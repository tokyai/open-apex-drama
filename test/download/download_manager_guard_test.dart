import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/danmaku_cue.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/providers/download_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// 记录取址次数的假仓库：编号不合规的任务不该走到取址这一步。
class _SpyRepository implements PlaybackRepository {
  int resolves = 0;

  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    resolves++;
    throw StateError('不应取址');
  }

  // implements 不继承默认实现，接口里带方法体的也要写一遍。
  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) =>
      resolve(episodeId);

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async => const <EpisodeInfo>[];

  @override
  void invalidate(String episodeId) {}

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) async =>
      const <DanmakuCue>[];
}

/// 等队列里没有排队 / 运行中的任务。
Future<void> _settle(DownloadManager manager) async {
  for (int i = 0; i < 50; i++) {
    final bool busy = manager.queue.value.any(
      (DownloadQueueItem item) =>
          item.status == DownloadQueueStatus.queued ||
          item.status == DownloadQueueStatus.running,
    );
    if (!busy) {
      return;
    }
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _SpyRepository spy;
  late DownloadManager manager;

  setUp(() {
    spy = _SpyRepository();
    final ProviderContainer container = ProviderContainer(
      overrides: [playbackRepositoryProvider.overrideWithValue(spy)],
    );
    addTearDown(container.dispose);
    manager = container.read(downloadManagerProvider);
  });

  test('分集编号含路径分隔符：任务直接失败并给出可读原因，不取址', () async {
    manager.enqueue(
      mockHero,
      const EpisodeInfo(
        id: '../escape',
        seriesId: '7345235185234561027',
        number: 1,
        title: '第一集',
        playable: true,
      ),
    );
    await _settle(manager);
    expect(spy.resolves, 0);
    final DownloadQueueItem item = manager.queue.value.single;
    expect(item.status, DownloadQueueStatus.failed);
    expect(item.error, '这一集的编号异常，暂不支持下载');
  });

  test('季编号含 ..：同样在取址前失败', () async {
    manager.enqueue(
      mockHero,
      const EpisodeInfo(
        id: '7345235185234561029',
        seriesId: '../..',
        number: 1,
        title: '第一集',
        playable: true,
      ),
    );
    await _settle(manager);
    expect(spy.resolves, 0);
    expect(manager.queue.value.single.status, DownloadQueueStatus.failed);
  });
}
