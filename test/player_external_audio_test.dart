import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/screens/watch_feed_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

const String _movieAudioUrl = 'https://cdn.example/movie-audio.mp4';
const String _movieVideoUrl = 'https://cdn.example/movie-1080.mp4';
const String _cencErrorText =
    'mov,mp4,m4a,3gp,3g2,mj2: Incorrect number of samples in encryption info';
const String _fatalErrorText = '...treating it as fatal error.';

int _openCount(FakePlatformPlayer player) => player.calls
    .where((String call) => call.startsWith('open:'))
    .length;

/// 第 1 集模拟分段电影（带独立音轨），第 2 集模拟单文件短剧（无独立音轨）。
class _MoviePlaybackRepository extends MockPlaybackRepository {
  _MoviePlaybackRepository({this.allEpisodesHaveAudio = false});

  final bool allEpisodesHaveAudio;

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return PlaybackBundle(
      episodeId: episodeId,
      streams: const <StreamInfo>[
        StreamInfo(
          definition: '1080p',
          url: _movieVideoUrl,
          backupUrl: '',
          height: 1080,
          dash: true,
        ),
      ],
      durationSeconds: 888,
      audioUrl: allEpisodesHaveAudio || episodeId.endsWith('-ep1')
          ? _movieAudioUrl
          : '',
    );
  }
}

/// 可在 seek / open 节点注入 CENC 二次失败或慢加载时序的假播放器。
class _CencHookFakePlayer extends FakePlatformPlayer {
  void Function(int seekCount, Duration target)? onSeek;
  bool holdDurationOnNextOpen = false;
  int _seekCount = 0;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (!holdDurationOnNextOpen) {
      await super.open(playable, play: play);
      return;
    }
    holdDurationOnNextOpen = false;
    calls.add('open:${(playable as Media).uri}');
    state = state.copyWith(
      playing: play,
      completed: false,
      position: Duration.zero,
      duration: Duration.zero,
    );
    completedController.add(false);
    playingController.add(play);
  }

  @override
  Future<void> seek(Duration duration) async {
    _seekCount++;
    await super.seek(duration);
    onSeek?.call(_seekCount, duration);
  }
}

void main() {
  late List<FakePlatformPlayer> created;
  late FakeClock clock;

  setUp(() {
    created = <FakePlatformPlayer>[];
    clock = FakeClock();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PlayerEnvironment environment() => PlayerEnvironment(
    now: clock.now,
    platformPlayerFactory: () {
      final FakePlatformPlayer player = FakePlatformPlayer();
      created.add(player);
      return player;
    },
  );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpPlayer(
    WidgetTester tester, {
    PlaybackRepository? playback,
    Size size = const Size(1280, 720),
    bool settleAfter = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            playback ?? _MoviePlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    if (settleAfter) {
      await settle(tester);
    }
  }

  test('applyExternalAudioTrack 用 change-list 清空并追加完整 URL', () async {
    final FakePlatformPlayer fake = FakePlatformPlayer();
    final Player player = Player(platformPlayer: fake);

    await applyExternalAudioTrack(
      player,
      const PlaybackBundle(
        episodeId: 'movie-ep1',
        streams: <StreamInfo>[],
        audioUrl: _movieAudioUrl,
      ),
    );
    expect(fake.audioFiles, <String>[_movieAudioUrl]);

    // 同一播放器切到另一部电影：必须先清空，不能累积旧音轨。
    await applyExternalAudioTrack(
      player,
      const PlaybackBundle(
        episodeId: 'movie-ep2',
        streams: <StreamInfo>[],
        audioUrl: 'https://cdn.example/other-audio.mp4',
      ),
    );
    expect(fake.audioFiles, <String>['https://cdn.example/other-audio.mp4']);

    await applyExternalAudioTrack(
      player,
      const PlaybackBundle(episodeId: 'drama-ep1', streams: <StreamInfo>[]),
    );
    expect(fake.audioFiles, isEmpty);

    expect(
      fake.calls,
      contains('command:change-list audio-files append $_movieAudioUrl'),
    );
    expect(
      fake.calls,
      contains(
        'command:change-list audio-files append '
        'https://cdn.example/other-audio.mp4',
      ),
    );
    expect(
      fake.calls.where(
        (String call) => call.startsWith('command:change-list audio-files clr'),
      ),
      hasLength(3),
    );
    expect(
      fake.calls.any((String call) => call.startsWith('setProperty:audio-files')),
      isFalse,
    );

    await player.dispose();
  });

  testWidgets('播放电影时在 open 前挂载独立音轨', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    expect(player.audioFiles, <String>[_movieAudioUrl]);
    final int clr = player.calls.indexWhere(
      (String call) => call.startsWith('command:change-list audio-files clr'),
    );
    final int append = player.calls.indexOf(
      'command:change-list audio-files append $_movieAudioUrl',
    );
    final int open = player.calls.indexOf('open:$_movieVideoUrl');
    expect(clr, isNonNegative);
    expect(append, greaterThan(clr));
    expect(open, greaterThan(append));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('电影切到无独立音轨的短剧时清空 audio-files', (WidgetTester tester) async {
    await pumpPlayer(tester, size: const Size(390, 844));
    final FakePlatformPlayer player = created.single;
    expect(player.audioFiles, <String>[_movieAudioUrl]);

    player.emitVideoSize(360, 640);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(created, hasLength(1));
    await settle(tester);

    expect(
      player.calls.where((String call) => call.startsWith('open:')),
      hasLength(2),
    );
    expect(player.audioFiles, isEmpty);
    expect(
      player.calls.where(
        (String call) =>
            call.startsWith('command:change-list audio-files append'),
      ),
      hasLength(1),
      reason: '无独立音轨的短剧不能追加任何音轨',
    );
    expect(
      player.calls.any(
        (String call) => call.startsWith('command:change-list audio-files clr'),
      ),
      isTrue,
    );
    expect(
      player.calls.any((String call) => call.startsWith('setProperty:audio-files')),
      isFalse,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('看剧流开流前挂载独立音轨', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<FakePlatformPlayer> players = <FakePlatformPlayer>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _MoviePlaybackRepository(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: WatchFeedScreen(
            environment: PlayerEnvironment(
              platformPlayerFactory: () {
                final FakePlatformPlayer player = FakePlatformPlayer();
                players.add(player);
                return player;
              },
            ),
          ),
        ),
      ),
    );
    for (int i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(players, isNotEmpty);
    expect(players.first.audioFiles, <String>[_movieAudioUrl]);
    final int append = players.first.calls.indexOf(
      'command:change-list audio-files append $_movieAudioUrl',
    );
    final int open = players.first.calls.indexOf('open:$_movieVideoUrl');
    expect(append, isNonNegative);
    expect(open, isNonNegative);
    expect(append, lessThan(open));
  });

  test('isCencEncryptionInfoError 只匹配 FFmpeg 加密信息样本数错误', () {
    expect(isCencEncryptionInfoError(_cencErrorText), isTrue);
    expect(isCencEncryptionInfoError('mov,mp4: other demuxer error'), isFalse);
  });

  test('isCencDemuxerFatalError 匹配 mpv demuxer 致命错误日志', () {
    expect(isCencDemuxerFatalError(_fatalErrorText), isTrue);
    expect(isCencDemuxerFatalError(_cencErrorText), isFalse);
  });

  testWidgets('电影 CENC seek 报错后从当前进度重新开流', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_openCount(player), 1);

    await tester.pump(const Duration(milliseconds: 50));
    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
    expect(player.audioFiles, <String>[_movieAudioUrl]);
    expect(
      player.calls.any((String call) => call.startsWith('command:audio-reload')),
      isFalse,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('连续 CENC 报错在防抖内只重开一次', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    for (int i = 0; i < 10; i++) {
      player.emitMpvLog(_cencErrorText);
    }
    player.emitMpvLog(_fatalErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('FFmpeg 日志缺失时仍由 fatal 日志触发重新开流', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('冷却内同位置报错不会重复重开', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('位置跳变后允许再次恢复', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    player.tickPosition(const Duration(seconds: 31));
    await tester.pump();
    player.tickPosition(const Duration(seconds: 60));
    await tester.pump();
    player.emitMpvLog(_cencErrorText);
    await settle(tester);

    expect(_openCount(player), 3);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:01:00')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('用户 seek 后 CENC 报错按 seek 目标恢复', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:05')),
      isTrue,
    );
    // 模拟 seek 前旧进度的滞后事件：恢复仍应以 seek 目标 5s 为准。
    player.tickPosition(const Duration(seconds: 120));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls
          .where((String call) => call.startsWith('seek:0:00:05'))
          .length,
      2,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('当前集未 open 前不触发重新开流', (WidgetTester tester) async {
    await pumpPlayer(tester, settleAfter: false);
    final FakePlatformPlayer player = created.single;

    player.emitMpvLog(_cencErrorText);
    await tester.pump(const Duration(milliseconds: 200));
    expect(_openCount(player), 0);

    await settle(tester);
    expect(_openCount(player), 1);
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('无独立音轨的短剧不会触发重新开流', (WidgetTester tester) async {
    await pumpPlayer(tester, playback: MockPlaybackRepository());
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await settle(tester);

    expect(_openCount(player), 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('非 error 级别或无关错误文本不触发重新开流', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText, level: 'warn');
    player.emitMpvLog('mov,mp4: some other demuxer error');
    await settle(tester);

    expect(_openCount(player), 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('页面销毁后待定的重开定时器不会执行', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 200));

    expect(_openCount(player), 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('切到无独立音轨的短剧后旧 CENC 报错不再触发重新开流', (WidgetTester tester) async {
    await pumpPlayer(tester, size: const Size(390, 844));
    final FakePlatformPlayer player = created.single;

    player.emitVideoSize(360, 640);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await settle(tester);
    expect(player.audioFiles, isEmpty);
    expect(_openCount(player), 2);

    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    player.emitMpvLog(_cencErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('主视频流被 CENC 异常打成 EOF 时从最后进度重新开流', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    player.emitMpvLog(_fatalErrorText);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('接近片尾的 completed 仍按自然播完处理', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    player.tickPosition(const Duration(seconds: 119));
    await tester.pump();
    player.emitMpvLog(_fatalErrorText);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await settle(tester);

    expect(
      player.calls.any((String call) => call.startsWith('seek:0:01:59')),
      isFalse,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('守卫拦截后的 completed 不会按自然播完跳集', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    player.emitEpisodeEnd();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(player.audioFiles, <String>[_movieAudioUrl]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('暂停后 CENC 恢复保持暂停', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    await player.pause();
    await tester.pump();
    expect(player.state.playing, isFalse);

    player.emitMpvLog(_cencErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
    expect(player.state.playing, isFalse);
    final int secondOpen = player.calls.lastIndexWhere(
      (String call) => call.startsWith('open:'),
    );
    expect(player.calls.skip(secondOpen + 1).contains('play'), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('CENC 报错后用户 seek，completed 仍按新目标恢复', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));

    player.emitEpisodeEnd();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:35')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('pending seek 超时后接受实际进度', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:05')),
      isTrue,
    );

    clock.advance(const Duration(seconds: 5));
    player.tickPosition(const Duration(seconds: 90));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:01:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('暂停后主视频流被 CENC 异常打成 EOF 时恢复仍保持暂停', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    await player.pause();
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await tester.pump();
    player.emitEpisodeEnd();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(player.state.playing, isFalse);
    final int secondOpen = player.calls.lastIndexWhere(
      (String call) => call.startsWith('open:'),
    );
    expect(player.calls.skip(secondOpen + 1).contains('play'), isFalse);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('恢复开流期间旧 fatal 日志不会在恢复后再次触发重开', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await tester.pump(const Duration(milliseconds: 130));
    player.emitMpvLog(_fatalErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    clock.advance(const Duration(seconds: 5));
    player.tickPosition(const Duration(seconds: 60));
    await tester.pump();
    player.emitEpisodeEnd();
    await settle(tester);

    expect(
      player.calls.any((String call) => call.startsWith('seek:0:01:00')),
      isFalse,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('恢复开流期间忽略用户 seek，不向重开中的播放器发命令', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_fatalErrorText);
    await tester.pump(const Duration(milliseconds: 130));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 10));

    await settle(tester);

    expect(_openCount(player), 2);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:35')),
      isFalse,
    );
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('恢复开流期间暂停，恢复完成后保持暂停', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(player.state.playing, isTrue);

    player.emitMpvLog(_fatalErrorText);
    await tester.pump(const Duration(milliseconds: 130));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(player.state.playing, isFalse);
    final int secondOpen = player.calls.lastIndexWhere(
      (String call) => call.startsWith('open:'),
    );
    expect(player.calls.skip(secondOpen + 1).contains('play'), isFalse);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('暂停恢复开流期间点播放，恢复完成后开始播放', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    await player.pause();
    await tester.pump();
    expect(player.state.playing, isFalse);

    player.emitMpvLog(_fatalErrorText);
    await tester.pump(const Duration(milliseconds: 130));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await settle(tester);

    expect(_openCount(player), 2);
    expect(player.state.playing, isTrue);
    final int secondOpen = player.calls.lastIndexWhere(
      (String call) => call.startsWith('open:'),
    );
    expect(player.calls.skip(secondOpen + 1).contains('play'), isTrue);
    expect(
      player.calls.any((String call) => call.startsWith('seek:0:00:30')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('守卫拦截后提示并可通过播放键重试恢复', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester);
    final FakePlatformPlayer player = created.single;
    player.tickPosition(const Duration(seconds: 30));
    await tester.pump();

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(player), 2);

    player.emitMpvLog(_cencErrorText);
    await settle(tester);
    player.emitEpisodeEnd();
    await tester.pump();
    expect(_openCount(player), 2);
    expect(find.text('该位置连续异常，请拖动进度条重试'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await settle(tester);

    expect(_openCount(player), 3);
    expect(
      player.calls
          .where((String call) => call.startsWith('seek:0:00:30'))
          .length,
      2,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('CENC 恢复重开后自身 seek 二次报错并提前 EOF 时命中守卫不误跳集', (
    WidgetTester tester,
  ) async {
    final _CencHookFakePlayer hookPlayer = _CencHookFakePlayer();
    hookPlayer.onSeek = (int seekCount, Duration _) {
      if (seekCount == 1) {
        hookPlayer.emitMpvLog(_fatalErrorText);
      }
    };
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _MoviePlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: clock.now,
              platformPlayerFactory: () => hookPlayer,
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    hookPlayer.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    hookPlayer.emitMpvLog(_cencErrorText);
    await settle(tester);
    expect(_openCount(hookPlayer), 2);
    expect(find.text('该位置连续异常，请拖动进度条重试'), findsOneWidget);

    // 恢复开流结束后的提前 EOF：应被守卫拦截，不能按自然播完跳到第 2 集。
    hookPlayer.emitEpisodeEnd();
    await settle(tester);
    expect(_openCount(hookPlayer), 2);
    expect(hookPlayer.audioFiles, <String>[_movieAudioUrl]);

    // 用户按播放键应可手动重试并从 30s 重开。
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await settle(tester);
    expect(_openCount(hookPlayer), 3);
    expect(
      hookPlayer.calls
          .where((String call) => call.startsWith('seek:0:00:30'))
          .length,
      2,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('CENC 恢复 seek 期间即提前 EOF 时不再调用 play 且命中守卫', (
    WidgetTester tester,
  ) async {
    final _CencHookFakePlayer hookPlayer = _CencHookFakePlayer();
    hookPlayer.onSeek = (int seekCount, Duration _) {
      if (seekCount == 1) {
        hookPlayer.emitMpvLog(_fatalErrorText);
        hookPlayer.emitEpisodeEnd();
      }
    };
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _MoviePlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: clock.now,
              platformPlayerFactory: () => hookPlayer,
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    hookPlayer.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    hookPlayer.emitMpvLog(_cencErrorText);
    await settle(tester);

    expect(_openCount(hookPlayer), 2);
    final int secondOpen = hookPlayer.calls.lastIndexWhere(
      (String call) => call.startsWith('open:'),
    );
    expect(
      hookPlayer.calls.skip(secondOpen + 1).contains('play'),
      isFalse,
      reason: 'seek 期间已触发提前 EOF 时不能再调用 play() 导致位置回零',
    );
    expect(find.text('该位置连续异常，请拖动进度条重试'), findsOneWidget);
    expect(hookPlayer.audioFiles, <String>[_movieAudioUrl]);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await settle(tester);
    expect(_openCount(hookPlayer), 3);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('旧 CENC 恢复被切集取代并滞后超时结束时不会清零新一轮恢复态', (
    WidgetTester tester,
  ) async {
    final _CencHookFakePlayer hookPlayer = _CencHookFakePlayer();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _MoviePlaybackRepository(allEpisodesHaveAudio: true),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: clock.now,
              platformPlayerFactory: () => hookPlayer,
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    // 第 1 集触发 CENC 恢复，让其卡在 _durationWhenLoaded（6 秒超时）。
    hookPlayer.tickPosition(const Duration(seconds: 30));
    await tester.pump();
    hookPlayer.holdDurationOnNextOpen = true;
    hookPlayer.emitMpvLog(_cencErrorText);
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump(const Duration(milliseconds: 500));
    expect(_openCount(hookPlayer), 2);

    // 切到第 2 集并完成开流（此时旧恢复的 duration 等待仍在途，约剩 5.5 秒）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(_openCount(hookPlayer), 3);

    // 推进到旧恢复 6 秒超时即将触发前 200ms，在第 2 集发起新一轮 CENC 恢复。
    await tester.pump(const Duration(milliseconds: 2800));
    hookPlayer.tickPosition(const Duration(seconds: 40));
    await tester.pump();
    hookPlayer.emitMpvLog(_cencErrorText);
    await tester.pump(const Duration(milliseconds: 130));

    // 越过旧恢复的 6 秒超时，新恢复仍在等待开流；此时按空格仍应切换恢复意图，
    // 而不被旧恢复滞后结束清零 _cencRecoverInFlight。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);

    expect(_openCount(hookPlayer), 4);
    expect(
      hookPlayer.state.playing,
      isFalse,
      reason: '旧恢复滞后结束后，新恢复期间的暂停操作仍应生效',
    );
    expect(
      hookPlayer.calls.any((String call) => call.startsWith('seek:0:00:40')),
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('加密集切到明文集复用播放器时清空 decryption_key 且保留默认 demuxer-lavf-o', (
    WidgetTester tester,
  ) async {
    final _EncryptedThenClearRepository repo = _EncryptedThenClearRepository();
    final FakePlatformPlayer fake = FakePlatformPlayer();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(repo),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: clock.now,
              platformPlayerFactory: () => fake,
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    expect(
      fake.properties['demuxer-lavf-o'],
      contains('decryption_key=00112233445566778899aabbccddeeff'),
    );
    expect(fake.properties['demuxer-lavf-o'], contains('seg_max_retry=5'));

    // 切到明文第 2 集：复用同一播放器时须移除旧密钥并保留默认 HLS/协议白名单参数。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);

    final String? clearLavf = fake.properties['demuxer-lavf-o'];
    expect(clearLavf, isNotNull);
    expect(clearLavf, isNot(contains('decryption_key=')));
    expect(clearLavf, contains('seg_max_retry=5'));
    expect(clearLavf, contains('strict=experimental'));
    expect(clearLavf, contains('allowed_extensions=ALL'));
    expect(clearLavf, contains('protocol_whitelist=['));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

class _EncryptedThenClearRepository extends MockPlaybackRepository {
  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final bool encrypted = episodeId.endsWith('-ep1');
    return PlaybackBundle(
      episodeId: episodeId,
      streams: <StreamInfo>[
        StreamInfo(
          definition: '1080p',
          url: encrypted
              ? 'https://cdn.example/ep1-enc.mp4'
              : 'https://cdn.example/ep2-clear.m3u8',
          backupUrl: '',
          height: 1080,
          hls: !encrypted,
          protected: encrypted,
        ),
      ],
      contentKeyHex: encrypted ? '00112233445566778899aabbccddeeff' : '',
      durationSeconds: 888,
    );
  }
}
