import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:apexduanju/data/mappers.dart' show paletteFor;
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/services/cover_cache.dart';
import 'package:apexduanju/services/heic_thumbnail_cache.dart';
import 'package:apexduanju/widgets/gradient_artwork.dart';
import 'package:apexduanju/widgets/poster_artwork.dart';

/// 1x1 透明 PNG，足够让 ImageProvider 成功解码。
final List<int> _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk'
  'YPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// 1x1 JPEG，模拟原生解码器返回的缩略图字节。
final List<int> _jpegBytes = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoH'
  'BwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQME'
  'BAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQU'
  'FBQUFBQUFBQUFBQUFBT/wAARCAABAAEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEA'
  'AAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIh'
  'MUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6'
  'Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZ'
  'mqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx'
  '8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREA'
  'AgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAV'
  'YnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hp'
  'anN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPE'
  'xcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD5'
  '0ooor8MP9Uz/2Q==',
);

/// 标准 ftyp 盒：size(4) + 'ftyp'(4) + major_brand(4) + minor_version(4) + 兼容品牌。
Uint8List _ftypBox({
  String major = 'heic',
  List<String> compat = const <String>[],
}) {
  final Uint8List bytes = Uint8List(16 + compat.length * 4);
  final int size = bytes.length;
  bytes[0] = (size >> 24) & 0xFF;
  bytes[1] = (size >> 16) & 0xFF;
  bytes[2] = (size >> 8) & 0xFF;
  bytes[3] = size & 0xFF;
  bytes.setAll(4, 'ftyp'.codeUnits);
  bytes.setAll(8, major.codeUnits);
  for (int i = 0; i < compat.length; i++) {
    bytes.setAll(16 + i * 4, compat[i].codeUnits);
  }
  return bytes;
}

Directory _tempDir() {
  final Directory dir = Directory.systemTemp.createTempSync(
    'apex_heic_widget_',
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

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('条件在 $timeout 内未满足');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await tester.pump();
  }
  await tester.pump();
}

Drama _drama(String id, {String coverUrl = 'https://cdn/a.heic'}) {
  return Drama(
    id: id,
    title: '测试剧$id',
    kind: '短剧',
    category: '短剧',
    tags: const <String>['短剧'],
    episodes: 1,
    rating: 0,
    viewers: '',
    description: '',
    coverColors: paletteFor('测试剧$id'),
    episodeTitles: const <String>[],
    coverUrl: coverUrl,
  );
}

HeicThumbnailCache _useAndroidHeicCache({
  required HeicThumbnailDecoder decoder,
  required Directory cacheDir,
  Future<bool> Function()? supportCheck,
}) {
  final HeicThumbnailCache original = HeicThumbnailCache.instance;
  final HeicThumbnailCache cache = HeicThumbnailCache(
    decoder: decoder,
    directoryProvider: () async => cacheDir,
    platformCheck: () => true,
    supportCheck: supportCheck,
  );
  HeicThumbnailCache.instance = cache;
  addTearDown(() => HeicThumbnailCache.instance = original);
  return cache;
}

void _useCoverCache(Stream<File> Function(String url, String key) fetch) {
  final CoverCache original = CoverCache.instance;
  CoverCache.instance = CoverCache.forTesting(fetch);
  addTearDown(() => CoverCache.instance = original);
}

Future<void> _pumpPoster(
  WidgetTester tester,
  Drama drama, {
  double width = 100,
  double height = 150,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: PosterArtwork(drama: drama),
          ),
        ),
      ),
    ),
  );
}

ImageProvider _unwrap(ImageProvider provider) {
  if (provider is ResizeImage) {
    return provider.imageProvider;
  }
  return provider;
}

bool _showsMemoryBytes(WidgetTester tester, Uint8List bytes) {
  final Finder finder = find.byType(Image);
  if (finder.evaluate().isEmpty) {
    return false;
  }
  final Image image = tester.widget<Image>(finder);
  final ImageProvider provider = _unwrap(image.image);
  return provider is MemoryImage && identical(provider.bytes, bytes);
}

bool _showsFile(WidgetTester tester, File file) {
  final Finder finder = find.byType(Image);
  if (finder.evaluate().isEmpty) {
    return false;
  }
  final Image image = tester.widget<Image>(finder);
  final ImageProvider provider = _unwrap(image.image);
  return provider is FileImage && provider.file.path == file.path;
}

void main() {
  testWidgets('Android HEIC 封面不走 Image.file，后台解码后显示 Image.memory', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Uint8List thumb = Uint8List.fromList(_jpegBytes);
      final List<(String path, int width)> calls = <(String, int)>[];
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls.add((path, width));
          return thumb;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumb));

      expect(calls.length, 1);
      expect(calls.single.$1, heic.path);
      final double dpr = tester.view.devicePixelRatio;
      expect(calls.single.$2, ((100 * dpr) / 256).ceil() * 256);
      final Image image = tester.widget<Image>(find.byType(Image));
      expect(image.image, isA<MemoryImage>());
      expect((image.image as MemoryImage).bytes, same(thumb));
      expect(_unwrap(image.image), isNot(isA<FileImage>()));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 解码未完成时保持渐变占位，不创建 Image.file', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Completer<Uint8List?> gate = Completer<Uint8List?>();
      final Completer<void> started = Completer<void>();
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) {
          if (!started.isCompleted) {
            started.complete();
          }
          return gate.future;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => started.isCompleted);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(GradientArtwork), findsOneWidget);

      final Uint8List thumb = Uint8List.fromList(_jpegBytes);
      gate.complete(thumb);
      await _pumpUntil(tester, () => cache.isIdle);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumb));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 解码失败回落渐变占位，不抛异常', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Completer<Uint8List?> gate = Completer<Uint8List?>();
      int calls = 0;
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) {
          calls++;
          return gate.future;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => calls == 1);
      gate.complete(null);
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();

      expect(find.byType(Image), findsNothing);
      expect(find.byType(GradientArtwork), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android 非 HEIC 封面仍走 Image.file，不调用 HEIC 解码器', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File png = File('${dir.path}/cover.png');
      await png.writeAsBytes(_pngBytes, flush: true);
      int calls = 0;
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return null;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(png));

      await _pumpPoster(tester, _drama('a', coverUrl: 'https://cdn/a.png'));
      await _pumpUntil(tester, () => _showsFile(tester, png));

      expect(calls, 0);
      final Image image = tester.widget<Image>(find.byType(Image));
      final ImageProvider provider = _unwrap(image.image);
      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, png.path);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('无后缀 URL 靠文件头识别 HEIC，不走 Image.file', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.bin');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Uint8List thumb = Uint8List.fromList(_jpegBytes);
      int calls = 0;
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return thumb;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(
        tester,
        _drama('a', coverUrl: 'https://cdn/cover?id=1'),
      );
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumb));

      expect(calls, 1);
      expect(
        _unwrap(tester.widget<Image>(find.byType(Image)).image),
        isA<MemoryImage>(),
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('无后缀 URL 且文件头读取失败时按 HEIC 处理，不落到 Image.file', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File missing = File('${dir.path}/missing.bin');
      int calls = 0;
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return Uint8List.fromList(_jpegBytes);
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(missing));

      await _pumpPoster(
        tester,
        _drama('a', coverUrl: 'https://cdn/cover?id=1'),
      );
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();

      expect(calls, 0);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(GradientArtwork), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('API < 28 不支持后台解码时回退 Image.file 原路径', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      int calls = 0;
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return Uint8List.fromList(_jpegBytes);
        },
        cacheDir: Directory('${dir.path}/thumbs'),
        supportCheck: () async => false,
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => _showsFile(tester, heic));

      expect(calls, 0);
      final ImageProvider provider = _unwrap(
        tester.widget<Image>(find.byType(Image)).image,
      );
      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, heic.path);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android 换剧时在途 HEIC 解码晚返回不覆盖新剧封面', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heicA = File('${dir.path}/a.heic');
      await heicA.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final File pngB = File('${dir.path}/b.png');
      await pngB.writeAsBytes(_pngBytes, flush: true);
      final Completer<Uint8List?> slowA = Completer<Uint8List?>();
      final Completer<void> startedA = Completer<void>();
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) {
          if (!startedA.isCompleted) {
            startedA.complete();
          }
          return slowA.future;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache(
        (String url, String key) =>
            Stream<File>.value(key == 'cover:a' ? heicA : pngB),
      );

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => startedA.isCompleted);

      await _pumpPoster(tester, _drama('b', coverUrl: 'https://cdn/b.png'));
      await _pumpUntil(tester, () => _showsFile(tester, pngB));

      slowA.complete(Uint8List.fromList(_jpegBytes));
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();

      expect(_showsFile(tester, pngB), isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 过期更新（新文件）重新解码并替换', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heicA = File('${dir.path}/a.heic');
      final File heicB = File('${dir.path}/b.heic');
      await heicA.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      await heicB.writeAsBytes(
        _ftypBox(major: 'heic', compat: <String>['mif1']),
        flush: true,
      );
      final Uint8List thumbA = Uint8List.fromList(_jpegBytes);
      final Uint8List thumbB = Uint8List.fromList(_jpegBytes);
      final StreamController<File> stream = StreamController<File>();
      addTearDown(stream.close);
      int calls = 0;
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return path == heicA.path ? thumbA : thumbB;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => stream.stream);

      await _pumpPoster(tester, _drama('a'));
      stream.add(heicA);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbA));

      stream.add(heicB);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbB));
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 布局宽度变化时按新宽度重取缩略图', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Uint8List thumbSmall = Uint8List.fromList(_jpegBytes);
      final Uint8List thumbLarge = Uint8List.fromList(_jpegBytes);
      final List<int> widths = <int>[];
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          widths.add(width);
          return width <= 512 ? thumbSmall : thumbLarge;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'), width: 100);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbSmall));
      final double dpr = tester.view.devicePixelRatio;
      final int smallWidth = ((100 * dpr) / 256).ceil() * 256;
      expect(widths, <int>[smallWidth]);

      await _pumpPoster(tester, _drama('a'), width: 300);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbLarge));
      final int largeWidth = ((300 * dpr) / 256).ceil() * 256;
      expect(widths, <int>[smallWidth, largeWidth]);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 宽度变化重取失败时保留旧图', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Uint8List thumbSmall = Uint8List.fromList(_jpegBytes);
      int calls = 0;
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return calls == 1 ? thumbSmall : null;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'), width: 100);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbSmall));

      await _pumpPoster(tester, _drama('a'), width: 300);
      await _pumpUntil(tester, () => calls == 2);
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();

      expect(_showsMemoryBytes(tester, thumbSmall), isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 组件 dispose 后在途解码返回不报错', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final Completer<Uint8List?> gate = Completer<Uint8List?>();
      final Completer<void> started = Completer<void>();
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) {
          if (!started.isCompleted) {
            started.complete();
          }
          return gate.future;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => started.isCompleted);

      await tester.pumpWidget(const SizedBox());
      gate.complete(Uint8List.fromList(_jpegBytes));
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();

      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 过期更新解析期间宽度变化不丢弃新文件', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heicA = File('${dir.path}/a.heic');
      final File heicB = File('${dir.path}/b.heic');
      await heicA.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      await heicB.writeAsBytes(
        _ftypBox(major: 'heic', compat: <String>['mif1']),
        flush: true,
      );
      final Uint8List thumbA = Uint8List.fromList(_jpegBytes);
      final Uint8List thumbB = Uint8List.fromList(_jpegBytes);
      final List<(String path, int width)> calls = <(String, int)>[];
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls.add((path, width));
          return path == heicA.path ? thumbA : thumbB;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      final StreamController<File> stream = StreamController<File>(sync: true);
      addTearDown(stream.close);
      _useCoverCache((String url, String key) => stream.stream);

      await _pumpPoster(
        tester,
        _drama('a', coverUrl: 'https://cdn/cover?id=1'),
        width: 100,
      );
      stream.add(heicA);
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbA));

      // 过期更新 B 开始解析（文件头读取在途）时立刻改变布局宽度。
      stream.add(heicB);
      await _pumpPoster(
        tester,
        _drama('a', coverUrl: 'https://cdn/cover?id=1'),
        width: 300,
      );
      await _pumpUntil(tester, () => _showsMemoryBytes(tester, thumbB));
      await _pumpUntil(tester, () => cache.isIdle);

      final double dpr = tester.view.devicePixelRatio;
      final int largeWidth = ((300 * dpr) / 256).ceil() * 256;
      expect(
        calls.any((c) => c.$1 == heicB.path && c.$2 == largeWidth),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('无后缀 URL 且文件为非 HEIC 时仍走 Image.file', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File png = File('${dir.path}/cover.bin');
      await png.writeAsBytes(_pngBytes, flush: true);
      int calls = 0;
      _useAndroidHeicCache(
        decoder: (String path, int width) async {
          calls++;
          return null;
        },
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(png));

      await _pumpPoster(
        tester,
        _drama('a', coverUrl: 'https://cdn/cover?id=1'),
      );
      await _pumpUntil(tester, () => _showsFile(tester, png));

      expect(calls, 0);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Android HEIC 缩略图字节损坏时回落渐变占位', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = _tempDir();
      final File heic = File('${dir.path}/cover.heic');
      await heic.writeAsBytes(_ftypBox(major: 'heic'), flush: true);
      final HeicThumbnailCache cache = _useAndroidHeicCache(
        decoder: (String path, int width) async =>
            Uint8List.fromList(<int>[1, 2, 3, 4]),
        cacheDir: Directory('${dir.path}/thumbs'),
      );
      _useCoverCache((String url, String key) => Stream<File>.value(heic));

      await _pumpPoster(tester, _drama('a'));
      await _pumpUntil(tester, () => cache.isIdle);
      await tester.pump();
      await tester.pump();

      expect(find.byType(GradientArtwork), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
