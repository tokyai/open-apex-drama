// B站游客模式，字段来自 jihuiduanju/lib/http/adapter/bili_adapter.dart。SHIXIAOYANG，2026/12/12。
import '../models/catalog.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import 'source.dart';
import 'source_adapter.dart';
import 'source_http.dart';

/// 使用公开搜索、视频详情和游客 MP4。只在打开作品后展开合集或分 P。
class Bili extends SourceAdapter {
  const Bili(super.http);
  static const _base = 'https://api.bilibili.com';

  @override
  Map<String, String> get headers => const {
    'Referer': 'https://www.bilibili.com/',
    'User-Agent': SourceHttp.webAgent,
  };
  @override
  List<String> get mediaDomains => const [
    'bilivideo.com',
    'bilivideo.cn',
    'bilibili.com',
    'akamaized.net',
  ];

  Future<Json> _get(String path, Map<String, String> query) async {
    final result = await http.request(
      '$_base$path',
      query: query,
      headers: headers,
    );
    if (text(result['code']) != '0') throw const SourceFailure('B站暂不支持本次游客请求');
    return object(result['data']);
  }

  String _title(Object? raw) => text(raw)
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .trim();

  Drama? _drama(Json row) {
    final bvid = text(row['bvid']);
    final title = _title(row['title']);
    if (bvid.isEmpty || title.isEmpty) return null;
    return sourceDrama(
      SourceId(DramaSource.bili, bvid),
      title: title,
      cover: text(row['pic']),
      category: text(row['typename']),
      description: text(row['description']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    // 用原源的「短剧」搜索入口浏览，避免逐个查询几十位剧场账号的合集。
    final data = await _get('/x/web-interface/wbi/search/type', {
      'search_type': 'video',
      'keyword': query.isEmpty ? '短剧' : query,
      'page': '$page',
    });
    return sourcePage(
      rows(data['result'] ?? const []),
      _drama,
      number(data['numPages']) > page,
      page,
    );
  }

  Future<Json> _view(String bvid) async {
    final result = await _get('/x/web-interface/wbi/view', {'bvid': bvid});
    if (result['bvid'] != bvid) throw const SourceFailure('B站视频与所选作品不符');
    return result;
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    final video = await _view(id.series);
    final season = video['ugc_season'];
    final owner = video['owner'];
    if (season is Json && owner is Json && text(season['id']).isNotEmpty) {
      return _season(id, text(season['id']), text(owner['mid']), video);
    }
    final chapters = <SourceEpisode>[];
    for (final part in rows(video['pages'] ?? const [])) {
      final cid = text(part['cid']);
      if (cid.isEmpty) continue;
      chapters.add(SourceEpisode('${id.series}|$cid', text(part['part'])));
    }
    if (chapters.isEmpty && text(video['cid']).isNotEmpty) {
      chapters.add(SourceEpisode('${id.series}|${video['cid']}', '正片'));
    }
    final drama = sourceDrama(
      id,
      title: _title(video['title']),
      cover: text(video['pic']),
      description: text(video['desc']),
      episodes: chapters.length,
    );
    return SourceDetail(drama, chapters);
  }

  Future<SourceDetail> _season(
    SourceId id,
    String season,
    String owner,
    Json video,
  ) async {
    final chapters = <SourceEpisode>[];
    final seen = <String>{};
    String title = _title(video['title']);
    String cover = text(video['pic']);
    // 合集接口每页最多 100 项，重复页和末页都停止，不为每一集再发详情请求。
    for (var page = 1; page <= 30; page++) {
      final data = await _get('/x/polymer/web-space/seasons_archives_list', {
        'mid': owner,
        'season_id': season,
        'page_num': '$page',
        'page_size': '100',
        'web_location': '1550715',
      });
      final meta = object(data['meta']);
      if (text(meta['season_id']) != season) {
        throw const SourceFailure('B站合集与所选作品不符');
      }
      if (_title(meta['name']).isNotEmpty) title = _title(meta['name']);
      if (text(meta['cover']).isNotEmpty) cover = text(meta['cover']);
      final archives = rows(data['archives']);
      final before = chapters.length;
      for (final row in archives) {
        final bvid = text(row['bvid']);
        if (bvid.isEmpty || !seen.add(bvid)) continue;
        chapters.add(SourceEpisode(bvid, _title(row['title'])));
      }
      final total = number(meta['total']);
      if (before == chapters.length ||
          archives.length < 100 ||
          (total > 0 && chapters.length >= total)) {
        break;
      }
    }
    final drama = sourceDrama(
      id,
      title: title,
      cover: cover,
      description: text(video['desc']),
      episodes: chapters.length,
    );
    return SourceDetail(drama, chapters);
  }

  @override
  Future<StreamInfo> resolve(SourceId id, SourceEpisode chapter) async {
    final parts = chapter.key.split('|');
    final bvid = parts.first;
    final cid = parts.length == 2
        ? parts.last
        : text((await _view(bvid))['cid']);
    if (cid.isEmpty) throw const SourceFailure('B站未返回分集信息');
    final data = await _get('/x/player/wbi/playurl', {
      'bvid': bvid,
      'cid': cid,
      'qn': '80',
      'fnver': '0',
      'fnval': '1',
      'fourk': '1',
      'platform': 'html5',
      'high_quality': '1',
    });
    final urls = rows(data['durl'] ?? const []);
    if (urls.length != 1) throw const SourceFailure('该视频没有可用的游客单文件流');
    return stream(text(urls.single['url']));
  }
}
