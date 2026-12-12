// 作者：SHIXIAOYANG，日期：2026/11/21。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'core_bundle.dart';

/// 本地核心只能请求上游 HTTP 和读写自己的游客档案，不能操作界面、账号或视频。
class CoreHost {
  CoreHost(this.directory);
  static const bodyLimit = 8 * 1024 * 1024;
  static const fileLimit = 1024 * 1024;
  final Directory directory;
  final _clients = <String, HttpClient>{};
  Future<void> _fileWrites = Future<void>.value();
  bool _closed = false;

  /// 分派固定的宿主能力；错误不返回签名 URL、原始上游正文或真实文件路径。
  Future<Map<String, dynamic>> handle(
    String id,
    String method,
    Map<String, dynamic> parameters,
  ) async {
    if (_closed) throw const CoreBundleException('本机核心宿主已关闭');
    switch (method) {
      case 'http':
        return _http(id, parameters);
      case 'readFile':
        await _fileWrites;
        final file = await _file(parameters['path']);
        if (!await file.exists()) return {'exists': false, 'content': ''};
        if (await file.length() > fileLimit) {
          throw const CoreBundleException('游客档案过大');
        }
        return {
          'exists': true,
          'content': base64Encode(await file.readAsBytes()),
        };
      case 'writeFile':
        await _changeFile(parameters, remove: false);
        return {};
      case 'removeFile':
        await _changeFile(parameters, remove: true);
        return {};
      default:
        throw const CoreBundleException('本地核心请求了未开放的宿主能力');
    }
  }

  Future<Map<String, dynamic>> _http(
    String id,
    Map<String, dynamic> parameters,
  ) async {
    // 更新包可以更新上游接口，但不能把本机桥接变成内网探测或无限请求入口。
    final address = Uri.tryParse('${parameters['url'] ?? ''}');
    final method = parameters['method'];
    if (address == null ||
        !_publicAddress(address) ||
        !const {'GET', 'POST', 'HEAD'}.contains(method) ||
        _clients.length >= 12 ||
        _clients.containsKey(id)) {
      throw const CoreBundleException('本地核心 HTTP 请求无效');
    }
    final encoded = parameters['body'];
    if (encoded is! String || encoded.length > (bodyLimit * 4 ~/ 3 + 8)) {
      throw const CoreBundleException('本地核心 HTTP 正文无效');
    }
    final body = base64Decode(encoded);
    if (body.length > bodyLimit) throw const CoreBundleException('HTTP 正文过大');

    // 每个 HTTP 有独立客户端，取消单个请求可以关闭真实连接。
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..autoUncompress = false
      ..findProxy = _direct
      ..connectionFactory = _connect;
    _clients[id] = client;
    final deadline = Timer(
      const Duration(seconds: 20),
      () => client.close(force: true),
    );
    try {
      final request = await client.openUrl(method as String, address);
      request.followRedirects = false;
      final headers = parameters['headers'];
      if (headers is! Map || headers.length > 64) {
        throw const CoreBundleException('本地核心 HTTP 请求头无效');
      }
      for (final entry in headers.entries) {
        final values = entry.value;
        if (entry.key is! String ||
            values is! List ||
            !values.every((value) => value is String) ||
            values.length > 8) {
          throw const CoreBundleException('本地核心 HTTP 请求头无效');
        }
        final name = entry.key as String;
        // Host 与消息边界由宿主决定，不能由下发的代码覆盖。
        if (const {
          'host',
          'transfer-encoding',
          'content-length',
          'connection',
          'proxy-authorization',
          'upgrade',
        }.contains(name.toLowerCase())) {
          continue;
        }
        request.headers.set(name, values);
      }
      if (body.isNotEmpty) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();

      // 原始 gzip 字节和多条 Set-Cookie 原样交回 Go，签名和解压仍由更新包负责。
      final content = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (content.length + chunk.length > bodyLimit) {
          throw const CoreBundleException('上游响应超过大小上限');
        }
        content.add(chunk);
      }
      final responseHeaders = <String, List<String>>{};
      response.headers.forEach(
        (name, values) => responseHeaders[name] = List.of(values),
      );
      return {
        'status': response.statusCode,
        'headers': responseHeaders,
        'body': base64Encode(content.takeBytes()),
      };
    } finally {
      deadline.cancel();
      _clients.remove(id);
      client.close(force: true);
    }
  }

  // 新增上游域名需要随壳审核，接口路径、参数和业务处理在核心内独立升级。
  static const _upstreams = {
    'api5-normal-sinfonlinea.fqnovel.com',
    'api5-normal-sinfonlineb.fqnovel.com',
    'log5-applog-lq.fqnovel.com',
    'reading.snssdk.com',
    'mssdk.zijieapi.com',
    'hongguoduanju.com',
    'xifan-api-cn.youlishipin.com',
    'www.kuaikaw.cn',
    'api.huangju.net',
    'huangguodrama.io',
    'app.whjzjx.cn',
    'u.shytkjgs.com',
    'api.bilibili.com',
    'read.api.duodutek.com',
  };

  bool _publicAddress(Uri address) {
    if (address.userInfo.isNotEmpty || address.hasFragment) return false;
    return address.scheme == 'https' &&
        address.port == 443 &&
        _upstreams.contains(address.host);
  }

  String _direct(Uri address) => 'DIRECT';

  // 先核对解析结果，再固定该 IP 发起连接。TLS 仍校验原始主机名。
  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (proxyHost != null || !_publicAddress(uri)) {
      throw const CoreBundleException('核心不允许访问此地址');
    }
    final addresses = await InternetAddress.lookup(uri.host)
        .timeout(const Duration(seconds: 6));
    final ip = addresses.where(_publicIP).firstOrNull;
    if (ip == null || _closed) throw const CoreBundleException('片源未解析到公网地址');
    return SecureSocket.startConnect(ip, uri.port);
  }

  bool _publicIP(InternetAddress ip) {
    final bytes = ip.rawAddress;
    if (ip.isLoopback ||
        ip.isLinkLocal ||
        ip.isMulticast ||
        ip.address == '0.0.0.0' ||
        ip.address == '::') {
      return false;
    }
    if (bytes.length == 4) {
      return bytes[0] != 0 &&
          bytes[0] < 224 &&
          bytes[0] != 10 &&
          !(bytes[0] == 100 && bytes[1] >= 64 && bytes[1] < 128) &&
          bytes[0] != 127 &&
          !(bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) &&
          !(bytes[0] == 192 && bytes[1] == 168);
    }
    // 只允许全球单播，排除本地地址及 IPv4 映射地址。
    return (bytes[0] & 0xe0) == 0x20;
  }

  Future<File> _file(dynamic path) async {
    // 核心只能访问自身的游客档案，不能读写壳的设置、更新文件或播放记录。
    if (path is! String ||
        !const {
          '/core/hongguo_device.json',
          '/core/hongguo_signer.json',
          '/core/huangju-device.txt',
          '/core/yaguo-device.txt',
        }.contains(path)) {
      throw const CoreBundleException('本地核心档案路径无效');
    }
    final file = File.fromUri(
      directory.uri.resolve(path.substring('/core/'.length)),
    );
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const CoreBundleException('本地核心档案不能是链接或目录');
    }
    return file;
  }

  Future<void> _changeFile(
    Map<String, dynamic> parameters, {
    required bool remove,
  }) {
    // 写操作串行落盘，读取会等已开始的写入完成。
    final operation = _fileWrites.then(
      (_) => _writeFile(parameters, remove: remove),
    );
    _fileWrites = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _writeFile(
    Map<String, dynamic> parameters, {
    required bool remove,
  }) async {
    final file = await _file(parameters['path']);
    if (remove) {
      if (await file.exists()) await file.delete();
      return;
    }
    final encoded = parameters['content'];
    if (encoded is! String || encoded.length > fileLimit * 4 ~/ 3 + 8) {
      throw const CoreBundleException('本地核心档案内容无效');
    }
    final content = base64Decode(encoded);
    if (content.length > fileLimit) throw const CoreBundleException('游客档案过大');
    final temporary = await directory.createTemp('core-write-');
    try {
      final staged = File.fromUri(temporary.uri.resolve('profile'));
      await staged.writeAsBytes(content, flush: true);
      await _file(parameters['path']);
      await staged.rename(file.path);
    } finally {
      // temporary 由应用在核心数据目录随机创建，清理不会进入视频或用户记录目录。
      await temporary.delete(recursive: true);
    }
  }

  /// 取消对应的上游连接，不把一次取消扩大为所有播放请求的失败。
  void cancel(String id) => _clients.remove(id)?.close(force: true);

  /// 核心退出后关闭全部连接，并等待已开始的原子档案写入结束。
  Future<void> close() async {
    _closed = true;
    for (final client in _clients.values.toList()) {
      client.close(force: true);
    }
    _clients.clear();
    await _fileWrites;
  }
}
