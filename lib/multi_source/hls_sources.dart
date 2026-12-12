// 移植自 jihuiduanju 的黄果 AI、星果、剧果普通源。SHIXIAOYANG，2026/12/12。
import '../models/catalog.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import 'source.dart';
import 'source_adapter.dart';
import 'source_http.dart';

/// 黄果 AI 的播放地址必须由选中的剧和真实集号共同取得。
class HuangguoAi extends SourceAdapter {
  const HuangguoAi(super.http);
  static const _base = 'https://huangguodrama.io';
  @override
  Map<String, String> get headers => const {
    'Referer': '$_base/',
    'User-Agent': SourceHttp.webAgent,
  };
  @override
  List<String> get mediaDomains => const [];

  // 黄果的媒体 CDN 不固定，下面在取址时单独校验 HTTPS 和清单格式。
  @override
  bool allowsHost(String host) => host.isNotEmpty;

  Future<Json> _load(
    String path, {
    Map<String, String> query = const {},
    Json? body,
  }) async {
    final result = await http.request(
      '$_base$path',
      query: query,
      body: body,
      headers: headers,
    );
    if (number(result['status']) != 1) {
      throw const SourceFailure('黄果AI 暂未返回有效数据');
    }
    return object(result['data']);
  }

  Drama? _drama(Json video) {
    final id = text(video['id']);
    final title = text(video['title']);
    if (id.isEmpty || title.isEmpty) return null;
    final count = number(video['episode_count']);
    return sourceDrama(
      SourceId(DramaSource.huangguoai, id),
      title: title,
      cover: text(video['cover']),
      category: categories(video['tags']),
      description: text(video['description']),
      episodes: count > 0 ? count : number(video['total_episodes']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    final data = await _load(
      '/api/videos/category/$category',
      query: {'sort': 'hot', 'page': '$page', 'size': '24'},
    );
    final pagination = data['pagination'];
    final pages = pagination is Json ? number(pagination['pages']) : 0;
    return sourcePage(
      rows(data['items']),
      _drama,
      pages == 0 || page < pages,
      page,
    );
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    if (!RegExp(r'^\d+$').hasMatch(id.series)) {
      throw const SourceFailure('黄果AI 剧集标识无效');
    }
    final video = await _load('/api/videos/${id.series}');
    final drama = _drama(video);
    if (drama == null) throw const SourceFailure('黄果AI 详情缺少剧集信息');
    final chapters = <SourceEpisode>[];
    for (final entry in rows(video['episodes'])) {
      final order = number(entry['ep_num']);
      final ep = order > 0 ? order : chapters.length + 1;
      final title = text(entry['title']);
      chapters.add(
        SourceEpisode('$ep', title == '第1集' ? '第$ep集' : title, order: ep),
      );
    }
    return SourceDetail(drama, chapters);
  }

  @override
  Future<StreamInfo> resolve(SourceId id, SourceEpisode chapter) async {
    // 官网每五分钟发布一次清单请求方式。查询不到配置时采用默认 POST。
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    bool shared;
    try {
      final config = await _load('/m3m/off/${now ~/ 300}.json');
      shared = config['method'] == 'GET';
    } on SourceFailure {
      shared = false;
    }
    final ep = chapter.key;
    final Json data;
    if (shared) {
      data = await _load(
        '/m3m/play/${id.series}/${now ~/ 1800}.json',
        query: {'kind': 'episode', 'ep': ep},
      );
    } else {
      data = await _load(
        '/api/videos/${id.series}/episodes/$ep/playback',
        body: {},
      );
    }
    if (text(data['id']) != id.series ||
        text(data['ep']) != ep ||
        data['manifest_method'] != 'GET') {
      throw const SourceFailure('黄果AI 播放信息与所选分集不符');
    }
    if (shared && number(data['timestamp']) <= now + 60) {
      throw const SourceFailure('播放清单已过期，请重试');
    }
    final uri = contentUri(text(object(data['streams'])['main']));
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        !uri.path.toLowerCase().endsWith('.m3u8')) {
      throw const SourceFailure('该集没有可用的正片清单');
    }
    return stream(uri.toString(), hls: true);
  }
}

/// 星果详情只返回分集，作品标题和封面使用同一部剧的目录或历史快照。
class Xingguo extends SourceAdapter {
  const Xingguo(super.http);
  static const _base = 'http://read.api.duodutek.com';
  @override
  Map<String, String> get headers => const {
    'Referer': '$_base/',
    'User-Agent': 'okhttp/5.1.0',
  };
  @override
  List<String> get mediaDomains => const ['wsljf.xyz'];

  Future<Object?> _load(String path, Map<String, String> params) async {
    // 这些是普通核心中声明的固定公开产品参数，不使用用户登录信息。
    final result = await http.request(
      '$_base/novel-api/$path',
      headers: headers,
      query: {
        'channel': 'oppo19',
        'osType': 'android',
        'version': '20',
        'token': 'juhe',
        'productId': '2a8c14d1-72e7-498b-af23-381028eb47c0',
        'vestId': '2be070e0-c824-4d0e-a67a-8f688890cadb',
        ...params,
      },
    );
    if (text(result['code']) != '0') throw const SourceFailure('星果请求失败');
    return result['data'];
  }

  Drama? _drama(Json item) {
    final id = text(item['id']);
    final title = text(item['name']);
    if (id.isEmpty || title.isEmpty) return null;
    return sourceDrama(
      SourceId(DramaSource.xingguo, id),
      title: title,
      cover: text(item['icon']),
      category: text(item['categoryName']),
      description: text(item['introduction']),
      episodes: number(item['chapterCount']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    final result = await _load('app/pageModel/getResourceById', {
      'resourceId': category,
      'pageNum': '$page',
      'pageSize': '10',
    });
    final items = rows(object(result)['datalist']);
    return sourcePage(items, _drama, items.length >= 10, page);
  }

  String _address(Json entry) {
    for (final group in rows(entry['shortPlayList'] ?? const [])) {
      for (final play in rows(group['chapterShortPlayVoList'] ?? const [])) {
        final uri = contentUri(text(play['shortPlayUrl']));
        if (uri != null && allowsHost(uri.host)) return uri.toString();
      }
    }
    return '';
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    final result = await _load('basedata/book/getChapterList', {
      'bookId': id.series,
    });
    final chapters = <SourceEpisode>[];
    for (final entry in rows(result)) {
      final order = number(entry['chapterIndex']);
      final ep = order > 0 ? order : chapters.length + 1;
      final url = _address(entry);
      chapters.add(
        SourceEpisode(
          '$ep',
          text(entry['chapterName']),
          order: ep,
          url: url,
          available: url.isNotEmpty,
        ),
      );
    }
    final drama = sourceDrama(id, title: id.source.label);
    return SourceDetail(drama, chapters);
  }

  @override
  Future<StreamInfo> resolve(SourceId id, SourceEpisode chapter) async =>
      stream(chapter.url, hls: true);
}

/// 剧果浏览无需登录，只有打开分集时才申请本机游客播放信息。
class Huangju extends SourceAdapter {
  const Huangju(super.http);
  static const _base = 'https://api.huangju.net';
  @override
  List<String> get mediaDomains => const ['huangju.net'];
  @override
  Map<String, String> get headers => const {
    'Referer': 'https://huangju.net/',
    'User-Agent': SourceHttp.mobileAgent,
  };

  Drama? _drama(Json item) {
    final slug = text(item['slug']);
    final id = text(item['id']);
    final title = text(item['title']);
    if (slug.isEmpty || id.isEmpty || title.isEmpty) return null;
    final category = item['category'];
    return sourceDrama(
      SourceId(DramaSource.huangju, '$slug-$id'),
      title: title,
      cover: text(item['coverUrl']),
      category: category is Json ? text(category['name']) : '',
      description: text(item['description']),
      episodes: number(item['totalEpisodes']),
    );
  }

  @override
  Future<DramaPage> catalog(String category, String query, int page) async {
    final data = await http.request(
      '$_base/dramas',
      headers: SourceHttp.huangjuHeaders,
      query: {
        'page': '$page',
        if (query.isNotEmpty) 'q': query,
        if (query.isEmpty && category.isNotEmpty) 'category': category,
      },
    );
    final size = number(data['pageSize']);
    final total = number(data['total']);
    return sourcePage(
      rows(data['items']),
      _drama,
      size <= 0 || total <= 0 || page * size < total,
      page,
    );
  }

  @override
  Future<SourceDetail> detail(SourceId id) async {
    if (!RegExp(r'^[^/\\?#&]+-\d+$').hasMatch(id.series)) {
      throw const SourceFailure('剧果剧集标识无效');
    }
    final data = await http.request(
      '$_base/dramas/${Uri.encodeComponent(id.series)}',
      headers: SourceHttp.huangjuHeaders,
    );
    final drama = _drama(data);
    if (drama == null) throw const SourceFailure('剧果详情缺少剧集信息');
    final chapters = <SourceEpisode>[];
    for (final entry in rows(data['episodes'])) {
      chapters.add(
        SourceEpisode(
          text(entry['id']),
          text(entry['title']),
          order: number(entry['epNo']),
          available: entry['playable'] != false,
        ),
      );
    }
    return SourceDetail(drama, chapters);
  }

  @override
  Future<StreamInfo> resolve(SourceId id, SourceEpisode chapter) async {
    if (!RegExp(r'^\d+$').hasMatch(chapter.key)) {
      throw const SourceFailure('剧果分集标识无效');
    }
    final token = await http.guest(DramaSource.huangju);
    final response = <String, String>{};
    final Json data;
    try {
      data = await http.request(
        '$_base/play/${chapter.key}',
        responseHeaders: response,
        headers: {
          ...SourceHttp.huangjuHeaders,
          'Authorization': 'Bearer $token',
        },
      );
    } on SourceFailure {
      http.forgetGuest(DramaSource.huangju);
      rethrow;
    }
    // http 合并重复响应头。仅取站点本次颁发的媒体访问字段，排除会话 Cookie。
    final cookies = <String>[];
    final fields = RegExp(
      r'(?:^|,\s*)(CloudFront-(?:Policy|Signature|Key-Pair-Id)=[A-Za-z0-9_~.=-]+)(?=;|,|$)',
    );
    for (final match in fields.allMatches(response['set-cookie'] ?? '')) {
      cookies.add(match.group(1)!);
    }
    final url = text(data['url']);
    if (!url.startsWith('https://')) throw const SourceFailure('剧果播放地址无效');
    return stream(
      url,
      hls: true,
      extra: {if (cookies.isNotEmpty) 'Cookie': cookies.join('; ')},
    );
  }
}
