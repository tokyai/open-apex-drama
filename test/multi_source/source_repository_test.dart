// 作者：SHIXIAOYANG，2026/12/12。用本地响应验证路由，不依赖外部片源。
import 'dart:convert';

import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/danmaku_cue.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_adapter.dart';
import 'package:apexduanju/multi_source/source_poster.dart';
import 'package:apexduanju/multi_source/source_repository.dart';
import 'package:apexduanju/services/dlna/cast_media.dart';
import 'package:apexduanju/services/download/download_media.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 红果前台解析有额外的恢复逻辑，不能和后台预取共用一个调用入口。
class _Original extends PlaybackRepository {
  final calls = <String>[];

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async {
    calls.add('episodes/$seriesId');
    return [];
  }

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    calls.add('prefetch/$episodeId');
    return PlaybackBundle(episodeId: episodeId, streams: const []);
  }

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) async {
    calls.add('play/$episodeId');
    return PlaybackBundle(episodeId: episodeId, streams: const []);
  }

  @override
  void invalidate(String episodeId) => calls.add('invalidate/$episodeId');

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) async {
    calls.add('danmaku/$seriesId/$episodeId');
    return [];
  }
}

http.Response _response(
  Object data, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(data)),
    status,
    headers: headers,
  );
}

class _Fixture {
  final requests = <http.Request>[];
  final replies = <http.Response>[];
  final original = _Original();
  late final repo = SourceRepository(client: MockClient(_send));
  late final playback = SourcePlayback(original, repo);

  Future<http.Response> _send(http.Request request) async {
    requests.add(request);
    return replies.removeAt(0);
  }
}

http.Response _fanguo({
  String id = '10',
  String host = 'media.youlishipin.com',
}) {
  return _response({
    'ret': 0,
    'result': {
      'duanjuId': id,
      'source': 'a',
      'title': '同名短剧',
      'total': 10,
      'episodeList': [
        {
          'index': 2,
          'episodeId': '12',
          'title': '第二集',
          'playUrl': 'https://$host/2.mp4',
        },
        {
          'index': 1,
          'episodeId': '11',
          'title': '第一集',
          'playUrl': 'https://$host/1.mp4',
        },
      ],
    },
  });
}

void main() {
  const fan = SourceId(DramaSource.fanguo, '10#a');
  final invalid = throwsA(isA<SourceFailure>());
  late _Fixture fixture;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fixture = _Fixture();
  });
  tearDown(() => fixture.repo.close());

  test('相同上游 ID 按源区分，含分隔符的剧名和分集键可跨进程恢复', () {
    const one = SourceId(DramaSource.heguo, '同名.1#2');
    const other = SourceId(DramaSource.bili, '同名.1#2');
    expect(one.seriesId, isNot(other.seriesId));
    final restored = SourceId.parse(one.episodeId('正片.1|甲'), episode: true);
    expect(restored.seriesId, one.seriesId);
    expect(restored.episode, '正片.1|甲');
    expect(restored.source, DramaSource.heguo);
  });

  test('红果分集、后台、前台、失效和弹幕完整委托给原仓库', () async {
    final player = fixture.playback;
    await player.episodes('10');
    await player.resolve('11');
    await player.resolveForPlayback('11');
    player.invalidate('11');
    await player.danmaku('10', '11');
    expect(fixture.original.calls, [
      'episodes/10',
      'prefetch/11',
      'play/11',
      'invalidate/11',
      'danmaku/10/11',
    ]);
    expect(fixture.requests, isEmpty);
  });

  test('损坏标识、无效搜索页码与非法分类不会发出请求或落入红果', () async {
    await expectLater(fixture.playback.episodes('ms1.unknown.YQ'), invalid);
    await expectLater(fixture.playback.resolve('ms1.hongguo.YQ.Yg'), invalid);
    await expectLater(fixture.playback.resolve('ms1.fanguo.%%.YQ'), invalid);
    await expectLater(
      fixture.repo.catalog(DramaSource.yaguo, query: '都市', page: 0),
      invalid,
    );
    await expectLater(
      fixture.repo.catalog(DramaSource.heguo, category: 'wrong'),
      invalid,
    );
    expect(fixture.requests, isEmpty);
    expect(fixture.original.calls, isEmpty);
  });

  test('详情与选集并发共用一次请求，按实际列表排序并校验分集归属', () async {
    fixture.replies.addAll([_fanguo(), _fanguo()]);
    final summary = fixture.repo.seriesDetail(fan.seriesId);
    final episodes = await fixture.playback.episodes(fan.seriesId);
    final drama = (await summary).drama;
    expect(drama.episodes, 2);
    expect(drama.episodeTitles, ['第一集', '第二集']);
    expect(episodes.first.id, fan.episodeId('11'));
    final id = episodes.first.id;
    final bundle = await fixture.playback.resolveForPlayback(id);
    final stream = bundle.streams.single;
    expect(stream.url, endsWith('/1.mp4'));
    expect(stream.httpHeaders, contains('Referer'));
    expect(downloadableStream(stream, bundle), isNull);
    expect(castableStream(stream, bundle), isNull);
    expect(await fixture.playback.danmaku(drama.id, id), isEmpty);
    await expectLater(
      fixture.playback.resolve(fan.episodeId('other')),
      invalid,
    );
    expect(fixture.requests, hasLength(1));
    fixture.playback.invalidate(id);
    await fixture.playback.resolve(id);
    expect(fixture.requests, hasLength(2));
    expect(fixture.original.calls, isEmpty);
  });

  test('上游失败或作品不符不缓存，重试后仍拒绝其他站点播放地址', () async {
    fixture.replies.addAll([
      _response({}, status: 503),
      _fanguo(id: '20'),
      _fanguo(host: 'notyoulishipin.com'),
    ]);
    await expectLater(fixture.repo.detail(fan.seriesId), invalid);
    await expectLater(fixture.repo.detail(fan.seriesId), invalid);
    final entries = await fixture.playback.episodes(fan.seriesId);
    expect(entries.first.playable, isFalse);
    await expectLater(fixture.repo.resolve(fan.episodeId('11')), invalid);
    expect(fixture.requests, hasLength(3));
  });

  test('河果只读取网页内嵌的目录数据，去重后保留下一页', () async {
    const book = {
      'bookId': 10,
      'bookName': '同名短剧',
      'bookTypeThree': [
        {'name': '甜宠'},
      ],
    };
    final data = jsonEncode({
      'props': {
        'pageProps': {
          'bookList': [book, book],
          'pages': 3,
        },
      },
    });
    final html =
        '<script type="application/json" id="__NEXT_DATA__">$data</script>';
    fixture.replies.add(http.Response.bytes(utf8.encode(html), 200));
    final page = await fixture.repo.catalog(
      DramaSource.heguo,
      category: '462',
      page: 2,
    );
    expect(fixture.requests.single.url.path, '/browse/462');
    expect(page.items.single.category, '河果短剧 · 甜宠');
    expect(page.cursor, '3');
  });

  test('星果指定短剧类型，搜索按请求页码计算末页，不混入推荐栏参数', () async {
    const source = DramaSource.xingguo;
    for (final index in [0, 1]) {
      fixture.replies.add(
        _response({
          'code': '0',
          'data': {
            'page': {'currentPage': index, 'totalCount': 21, 'pageSize': 20},
            'datalist': [
              {'id': 12 + index, 'name': '千金驾到', 'chapterCount': 80},
            ],
          },
        }),
      );
    }

    final first = await fixture.repo.catalog(source, query: ' 千金驾到 ');
    final last = await fixture.repo.catalog(source, query: '千金驾到', page: 2);

    final url = fixture.requests.last.url;
    expect(url.scheme, 'https');
    expect(url.path, '/novel-api/basedata/book/searchBook');
    expect(url.queryParameters['key'], '千金驾到');
    expect(url.queryParameters['bookType'], '4');
    expect(url.queryParameters['pageNum'], '2');
    expect(url.queryParameters['pageSize'], '20');
    expect(url.queryParameters, isNot(contains('resourceId')));
    expect(first.cursor, '2');
    expect(last.hasMore, isFalse);
    expect(last.items.single.episodes, 80);
    expect(last.items.single.id, const SourceId(source, '13').seriesId);
  });

  test('星果推荐页过滤掉部分作品时仍可继续翻页', () async {
    fixture.replies.add(
      _response({
        'code': 0,
        'data': {
          'page': {'currentPage': 1, 'totalCount': 44},
          'datalist': [
            {'id': 42, 'name': '剧场作品'},
          ],
        },
      }),
    );
    final page = await fixture.repo.catalog(DramaSource.xingguo);
    final url = fixture.requests.single.url;
    expect(url.path, '/novel-api/app/pageModel/getResourceById');
    expect(url.queryParameters['resourceId'], '1287');
    expect(url.queryParameters, isNot(contains('key')));
    expect(page.hasMore, isTrue);
  });

  test('星果从收藏冷启动沿用剧名和封面，缺失媒体的分集不可点', () async {
    const id = SourceId(DramaSource.xingguo, '42');
    final initial = sourceDrama(
      id,
      title: '收藏中的剧名',
      cover: 'https://cover.example.com/42.jpg',
    );
    fixture.replies.add(
      _response({
        'code': 0,
        'data': [
          {'chapterIndex': 1, 'chapterName': '开篇'},
        ],
      }),
    );
    final detail = await fixture.repo.seriesDetail(id.seriesId);
    final drama = detailDrama(initial, detail.drama);
    expect(drama.title, initial.title);
    expect(drama.coverUrl, initial.coverUrl);
    expect(drama.episodes, 1);
    expect(
      (await fixture.playback.episodes(id.seriesId)).single.playable,
      isFalse,
    );
    await expectLater(fixture.playback.resolve(id.episodeId('1')), invalid);
  });

  test('芽果只展示关键词命中，排除相似与推荐，空结果不回退到剧场', () async {
    const source = DramaSource.yaguo;
    const hit = {
      'id': 12,
      'title': '都市异能',
      'classes': ['都市'],
    };
    const other = {'id': 13, 'title': '推荐剧集'};
    fixture.replies.add(
      _response({
        'code': 'ok',
        'data': {'token': 'fixture'},
      }),
    );
    for (final matches in [
      [hit, hit],
      [],
    ]) {
      fixture.replies.add(
        _response({
          'code': 'ok',
          'data': {
            'theater': {
              'search_data': matches,
              'similar_data': [other],
              'recommend_data': [other],
            },
          },
        }),
      );
    }

    final page = await fixture.repo.catalog(source, query: ' 都市 ');
    final next = await fixture.repo.catalog(source, query: '都市', page: 2);
    final empty = await fixture.repo.catalog(source, query: '无匹配');

    expect(fixture.requests, hasLength(3));
    final request = fixture.requests[1];
    expect(request.method, 'POST');
    expect(request.url.path, '/v3/search');
    expect(request.headers['authorization'], 'fixture');
    expect(jsonDecode(utf8.decode(request.bodyBytes)), {'text': '都市'});
    expect(page.items.single.id, const SourceId(source, '12').seriesId);
    expect(page.items.single.tags, contains('都市'));
    expect(page.hasMore, isFalse);
    expect(next.items, isEmpty);
    expect(empty.items, isEmpty);
  });

  test('芽果仅对本源接口使用游客会话，目录与详情共用一次登录', () async {
    const drama = {'id': 12, 'title': '小剧场'};
    fixture.replies.addAll([
      _response({
        'code': 'ok',
        'data': {'token': 'fixture'},
      }),
      _response({
        'code': 'ok',
        'data': {
          'list': [
            {'theater': drama},
          ],
        },
      }),
      _response({
        'code': 'ok',
        'data': {
          ...drama,
          'theaters': [
            {'id': 1, 'son_video_url': 'https://qiniu.jxkfxz.com/a.mp4'},
          ],
        },
      }),
    ]);
    final page = await fixture.repo.catalog(DramaSource.yaguo);
    final eps = await fixture.playback.episodes(page.items.single.id);
    final bundle = await fixture.playback.resolve(eps.single.id);
    expect(fixture.requests, hasLength(3));
    expect(fixture.requests.last.headers['authorization'], 'fixture');
    expect(bundle.streams.single.httpHeaders, isNot(contains('authorization')));
  });

  test('剧果游客创建接受 201，播放头仅带对应媒体字段', () async {
    const id = SourceId(DramaSource.huangju, 'test-10');
    fixture.replies.addAll([
      _response({
        'id': 10,
        'slug': 'test',
        'title': '剧果测试',
        'episodes': [
          {'id': 12, 'epNo': 1},
        ],
      }),
      _response({'token': 'fixture'}, status: 201),
      _response(
        {'url': 'https://media.huangju.net/main.m3u8'},
        headers: {
          'set-cookie':
              'unrelated=skip; Path=/, CloudFront-Policy=test; Secure, CloudFront-Signature=sample; Secure',
        },
      ),
    ]);
    final bundle = await fixture.playback.resolveForPlayback(
      id.episodeId('12'),
    );
    final stream = bundle.streams.single;
    expect(stream.hls, isTrue);
    expect(
      stream.httpHeaders!['Cookie'],
      'CloudFront-Policy=test; CloudFront-Signature=sample',
    );
    expect(stream.httpHeaders, isNot(contains('Authorization')));
    expect(fixture.requests.last.url.path, '/play/12');
  });

  test('黄果在任意分类下搜索全库视频，特殊字符与中文完整传递', () async {
    const source = DramaSource.huangguoai;
    fixture.replies.add(
      _response({
        'status': 1,
        'data': {
          'items': [
            {
              'id': 42,
              'title': '都市 + 奇幻',
              'cover': 'https://pic.hfdqcn.cn/a.jpg',
            },
          ],
          'pagination': {'page': 2, 'pages': 2},
        },
      }),
    );

    final page = await fixture.repo.catalog(
      source,
      category: 'ai-manju',
      query: ' 都市 + 奇幻&重生 ',
      page: 2,
    );
    final url = fixture.requests.single.url;
    expect(url.path, '/api/search');
    expect(url.queryParameters, {
      'type': 'video',
      'q': '都市 + 奇幻&重生',
      'page': '2',
      'size': '36',
    });
    expect(page.items.single.id, const SourceId(source, '42').seriesId);
    expect(usesSourcePoster(page.items.single), isTrue);
    expect(page.hasMore, isFalse);
  });

  test('黄果全库、最新、原创、旧分类和中文题材使用各自的分页接口', () async {
    const source = DramaSource.huangguoai;
    const categories = ['', 'new', 'original', 'ai-duanju', 'ai-manju', '重生'];
    for (final category in categories) {
      fixture.replies.add(
        _response({
          'status': 1,
          'data': {
            'items': [
              {'id': 12, 'title': '题材作品'},
            ],
            'pagination': {'page': 2, 'pages': 3},
          },
        }),
      );
      final page = await fixture.repo.catalog(
        source,
        category: category,
        page: 2,
      );
      expect(page.cursor, '3');
      expect(fixture.requests.last.url.queryParameters['page'], '2');
    }

    final requests = fixture.requests;
    expect(requests[0].url.path, '/api/videos');
    expect(requests[0].url.queryParameters['sort'], 'hot');
    expect(requests[1].url.queryParameters['sort'], 'new');
    expect(requests[2].url.queryParameters['is_original'], '1');
    expect(requests[3].url.path, '/api/videos/category/ai-duanju');
    expect(requests[4].url.path, '/api/videos/category/ai-manju');
    expect(requests[5].url.pathSegments, ['api', 'videos', 'tag', '重生']);
  });

  test('黄果按真实集号解析且拒绝错集，特殊海报限定来源', () async {
    const id = SourceId(DramaSource.huangguoai, '15');
    const cover = 'https://pic.qnlycc.cn/poster';
    fixture.replies.addAll([
      _response({
        'status': 1,
        'data': {
          'id': 15,
          'title': '黄果测试',
          'cover': cover,
          'episodes': [
            {'ep_num': 3, 'title': '第1集'},
          ],
        },
      }),
      _response({
        'status': 1,
        'data': {'method': 'POST'},
      }),
      _response({
        'status': 1,
        'data': {
          'id': 15,
          'ep': 2,
          'manifest_method': 'GET',
          'streams': {'main': 'https://static.example.com/main.m3u8'},
        },
      }),
    ]);
    final summary = await fixture.repo.seriesDetail(id.seriesId);
    expect(summary.drama.episodeTitles.single, '第3集');
    expect(usesSourcePoster(summary.drama), isTrue);
    expect(
      usesSourcePoster(sourceDrama(fan, title: '其他源', cover: cover)),
      isFalse,
    );
    await expectLater(fixture.playback.resolve(id.episodeId('3')), invalid);
    expect(fixture.requests.last.url.path, endsWith('/episodes/3/playback'));
  });

  test('B站搜索移除高亮标记，选第二个分P按第二个 cid 播放', () async {
    fixture.replies.addAll([
      _response({
        'code': 0,
        'data': {
          'numPages': 2,
          'result': [
            {'bvid': 'BV1', 'title': '<em>都市</em>短剧'},
          ],
        },
      }),
      _response({
        'code': 0,
        'data': {
          'bvid': 'BV1',
          'title': '都市短剧',
          'pages': [
            {'cid': 11, 'part': '上'},
            {'cid': 12, 'part': '下'},
          ],
        },
      }),
      _response({
        'code': 0,
        'data': {
          'durl': [
            {'url': 'https://cdn.bilivideo.com/video.mp4'},
          ],
        },
      }),
    ]);
    final page = await fixture.repo.catalog(DramaSource.bili, query: ' 都市 ');
    expect(page.items.single.title, '都市短剧');
    expect(fixture.requests.first.url.queryParameters['keyword'], '都市');
    final eps = await fixture.playback.episodes(page.items.single.id);
    final bundle = await fixture.playback.resolve(eps.last.id);
    expect(fixture.requests.last.url.queryParameters['cid'], '12');
    expect(bundle.streams.single.hls, isFalse);
  });
}
