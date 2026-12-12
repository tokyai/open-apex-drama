// 目录与分集字段对应 jihuiduanju/native/ordinarycore/core 的同名源。SHIXIAOYANG，2026/12/12。
import '../models/catalog.dart';
import '../models/drama.dart';
import 'source.dart';
import 'source_adapter.dart';
import 'source_http.dart';

/// 饭果用同一个关键词接口提供分类和搜索，接口只返回一页。
class Fanguo extends SourceAdapter {
  const Fanguo(super.http);
  static const _base = 'https://xifan-api-cn.youlishipin.com';
  @override
  List<String> get mediaDomains => const [
    'youlishipin.com',
    'heytapdownload.com',
  ];
  @override
  Map<String, String> get headers => const {
    'Referer': '$_base/',
    'User-Agent': SourceHttp.mobileAgent,
  };

  Drama? _drama(Json item) {
    final id = text(item['duanjuId']);
    final upstream = text(item['source']);
    final title = text(item['title']);
    if (id.isEmpty || upstream.isEmpty || title.isEmpty) return null;
    return sourceDrama(
      SourceId(DramaSource.fanguo, '$id#$upstream'),
      title: title,
      cover: text(item['coverImageUrl']),
      category: categories(item['categories']),
      description: text(item['desc']),
      episodes: number(item['total']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    if (page > 1) return const DramaPage(items: []);
    final data = await http.request(
      '$_base/xifan/search/getSearchList',
      headers: headers,
      query: {'keyword': query.isEmpty ? category : query},
    );
    if (text(data['ret']) != '0') throw const SourceFailure('饭果搜索失败');
    final videos = <Json>[];
    for (final section in rows(object(data['result'])['elements'])) {
      for (final entry in rows(section['contents'] ?? const [])) {
        final video = entry['duanjuVo'];
        if (video is Json) videos.add(video);
      }
    }
    return sourcePage(videos, _drama, false, page);
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    // 上游可能复用同一数字剧号，必须同时带原始 source。
    final parts = id.series.split('#');
    if (parts.length != 2 || parts.contains('')) {
      throw const SourceFailure('饭果剧集标识无效');
    }
    final data = await http.request(
      '$_base/xifan/drama/getDuanjuInfo',
      headers: headers,
      query: {'duanjuId': parts.first, 'source': parts.last},
    );
    if (text(data['ret']) != '0') throw const SourceFailure('饭果详情加载失败');
    final result = object(data['result']);
    final drama = _drama(result);
    if (drama == null) throw const SourceFailure('饭果详情缺少剧集信息');
    final chapters = <SourceEpisode>[];
    for (final entry in rows(result['episodeList'])) {
      final url = text(entry['playUrl']);
      chapters.add(
        SourceEpisode(
          text(entry['episodeId']),
          text(entry['title']),
          order: number(entry['index']),
          url: url,
          available: hasMedia(url),
        ),
      );
    }
    return SourceDetail(drama, chapters);
  }
}

/// 河果目录和详情是网页中的静态数据，搜索是分页的 JSON 接口。
class Heguo extends SourceAdapter {
  const Heguo(super.http);
  static const _base = 'https://www.kuaikaw.cn';
  @override
  List<String> get mediaDomains => const [
    'cbread.cn',
    'kuaikaw.cn',
    'zqkanshu.com',
  ];
  @override
  Map<String, String> get headers => const {
    'Referer': '$_base/',
    'User-Agent': SourceHttp.mobileAgent,
  };

  Drama? _drama(Json item) {
    final id = text(item['bookId']);
    final title = text(item['bookName']);
    if (id.isEmpty || title.isEmpty) return null;
    return sourceDrama(
      SourceId(DramaSource.heguo, id),
      title: title,
      cover: text(item['coverWap']),
      category: categories(item['bookTypeThree']),
      description: text(item['introduction']),
      episodes: number(item['totalChapterNum']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    if (query.isNotEmpty) {
      final data = await http.request(
        '$_base/seo/video/6007',
        headers: headers,
        body: {'keyword': query, 'index': page, 'sourceType': 2},
      );
      if (text(data['retCode']) != '0') throw const SourceFailure('河果搜索失败');
      final result = object(data['data']);
      return sourcePage(
        rows(result['bookList']),
        _drama,
        number(result['isMore']) != 0,
        page,
      );
    }
    final path = category.isEmpty ? '/browse' : '/browse/$category';
    final result = await http.request(
      '$_base$path',
      nextPage: true,
      headers: headers,
      query: {'page': '$page'},
    );
    return sourcePage(
      rows(result['bookList']),
      _drama,
      page < number(result['pages']),
      page,
    );
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    if (!RegExp(r'^[\w-]+$').hasMatch(id.series)) {
      throw const SourceFailure('河果剧集标识无效');
    }
    final data = await http.request(
      '$_base/drama/${id.series}',
      headers: headers,
      nextPage: true,
    );
    final drama = _drama(object(data['bookInfoVo']));
    if (drama == null) throw const SourceFailure('河果详情缺少剧集信息');
    final chapters = <SourceEpisode>[];
    for (final entry in rows(data['chapterList'])) {
      final video = entry['chapterVideoVo'];
      final url = video is Json ? text(video['mp4']) : '';
      chapters.add(
        SourceEpisode(
          text(entry['chapterId']),
          text(entry['chapterName']),
          order: number(entry['chapterIndex']),
          url: url,
          available: hasMedia(url),
        ),
      );
    }
    return SourceDetail(drama, chapters);
  }
}

/// 芽果的游客凭据只用于目录、搜索与详情，播放直链不转发登录信息。
class Yaguo extends SourceAdapter {
  const Yaguo(super.http);
  static const _base = 'https://app.whjzjx.cn';
  @override
  List<String> get mediaDomains => const ['qiniu.jxkfxz.com', 'xingya.com.cn'];
  @override
  Map<String, String> get headers => const {
    'Referer': '$_base/',
    'User-Agent': 'okhttp/5.1.0',
  };

  Future<Json> _load(
    String path, {
    Map<String, String> query = const {},
    Json? body,
  }) async {
    final token = await http.guest(DramaSource.yaguo);
    try {
      final result = await http.request(
        '$_base$path',
        query: query,
        body: body,
        headers: {
          ...headers,
          'platform': '1',
          'version_name': '3.8.3.1',
          'authorization': token,
        },
      );
      if (result['code'] != 'ok') throw const SourceFailure('芽果请求失败，请重试');
      return object(result['data']);
    } on SourceFailure {
      http.forgetGuest(DramaSource.yaguo);
      rethrow;
    }
  }

  Drama? _drama(Json item) {
    final id = text(item['id']);
    final title = text(item['title']);
    if (id.isEmpty || title.isEmpty) return null;
    return sourceDrama(
      SourceId(DramaSource.yaguo, id),
      title: title,
      cover: text(item['cover_url']),
      category: categories(item['tags'] ?? item['theme'] ?? item['classes']),
      description: text(item['introduction'] ?? item['descrip']),
      episodes: number(item['total']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    if (query.isNotEmpty) {
      // 搜索只返回一批结果，没有下一页游标。无匹配时下发的推荐和相似作品不能当成命中。
      if (page > 1) return const DramaPage(items: []);
      final data = await _load('/v3/search', body: {'text': query});
      final matches = rows(object(data['theater'])['search_data']);
      return sourcePage(matches, _drama, false, page);
    }

    final result = await _load(
      '/cloud/v2/theater/home_page',
      query: {
        'class2_ids': '0',
        'page_num': '$page',
        'page_size': '24',
        'theater_class_id': category,
        'type': '1',
      },
    );
    final videos = <Json>[];
    for (final entry in rows(result['list'])) {
      final video = entry['theater'];
      if (video is Json) videos.add(video);
    }
    return sourcePage(videos, _drama, videos.length >= 24, page);
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    final result = await _load(
      '/v2/theater_parent/detail',
      query: {'theater_parent_id': id.series},
    );
    final drama = _drama(result);
    if (drama == null) throw const SourceFailure('芽果详情缺少剧集信息');
    final chapters = <SourceEpisode>[];
    for (final entry in rows(result['theaters'])) {
      final url = text(entry['son_video_url']);
      chapters.add(
        SourceEpisode(
          text(entry['id']),
          text(entry['son_title']),
          order: number(entry['num']),
          url: url,
          available: hasMedia(url),
        ),
      );
    }
    return SourceDetail(drama, chapters);
  }
}
