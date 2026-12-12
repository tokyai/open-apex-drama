// 作者：SHIXIAOYANG，2026/12/12。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'source.dart';

typedef Json = Map<String, dynamic>;

/// JSON 的业务标识有时是数字，有时是字符串，不把 null 当成字符串 ID。
String text(Object? value) {
  if (value is String || value is num) return '$value'.trim();
  return '';
}

/// 缺失的数量字段不展示，不能伪造集数。
int number(Object? value) => int.tryParse(text(value)) ?? 0;

/// 必需字段结构错误时显示失败，避免把接口变化显示成空片库。
Json object(Object? value) {
  if (value is Json) return value;
  throw const SourceFailure('片源返回的数据格式异常');
}

/// 列表中忽略非内容行，例如搜索接口插入的广告占位。
Iterable<Json> rows(Object? value) {
  if (value is List) return value.whereType<Json>();
  throw const SourceFailure('片源未返回列表');
}

/// 只连接适配器内固定的服务地址。关闭自动跳转，游客凭据不能随重定向发往第三方。
class SourceHttp {
  SourceHttp(this.client);
  final http.Client client;
  static const _limit = 3 * 1024 * 1024;
  static const _timeout = Duration(seconds: 20);
  static const webAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const mobileAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  /// 非空 [body] 表示 JSON POST。只在河果网页中读取内嵌 JSON，不执行脚本。
  Future<Json> request(
    String address, {
    Map<String, String> query = const {},
    Map<String, String> headers = const {},
    Json? body,
    bool nextPage = false,
    Map<String, String>? responseHeaders,
  }) async {
    final uri = Uri.parse(
      address,
    ).replace(queryParameters: query.isEmpty ? null : query);
    final request = http.Request(body == null ? 'GET' : 'POST', uri);
    request.followRedirects = false;
    request.headers.addAll({
      'User-Agent': webAgent,
      'Referer': '${uri.origin}/',
      ...headers,
    });
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    // 限制整次响应的等待时间与解压后体积，失败时不暴露请求参数。
    try {
      final response = await _receive(request).timeout(_timeout);
      responseHeaders?.addAll(response.headers);
      var content = utf8.decode(response.bodyBytes);
      if (nextPage) content = _nextData(content);
      final data = object(jsonDecode(content));
      if (nextPage) return object(object(data['props'])['pageProps']);
      return data;
    } on TimeoutException {
      throw const SourceFailure('片源响应超时，请稍后重试');
    } on http.ClientException {
      throw const SourceFailure('无法连接片源，请检查网络');
    } on IOException {
      throw const SourceFailure('片源网络请求失败');
    } on FormatException {
      throw const SourceFailure('片源返回的数据格式异常');
    }
  }

  Future<http.Response> _receive(http.Request request) async {
    final response = await client.send(request);
    final bytes = BytesBuilder(copy: false);
    // 使用 await for 逐块限制内存，抛错时 Dart 会取消当前流的订阅。
    await for (final chunk in response.stream.timeout(_timeout)) {
      if (bytes.length + chunk.length > _limit) {
        throw const SourceFailure('片源响应过大');
      }
      bytes.add(chunk);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SourceFailure('片源暂不可用（HTTP ${response.statusCode}）');
    }
    return http.Response.bytes(
      bytes.takeBytes(),
      response.statusCode,
      headers: response.headers,
    );
  }

  String _nextData(String html) {
    final start = RegExp(
      r'''<script\b[^>]*\bid=["']__NEXT_DATA__["'][^>]*>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (start == null) throw const SourceFailure('河果页面缺少剧集数据');
    final end = html.indexOf('</script>', start.end);
    if (end < 0) throw const SourceFailure('河果页面数据不完整');
    return html.substring(start.end, end);
  }

  final _guests = <DramaSource, Future<String>>{};

  /// 两个站点各自使用本机随机游客标识，令牌仅在内存中复用，失败后允许重试。
  Future<String> guest(DramaSource source) async {
    final pending = _guests.putIfAbsent(source, () => _login(source));
    try {
      return await pending;
    } catch (_) {
      forgetGuest(source);
      rethrow;
    }
  }

  /// 片源拒绝游客请求后，下一次由用户重试时重新建立游客会话。
  void forgetGuest(DramaSource source) => _guests.remove(source);

  Future<String> _login(DramaSource source) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'multiSource.${source.name}.device.v1';
    var device = prefs.getString(key);
    if (device == null || device.isEmpty) {
      final random = Random.secure();
      final bytes = List.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 15) | 64;
      bytes[8] = (bytes[8] & 63) | 128;
      final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      device =
          '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
      if (!await prefs.setString(key, device)) {
        throw const SourceFailure('无法保存片源游客标识');
      }
    }
    // 游客登录只发到本源固定地址，不使用红果账户或用户设备信息。
    String token;
    if (source == DramaSource.yaguo) {
      final data = await request(
        'https://u.shytkjgs.com/user/v1/account/login',
        headers: {'User-Agent': 'okhttp/5.1.0', 'platform': '1'},
        body: {'device': device},
      );
      if (data['code'] != 'ok') throw const SourceFailure('芽果游客服务暂不可用');
      token = text(object(data['data'])['token']);
    } else if (source == DramaSource.huangju) {
      final data = await request(
        'https://api.huangju.net/auth/guest',
        headers: huangjuHeaders,
        body: {'deviceId': device},
      );
      token = text(data['token']);
    } else {
      throw const SourceFailure('该源没有游客服务');
    }
    if (token.isEmpty) throw const SourceFailure('片源未返回游客凭据');
    return token;
  }

  static const huangjuHeaders = {
    'User-Agent': mobileAgent,
    'Origin': 'https://huangju.net',
    'Referer': 'https://huangju.net/',
    'Accept': 'application/json, text/plain, */*',
  };
}
