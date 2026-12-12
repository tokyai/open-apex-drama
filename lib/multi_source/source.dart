// 作者：SHIXIAOYANG，2026/12/12。
import 'dart:convert';

/// 与 jihuiduanju 默认核心的源名保持一致。名称只作显示，枚举名用于持久身份。
enum DramaSource {
  hongguo('红果短剧', {}),
  huangguoai('黄果AI', {
    '': '全库热门',
    'new': '最新上架',
    'original': '黄果原创',
    'ai-duanju': 'AI 短剧',
    'ai-manju': 'AI 漫剧',
    // 题材接口使用中文标签名，数字 ID 和站点导航中的拼音都会返回空列表。
    '都市': '都市',
    '穿越': '穿越',
    '逆袭': '逆袭',
    '重生': '重生',
    '系统': '系统',
    '古风': '古风',
    '玄幻': '玄幻',
    '奇幻': '奇幻',
    '甜宠': '甜宠',
    '悬疑': '悬疑',
    '职场': '职场',
    '乡村': '乡村',
    '脑洞': '脑洞',
    '超能力': '超能力',
    '复仇': '复仇',
    '武侠': '武侠',
  }),
  yaguo('芽果短剧', {'1': '剧场', '9': '榜单'}),
  xingguo('星果短剧', {
    '1287': '推荐一',
    '1288': '推荐二',
    '1289': '推荐三',
    '1290': '推荐四',
    '1291': '推荐五',
  }),
  fanguo('饭果短剧', {
    '都市': '都市',
    '甜宠': '甜宠',
    '逆袭': '逆袭',
    '战神': '战神',
    '古装': '古装',
    '穿越': '穿越',
    '萌宝': '萌宝',
  }),
  heguo('河果短剧', {
    '': '全部',
    '462': '甜宠',
    '1102': '古装仙侠',
    '1145': '现代言情',
    '1170': '青春',
    '585': '豪门恩怨',
    '417-464': '逆袭',
    '439-465': '重生',
    '1159': '系统',
    '1147': '总裁',
    '943': '职场商战',
  }),
  huangju('剧果短剧', {
    '': '全部',
    'urban': '都市',
    'modern-romance': '现言',
    'romance': '爱情',
    'fantasy': '玄幻',
    'brain-hole': '脑洞',
    'suspense': '悬疑',
    'chuan-yue': '穿越',
    'qing-chun': '青春',
    'xian-xia': '仙侠',
    'adult': '成人',
  }),
  bili('B站短剧', {'': '热门短剧'});

  const DramaSource(this.label, this.categories);

  final String label;
  final Map<String, String> categories;

  /// 未知的旧设置不允许落到其他片源。
  static DramaSource? fromName(String name) {
    for (final source in values) {
      if (source.name == name) return source;
    }
    return null;
  }
}

/// 只传递可展示的故障原因，避免响应原文、临时地址出现在界面或日志里。
class SourceFailure implements Exception {
  const SourceFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 历史、收藏和下载都以原有字符串 ID 为键。分隔符不能落入编码段，
/// 也不能使用 Windows 文件名不接受的冒号。ID 不携带 URL 和请求头。
class SourceId {
  const SourceId(this.source, this.series, [this.episode = '']);

  final DramaSource source;
  final String series;
  final String episode;
  static const _prefix = 'ms1.';

  /// 保留整个前缀，损坏的扩展 ID 也不能发给红果 SDK。
  static bool isExternal(String id) => id.startsWith(_prefix);

  /// 展示层只判断来源，损坏的历史条目由实际取详情时统一报错。
  static bool belongsTo(String id, DramaSource source) =>
      id.startsWith('$_prefix${source.name}.');

  static String _encode(String value) =>
      base64Url.encode(utf8.encode(value)).replaceAll('=', '');

  String get seriesId => '$_prefix${source.name}.${_encode(series)}';

  /// 按实际分集身份寻址，跨进程打开时无需依赖上一次浏览的片源。
  String episodeId(String key) => '$seriesId.${_encode(key)}';

  /// 校验分段数量和编码，跨设备恢复的记录同样按不可信输入处理。
  static SourceId parse(String value, {bool episode = false}) {
    const invalid = SourceFailure('片源或剧集标识无效');
    if (!isExternal(value) || value.length > 1024) throw invalid;
    final parts = value.split('.');
    if (parts.length != (episode ? 4 : 3)) throw invalid;
    final source = DramaSource.fromName(parts[1]);
    if (source == null || source == DramaSource.hongguo) throw invalid;
    try {
      final series = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[2])),
      );
      final key = episode
          ? utf8.decode(base64Url.decode(base64Url.normalize(parts[3])))
          : '';
      final id = SourceId(source, series, key);
      if (series.isEmpty || (episode && key.isEmpty)) throw invalid;
      final canonical = episode ? id.episodeId(key) : id.seriesId;
      if (value != canonical) throw invalid;
      return id;
    } on FormatException {
      throw invalid;
    }
  }
}
