// 作者：SHIXIAOYANG，2026/12/12。只使用合成上游响应，避免测试依赖游客设备。
import 'dart:convert';

import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/multi_source/hls_sources.dart';
import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_http.dart';
import 'package:apexduanju/multi_source/source_manager.dart';
import 'package:apexduanju/multi_source/source_preferences.dart';
import 'package:apexduanju/multi_source/source_repository.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/source_core/remote_hongguo.dart';
import 'package:apexduanju/source_core/remote_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fan = DramaSource.fanguo;
const _red = DramaSource.hongguo;
const _fanId = SourceId(_fan, '10#a');
const _fanItem = {
  'id': 'fanguo:10#a',
  'source': 'fanguo',
  'sourceId': '10#a',
  'title': '远程作品',
};
const _redItem = {
  'id': 'hongguo:10',
  'source': 'hongguo',
  'sourceId': '10',
  'title': '红果作品',
};

// 对比调用记录，判断是否错误地请求了其他线路。
class _Fixture {
  final remote = <String>[];
  final local = <String>[];
  final localQueries = <Map<String, String>>[];
  final replies = <Json>[];
  late final repo = SourceRepository(
    client: MockClient(_send),
    remote: RemoteSources(request: request),
  );
  Future<Json> request(DramaSource source, String action, Json params) async {
    remote.add('${source.name}/$action');
    if (replies.isEmpty) throw const SourceFailure('远程不可用');
    return replies.removeAt(0);
  }

  Future<http.Response> _send(http.Request req) async {
    local.add(req.url.path);
    localQueries.add(req.url.queryParameters);
    final data = {
      'ret': 0,
      'result': {
        'elements': [],
        'duanjuId': '10',
        'source': 'a',
        'title': '本地作品',
        'episodeList': [
          {
            'index': 1,
            'episodeId': '11',
            'title': '本地第一集',
            'playUrl': 'https://media.youlishipin.com/local.mp4',
          },
        ],
      },
    };
    return http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
  }
}

class _LocalPlayback extends MockPlaybackRepository {
  final calls = <String>[];
  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async {
    calls.add('episodes');
    return [];
  }

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    calls.add('prefetch');
    return PlaybackBundle(episodeId: episodeId, streams: const []);
  }

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) async {
    calls.add('play');
    return PlaybackBundle(episodeId: episodeId, streams: const []);
  }
}

void _select(DramaSource source) {
  sourceOptions.value = [
    for (final item in DramaSource.values)
      SourceOption(item, remote: item == source),
  ];
}

void main() {
  late _Fixture fixture;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sourceOptions.value = defaultSources();
    fixture = _Fixture();
  });
  tearDown(() {
    fixture.repo.close();
    sourceOptions.value = defaultSources();
  });

  test('旧设置保留顺序、停用和名称，八源逐个切换且重载后互不影响', () async {
    SharedPreferences.setMockInitialValues({
      'multiSource.options.v1': '[{"source":"fanguo","name":"收藏","enabled":false},{"source":"hongguo"}]',
    });
    await loadSourceOptions();
    expect(sourceOptions.value.first.label, '收藏');
    expect(sourceOptions.value.first.enabled, false);
    expect(prefersRemote(_fan), false);
    for (final target in DramaSource.values) {
      _select(target);
      await saveSourceOptions(sourceOptions.value.reversed.toList());
      sourceOptions.value = defaultSources();
      await loadSourceOptions();
      expect(sourceOptions.value.first.source, DramaSource.bili);
      expect(DramaSource.values.where(prefersRemote), [target]);
    }
    await saveSourceOptions(defaultSources());
    expect(DramaSource.values.where(prefersRemote), isEmpty);
  });

  test('本地模式完全跳过远程，远程空搜索不兜底，管理页能测未保存的指定线路', () async {
    final repo = fixture.repo;
    _select(DramaSource.bili);
    await repo.catalog(_fan);
    expect(fixture.remote, isEmpty);
    expect(fixture.local, hasLength(1));
    _select(_fan);
    fixture.replies.add({'items': []});
    expect((await repo.catalog(_fan, query: '无匹配')).items, isEmpty);
    expect(fixture.local, hasLength(1));
    await repo.catalog(_fan, query: '测试');
    expect(fixture.local, hasLength(2));
    expect(prefersRemote(_fan), true);
    await repo.testCatalog(const SourceOption(_fan));
    expect(fixture.remote, hasLength(2));
    await expectLater(
      repo.testCatalog(const SourceOption(_fan, remote: true)),
      throwsA(isA<SourceFailure>()),
    );
    expect(fixture.local, hasLength(3));
  });

  test('远程目录、分集与播放沿用原 ms1 身份，回退重新读取本地详情', () async {
    _select(_fan);
    fixture.replies.addAll([
      {
        'items': [_fanItem],
        'hasMore': true,
      },
      {
        'drama': _fanItem,
        'chapters': [
          {'id': 'fanguo:10#a:11', 'source': 'fanguo', 'currentEpisode': 1},
          {
            'id': 'fanguo:10#a:12',
            'source': 'fanguo',
            'currentEpisode': 2,
            'playable': false,
          },
        ],
      },
      {'url': 'https://media.youlishipin.com/remote.mp4'},
    ]);
    final page = await fixture.repo.catalog(_fan);
    expect(page.items.single.id, _fanId.seriesId);
    expect(page.cursor, '2');
    final detail = await fixture.repo.detail(_fanId.seriesId);
    final episode = detail.episodes.first.id;
    expect(episode, _fanId.episodeId('11'));
    expect(detail.episodes.last.playable, false);
    expect(
      (await fixture.repo.resolve(episode)).streams.single.url,
      endsWith('/remote.mp4'),
    );
    expect(fixture.local, isEmpty);
    expect(
      (await fixture.repo.resolve(episode)).streams.single.url,
      endsWith('/local.mp4'),
    );
    expect(fixture.local.single, endsWith('/getDuanjuInfo'));
    expect(fixture.remote, [
      'fanguo/catalog',
      'fanguo/detail',
      'fanguo/prepareHandoff',
      'fanguo/prepareHandoff',
    ]);
  });

  test('远程题材更新无需改动本地表，未知题材不会交给其他片源', () async {
    _select(_fan);
    fixture.replies.addAll([
      {
        'items': [
          {'id': 'extra', 'name': '新题材'},
        ],
      },
      {
        'items': [_fanItem],
      },
    ]);
    expect(await fixture.repo.categories(_fan), {'extra': '新题材'});
    expect(
      (await fixture.repo.catalog(_fan, category: 'extra')).items.single.id,
      _fanId.seriesId,
    );
    sourceOptions.value = defaultSources();
    expect(await fixture.repo.categories(_fan), same(_fan.categories));
    await expectLater(
      fixture.repo.catalog(_fan, category: 'extra'),
      throwsA(isA<SourceFailure>()),
    );
    expect(fixture.local, isEmpty);
    expect(fixture.remote, ['fanguo/categories', 'fanguo/catalog']);
  });

  test('远程断线仅将已声明的空分类映射为本站默认分类，独有题材不替代', () async {
    _select(_fan);
    final repo = fixture.repo;
    await expectLater(
      repo.catalog(_fan, category: ''),
      throwsA(isA<SourceFailure>()),
    );
    fixture.replies.add({
      'items': [
        {'id': '', 'name': '全部'},
        {'id': 'extra', 'name': '新题材'},
      ],
    });
    await repo.categories(_fan);
    await repo.catalog(_fan, category: '');
    await expectLater(
      repo.catalog(_fan, category: 'extra'),
      throwsA(isA<SourceFailure>()),
    );
    expect(fixture.localQueries.single['keyword'], '都市');
    expect(fixture.remote, [
      'fanguo/categories',
      'fanguo/catalog',
      'fanguo/catalog',
    ]);
    expect(prefersRemote(_fan), isTrue);
  });

  test('仅红果切线重建红果仓库，Mock 不尝试启用远程', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final local = container.read(catalogRepositoryProvider);
    expect(local, isA<SdkCatalogRepository>());
    _select(_fan);
    expect(container.read(catalogRepositoryProvider), same(local));
    _select(_red);
    expect(container.read(catalogRepositoryProvider), isA<RemoteCatalog>());
    expect(container.read(rankRepositoryProvider), isA<RemoteCatalog>());
    final playback =
        container.read(playbackRepositoryProvider) as SourcePlayback;
    expect(playback.original, isA<RemotePlayback>());
    container.read(dataModeProvider.notifier).set(DataMode.mock);
    expect(
      container.read(catalogRepositoryProvider),
      isA<MockCatalogRepository>(),
    );
    expect(
      container.read(playbackRepositoryProvider),
      isA<MockPlaybackRepository>(),
    );
    container.read(dataModeProvider.notifier).set(DataMode.sdk);
    sourceOptions.value = defaultSources();
    expect(
      container.read(catalogRepositoryProvider),
      isA<SdkCatalogRepository>(),
    );
  });

  test('红果详情与播放沿用裸 ID，远程失败分别回退预取与前台入口', () async {
    final core = RemoteHongguo(request: fixture.request);
    final local = _LocalPlayback();
    final playback = RemotePlayback(core, local);
    fixture.replies.addAll([
      {
        'drama': _redItem,
        'chapters': [
          {'id': 'hongguo:10:11', 'source': 'hongguo', 'currentEpisode': 1},
        ],
      },
      {
        'streams': [
          {
            'definition': '720p',
            'url': 'https://media.fqnovelvod.com/test.mp4',
          },
        ],
      },
    ]);
    expect((await playback.episodes('10')).single.id, '11');
    expect((await playback.resolve('11')).streams.single.definition, '720p');
    await playback.resolve('11');
    await playback.resolveForPlayback('11');
    expect(local.calls, ['prefetch', 'play']);
  });

  test('并发等待者共享已校验的红果详情，其他作品的分集不能用于播放', () async {
    final local = _LocalPlayback();
    final player = RemotePlayback(
      RemoteHongguo(request: fixture.request),
      local,
    );
    fixture.replies.add({
      'drama': {..._redItem, 'id': 'hongguo:99', 'sourceId': '99'},
      'chapters': [
        {'id': 'hongguo:10:11', 'source': 'hongguo', 'currentEpisode': 1},
      ],
    });
    await Future.wait([player.episodes('10'), player.episodes('10')]);
    expect(fixture.remote, ['hongguo/detail']);
    expect(local.calls, ['episodes', 'episodes']);
  });

  test('播放拒绝失效、错误域名、无法解码、未授权的头及非清单地址', () {
    final invalid = throwsA(isA<SourceFailure>());
    const url = 'https://media.fqnovelvod.com/test.mp4';
    for (final value in <Json>[
      {'url': url, 'expiresAt': 1},
      {'url': 'https://fqnovelvod.com.example.com/file'},
      {'url': url, 'codec': 'bytevc2'},
      {
        'url': url,
        'headers': {'Authorization': 'example'},
      },
      {'url': url, 'protected': true},
      {'url': url, 'dash': true},
    ]) {
      PlaybackBundle read() => remotePlayback(_red, '11', value);
      expect(read, invalid);
    }
    final client = http.Client();
    addTearDown(client.close);
    final adapter = HuangguoAi(SourceHttp(client));
    PlaybackBundle readAi() => remotePlayback(DramaSource.huangguoai, '11', {
      'url': url,
    }, local: adapter);
    expect(readAi, invalid);
  });

  testWidgets('窄屏可为红果和扩展源单独切线，点击保存前不修改偏好', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(_restoreSize);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourceTabs(
            selected: _red,
            onChanged: _ignore,
            repo: fixture.repo,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('片源管理'));
    await tester.pumpAndSettle();
    for (final source in [_red, DramaSource.huangguoai]) {
      await tester.tap(find.byKey(ValueKey('route-${source.name}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('远程源').last);
      await tester.pumpAndSettle();
    }
    expect(DramaSource.values.where(prefersRemote), isEmpty);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(DramaSource.values.where(prefersRemote), [
      _red,
      DramaSource.huangguoai,
    ]);
    expect(fixture.remote, isEmpty);
  });
}

void _ignore(DramaSource source) {}
Future<void> _restoreSize() =>
    TestWidgetsFlutterBinding.instance.setSurfaceSize(null);
