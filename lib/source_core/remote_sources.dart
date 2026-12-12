// 作者：SHIXIAOYANG，2026/12/12。
import 'package:flutter/foundation.dart';

import '../models/catalog.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import '../multi_source/source.dart';
import '../multi_source/source_adapter.dart';
import '../multi_source/source_http.dart';
import 'core_update.dart';

typedef CoreRequest = Future<Json> Function(DramaSource, String, Json);

/// 只有远程调用失败才尝试本地一次，合法的空搜索结果不能触发第二次查询。
Future<T> withLocalFallback<T>(
  DramaSource source,
  Future<T> Function() remote,
  Future<T> Function() local,
) async {
  try {
    return await remote();
  } catch (error) {
    debugPrint('${source.label}远程调用失败，使用本地源（${error.runtimeType}）');
  }
  return local();
}

/// 核心的 source:id 只在协议内使用。收藏、详情和分集始终使用现有 ms1 标识。
class RemoteSources {
  RemoteSources({CoreRequest? request})
    : request = request ?? sourceCore.request;
  final CoreRequest request;
  final _pending = <String, Future<SourceDetail>>{};
  final _details = <String, ({SourceDetail value, DateTime expires})>{};

  final _categories = <DramaSource, Map<String, String>>{};

  /// 核心可以单独增减本站题材。校验整份分类后再开放对应的目录请求。
  Future<Map<String, String>> categories(DramaSource source) async {
    final data = await request(source, 'categories', {});
    final result = <String, String>{};
    for (final row in rows(data['items'])) {
      final id = row['id'];
      final name = text(row['name']);
      if (id is! String ||
          id.length > 128 ||
          name.isEmpty ||
          name.length > 64 ||
          result.containsKey(id) ||
          result.length >= 100) {
        throw const SourceFailure('远程分类格式无效');
      }
      result[id] = name;
    }
    if (result.isEmpty) throw const SourceFailure('远程片源没有分类');
    _categories[source] = Map.unmodifiable(result);
    return _categories[source]!;
  }

  /// 本地未收录的分类必须先出现在对应源声明的分类表中。
  bool hasCategory(DramaSource source, String id) =>
      _categories[source]?.containsKey(id) == true;

  /// 获取指定线路的真实目录，管理页测试复用此入口且不走兜底。
  Future<DramaPage> catalog(
    DramaSource source,
    String category,
    String query,
    int page,
  ) async {
    final data = await request(source, 'catalog', {
      'category': category,
      'query': query,
      'page': page,
    });
    if (data['localSearch'] == true && query.isNotEmpty) {
      throw const SourceFailure('远程核心不支持全库搜索');
    }
    Drama parse(Json value) => _drama(source, value);
    return sourcePage(
      rows(data['items']),
      parse,
      data['hasMore'] == true,
      page,
    );
  }

  Drama _drama(DramaSource source, Json row) {
    final series = text(row['sourceId']);
    if (row['source'] != source.name || row['id'] != '${source.name}:$series') {
      throw const SourceFailure('远程核心返回了其他片源的作品');
    }
    var title = text(row['title']);
    if (source == DramaSource.xingguo && title.isEmpty) title = source.label;
    return sourceDrama(
      SourceId(source, series),
      title: title,
      cover: text(row['cover']),
      description: text(row['description']),
      category: text(row['category']),
      episodes: number(row['episodes']),
    );
  }

  /// 单独缓存远程分集。播放失败后清空该剧，迟到的旧结果不得重建缓存。
  Future<SourceDetail> detail(SourceId id) async {
    final key = id.seriesId;
    final cached = _details[key];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return cached.value;
    }
    final pending = _pending[key];
    if (pending != null) return pending;
    final loading = _load(id);
    _pending[key] = loading;
    try {
      final value = await loading;
      if (identical(_pending[key], loading)) {
        _details[key] = (
          value: value,
          expires: DateTime.now().add(const Duration(minutes: 1)),
        );
        if (_details.length > 32) _details.remove(_details.keys.first);
      }
      return value;
    } finally {
      if (identical(_pending[key], loading)) _pending.remove(key);
    }
  }

  Future<SourceDetail> _load(SourceId id) async {
    final key = '${id.source.name}:${id.series}';
    final data = await request(id.source, 'detail', {
      'drama': {'id': key},
    });
    final drama = _drama(id.source, object(data['drama']));
    if (drama.id != id.seriesId) throw const SourceFailure('远程剧集与请求不符');
    final chapters = <SourceEpisode>[];
    for (final item in rows(data['chapters'])) {
      final value = text(item['id']);
      if (item['source'] != id.source.name || !value.startsWith('$key:')) {
        throw const SourceFailure('远程分集与当前作品不符');
      }
      chapters.add(
        SourceEpisode(
          value.substring(key.length + 1),
          text(item['title']),
          order: number(item['currentEpisode']),
          available: item['playable'] != false,
        ),
      );
    }
    return SourceDetail(drama, chapters);
  }

  /// 只传递核对过的剧集标识，绝不向核心传递已保存的临时播放地址。
  Future<PlaybackBundle> resolve(SourceId id, SourceAdapter local) async {
    final episodeId = id.episodeId(id.episode);
    final chapter = (await detail(id)).byId[episodeId];
    if (chapter == null || !chapter.available) {
      throw const SourceFailure('远程源没有可用分集');
    }
    final key = '${id.source.name}:${id.series}';
    final value = await request(id.source, 'prepareHandoff', {
      'drama': {'id': key},
      'chapter': {'id': '$key:${chapter.key}'},
      'index': chapter.order,
    });
    return remotePlayback(id.source, episodeId, value, local: local);
  }

  /// 同时使进行中的旧详情失效，下一次取址必须重新核对分集。
  void invalidate(String seriesId) {
    _pending.remove(seriesId);
    _details.remove(seriesId);
  }
}

// 只传递播放器需要的公开头。剧果仅接受该媒体域名下的临时分发字段。
Map<String, String>? _headers(DramaSource source, Object? raw) {
  if (raw == null) return null;
  final result = <String, String>{};
  for (final entry in object(raw).entries) {
    final name = entry.key.toLowerCase();
    final value = text(entry.value);
    if (value.isEmpty ||
        value.length > 8192 ||
        value.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const SourceFailure('远程播放请求头无效');
    }
    if (name == 'cookie' && source == DramaSource.huangju) {
      final pattern = RegExp(
        r'^CloudFront-(Policy|Signature|Key-Pair-Id)=[A-Za-z0-9_~.=-]+$',
      );
      if (!value.split(';').every((s) => pattern.hasMatch(s.trim()))) {
        throw const SourceFailure('远程媒体凭据无效');
      }
    } else if (!const {'user-agent', 'referer', 'origin'}.contains(name)) {
      throw const SourceFailure('远程播放请求头未开放');
    }
    result[entry.key] = value;
  }
  return result.isEmpty ? null : result;
}

String _media(DramaSource source, SourceAdapter? local, Object? value) {
  final uri = contentUri(text(value));
  if (uri == null ||
      (source != DramaSource.hongguo && local == null) ||
      (local != null && !local.allowsHost(uri.host))) {
    throw const SourceFailure('远程播放地址无效');
  }
  if (source == DramaSource.huangju &&
      (uri.scheme != 'https' || uri.port != 443)) {
    throw const SourceFailure('剧果远程媒体必须使用 HTTPS');
  }
  if (source == DramaSource.huangguoai &&
      (uri.scheme != 'https' ||
          uri.port != 443 ||
          !uri.path.toLowerCase().endsWith('.m3u8'))) {
    throw const SourceFailure('黄果AI 远程清单无效');
  }
  if (source == DramaSource.hongguo) {
    const domains = ['qznovelvod.com', 'fqnovelvod.com', 'douyinvod.com'];
    if (!domains.any((d) => uri.host == d || uri.host.endsWith('.$d'))) {
      throw const SourceFailure('红果远程媒体域名无效');
    }
  }
  return uri.toString();
}

/// 兼容参考核心的单流协议和独立核心的多清晰度列表。媒体信息只在内存中传给播放器。
PlaybackBundle remotePlayback(
  DramaSource source,
  String episodeId,
  Json data, {
  SourceAdapter? local,
}) {
  if (text(data['audioUrl']).isNotEmpty) {
    throw const SourceFailure('此音轨需要本地播放器支持');
  }
  final headers = _headers(source, data['headers']);
  final key = text(data['decryptionKey']);
  if (key.isNotEmpty && !RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(key)) {
    throw const SourceFailure('播放信息不完整');
  }
  final streams = <StreamInfo>[];
  final candidates = data['streams'] == null ? [data] : rows(data['streams']);
  for (final stream in candidates) {
    if (stream['dash'] == true) continue;
    final url = _media(source, local, stream['url']);
    final backup = text(stream['backup_url']);
    final definition = text(stream['definition']);
    streams.add(
      StreamInfo(
        definition: definition.isEmpty ? '默认' : definition,
        url: url,
        backupUrl: backup.isEmpty ? '' : _media(source, local, backup),
        httpHeaders: headers,
        width: number(stream['width']),
        height: number(stream['height']),
        codec: text(stream['codec']),
        protected: stream['protected'] == true || key.isNotEmpty,
        encryption: text(stream['encryption']),
        dash: stream['dash'] == true,
        hls:
            stream['hls'] == true ||
            Uri.parse(url).path.toLowerCase().endsWith('.m3u8'),
      ),
    );
  }
  final bundle = PlaybackBundle(
    episodeId: episodeId,
    streams: streams,
    contentKeyHex: key,
    expiresAt: number(data['expiresAt']),
    durationSeconds: number(data['durationSeconds']),
  );
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if (!bundle.hasPlayableStream ||
      (bundle.expiresAt > 0 && bundle.expiresAt <= now + 30)) {
    throw const SourceFailure('远程源未返回可用媒体');
  }
  return bundle;
}
