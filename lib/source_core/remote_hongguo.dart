// 作者：SHIXIAOYANG，2026/12/12。
import '../data/mappers.dart';
import '../data/repository/repositories.dart';
import '../models/catalog.dart';
import '../models/danmaku_cue.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import '../models/series_detail.dart';
import '../multi_source/source.dart';
import '../multi_source/source_adapter.dart';
import '../multi_source/source_http.dart';
import 'core_update.dart';
import 'remote_sources.dart';

const _source = DramaSource.hongguo;

// 红果的历史和播放器都用裸 ID，只有跨核心调用时添加限定前缀。
String _id(Json item) {
  final id = text(item['sourceId']);
  if (item['source'] != 'hongguo' ||
      item['id'] != 'hongguo:$id' ||
      !RegExp(r'^\d+$').hasMatch(id)) {
    throw const SourceFailure('远程红果作品标识无效');
  }
  return id;
}

Drama _drama(Json item) {
  final id = _id(item);
  final title = text(item['title']);
  if (title.isEmpty) throw const SourceFailure('红果剧名缺失');
  final tags = item['subtitles'];
  final kind = text(item['kind']);
  final count = number(item['seasonCount']);
  return Drama(
    id: id,
    title: title,
    kind: kind.isEmpty ? '短剧' : kind,
    category: text(item['category']),
    tags: tags is List ? tags.whereType<String>().toList() : const [],
    episodes: number(item['episodes']),
    rating: double.tryParse(text(item['score'])) ?? 0,
    viewers: text(item['followers']),
    description: text(item['description']),
    coverColors: paletteFor(id),
    coverUrl: contentUri(text(item['cover']))?.toString() ?? '',
    episodeTitles: const [],
    seasonCount: count,
    isMultiSeason: count > 1 || text(item['albumId']).isNotEmpty,
  );
}

/// 一个红果远程实例共享短期详情和分集归属，不污染本地 SDK 的设备与缓存。
class RemoteHongguo {
  RemoteHongguo({CoreRequest? request})
    : _request = request ?? sourceCore.request;
  final CoreRequest _request;
  final _details = <String, ({Future<Json> value, DateTime expires})>{};
  final _series = <String, String>{};
  final _resolving = <String, Future<PlaybackBundle>>{};

  Future<Json> _call(String action, [Json params = const {}]) =>
      _request(_source, action, params);

  Future<DramaPage> _page(String action, Json params) async {
    final page = await _call(action, params);
    final items = rows(page['items']).map(_drama).toList();
    final cursor = text(page['cursor']);
    return DramaPage(
      items: items,
      cursor: cursor,
      hasMore: cursor.isNotEmpty && page['hasMore'] == true,
    );
  }

  Future<Json> _detail(String id) async {
    final cached = _details[id];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return cached.value;
    }
    // 并发的详情、分集和播放必须共享校验后的结果，不能缓存原始响应。
    final pending = _loadDetail(id);
    _details[id] = (
      value: pending,
      expires: DateTime.now().add(const Duration(minutes: 1)),
    );
    if (_details.length > 20) _details.remove(_details.keys.first);
    try {
      return await pending;
    } catch (_) {
      if (identical(_details[id]?.value, pending)) _details.remove(id);
      rethrow;
    }
  }

  Future<Json> _loadDetail(String id) async {
    final data = await _call('detail', {
      'drama': {'id': 'hongguo:$id'},
    });
    if (_id(object(data['drama'])) != id) {
      throw const SourceFailure('红果详情与请求不符');
    }
    return data;
  }

  Future<List<EpisodeInfo>> _episodes(String id) async {
    final data = await _detail(id);
    final result = <EpisodeInfo>[];
    final prefix = 'hongguo:$id:';
    final seen = <String>{};
    for (final chapter in rows(data['chapters'])) {
      final key = text(chapter['id']);
      if (chapter['source'] != 'hongguo' || !key.startsWith(prefix)) {
        throw const SourceFailure('分集归属异常');
      }
      final episode = key.substring(prefix.length);
      if (!RegExp(r'^\d+$').hasMatch(episode) || !seen.add(episode)) {
        throw const SourceFailure('分集标识异常');
      }
      result.add(
        EpisodeInfo(
          id: episode,
          seriesId: id,
          number: number(chapter['currentEpisode']),
          title: text(chapter['title']),
          playable: chapter['playable'] != false,
        ),
      );
    }
    if (result.isEmpty) throw const SourceFailure('未取得红果分集');
    // 整份目录验证成功后才更新分集映射，冷启动缺失映射时保留 SDK 的原有能力。
    for (final episode in result) {
      if (!episode.playable) {
        _series.remove(episode.id);
        continue;
      }
      _series[episode.id] = id;
      if (_series.length > 5000) _series.remove(_series.keys.first);
    }
    return result;
  }

  Json _chapter(String id, String episode) => {
    'drama': {'id': 'hongguo:$id'},
    'chapter': {'id': 'hongguo:$id:$episode'},
  };

  Future<PlaybackBundle> _resolve(String episode) async {
    final id = _series[episode];
    if (id == null) throw const SourceFailure('未取得分集归属');
    final pending = _resolving[episode];
    if (pending != null) return pending;
    final loading = _play(id, episode);
    _resolving[episode] = loading;
    try {
      return await loading;
    } finally {
      if (identical(_resolving[episode], loading)) _resolving.remove(episode);
    }
  }

  Future<PlaybackBundle> _play(String id, String episode) async {
    final data = await _call('prepareHandoff', _chapter(id, episode));
    return remotePlayback(_source, episode, data);
  }

  Future<List<DanmakuCue>> _danmaku(String id, String episode) async {
    final cues = <DanmakuCue>[];
    var cursor = '';
    // 与原仓库相同，最多取三十页，空游标或重复游标立即停止。
    for (var page = 0; page < 30; page++) {
      final data = await _call('danmaku', {
        ..._chapter(id, episode),
        'cursor': cursor,
      });
      for (final item in rows(data['items'])) {
        final label = text(item['text']);
        if (label.isNotEmpty) {
          cues.add(
            DanmakuCue(text: label, offsetMs: number(item['offset_ms'])),
          );
        }
      }
      final next = text(data['cursor']);
      if (data['has_more'] != true || next.isEmpty || next == cursor) break;
      cursor = next;
    }
    cues.sort((a, b) => a.offsetMs.compareTo(b.offsetMs));
    return cues;
  }
}

/// 仅选择远程红果时安装，保留原有仓库作为每个动作的独立回退入口。
class RemoteCatalog implements CatalogRepository, RankRepository {
  RemoteCatalog(this.core, this.local, this.ranks);
  final RemoteHongguo core;
  final CatalogRepository local;
  final RankRepository ranks;

  @override
  Future<DramaPage> discoverFeed(String channelLabel, {String cursor = ''}) {
    final channel = kDiscoverChannels[channelLabel];
    if (channel == null) {
      return local.discoverFeed(channelLabel, cursor: cursor);
    }
    return withLocalFallback(
      _source,
      () => core._page('discoverFeed', {'channel': channel, 'cursor': cursor}),
      () => local.discoverFeed(channelLabel, cursor: cursor),
    );
  }

  @override
  Future<SearchPage> searchPage(
    String query, {
    String cursor = '',
    int pageSize = 20,
  }) {
    return withLocalFallback(_source, () async {
      final page = await core._page('searchPage', {
        'query': query,
        'cursor': cursor,
        'pageSize': pageSize,
      });
      return SearchPage(
        items: page.items,
        cursor: page.cursor,
        hasMore: page.hasMore,
      );
    }, () => local.searchPage(query, cursor: cursor, pageSize: pageSize));
  }

  @override
  Future<List<String>> suggest(String prefix) =>
      withLocalFallback(_source, () async {
        final data = await core._call('suggestions', {'query': prefix});
        return [for (final item in rows(data['items'])) text(item['text'])];
      }, () => local.suggest(prefix));

  @override
  Future<SearchHome> searchHome() =>
      withLocalFallback(_source, _searchHome, local.searchHome);

  Future<SearchHome> _searchHome() async {
    final data = await core._call('hotSearch');
    final boards = rows(data['boards']);
    final hot = <SearchCandidate>[];
    if (boards.isNotEmpty) {
      for (final item in rows(boards.first['items'])) {
        final drama = _drama(item);
        hot.add(
          SearchCandidate(
            text: drama.title,
            seriesId: drama.id,
            coverUrl: drama.coverUrl,
            episodeCount: drama.episodes,
            score: text(item['score']),
          ),
        );
      }
    }
    return SearchHome(
      guesses: [
        for (final guess in data['guesses'] as List)
          SearchCandidate(text: text(guess)),
      ],
      hotBoard: hot,
    );
  }

  @override
  Future<List<Drama>> categorySeries(String categoryId) =>
      withLocalFallback(_source, () async {
        final page = await core._page('categorySeries', {'id': categoryId});
        return page.items;
      }, () => local.categorySeries(categoryId));

  @override
  Future<DramaPage> filter({
    Map<String, List<String>>? selections,
    String cursor = '',
  }) => withLocalFallback(
    _source,
    () => core._page('filterPage', {
      'selections': selections ?? {},
      'cursor': cursor,
    }),
    () => local.filter(selections: selections, cursor: cursor),
  );

  @override
  Future<List<FilterGroupData>> filterPanel({String genre = ''}) =>
      withLocalFallback(
        _source,
        () => _filters(genre),
        () => local.filterPanel(genre: genre),
      );

  Future<List<FilterGroupData>> _filters(String genre) async {
    // 默认面板沿用原请求，独立体裁不能混用默认面板的选项 ID。
    final data = await core._call('filterPanel', {
      if (genre.isNotEmpty) 'genre': genre,
    });
    final filters = <FilterGroupData>[];
    for (final row in rows(data['rows'])) {
      filters.add(
        FilterGroupData(
          key: text(row['key']),
          name: text(row['name']),
          options: [
            for (final option in rows(row['options']))
              (text(option['name']), text(option['value'])),
          ],
        ),
      );
    }
    return filters;
  }

  @override
  Future<SeriesDetailData> seriesDetail(String seriesId) => withLocalFallback(
    _source,
    () => _detail(seriesId),
    () => local.seriesDetail(seriesId),
  );

  Future<SeriesDetailData> _detail(String id) async {
    final data = await core._detail(id);
    final item = object(data['drama']);
    final drama = _drama(item);
    final seasons = <SeasonInfo>[];
    // 季信息和推荐为补充字段，某一项缺失不应使已取得的剧集无法播放。
    if (drama.isMultiSeason) {
      final album = await _optional('seasons', id);
      for (final season in rows(album['items'] ?? [])) {
        seasons.add(
          SeasonInfo(
            seriesId: text(season['id']),
            title: text(season['title']),
            index: number(season['index']),
            episodeCount: number(season['episodes']),
          ),
        );
      }
    }
    final related = await _optional('recommend', id);
    return SeriesDetailData(
      drama: drama,
      seasons: seasons,
      isMultiSeason: drama.isMultiSeason,
      relatedAlbumId: text(item['albumId'])
          .replaceFirst(RegExp(r'^album:'), ''),
      recommend: rows(related['items'] ?? []).map(_drama).toList(),
    );
  }

  Future<Json> _optional(String action, String id) async {
    try {
      return await core._call(action, {'id': id});
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<List<Drama>> newReleases({String? date}) =>
      withLocalFallback(_source, () async {
        final page = await core._page('newReleases', {'date': date ?? ''});
        return page.items;
      }, () => local.newReleases(date: date));

  @override
  Future<RankPage> rankPage({String? contentId, String? boardId}) =>
      withLocalFallback(
        _source,
        () => _rank(contentId ?? '', boardId ?? ''),
        () => ranks.rankPage(contentId: contentId, boardId: boardId),
      );

  Future<RankPage> _rank(String content, String board) async {
    final page = await core._call('shortRank', {
      'content': content,
      'board': board,
    });
    final current = text(page['content']);
    final tabs = <RankTab>[];
    for (final tab in rows(page['tabs'])) {
      tabs.add(
        RankTab(
          label: text(tab['label']),
          contentId: text(tab['contentId']),
          boardId: text(tab['boardId']),
          contentLabel: text(tab['contentLabel']),
          contentSelected:
              tab['contentId'] == current || tab['selected'] == true,
          selected: tab['selected'] == true,
        ),
      );
    }
    final entries = <RankEntry>[];
    for (final entry in rows(page['entries'])) {
      final drama = object(entry['drama']);
      final details = entry['details'];
      entries.add(
        RankEntry(
          rank: number(entry['rank']),
          actor: text(entry['actor']),
          actorId: text(entry['actorId']),
          avatarUrl: contentUri(text(entry['avatar']))?.toString() ?? '',
          intro: text(entry['intro']),
          details: details is List
              ? details.whereType<String>().toList()
              : const [],
          drama: text(drama['id']).isEmpty ? null : _drama(drama),
          score: text(entry['score']),
        ),
      );
    }
    return RankPage(
      tabs: tabs,
      entries: entries,
      contentId: current,
      boardId: text(page['board']),
    );
  }
}

/// 保留预加载和前台点播的不同恢复策略，扩展源继续由 SourcePlayback 分发。
class RemotePlayback extends PlaybackRepository {
  RemotePlayback(this.core, this.local);
  final RemoteHongguo core;
  final PlaybackRepository local;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) => withLocalFallback(
    _source,
    () => core._episodes(seriesId),
    () => local.episodes(seriesId),
  );

  @override
  Future<PlaybackBundle> resolve(String episodeId) => withLocalFallback(
    _source,
    () => core._resolve(episodeId),
    () => local.resolve(episodeId),
  );

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) =>
      withLocalFallback(
        _source,
        () => core._resolve(episodeId),
        () => local.resolveForPlayback(episodeId),
      );

  @override
  void invalidate(String episodeId) {
    core._resolving.remove(episodeId);
    local.invalidate(episodeId);
  }

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) =>
      withLocalFallback(
        _source,
        () => core._danmaku(seriesId, episodeId),
        () => local.danmaku(seriesId, episodeId),
      );
}
