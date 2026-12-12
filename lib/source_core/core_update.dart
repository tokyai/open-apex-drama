// 作者：SHIXIAOYANG，2026/12/12。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../app_state/update_channel_prefs.dart';
import '../multi_source/source.dart';
import '../multi_source/source_http.dart';
import 'core_bundle.dart';
import 'local_core_runtime.dart';

/// 仅远程线路和更新入口共用。默认本地源不创建 WebView。
final sourceCore = CoreUpdate();

/// 测试可注入下载、签名及运行环境，正式包只信任编译时指定的公钥。
class CoreUpdate extends ChangeNotifier {
  CoreUpdate({
    this.root,
    this.appVersion,
    this.server,
    this.download = _download,
    this.verify = CoreBundle.verifySignature,
    this.digest,
    this.start = WasmCoreRuntime.start,
  });

  // 和其他客户端共用 HTTPS 入口，清单、版本目录与签名独立。
  static const _stableUrl = String.fromEnvironment(
    'CORE_UPDATE_URL',
    defaultValue: 'https://104.233.232.238:8443/apex-core/',
  );

  final Directory? root;
  final int? appVersion;
  final Uri? server;
  final Future<void> Function(Uri, File, int) download;
  final Future<void> Function(String, String) verify;
  final Future<String?> Function(File)? digest;
  final Future<LocalCoreRuntime> Function(CoreBundle, Directory) start;
  late Directory _root;
  late int _appVersion;
  Future<void> _stateQueue = Future<void>.value();
  Future<void>? _opening;
  Future<void>? _loading;
  Future<void>? _recovering;
  LocalCoreRuntime? _runtime;
  Set<String> _sources = {};
  int _highest = 0;
  int _active = 0;
  int _previous = 0;
  int _pending = 0;
  int _trial = 0;
  int _starting = 0;
  String _version = '';
  String _message = '';
  bool busy = false;
  String get versionLabel => _version.isEmpty ? '本地源' : _version;
  String get status {
    if (_message.isNotEmpty) return _message;
    if (server == null && _stableUrl.isEmpty) {
      return '此安装包未配置核心更新地址，远程线路会回退本地';
    }
    if (_trial != 0 && _trial == _pending) return '已下载 $_trial，首次访问远程源时启用';
    if (_pending != 0) return '已下载 $_pending，重启后生效 · 当前 $versionLabel';
    if (_active != 0) return '当前 $versionLabel · 按片源选择使用';
    return '未加载远程核心 · 使用本地源';
  }

  String get _statusForPending =>
      _trial == _pending ? '核心已下载，首次访问远程源时启用' : '核心已下载，重启后生效';

  /// 客户端兼容码从基础版本计算，避免分 ABI 的安装码偏移。
  static int baseVersion(String version) {
    final parts = version.split('.');
    if (parts.length != 3) throw const CoreBundleException('无法读取客户端版本');
    return int.parse(parts[0]) * 100 +
        int.parse(parts[1]) * 10 +
        int.parse(parts[2]);
  }

  Directory _folder(int version) =>
      Directory.fromUri(_root.uri.resolve('v$version/'));
  File get _state => File.fromUri(_root.uri.resolve('state.json'));

  // 状态只记录版本号。即使本机状态损坏，磁盘包也必须重新验签才能运行。
  Future<void> _open() async {
    _root =
        root ??
        Directory.fromUri(
          (await getApplicationSupportDirectory()).uri.resolve('source-core/'),
        );
    _appVersion =
        appVersion ?? baseVersion((await PackageInfo.fromPlatform()).version);
    await _root.create(recursive: true);
    if (!await _state.exists()) return;
    final state = await _readState();
    _highest = number(state['highest']);
    _active = number(state['active']);
    _previous = number(state['previous']);
    _pending = number(state['pending']);
    _version = text(state['label']);
    // 只在进程首次打开状态时认领待启用版本。安装过程绝不替换当前运行环境。
    _trial = _pending;
    if (number(state['starting']) != 0) {
      await _reject(number(state['starting']));
    }
  }

  Future<Json> _readState() async {
    // 损坏的状态文件不能让启动或后续手动更新永久失败。损坏时不尝试执行孤立工件。
    try {
      if (await _state.length() > 4096) throw const FormatException();
      final state = jsonDecode(await _state.readAsString());
      if (state is! Json) throw const FormatException();
      final highest = state['highest'];
      if (highest is! int || highest < 0 || highest > 9007199254740991) {
        throw const FormatException();
      }
      for (final key in ['active', 'previous', 'pending', 'starting']) {
        final version = state[key];
        if (version is! int || version < 0 || version > highest) {
          throw const FormatException();
        }
      }
      return state;
    } on FormatException {
      debugPrint('核心状态损坏，已停用磁盘包，等待重新验证下载');
      return {};
    }
  }

  // 下载和冷启动可能同时提交，按调用顺序写快照，保留尚未完成握手的崩溃标记。
  Future<void> _save() {
    final snapshot = jsonEncode({
      'highest': _highest,
      'active': _active,
      'previous': _previous,
      'pending': _pending,
      'starting': _starting,
      'label': _version,
    });
    final operation = _stateQueue.then((_) => _write(snapshot));
    // 原始失败交给提交方处理，后续保存仍可继续。
    _stateQueue = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _write(String snapshot) async {
    final temp = File.fromUri(_root.uri.resolve('state.tmp'));
    await temp.writeAsString(snapshot, flush: true);
    await temp.rename(_state.path);
  }

  Future<CoreBundle> _manifest(Directory directory) async {
    final file = File.fromUri(directory.uri.resolve('manifest.json'));
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file ||
        await file.length() > CoreBundle.manifestLimit) {
      throw const CoreBundleException('核心清单缺失或过大');
    }
    return CoreBundle.verify(
      envelope: await file.readAsBytes(),
      directory: directory,
      appVersion: _appVersion,
      verifySignature: verify,
    );
  }

  Future<void> _checkFiles(CoreBundle bundle) async {
    final digestOf = digest;
    if (digestOf == null) return bundle.verifyFiles();
    return bundle.verifyFiles(digestOf: digestOf);
  }

  // 预发布使用独立清单，服务端未配置时沿用稳定清单。
  Uri _endpoint() {
    const preview = String.fromEnvironment(
      'CORE_PREVIEW_URL',
      defaultValue: _stableUrl,
    );
    final url = updateChannelNotifier.value == UpdateChannel.prerelease
        ? preview
        : _stableUrl;
    final value = server ?? Uri.tryParse(url);
    if (value == null ||
        value.scheme != 'https' ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasQuery ||
        value.hasFragment) {
      throw const CoreBundleException('尚未配置 HTTPS 核心更新地址');
    }
    if (value.path.endsWith('/')) return value;
    return value.replace(path: '${value.path}/');
  }

  /// 启动和手动检查共用下载锁。只有清单验签通过、用户确认后才下载两个工件。
  Future<String> check(Future<bool> Function(CoreBundle) confirm) async {
    if (busy) return '正在检查核心更新';
    busy = true;
    _signal('正在检查远程核心…');
    Directory? staging;
    try {
      final endpoint = _endpoint();
      await (_opening ??= _open());
      await _loading;
      await _recovering;
      staging = await _root.createTemp('download-');
      await download(
        endpoint.resolve('manifest.json'),
        File.fromUri(staging.uri.resolve('manifest.json')),
        CoreBundle.manifestLimit,
      );
      final next = await _manifest(staging);
      if (next.version < _highest) return '已忽略旧版核心';
      if (next.version == _pending) return _statusForPending;
      if (next.version == _active) return '已是最新核心 ${next.coreVersion}';
      if (next.version == _highest) return '该版本已回退，等待新版核心';
      if (!await confirm(next)) return '已取消核心更新';
      for (final name in CoreBundle.requiredFiles) {
        _signal('正在下载 ${next.coreVersion}…');
        await download(
          endpoint.resolve('releases/${next.version}/$name'),
          File.fromUri(staging.uri.resolve(name)),
          next.files[name]!.size,
        );
      }
      _signal('正在校验远程核心…');
      await _checkFiles(next);
      await _loading;
      await _recovering;
      final target = _folder(next.version);
      // 仅清理此前在移入目录和保存状态之间中断的孤立版本。
      if (await target.exists()) await target.delete(recursive: true);
      await staging.rename(target.path);
      staging = null;
      final oldHighest = _highest;
      final oldPending = _pending;
      _highest = _pending = next.version;
      try {
        await _save();
      } catch (_) {
        _highest = oldHighest;
        _pending = oldPending;
        rethrow;
      }
      await _prune();
      return '核心 ${next.coreVersion} 已验证，下次启动生效';
    } finally {
      busy = false;
      _signal('');
      if (staging != null && await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  Future<void> _prune() async {
    // 不跟随链接，不清理尚未初始化的旧候选包和用户数据目录。
    final keep = {_active, _pending, _previous, _trial};
    await for (final entry in _root.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!RegExp(r'^v[1-9][0-9]*$').hasMatch(name)) continue;
      if (!keep.contains(int.parse(name.substring(1)))) {
        await entry.delete(recursive: true);
      }
    }
  }

  void _signal(String message) {
    _message = message;
    notifyListeners();
  }

  Future<void> _reject(int version) async {
    _starting = 0;
    if (_trial == version) _trial = 0;
    if (_pending == version) _pending = 0;
    if (_active == version) {
      _active = _previous;
      _previous = 0;
      _version = '';
    }
    await _save();
    _signal('核心 $version 不可用，已回退');
  }

  // 从磁盘启动前重新检查签名与文件摘要，握手通过后才提交活动版本。
  Future<void> _activate(int version) async {
    final bundle = await _manifest(_folder(version));
    if (bundle.version != version) throw const CoreBundleException('核心目录与清单不符');
    await _checkFiles(bundle);
    final data = Directory.fromUri(_root.uri.resolve('profiles/'));
    await data.create(recursive: true);
    _starting = version;
    await _save();
    final runtime = await start(bundle, data);
    try {
      final info = await _invoke(runtime, {
        'action': 'initialize',
        'directory': '/core',
      });
      final names = info['supportedSources'];
      if (info['runtimeABI'] != CoreBundle.runtimeABI ||
          info['version'] != bundle.coreVersion ||
          names is! List ||
          !DramaSource.values.every((source) => names.contains(source.name))) {
        throw const CoreRuntimeException('远程核心版本或能力不匹配');
      }
      if (_active != version) _previous = _active;
      _active = version;
      if (_pending == version) _pending = 0;
      _trial = 0;
      _version = bundle.coreVersion;
      _starting = 0;
      await _save();
      _sources = names.whereType<String>().toSet();
      _runtime = runtime;
      _signal('');
    } catch (_) {
      await runtime.close();
      rethrow;
    }
  }

  Future<void> _restore() async {
    await (_opening ??= _open());
    for (final version in {_trial, _active, _previous}) {
      if (version <= 0) continue;
      try {
        await _activate(version);
        return;
      } catch (error) {
        debugPrint('远程核心 $version 加载失败（${error.runtimeType}）');
        await _reject(version);
      }
    }
  }

  Future<void> _recover(LocalCoreRuntime failed) async {
    if (!identical(failed, _runtime)) return;
    _runtime = null;
    _sources.clear();
    await failed.close();
    await _reject(_active);
    _loading = _restore();
    await _loading;
  }

  /// 业务失败只影响当前请求。运行环境退出才隔离版本，并尝试恢复上一份核心。
  Future<Json> request(DramaSource source, String action, Json params) async {
    await _recovering;
    await (_loading ??= _restore());
    final runtime = _runtime;
    if (runtime == null) throw const SourceFailure('远程核心未就绪，请检查核心更新');
    if (!_sources.contains(source.name)) {
      throw const SourceFailure('已安装核心不支持此片源');
    }
    try {
      return await _invoke(runtime, {
        ...params,
        'source': source.name,
        'action': action,
      });
    } on CoreRuntimeException {
      _recovering ??= _recover(runtime).whenComplete(_finishRecovery);
      await _recovering;
      rethrow;
    }
  }

  void _finishRecovery() => _recovering = null;

  Future<Json> _invoke(LocalCoreRuntime runtime, Json input) async {
    final response = await runtime.request(jsonEncode(input));
    final Json result;
    try {
      result = object(jsonDecode(response));
    } on FormatException {
      throw const CoreRuntimeException('核心消息格式错误');
    } on SourceFailure {
      throw const CoreRuntimeException('核心消息结构错误');
    }
    if (result['runtimeFailure'] == true) {
      throw const CoreRuntimeException('远程核心异常退出');
    }
    if (result['ok'] != true) throw const SourceFailure('远程源暂不可用');
    return object(result['data']);
  }
}

// 清单和工件只来自同一 HTTPS 站点，限制下载时间、落盘大小和重定向。
Future<void> _download(Uri uri, File file, int limit) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  final manifest =
      limit == CoreBundle.manifestLimit && uri.path.endsWith('/manifest.json');
  final deadline = Timer(
    Duration(seconds: manifest ? 12 : 180),
    () => client.close(force: true),
  );
  try {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200 || response.contentLength > limit) {
      throw const CoreBundleException('核心下载失败或文件过大');
    }
    final output = file.openWrite();
    var size = 0;
    try {
      await for (final bytes in response) {
        size += bytes.length;
        if (size > limit) throw const CoreBundleException('核心文件大小不符');
        output.add(bytes);
        await output.flush();
      }
    } finally {
      await output.close();
    }
  } finally {
    deadline.cancel();
    client.close(force: true);
  }
}
