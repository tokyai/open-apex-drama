import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:apexduanju/services/cover_cache.dart';
import 'package:apexduanju/services/heic_thumbnail_cache.dart';

Uint8List _bytes(int seed, [int length = 16]) {
  final Uint8List bytes = Uint8List.fromList(
    List<int>.generate(length, (int i) => (seed + i) & 0xFF),
  );
  if (length >= 4) {
    bytes[0] = 0xFF;
    bytes[1] = 0xD8;
    bytes[length - 2] = 0xFF;
    bytes[length - 1] = 0xD9;
  } else if (length >= 2) {
    bytes[0] = 0xFF;
    bytes[1] = 0xD8;
  }
  return bytes;
}

Directory _tempDir() {
  final Directory dir = Directory.systemTemp.createTempSync(
    'apex_heic_cache_test_',
  );
  addTearDown(() async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // 测试目录清理失败不影响断言。
    }
  });
  return dir;
}

Future<File> _sourceFile(
  Directory dir,
  String name, {
  int seed = 1,
  int length = 32,
}) async {
  final File file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(_bytes(seed, length), flush: true);
  return file;
}

List<File> _cachedFiles(Directory dir) {
  if (!dir.existsSync()) {
    return <File>[];
  }
  return dir
      .listSync()
      .whereType<File>()
      .where((File file) => file.path.endsWith('.jpg'))
      .toList();
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('条件在 $timeout 内未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 给新写入的缩略图打上递增 mtime，避免依赖文件系统时间精度。
Future<void> _stampNewFiles(
  Directory dir,
  Set<String> seen,
  DateTime time,
) async {
  for (final File file in _cachedFiles(dir)) {
    if (seen.add(file.path)) {
      await file.setLastModified(time);
    }
  }
}

class _FailingClearCache extends HeicThumbnailCache {
  _FailingClearCache() : super(platformCheck: () => true);

  @override
  Future<bool> clear() async => false;
}

class _ThrowingClearCache extends HeicThumbnailCache {
  _ThrowingClearCache() : super(platformCheck: () => true);

  @override
  Future<bool> clear() async => throw StateError('thumb boom');
}

void main() {
  group('HeicThumbnailCache', () {
    test('解码一次后命中内存与磁盘缓存', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          expect(path, source.path);
          expect(width, 512);
          return _bytes(7, 64);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final Uint8List? first = await cache.load(source, 512);
      expect(first, isNotNull);
      expect(calls, 1);
      final Uint8List? second = await cache.load(source, 512);
      expect(second, first);
      expect(calls, 1);

      // 新实例模拟冷启动：直接读磁盘，不再调用解码器。
      int coldCalls = 0;
      final HeicThumbnailCache cold = HeicThumbnailCache(
        decoder: (String path, int width) async {
          coldCalls++;
          return _bytes(9, 64);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      final Uint8List? fromDisk = await cold.load(source, 512);
      expect(fromDisk, first);
      expect(coldCalls, 0);
    });

    test('目标宽度不同分别缓存，非法宽度回落默认值', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final List<int> widths = <int>[];
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          widths.add(width);
          return _bytes(width & 0xFF, 32);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      await cache.load(source, 256);
      await cache.load(source, 512);
      await cache.load(source, 256);
      final File source2 = await _sourceFile(dir, 'b.heic', seed: 2);
      await cache.load(source2, 0);
      expect(widths, <int>[256, 512, HeicThumbnailCache.defaultTargetWidth]);
      expect(_cachedFiles(cacheDir).length, 3);
    });

    test('源文件更新后缓存失效并重新解码', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 32);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final Uint8List? first = await cache.load(source, 512);
      expect(calls, 1);
      await source.writeAsBytes(_bytes(3, 64), flush: true);
      await source.setLastModified(
        DateTime.now().add(const Duration(seconds: 2)),
      );
      final Uint8List? second = await cache.load(source, 512);
      expect(calls, 2);
      expect(second, isNot(equals(first)));
    });

    test('解码失败返回 null 且不写缓存，后续可重试', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          if (calls == 1) {
            return null;
          }
          if (calls == 2) {
            throw StateError('decode boom');
          }
          return _bytes(5, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      expect(await cache.load(source, 512), isNull);
      expect(await cache.load(source, 512), isNull);
      expect(_cachedFiles(cacheDir), isEmpty);
      final Uint8List? bytes = await cache.load(source, 512);
      expect(bytes, isNotNull);
      expect(calls, 3);
      expect(_cachedFiles(cacheDir).length, 1);
    });

    test('源文件不存在时返回 null 且不调用解码器', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(1, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final File missing = File('${dir.path}/missing.heic');
      expect(await cache.load(missing, 512), isNull);
      expect(calls, 0);
    });

    test('并发解码限制为 2 路', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final List<File> sources = <File>[];
      for (int i = 0; i < 5; i++) {
        sources.add(
          await _sourceFile(dir, 'c$i.heic', seed: i, length: 32 + i),
        );
      }
      int active = 0;
      int maxActive = 0;
      final List<Completer<Uint8List?>> gates = <Completer<Uint8List?>>[];
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) {
          active++;
          if (active > maxActive) {
            maxActive = active;
          }
          final Completer<Uint8List?> gate = Completer<Uint8List?>();
          gates.add(gate);
          return gate.future.then((Uint8List? value) {
            active--;
            return value;
          });
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final List<Future<Uint8List?>> futures = sources
          .map((File file) => cache.load(file, 512))
          .toList();
      int completed = 0;
      while (completed < sources.length) {
        await _waitUntil(() => gates.length > completed);
        gates[completed].complete(_bytes(completed, 16));
        completed++;
      }
      final List<Uint8List?> results = await Future.wait(futures);
      expect(results.every((Uint8List? bytes) => bytes != null), isTrue);
      expect(maxActive, 2);
    });

    test('同一文件并发请求只解码一次', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final Completer<Uint8List?> gate = Completer<Uint8List?>();
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) {
          calls++;
          return gate.future;
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final Future<Uint8List?> first = cache.load(source, 512);
      final Future<Uint8List?> second = cache.load(source, 512);
      await _waitUntil(() => calls == 1);
      gate.complete(_bytes(4, 16));
      final List<Uint8List?> results = await Future.wait(<Future<Uint8List?>>[
        first,
        second,
      ]);
      expect(results[0], results[1]);
      expect(calls, 1);
    });

    test('clear 清空磁盘与内存，在途解码晚返回不写回', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final File source2 = await _sourceFile(
        dir,
        'b.heic',
        seed: 2,
        length: 40,
      );
      Completer<Uint8List?>? gate;
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) {
          calls++;
          final Completer<Uint8List?> completer = Completer<Uint8List?>();
          gate = completer;
          return completer.future;
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final Future<Uint8List?> firstFuture = cache.load(source, 512);
      await _waitUntil(() => gate != null);
      gate!.complete(_bytes(1, 16));
      expect(await firstFuture, isNotNull);
      expect(await cache.sizeBytes(), 16);

      final Future<Uint8List?> pending = cache.load(source2, 512);
      await _waitUntil(() => calls == 2);
      expect(await cache.clear(), isTrue);
      expect(await cache.sizeBytes(), 0);
      gate!.complete(_bytes(2, 16));
      expect(await pending, isNull);
      expect(await cache.sizeBytes(), 0);
      expect(_cachedFiles(cacheDir), isEmpty);

      final Future<Uint8List?> retry = cache.load(source, 512);
      await _waitUntil(() => calls == 3);
      gate!.complete(_bytes(3, 16));
      expect(await retry, isNotNull);
    });

    test('clear 发生在 load 入口早期阶段时不写回内存与磁盘', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(1, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      final Future<Uint8List?> loadFuture = cache.load(source, 512);
      final Future<bool> clearFuture = cache.clear();
      expect(await clearFuture, isTrue);
      expect(await loadFuture, isNull);
      expect(calls, 0);
      expect(_cachedFiles(cacheDir), isEmpty);
      expect(await cache.sizeBytes(), 0);
    });

    test('clear 发生在 directoryProvider 延迟期间时不写回缓存', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final Completer<Directory> dirGate = Completer<Directory>();
      bool providerCalled = false;
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(1, 16);
        },
        directoryProvider: () {
          providerCalled = true;
          return dirGate.future;
        },
        platformCheck: () => true,
      );

      final Future<Uint8List?> loadFuture = cache.load(source, 512);
      await _waitUntil(() => providerCalled);
      final Future<bool> clearFuture = cache.clear();
      dirGate.complete(cacheDir);
      expect(await clearFuture, isTrue);
      expect(await loadFuture, isNull);
      expect(calls, 0);
      expect(_cachedFiles(cacheDir), isEmpty);
      expect(await cache.sizeBytes(), 0);
    });

    test('磁盘命中路径在 clear 后不写回内存', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int warmCalls = 0;
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async {
          warmCalls++;
          return _bytes(1, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), isNotNull);
      expect(warmCalls, 1);
      expect(_cachedFiles(cacheDir).length, 1);

      final Completer<Directory> dirGate = Completer<Directory>();
      bool providerCalled = false;
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(9, 16);
        },
        directoryProvider: () {
          providerCalled = true;
          return dirGate.future;
        },
        platformCheck: () => true,
      );
      final Future<Uint8List?> loadFuture = cache.load(source, 512);
      await _waitUntil(() => providerCalled);
      final Future<bool> clearFuture = cache.clear();
      dirGate.complete(cacheDir);
      expect(await clearFuture, isTrue);
      expect(await loadFuture, isNull);
      expect(calls, 0);
      expect(_cachedFiles(cacheDir), isEmpty);

      // 后续重新加载必须走解码器，说明内存没有被在途 load 污染。
      final Future<Uint8List?> retry = cache.load(source, 512);
      await _waitUntil(() => calls == 1);
      expect(await retry, isNotNull);
      expect(calls, 1);
    });

    test('平台未启用时不解码', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(1, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => false,
      );

      expect(await cache.load(source, 512), isNull);
      expect(calls, 0);
      expect(_cachedFiles(cacheDir), isEmpty);
    });

    test('API < 28 不支持时在磁盘 I/O 前返回 null', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      bool providerCalled = false;
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(1, 16);
        },
        directoryProvider: () async {
          providerCalled = true;
          return cacheDir;
        },
        platformCheck: () => true,
        supportCheck: () async => false,
      );

      expect(await cache.isSupported(), isFalse);
      expect(await cache.load(source, 512), isNull);
      expect(providerCalled, isFalse);
      expect(calls, 0);
    });

    test('支持查询异常后清空缓存并可重试', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int attempts = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        supportCheck: () async {
          attempts++;
          if (attempts == 1) {
            throw StateError('transient');
          }
          return true;
        },
      );

      expect(await cache.load(source, 512), isNull);
      expect(await cache.load(source, 512), isNotNull);
      expect(attempts, 2);
    });

    test('超出最大条目数时淘汰最旧缩略图', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxEntries: 2,
        maxMemoryEntries: 0,
      );
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      final File b = await _sourceFile(dir, 'b.heic', seed: 2, length: 21);
      final File c = await _sourceFile(dir, 'c.heic', seed: 3, length: 22);
      final Set<String> seen = <String>{};
      final DateTime base = DateTime(2026, 1, 1);

      await cache.load(a, 512);
      await _stampNewFiles(cacheDir, seen, base);
      await cache.load(b, 512);
      await _stampNewFiles(
        cacheDir,
        seen,
        base.add(const Duration(seconds: 1)),
      );
      await cache.load(c, 512);
      await _stampNewFiles(
        cacheDir,
        seen,
        base.add(const Duration(seconds: 2)),
      );
      expect(_cachedFiles(cacheDir).length, 2);
      expect(calls, 3);

      // b 仍在磁盘上，命中缓存不再解码。
      await cache.load(b, 512);
      expect(calls, 3);
      // a 已被淘汰，重新加载需要解码。
      await cache.load(a, 512);
      expect(calls, 4);
    });

    test('超出最大磁盘字节数时按字节淘汰最旧缩略图', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxDiskBytes: 32,
        maxMemoryEntries: 0,
      );
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      final File b = await _sourceFile(dir, 'b.heic', seed: 2, length: 21);
      final File c = await _sourceFile(dir, 'c.heic', seed: 3, length: 22);
      final Set<String> seen = <String>{};
      final DateTime base = DateTime(2026, 1, 1);

      await cache.load(a, 512);
      await _stampNewFiles(cacheDir, seen, base);
      await cache.load(b, 512);
      await _stampNewFiles(
        cacheDir,
        seen,
        base.add(const Duration(seconds: 1)),
      );
      expect(await cache.sizeBytes(), 32);
      await cache.load(c, 512);
      await _stampNewFiles(
        cacheDir,
        seen,
        base.add(const Duration(seconds: 2)),
      );
      expect(_cachedFiles(cacheDir).length, 2);
      expect(await cache.sizeBytes(), 32);
      expect(calls, 3);

      await cache.load(b, 512);
      expect(calls, 3);
      await cache.load(a, 512);
      expect(calls, 4);
    });

    test('内存 LRU 按条目数淘汰', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      final File b = await _sourceFile(dir, 'b.heic', seed: 2, length: 21);
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxMemoryEntries: 1,
      );

      await cache.load(a, 512);
      await cache.load(b, 512);
      expect(calls, 2);
      await cacheDir.delete(recursive: true);

      // b 还在内存里，不触发解码。
      expect(await cache.load(b, 512), isNotNull);
      expect(calls, 2);
      // a 已被内存 LRU 淘汰，磁盘也删了，需要重新解码。
      expect(await cache.load(a, 512), isNotNull);
      expect(calls, 3);
    });

    test('内存 LRU 按字节上限淘汰', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      final File b = await _sourceFile(dir, 'b.heic', seed: 2, length: 21);
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxMemoryBytes: 16,
      );

      await cache.load(a, 512);
      await cache.load(b, 512);
      expect(calls, 2);
      await cacheDir.delete(recursive: true);

      expect(await cache.load(b, 512), isNotNull);
      expect(calls, 2);
      expect(await cache.load(a, 512), isNotNull);
      expect(calls, 3);
    });

    test('单条超过内存字节上限时不保留在内存', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 32);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxMemoryBytes: 16,
      );

      expect(await cache.load(a, 512), isNotNull);
      expect(calls, 1);
      await cacheDir.delete(recursive: true);
      expect(await cache.load(a, 512), isNotNull);
      expect(calls, 2);
    });

    test('构造参数越界时钳制到安全范围', () {
      final HeicThumbnailCache cache = HeicThumbnailCache(
        platformCheck: () => true,
        maxConcurrent: 0,
        maxEntries: -1,
        maxDiskBytes: -1,
        maxMemoryEntries: -1,
        maxMemoryBytes: -1,
      );
      expect(cache.maxConcurrent, 1);
      expect(cache.maxEntries, 0);
      expect(cache.maxDiskBytes, 0);
      expect(cache.maxMemoryEntries, 0);
      expect(cache.maxMemoryBytes, 0);
    });

    test('clear 失败返回 false 并暴露错误', () async {
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async =>
            throw const FileSystemException('provider boom'),
        platformCheck: () => true,
      );
      expect(await cache.clear(), isFalse);
    });

    test('CoverCache.clear 一并清理缩略图', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      final HeicThumbnailCache original = HeicThumbnailCache.instance;
      HeicThumbnailCache.instance = cache;
      addTearDown(() => HeicThumbnailCache.instance = original);

      expect(await cache.load(source, 512), isNotNull);
      expect(await cache.sizeBytes(), 16);
      final CoverCache coverCache = CoverCache.forTesting(
        (String url, String key) => Stream<File>.empty(),
      );
      await coverCache.clear();
      expect(await cache.sizeBytes(), 0);
      expect(_cachedFiles(cacheDir), isEmpty);
    });

    test('CoverCache.sizeBytes 计入缩略图占用', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 24),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      final HeicThumbnailCache originalThumb = HeicThumbnailCache.instance;
      final CoverCache originalCover = CoverCache.instance;
      HeicThumbnailCache.instance = cache;
      CoverCache.instance = CoverCache.forTesting(
        (String url, String key) => Stream<File>.empty(),
      );
      addTearDown(() {
        HeicThumbnailCache.instance = originalThumb;
        CoverCache.instance = originalCover;
      });

      expect(await cache.load(source, 512), isNotNull);
      expect(await CoverCache.instance.sizeBytes(), 24);
    });

    test('CoverCache.clear 能感知缩略图清理失败', () async {
      final HeicThumbnailCache original = HeicThumbnailCache.instance;
      HeicThumbnailCache.instance = _FailingClearCache();
      addTearDown(() => HeicThumbnailCache.instance = original);

      final CoverCache coverCache = CoverCache.forTesting(
        (String url, String key) => Stream<File>.empty(),
      );
      await expectLater(coverCache.clear(), throwsA(isA<StateError>()));
    });

    test('磁盘命中更新 mtime，按最近访问淘汰', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return _bytes(calls, 16);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxEntries: 2,
        maxMemoryEntries: 0,
      );
      final File a = await _sourceFile(dir, 'a.heic', seed: 1, length: 20);
      final File b = await _sourceFile(dir, 'b.heic', seed: 2, length: 21);
      final File c = await _sourceFile(dir, 'c.heic', seed: 3, length: 22);
      final Set<String> seen = <String>{};
      final DateTime base = DateTime(2026, 1, 1);

      await cache.load(a, 512);
      await _stampNewFiles(cacheDir, seen, base);
      await cache.load(b, 512);
      await _stampNewFiles(
        cacheDir,
        seen,
        base.add(const Duration(seconds: 1)),
      );
      expect(calls, 2);

      // 访问 a 更新 mtime，使 b 成为最久未访问的条目。
      await cache.load(a, 512);
      expect(calls, 2);
      await cache.load(c, 512);
      expect(calls, 3);
      expect(_cachedFiles(cacheDir).length, 2);

      await cache.load(a, 512);
      expect(calls, 3);
      await cache.load(b, 512);
      expect(calls, 4);
    });

    test('sizeBytes 忽略临时文件，扫描时清理残留临时文件', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      await cacheDir.create(recursive: true);
      final File orphan = File('${cacheDir.path}/orphan.jpg.tmp.123');
      await orphan.writeAsBytes(_bytes(1, 8), flush: true);
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      expect(await cache.sizeBytes(), 0);
      expect(await cache.load(source, 512), isNotNull);
      expect(await orphan.exists(), isFalse);
      expect(await cache.sizeBytes(), 16);
    });

    test('API < 28 时 clear 与 sizeBytes 不访问目录', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      bool providerCalled = false;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async {
          providerCalled = true;
          return cacheDir;
        },
        platformCheck: () => true,
        supportCheck: () async => false,
      );

      expect(await cache.isSupported(), isFalse);
      expect(await cache.clear(), isTrue);
      expect(await cache.sizeBytes(), 0);
      expect(providerCalled, isFalse);
    });

    test('isSupported 同步抛错后返回 false 并可重试', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int attempts = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        supportCheck: () {
          attempts++;
          if (attempts == 1) {
            throw StateError('sync boom');
          }
          return Future<bool>.value(true);
        },
      );

      expect(await cache.load(source, 512), isNull);
      expect(await cache.load(source, 512), isNotNull);
      expect(attempts, 2);
    });

    test('clear 失败后可重试', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      int attempts = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () {
          attempts++;
          if (attempts == 1) {
            throw StateError('provider boom');
          }
          return Future<Directory>.value(cacheDir);
        },
        platformCheck: () => true,
      );

      expect(await cache.clear(), isFalse);
      expect(await cache.clear(), isTrue);
      expect(attempts, 2);
    });

    test('clear 期间新 load 等待清理完成，不读旧磁盘文件', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), isNotNull);

      final Completer<Directory> dirGate = Completer<Directory>();
      bool providerCalled = false;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () {
          providerCalled = true;
          return dirGate.future;
        },
        platformCheck: () => true,
      );

      final Future<bool> clearFuture = cache.clear();
      await _waitUntil(() => providerCalled);
      final Future<Uint8List?> loadFuture = cache.load(source, 512);
      dirGate.complete(cacheDir);
      expect(await clearFuture, isTrue);
      final Uint8List? loaded = await loadFuture;
      expect(loaded, _bytes(2, 16));
      expect(_cachedFiles(cacheDir).length, 1);
      expect(await _cachedFiles(cacheDir).single.readAsBytes(), _bytes(2, 16));
    });

    test('并发写入与淘汰串行执行，最终不超过上限', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final List<File> sources = <File>[];
      for (int i = 0; i < 6; i++) {
        sources.add(
          await _sourceFile(dir, 'c$i.heic', seed: i, length: 20 + i),
        );
      }
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        maxEntries: 2,
        maxDiskBytes: 32,
        maxMemoryEntries: 0,
      );

      final List<Uint8List?> results = await Future.wait(
        sources.map((File file) => cache.load(file, 512)),
      );
      expect(results.every((Uint8List? bytes) => bytes != null), isTrue);
      expect(_cachedFiles(cacheDir).length <= 2, isTrue);
      expect((await cache.sizeBytes())! <= 32, isTrue);
    });

    test('CoverCache.clear 保留缩略图清理异常', () async {
      final HeicThumbnailCache original = HeicThumbnailCache.instance;
      HeicThumbnailCache.instance = _ThrowingClearCache();
      addTearDown(() => HeicThumbnailCache.instance = original);

      final CoverCache coverCache = CoverCache.forTesting(
        (String url, String key) => Stream<File>.empty(),
      );
      await expectLater(
        coverCache.clear(),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            'thumb boom',
          ),
        ),
      );
    });

    test('空缓存文件会被删除并重新解码', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), _bytes(1, 16));
      final File cached = _cachedFiles(cacheDir).single;
      await cached.writeAsBytes(<int>[], flush: true);

      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await cache.load(source, 512), _bytes(2, 16));
      expect(await cached.length(), 16);
    });

    test('非 JPEG 缓存文件会被删除并重新解码', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), _bytes(1, 16));
      final File cached = _cachedFiles(cacheDir).single;
      await cached.writeAsBytes(<int>[1, 2, 3, 4], flush: true);

      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await cache.load(source, 512), _bytes(2, 16));
      expect(await cached.readAsBytes(), _bytes(2, 16));
    });

    test('截断 JPEG 缓存文件会被删除并重新解码', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), _bytes(1, 16));
      final File cached = _cachedFiles(cacheDir).single;
      await cached.writeAsBytes(<int>[0xFF, 0xD8, 0x00, 0x00], flush: true);

      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await cache.load(source, 512), _bytes(2, 16));
      expect(await cached.readAsBytes(), _bytes(2, 16));
    });

    test('解码器返回非 JPEG 字节时不缓存并返回 null', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int calls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async {
          calls++;
          return Uint8List.fromList(<int>[1, 2, 3, 4]);
        },
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );

      expect(await cache.load(source, 512), isNull);
      expect(calls, 1);
      expect(_cachedFiles(cacheDir), isEmpty);
      expect(await cache.load(source, 512), isNull);
      expect(calls, 2);
    });

    test('写入失败时清理临时文件', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache warm = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await warm.load(source, 512), _bytes(1, 16));
      final File cached = _cachedFiles(cacheDir).single;
      final String targetPath = cached.path;
      await cached.delete();
      await Directory(targetPath).create(recursive: true);

      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      expect(await cache.load(source, 512), _bytes(2, 16));
      final List<FileSystemEntity> leftovers = cacheDir
          .listSync()
          .where((FileSystemEntity entity) => entity.path.contains('.jpg.tmp.'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('MissingPluginException 不永久标记不支持，后续可重试', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int attempts = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
        supportCheck: () async {
          attempts++;
          if (attempts == 1) {
            throw MissingPluginException('channel missing');
          }
          return true;
        },
      );

      expect(await cache.load(source, 512), isNull);
      expect(await cache.load(source, 512), isNotNull);
      expect(attempts, 2);
    });

    test('clear 缓存 directoryProvider 结果，后续 load 不重复调用', () async {
      final Directory dir = _tempDir();
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      int providerCalls = 0;
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(1, 16),
        directoryProvider: () async {
          providerCalls++;
          return cacheDir;
        },
        platformCheck: () => true,
      );

      expect(await cache.clear(), isTrue);
      expect(await cache.load(source, 512), isNotNull);
      expect(providerCalls, 1);
    });

    test('CoverCache.sizeBytes 统计封面目录与缩略图', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final Directory dir = _tempDir();
      final Directory coverDir = Directory('${dir.path}/apexDramaCovers')
        ..createSync(recursive: true);
      await File('${coverDir.path}/cover.bin')
          .writeAsBytes(_bytes(1, 10), flush: true);
      final Directory cacheDir = Directory('${dir.path}/thumbs');
      final File source = await _sourceFile(dir, 'a.heic');
      final HeicThumbnailCache cache = HeicThumbnailCache(
        decoder: (String path, int width) async => _bytes(2, 24),
        directoryProvider: () async => cacheDir,
        platformCheck: () => true,
      );
      final HeicThumbnailCache originalThumb = HeicThumbnailCache.instance;
      final CoverCache originalCover = CoverCache.instance;
      HeicThumbnailCache.instance = cache;
      addTearDown(() {
        HeicThumbnailCache.instance = originalThumb;
        CoverCache.instance = originalCover;
        TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
      });
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (MethodCall call) async => dir.path,
          );

      expect(await cache.load(source, 512), isNotNull);
      expect(await CoverCache.instance.sizeBytes(), 34);
    });
  });
}
