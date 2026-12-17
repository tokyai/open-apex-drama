import 'dart:io';
import 'dart:typed_data';

/// WebDAV 地址的传输安全提示。
///
/// Manifest 为了自建 / 局域网 WebDAV 全局放开了明文 HTTP。局域网内明文可以
/// 接受；但地址指向局域网之外的主机时，账号密码（Basic 认证）与同步数据会
/// 明文过网。地址由用户自己填写，所以只提示、不拦截。
///
/// 返回提示文案；无需提示返回 null。
String? plaintextHttpWarning(String serverUrl) {
  final Uri? uri = Uri.tryParse(serverUrl.trim());
  if (uri == null ||
      !uri.isScheme('http') ||
      uri.host.isEmpty ||
      _isLocalHost(uri.host)) {
    return null;
  }
  return '当前是明文 HTTP，且服务器不在局域网内：账号密码与同步数据在网络上不加密，建议改用 https://';
}

/// 单段主机名、`.local` 这类本地域名，以及私网 / 回环 / 链路本地地址。
bool _isLocalHost(String host) {
  // IPv6 字面量在 Uri.host 里带着方括号。
  final String bare = host.startsWith('[')
      ? host.substring(1, host.length - 1)
      : host;
  final InternetAddress? address = InternetAddress.tryParse(bare);
  if (address != null) {
    return _isLocalAddress(address);
  }
  final String name = bare.toLowerCase();
  if (!name.contains('.')) {
    return true;
  }
  return const <String>{
    '.local',
    '.lan',
    '.home',
    '.home.arpa',
    '.internal',
    '.localhost',
    '.localdomain',
  }.any((String suffix) => name.endsWith(suffix));
}

bool _isLocalAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal) {
    return true;
  }
  final Uint8List bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    // 10/8、172.16/12、192.168/16 之外的公网地址不算本地。
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }
  // IPv6：唯一本地地址 fc00::/7。
  return (bytes[0] & 0xFE) == 0xFC;
}
