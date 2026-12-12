// 作者：SHIXIAOYANG，2026/12/12。
import 'package:http/http.dart' as http;

import '../data/repository/repositories.dart';
import '../models/catalog.dart';
import '../models/danmaku_cue.dart';
import '../models/playback.dart';
import '../models/series_detail.dart';
import '../source_core/remote_sources.dart';
import 'bili.dart';
import 'hls_sources.dart';
import 'mp4_sources.dart';
import 'source.dart';
import 'source_adapter.dart';
import 'source_http.dart';
import 'source_preferences.dart';

/// 扩展源只负责本源的内容，不持有红果 SDK 或界面的当前选中项。
class SourceRepository {
  SourceRepository({http.Client? client, RemoteSources? remote})
    : _remote = remote ?? RemoteSources(),
      _http = SourceHttp(client ?? http.Client()) {
    _adapters = {
      DramaSource.fanguo: Fanguo(_http),
      DramaSource.heguo: Heguo(_http),
      DramaSource.yaguo: Yaguo(_http),
      DramaSource.xingguo: Xingguo(_http),
      DramaSource.huangguoai: HuangguoAi(_http),
      DramaSource.huangju: Huangju(_http),
      DramaSource.bili: Bili(_http),
    };
  }

  final RemoteSources _remote;
  final SourceHttp _http;
  late final Map<DramaSource, SourceAdapter> _adapters;
  // 详情与有效期一起写入和淘汰，避免两个缓存的键不同步。
  final _details = <String, ({SourceDetail detail, DateTime expires})>{};
  final _pending = <String, Future<SourceDetail>>{};

  /// 仅在浏览远程片源时读取其分类；核心异常时仍可浏览本地已知分类。
  Future<Map<String, String>> categories(DramaSource source) async {
    if (!prefersRemote(source)) return source.categories;
    return withLocalFallback(
      source,
      () => _remote.categories(source),
      () async => source.categories,
    );
  }

  /// 按源自己的分类或关键词翻页，拒绝拿普通目录充当搜索结果。
  Future<DramaPage> catalog(
    DramaSource source, {
    String? category,
    String query = '',
    int page = 1,
  }) async {
    final adapter = _adapters[source];
    if (adapter == null) throw const SourceFailure('当前片源未接入扩展目录');
    if (page < 1) throw const SourceFailure('无效页码');
    final selected = category ?? source.categories.keys.first;
    final remote = prefersRemote(source);
    final keyword = query.trim();
    var localCategory = selected;
    if (!source.categories.containsKey(selected)) {
      if (!remote || !_remote.hasCategory(source, selected)) {
        throw const SourceFailure('该片源不支持此分类');
      }
      // 核心用空编号表示默认分类。独有题材没有本地等价项，不能用首页替代。
      if (selected.isNotEmpty) {
        return _remote.catalog(source, selected, keyword, page);
      }
      localCategory = source.categories.keys.first;
    }
    if (!remote) return adapter.catalog(localCategory, keyword, page);
    return withLocalFallback(
      source,
      () => _remote.catalog(source, selected, keyword, page),
      () => adapter.catalog(localCategory, keyword, page),
    );
  }

  /// 只测草稿选择的线路，不能把本地兜底当成远程成功。
  Future<DramaPage> testCatalog(SourceOption item) {
    final source = item.source;
    final category = source.categories.keys.firstOrNull ?? '';
    if (item.remote) return _remote.catalog(source, category, '', 1);
    if (source == DramaSource.hongguo) {
      throw const SourceFailure('红果本地目录由原应用管理');
    }
    if (!prefersRemote(source)) return catalog(source);
    return _adapters[source]!.catalog(category, '', 1);
  }

  /// 详情与选集并行加载时共享同一请求。失败直接移出，短期缓存只保留最近的剧。
  Future<SourceDetail> detail(String seriesId) async {
    final id = SourceId.parse(seriesId);
    if (!prefersRemote(id.source)) return _localDetail(id);
    return withLocalFallback(
      id.source,
      () => _remote.detail(id),
      () => _localDetail(id),
    );
  }

  Future<SourceDetail> _localDetail(SourceId id) async {
    final seriesId = id.seriesId;
    final cached = _details[seriesId];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return cached.detail;
    }
    final current = _pending[seriesId];
    if (current != null) return current;
    final pending = _loadDetail(id);
    _pending[seriesId] = pending;
    try {
      return await pending;
    } finally {
      _pending.remove(seriesId);
    }
  }

  Future<SourceDetail> _loadDetail(SourceId id) async {
    final result = await _adapters[id.source]!.detail(id);
    if (result.drama.id != id.seriesId) throw const SourceFailure('片源返回了其他作品');
    _details[id.seriesId] = (
      detail: result,
      expires: DateTime.now().add(const Duration(minutes: 1)),
    );
    if (_details.length > 32) _details.remove(_details.keys.first);
    return result;
  }

  /// 原页面只需要剧集信息。真实分集总数以同一响应的选集列表为准。
  Future<SeriesDetailData> seriesDetail(String seriesId) async {
    final result = await detail(seriesId);
    return SeriesDetailData(drama: result.drama);
  }

  /// 即使从历史冷启动也重新核对分集归属，不信任外部传进来的媒体地址。
  Future<PlaybackBundle> resolve(String episodeId) async {
    final id = SourceId.parse(episodeId, episode: true);
    if (!prefersRemote(id.source)) return _localResolve(id, episodeId);
    return withLocalFallback(
      id.source,
      () => _remote.resolve(id, _adapters[id.source]!),
      () => _localResolve(id, episodeId),
    );
  }

  Future<PlaybackBundle> _localResolve(SourceId id, String episodeId) async {
    // 整条链回退，不把远程分集中的临时 URL 交给本地适配器。
    final result = await _localDetail(id);
    final chapter = result.byId[episodeId];
    if (chapter == null || !chapter.available) {
      throw const SourceFailure('该分集暂不可播放');
    }
    final stream = await _adapters[id.source]!.resolve(id, chapter);
    return PlaybackBundle(episodeId: episodeId, streams: [stream]);
  }

  /// 直链可能随目录响应过期，播放器要求重试时重新读取该剧。
  void invalidate(String episodeId) {
    final seriesId = SourceId.parse(episodeId, episode: true).seriesId;
    _remote.invalidate(seriesId);
    _details.remove(seriesId);
  }

  /// Provider 销毁时释放连接池及临时播放数据。
  void close() {
    _http.client.close();
    _details.clear();
  }
}

/// 只有带扩展前缀的请求才走扩展源。红果前台恢复、预取和弹幕保持原调用语义。
class SourcePlayback extends PlaybackRepository {
  SourcePlayback(this.original, this.sources);
  final PlaybackRepository original;
  final SourceRepository sources;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async {
    if (!SourceId.isExternal(seriesId)) return original.episodes(seriesId);
    final detail = await sources.detail(seriesId);
    return detail.episodes;
  }

  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    if (!SourceId.isExternal(episodeId)) return original.resolve(episodeId);
    return sources.resolve(episodeId);
  }

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) {
    if (!SourceId.isExternal(episodeId)) {
      return original.resolveForPlayback(episodeId);
    }
    return sources.resolve(episodeId);
  }

  @override
  void invalidate(String episodeId) {
    if (SourceId.isExternal(episodeId)) {
      sources.invalidate(episodeId);
    } else {
      original.invalidate(episodeId);
    }
  }

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) async {
    if (SourceId.isExternal(seriesId) || SourceId.isExternal(episodeId)) {
      return const [];
    }
    return original.danmaku(seriesId, episodeId);
  }
}
