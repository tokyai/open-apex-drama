/// 下载目录与文件名的路径段准入规则。
///
/// ID 来自远端接口并直接拼进磁盘路径，所以写盘之前必须过这里：
/// - 远端下发的 ID 走最严的 [isSafeId] / [requireSafeId]；
/// - 从磁盘扫描出来的名字（用户可能改过）只挡越界，见 [requireNoTraversal]。
class DownloadIds {
  const DownloadIds._();

  /// 远端下发的 ID 只允许字母数字与 `_` `-`：先挡住路径分隔符与 `..`，
  /// 写盘就不会越出下载根目录。
  static final RegExp _safeId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// Windows 的保留设备名：拼出来的目录要么建不出来，要么指向设备。
  static final RegExp _reservedName = RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  );

  /// [dramaId] / [episodeId] 能否用作下载目录与文件名。
  static bool isSafeId(String id) =>
      _safeId.hasMatch(id) && !_reservedName.hasMatch(id);

  /// 同 [isSafeId]，不合规抛 [ArgumentError]。
  static String requireSafeId(String id) {
    if (!isSafeId(id)) {
      throw ArgumentError.value(
        id,
        'id',
        '下载 ID 只能包含字母、数字、下划线与短横线',
      );
    }
    return id;
  }

  /// 路径段不能带分隔符、控制字符，也不能是 `.` / `..`。比 [requireSafeId]
  /// 宽：删除与本地探测拿到的 ID 来自磁盘上的文件名（用户可能改过），
  /// 只需保证不越界。
  static String requireNoTraversal(String segment) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains(RegExp(r'[\\/\x00]'))) {
      throw ArgumentError.value(segment, 'id', '路径段不合法');
    }
    return segment;
  }
}
