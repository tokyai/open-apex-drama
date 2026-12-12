// 从 jihuiduanju 普通核心的目录和详情字段映射到 ApexDrama。SHIXIAOYANG，2026/12/12。
import 'package:flutter/material.dart' show Color;

import '../models/catalog.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import 'source.dart';
import 'source_http.dart';

/// 只在内存保留上游分集信息。临时媒体地址不写入观看记录。
class SourceEpisode {
  const SourceEpisode(
    this.key,
    this.title, {
    this.url = '',
    this.available = true,
    this.order = 0,
  });
  final String key;
  final String title;
  final String url;
  final bool available;
  final int order;
}

/// 详情和选集来自同一份响应，避免页面同时请求两次上游。
class SourceDetail {
  SourceDetail(Drama summary, List<SourceEpisode> chapters) {
    final id = SourceId.parse(summary.id);
    // 原播放器用连续序号选集。上游的真实集号和 ID 始终留在分集键里。
    final ordered = chapters.every((chapter) => chapter.order > 0);
    if (ordered) chapters.sort(_byEpisode);
    for (final chapter in chapters) {
      final key = id.episodeId(chapter.key);
      if (chapter.key.isEmpty || byId.containsKey(key)) {
        throw const SourceFailure('片源返回的分集标识缺失或重复');
      }
      byId[key] = chapter;
      episodes.add(
        EpisodeInfo(
          id: key,
          seriesId: summary.id,
          number: episodes.length + 1,
          title: chapter.title.isEmpty
              ? '第${episodes.length + 1}集'
              : chapter.title,
          playable: chapter.available,
        ),
      );
    }
    if (episodes.isEmpty) throw const SourceFailure('该片源暂无可用分集');
    drama = _withEpisodes(summary, [for (final ep in episodes) ep.title]);
  }

  static int _byEpisode(SourceEpisode a, SourceEpisode b) =>
      a.order.compareTo(b.order);
  late final Drama drama;
  final episodes = <EpisodeInfo>[];
  final byId = <String, SourceEpisode>{};
}

/// 星果只提供分集。即使冷启动或从收藏进入，也保留入口已有的剧名和封面。
Drama detailDrama(Drama initial, Drama? fetched) {
  if (fetched == null) return initial;
  if (!SourceId.belongsTo(fetched.id, DramaSource.xingguo)) return fetched;
  return _withEpisodes(initial, fetched.episodeTitles);
}

// 上游标注的总集数可能包含未发布的分集，续播和选集都以实际列表为准。
Drama _withEpisodes(Drama item, List<String> titles) => Drama(
  id: item.id,
  title: item.title,
  kind: item.kind,
  category: item.category,
  tags: item.tags,
  episodes: titles.length,
  rating: item.rating,
  viewers: item.viewers,
  description: item.description,
  coverColors: item.coverColors,
  coverUrl: item.coverUrl,
  badge: item.badge,
  episodeTitles: titles,
);

/// 只接受标准 HTTP(S) 内容地址，拒绝本机地址、嵌入凭据和非标准端口。
Uri? contentUri(String value) {
  if (value.isEmpty || value.length > 8192) return null;
  final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return null;
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (uri.port != 80 && uri.port != 443) return null;
  if (!RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(uri.host)) return null;
  if (uri.host.endsWith('.localhost') || uri.host.endsWith('.local')) {
    return null;
  }
  return uri;
}

/// 部分源把题材列表放在字符串数组里，河果则用带名称的对象。
String categories(Object? value) {
  if (value is! List) return text(value);
  final labels = <String>[];
  for (final item in value) {
    final name = item is Json ? text(item['name']) : text(item);
    if (name.isNotEmpty) labels.add(name);
  }
  return labels.join('/');
}

/// 原项目的历史会保留 category，附上片源名后同名作品也可区分。
Drama sourceDrama(
  SourceId id, {
  required String title,
  String cover = '',
  String category = '',
  String description = '',
  int episodes = 0,
}) {
  if (title.isEmpty || id.series.isEmpty) throw const SourceFailure('剧集信息缺失');
  final label = id.source.label;
  return Drama(
    id: id.seriesId,
    title: title,
    kind: '短剧',
    category: category.isEmpty ? label : '$label · $category',
    tags: [label, if (category.isNotEmpty) ...category.split('/')],
    episodes: episodes,
    description: description,
    rating: 0,
    viewers: '',
    coverUrl: contentUri(cover)?.toString() ?? '',
    coverColors: const [
      Color(0xff846693),
      Color(0xff503d64),
      Color(0xff282238),
    ],
    episodeTitles: const [],
  );
}

/// 按源内 ID 去重。目录和详情共用字段映射，防止收藏恢复后身份变化。
DramaPage sourcePage(
  Iterable<Json> entries,
  Drama? Function(Json) parse,
  bool more,
  int page,
) {
  final seen = <String>{};
  final items = <Drama>[];
  for (final entry in entries) {
    final drama = parse(entry);
    if (drama != null && seen.add(drama.id)) items.add(drama);
  }
  final hasMore = more && items.isNotEmpty;
  return DramaPage(
    items: items,
    hasMore: hasMore,
    cursor: hasMore ? '${page + 1}' : '',
  );
}

/// 每个源只需要实现目录和详情。播放前还要额外取址的源覆写 resolve。
abstract class SourceAdapter {
  const SourceAdapter(this.http);
  final SourceHttp http;

  /// 只查询指定片源的一页。关键词非空时不能回退到分类浏览。
  Future<DramaPage> catalog(String category, String query, int page);

  /// 校验上游作品身份，再交给原有详情和播放器。
  Future<SourceDetail> detail(SourceId id);

  /// 明文直链由详情提供，其他源按需请求选中分集。
  Future<StreamInfo> resolve(SourceId id, SourceEpisode chapter) async =>
      stream(chapter.url);

  List<String> get mediaDomains;
  Map<String, String> get headers;

  /// 直链源在选集时就标出不可用的分集，正式播放仍会再次检查。
  bool hasMedia(String url) {
    final uri = contentUri(url);
    return uri != null && allowsHost(uri.host);
  }

  /// 只把本站媒体地址交给播放器，登录头不进入流模型。
  StreamInfo stream(
    String url, {
    bool hls = false,
    Map<String, String> extra = const {},
  }) {
    final uri = contentUri(url);
    if (uri == null || !allowsHost(uri.host)) {
      throw const SourceFailure('该集没有兼容的播放地址');
    }
    return StreamInfo(
      definition: '默认',
      url: uri.toString(),
      backupUrl: '',
      hls: hls,
      httpHeaders: {...headers, ...extra},
    );
  }

  /// 域名匹配必须停在标签边界，不能只比对字符串末尾。
  bool allowsHost(String host) {
    for (final domain in mediaDomains) {
      if (host == domain || host.endsWith('.$domain')) return true;
    }
    return false;
  }
}
