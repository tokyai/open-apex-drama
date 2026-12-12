// 作者：SHIXIAOYANG，日期：2026/11/22。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'core_bundle.dart';
import 'core_host.dart';

/// 宿主退出、Wasm 故障或协议损坏；与正常的上游解析失败区分，供版本回退使用。
class CoreRuntimeException extends CoreBundleException {
  const CoreRuntimeException(super.message);
}

/// 远程核心在本机执行，测试可注入内存实现。
abstract class LocalCoreRuntime {
  /// 在设备上执行一个核心动作，返回统一业务协议的 JSON。
  Future<String> request(String body);

  /// 释放该版本的运行环境，不删除已下载工件或用户数据。
  Future<void> close();
}

/// Android 的系统 WebView 只运行本机 Go WebAssembly，没有页面布局。
class WasmCoreRuntime implements LocalCoreRuntime {
  WasmCoreRuntime._(this.bundle, this.host, this.channel);
  final CoreBundle bundle;
  final CoreHost host;
  final MethodChannel channel;
  final _ready = Completer<void>();
  final _pending = <String, Completer<String>>{};
  final _session = base64UrlEncode(
    List<int>.generate(24, (_) => Random.secure().nextInt(256)),
  );
  HttpServer? _server;
  var _sequence = 0;
  bool _closed = false;
  bool _failed = false;

  /// 加载已验证的本地工件；加载或握手失败时销毁整份环境，允许恢复上一版。
  static Future<WasmCoreRuntime> start(
    CoreBundle bundle,
    Directory directory,
  ) async {
    final runtime = WasmCoreRuntime._(
      bundle,
      CoreHost(directory),
      const MethodChannel('apexduanju/core_runtime'),
    );
    // 先注册响应通道和本地 HTTP，避免 WebView 完成握手时 Dart 尚未准备好。
    runtime.channel.setMethodCallHandler(runtime._event);
    // 原生通道可能先报告失败再返回 start，预先监听以免出现未处理的异步错误。
    unawaited(runtime._ready.future.catchError((Object _) {}));
    try {
      final runner = await rootBundle.loadString('assets/core/runner.js');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      runtime._server = server;
      server.listen((request) => unawaited(runtime._serve(request, runner)));
      final address = 'http://localhost:${server.port}/${runtime._session}/';
      await runtime.channel.invokeMethod<void>('start', {
        'url': address,
        'session': runtime._session,
      });
      await runtime._ready.future.timeout(const Duration(seconds: 10));
      return runtime;
    } catch (_) {
      await runtime.close();
      rethrow;
    }
  }

  Future<void> _event(MethodCall call) async {
    // 每份 WebView 有独立 session，旧版本的迟到消息不能完成新版本的请求。
    final arguments = call.arguments;
    if (_closed ||
        call.method != 'event' ||
        arguments is! Map ||
        arguments['session'] != _session ||
        arguments['message'] is! String) {
      return;
    }
    try {
      final event = jsonDecode(arguments['message'] as String);
      if (event is! Map) throw const CoreRuntimeException('本地核心消息格式无效');
      switch (event['type']) {
        case 'ready':
          if (!_ready.isCompleted) _ready.complete();
        case 'response':
          final result = _pending.remove(event['id']);
          final body = event['body'];
          if (result == null) return;
          if (body is! String || body.length > 8 * 1024 * 1024) {
            result.completeError(const CoreRuntimeException('本地核心响应无效'));
          } else {
            result.complete(body);
          }
        case 'fatal':
          _fail();
      }
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    _failed = true;
    const error = CoreRuntimeException('本地核心运行环境已退出');
    if (!_ready.isCompleted) _ready.completeError(error);
    for (final result in _pending.values) {
      if (!result.isCompleted) result.completeError(error);
    }
    _pending.clear();
  }

  @override
  Future<String> request(String body) async {
    if (_closed || _failed || !_ready.isCompleted) {
      throw const CoreRuntimeException('本地核心未就绪');
    }
    // 并发满时只降级本次调用，不能把整个版本标记为损坏。
    if (_pending.length >= 3) throw const CoreBundleException('核心繁忙');
    // 真实数据目录只保留在 Dart，Wasm 始终使用受限的虚拟 /core。
    final input = jsonDecode(body);
    var encoded = body;
    if (input is Map && input['action'] == 'initialize') {
      encoded = jsonEncode({...input, 'directory': '/core'});
    }
    final id = '${++_sequence}';
    final result = Completer<String>();
    unawaited(result.future.catchError((Object _) => ''));
    _pending[id] = result;
    try {
      // jsonEncode 保护业务参数边界，不允许剧名或请求字符串变成 JS 代码。
      await channel.invokeMethod<void>('evaluate', {
        'script':
            'duanjuWasmRequest(${jsonEncode(id)}, ${jsonEncode(encoded)});',
      });
      return await result.future.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw const CoreRuntimeException('本地核心响应超时');
    } on MissingPluginException {
      throw const CoreRuntimeException('本地核心通道已关闭');
    } on PlatformException {
      throw const CoreRuntimeException('本地核心运行环境不可用');
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> _serve(HttpRequest request, String runner) async {
    final prefix = '/$_session/';
    try {
      // 服务只监听 loopback；host 属性已去掉端口，须分别验证主机和端口才能接受真实 WebView 请求。
      if (_closed ||
          !request.uri.path.startsWith(prefix) ||
          request.headers.host != 'localhost' ||
          request.headers.port != _server?.port) {
        request.response.statusCode = HttpStatus.notFound;
        return;
      }
      final name = request.uri.path.substring(prefix.length);
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      request.response.headers.set('X-Content-Type-Options', 'nosniff');
      if (request.method == 'POST' && (name == 'host' || name == 'cancel')) {
        await _hostRequest(request, cancel: name == 'cancel');
        return;
      }
      if (request.method != 'GET') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      if (name.isEmpty) {
        request.response.headers.contentType = ContentType.html;
        request.response.headers.set(
          'Content-Security-Policy',
          "default-src 'none'; script-src 'self' 'unsafe-eval'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'",
        );
        request.response.write(
          '<!doctype html><meta charset="utf-8">'
          '<script src="wasm_exec.js"></script><script src="runner.js"></script>',
        );
        return;
      }
      if (name == 'runner.js') {
        request.response.headers.contentType = ContentType(
          'application',
          'javascript',
          charset: 'utf-8',
        );
        request.response.write(runner);
        return;
      }
      if (!const {'core.wasm', 'wasm_exec.js'}.contains(name)) {
        request.response.statusCode = HttpStatus.notFound;
        return;
      }
      final file = File.fromUri(bundle.directory.uri.resolve(name));
      request.response.headers.contentType = name.endsWith('.wasm')
          ? ContentType('application', 'wasm')
          : ContentType('application', 'javascript');
      await request.response.addStream(file.openRead());
    } catch (_) {
      request.response.statusCode = HttpStatus.internalServerError;
    } finally {
      await request.response.close();
    }
  }

  Future<void> _hostRequest(HttpRequest request, {required bool cancel}) async {
    // 按块限制入参，HTTP 正文包含 Base64 时仍有明确的内存上限。
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (bytes.length + chunk.length > 12 * 1024 * 1024) {
        throw const CoreBundleException('本机宿主请求过大');
      }
      bytes.add(chunk);
    }
    final input = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (input is! Map ||
        input['id'] is! String ||
        !RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(input['id'] as String)) {
      throw const CoreBundleException('本机宿主请求无效');
    }
    request.response.headers.contentType = ContentType.json;
    if (cancel) {
      host.cancel(input['id'] as String);
      request.response.write('{"ok":true,"data":{}}');
      return;
    }
    try {
      final parameters = input['parameters'];
      if (input['method'] is! String || parameters is! Map) {
        throw const CoreBundleException('本机宿主参数无效');
      }
      final result = await host.handle(
        input['id'] as String,
        input['method'] as String,
        Map<String, dynamic>.from(parameters),
      );
      request.response.write(jsonEncode({'ok': true, 'data': result}));
    } catch (_) {
      request.response.write('{"ok":false}');
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _fail();
    // 先停止运行环境，再关闭本机 HTTP 和正在执行的上游请求。
    try {
      await channel.invokeMethod<void>('stop');
    } on PlatformException {
      // 缺少系统 WebView 时同样释放其他资源，启动继续使用内置核心。
    } on MissingPluginException {
      // 桌面测试没有移动平台通道，不能让回收失败掩盖原始加载错误。
    }
    channel.setMethodCallHandler(null);
    await _server?.close(force: true);
    await host.close();
  }
}
