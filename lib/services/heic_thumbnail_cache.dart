import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Android HEIC 封面缩略图解码器：把源文件按目标宽度解码成 JPEG 字节。
typedef HeicThumbnailDecoder = Future<Uint8List?> Function(
  String path,
  int targetWidth,
);

/// Android HEIC 封面后台解码与缓存。
///
/// 原生侧（`apexduanju/image` 通道）在后台线程用 ImageDecoder /
/// BitmapFactory 解码 HEIC 并压缩成 JPEG；这里负责：
/// - 按「源文件路径 + mtime + 大小 + 目标宽度」做磁盘与内存 LRU 缓存
///   （磁盘命中会更新 mtime，淘汰最久未访问的条目）；
/// - 限制同时解码 2 路，避免多张封面同时抢 HEVC 解码器；
/// - 磁盘写入、扫描、淘汰与清理串行执行，清理期间的新加载会等待清理完成；
/// - 清理封面缓存时一并清空缩略图；
/// - 解码失败返回 null，由调用方回落渐变占位。
class HeicThumbnailCache {
  HeicThumbnailCache({
    HeicThumbnailDecoder? decoder,
    Future<Directory> Function()? directoryProvider,
    bool Function()? platformCheck,
    Future<bool> Function()? supportCheck,
    int maxConcurrent = 2,
    int maxEntries = 1500,
    int maxDiskBytes = 64 * 1024 * 1024,
    int maxMemoryEntries = 128,
    int maxMemoryBytes = 24 * 1024 * 1024,
  }) : maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent,
       maxEntries = maxEntries < 0 ? 0 : maxEntries,
       maxDiskBytes = maxDiskBytes < 0 ? 0 : maxDiskBytes,
       maxMemoryEntries = maxMemoryEntries < 0 ? 0 : maxMemoryEntries,
       maxMemoryBytes = maxMemoryBytes < 0 ? 0 : maxMemoryBytes,
       _decoder = decoder ?? _decodeViaChannel,
       _directoryProvider = directoryProvider ?? _defaultDirectory,
       _platformCheck = platformCheck ?? _defaultPlatformCheck,
       _supportCheck =
           supportCheck ??
           (decoder != null ? _alwaysSupported : _queryNativeSupport);

  static HeicThumbnailCache instance = HeicThumbnailCache();

  /// 布局宽度拿不到时的默认缩略图宽度。
  static const int defaultTargetWidth = 512;

  static const String _dirName = 'apexDramaHeicThumbs';
  static const MethodChannel _channel = MethodChannel('apexduanju/image');

  final HeicThumbnailDecoder _decoder;
  final Future<Directory> Function() _directoryProvider;
  final bool Function() _platformCheck;
  final Future<bool> Function() _supportCheck;
  final int maxConcurrent;
  final int maxEntries;
  final int maxDiskBytes;
  final int maxMemoryEntries;
  final int maxMemoryBytes;

  final LinkedHashMap<String, Uint8List> _memory =
      LinkedHashMap<String, Uint8List>();
  int _memoryBytes = 0;
  final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _active = 0;
  int _generation = 0;
  Future<Directory>? _dirFuture;
  int? _entryCount;
  int? _diskBytes;
  bool _pruning = false;
  Future<bool>? _supportedFuture;
  bool _knownUnsupported = false;
  int _clearing = 0;
  Completer<void>? _clearDone;
  Future<void> _diskQueue = Future<void>.value();

  /// 当前平台是否启用 Android HEIC 后台解码（测试可注入覆盖）。
  bool get isEnabled => _platformCheck();

  /// 是否没有在途加载/解码（测试等待异步收尾用）。
  @visibleForTesting
  bool get isIdle => _inFlight.isEmpty && _active == 0;

  /// 当前平台与原生实现是否支持 HEIC 解码（API 28+）。
  ///
  /// 查询失败时清空缓存，下次调用可重试。
  Future<bool> isSupported() async {
    if (!isEnabled) {
      return false;
    }
    Future<bool>? future;
    try {
      future = _supportedFuture ??= _supportCheck();
      final bool supported = await future;
      if (!supported) {
        _knownUnsupported = true;
      }
      return supported;
    } catch (error) {
      if (future != null && identical(_supportedFuture, future)) {
        _supportedFuture = null;
      }
      debugPrint('[heic-thumb] 查询原生支持失败：$error');
      return false;
    }
  }

  /// 已确认原生不支持（如 API < 28）时跳过磁盘清理/统计。
  ///
  /// 查询异常不等同于不支持，仍会继续清理，避免临时失败导致缓存清不掉。
  Future<bool> _isUnsupported() async {
    if (_knownUnsupported) {
      return true;
    }
    final Future<bool>? pending = _supportedFuture;
    if (pending != null) {
      try {
        final bool supported = await pending;
        if (!supported) {
          _knownUnsupported = true;
        }
        return !supported;
      } catch (_) {
        return false;
      }
    }
    final bool supported = await isSupported();
    return !supported && _knownUnsupported;
  }

  Future<void> _waitForClear() async {
    final Completer<void>? done = _clearDone;
    if (done != null) {
      await done.future;
    }
  }

  Future<T> _withDiskLock<T>(Future<T> Function() action) {
    final Completer<void> release = Completer<void>();
    final Future<void> previous = _diskQueue;
    _diskQueue = release.future;
    return previous.then((_) => action()).whenComplete(() {
      if (!release.isCompleted) {
        release.complete();
      }
    });
  }

  static bool _defaultPlatformCheck() => Platform.isAndroid;

  static Future<bool> _alwaysSupported() async => true;

  static Future<bool> _queryNativeSupport() async {
    return await _channel.invokeMethod<bool>('isHeicSupported') ?? false;
  }

  static Future<Directory> _defaultDirectory() async {
    final Directory base = await getTemporaryDirectory();
    return Directory('${base.path}${Platform.pathSeparator}$_dirName');
  }

  /// 取 [source] 的缩略图 JPEG 字节；失败或平台不支持返回 null。
  Future<Uint8List?> load(File source, int targetWidth) async {
    if (!isEnabled) {
      return null;
    }
    // 在任何 await 之前捕获 generation：clear() 发生在 stat / 建目录 /
    // 读磁盘命中期间时，在途 load 不能把结果写回内存或磁盘。
    final int gen = _generation;
    if (!await isSupported()) {
      return null;
    }
    if (gen != _generation) {
      return null;
    }
    final int width = targetWidth > 0 ? targetWidth : defaultTargetWidth;
    final FileStat stat;
    try {
      stat = await source.stat();
    } catch (_) {
      return null;
    }
    if (gen != _generation) {
      return null;
    }
    if (stat.type != FileSystemEntityType.file) {
      return null;
    }
    final String key = _cacheKey(
      source.path,
      stat.modified.millisecondsSinceEpoch,
      stat.size,
      width,
    );
    final Uint8List? memory = _memoryGet(key);
    if (memory != null) {
      return memory;
    }
    final Future<Uint8List?>? existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }
    final Future<Uint8List?> future = _loadAndDecode(key, source, width, gen);
    _inFlight[key] = future;
    try {
      return await future;
    } catch (error) {
      debugPrint('[heic-thumb] 读取缩略图失败：$error');
      return null;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  /// 清空内存与磁盘缩略图；在途解码晚返回时不再写回缓存。
  ///
  /// 返回是否清理成功；失败时记录日志，调用方（如 CoverCache）可感知。
  Future<bool> clear() async {
    if (!isEnabled) {
      return true;
    }
    if (await _isUnsupported()) {
      return true;
    }
    _clearing++;
    final Completer<void> done = _clearDone ??= Completer<void>();
    _generation++;
    _memory.clear();
    _memoryBytes = 0;
    _inFlight.clear();
    _entryCount = null;
    _diskBytes = null;
    try {
      final Directory dir = await _resolveDir();
      await _withDiskLock(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      return true;
    } catch (error) {
      debugPrint('[heic-thumb] 清理缓存失败：$error');
      return false;
    } finally {
      _clearing--;
      if (_clearing == 0) {
        _clearDone = null;
        if (!done.isCompleted) {
          done.complete();
        }
      }
    }
  }

  /// 估算缩略图缓存占用（字节）。统计失败时返回 null。
  Future<int?> sizeBytes() async {
    if (!isEnabled) {
      return 0;
    }
    if (await _isUnsupported()) {
      return 0;
    }
    await _waitForClear();
    try {
      final Directory dir = await _resolveDir();
      return await _withDiskLock(() async {
        if (!await dir.exists()) {
          return 0;
        }
        int total = 0;
        await for (final FileSystemEntity entity in dir.list(
          followLinks: false,
        )) {
          if (entity is File && _isCacheFile(entity)) {
            total += await entity.length();
          }
        }
        return total;
      });
    } catch (_) {
      _dirFuture = null;
      return null;
    }
  }

  Future<Uint8List?> _loadAndDecode(
    String key,
    File source,
    int width,
    int gen,
  ) async {
    try {
      if (gen != _generation) {
        return null;
      }
      if (_clearing > 0) {
        await _waitForClear();
        if (gen != _generation) {
          return null;
        }
      }
      final Directory dir = await _ensureDir(gen);
      if (gen != _generation) {
        return null;
      }
      final File cached = File('${dir.path}${Platform.pathSeparator}$key.jpg');
      final Uint8List? disk = await _readCached(cached);
      if (gen != _generation) {
        return null;
      }
      if (disk != null) {
        await _touchCached(cached);
        if (gen != _generation) {
          return null;
        }
        _memoryPut(key, disk);
        return disk;
      }
      final Uint8List? bytes = await _runLimited(() async {
        if (gen != _generation) {
          return null;
        }
        try {
          return await _decoder(source.path, width);
        } catch (error) {
          debugPrint('[heic-thumb] 解码异常：$error');
          return null;
        }
      });
      if (bytes == null || gen != _generation) {
        return null;
      }
      if (!_looksLikeJpeg(bytes)) {
        debugPrint('[heic-thumb] 解码结果不是 JPEG，忽略');
        return null;
      }
      _memoryPut(key, bytes);
      await _writeCached(dir, cached, bytes, gen);
      return bytes;
    } catch (error) {
      debugPrint('[heic-thumb] 加载失败：$error');
      return null;
    }
  }

  static Future<Uint8List?> _decodeViaChannel(String path, int width) async {
    try {
      return await _channel.invokeMethod<Uint8List>(
        'decodeHeic',
        <String, Object>{'path': path, 'targetWidth': width},
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('[heic-thumb] 原生解码失败：${error.message}');
      return null;
    }
  }

  Future<Directory> _resolveDir() async {
    try {
      return await (_dirFuture ??= _directoryProvider());
    } catch (error) {
      _dirFuture = null;
      rethrow;
    }
  }

  Future<Directory> _ensureDir(int gen) async {
    final Directory dir = await _resolveDir();
    if (gen != _generation) {
      return dir;
    }
    await _withDiskLock(() async {
      if (gen != _generation) {
        return;
      }
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      if (gen != _generation) {
        return;
      }
      if (_entryCount == null || _diskBytes == null) {
        await _scanDiskStats(dir, gen);
      }
    });
    return dir;
  }

  Future<void> _scanDiskStats(Directory dir, int gen) async {
    int count = 0;
    int bytes = 0;
    try {
      await for (final FileSystemEntity entity in dir.list(
        followLinks: false,
      )) {
        if (entity is File) {
          if (_isTempFile(entity)) {
            try {
              await entity.delete();
            } catch (_) {
              // 残留临时文件清理失败不影响统计。
            }
          } else if (_isCacheFile(entity)) {
            count++;
            try {
              bytes += await entity.length();
            } catch (_) {
              // 单个文件统计失败不影响其余条目。
            }
          }
        }
      }
      if (gen == _generation) {
        _entryCount = count;
        _diskBytes = bytes;
      }
    } catch (error) {
      debugPrint('[heic-thumb] 扫描缓存目录失败：$error');
      if (gen == _generation) {
        _entryCount = null;
        _diskBytes = null;
      }
    }
  }

  Future<Uint8List?> _readCached(File file) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final Uint8List bytes = await file.readAsBytes();
      if (!_looksLikeJpeg(bytes)) {
        await _deleteQuietly(file);
        _entryCount = null;
        _diskBytes = null;
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  static bool _looksLikeJpeg(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[bytes.length - 2] == 0xFF &&
        bytes[bytes.length - 1] == 0xD9;
  }

  Future<void> _touchCached(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {
      // 更新访问时间失败不影响缓存命中。
    }
  }

  Future<void> _writeCached(
    Directory dir,
    File target,
    Uint8List bytes,
    int gen,
  ) async {
    try {
      if (gen != _generation) {
        return;
      }
      await _withDiskLock(() async {
        if (gen != _generation) {
          return;
        }
        await dir.create(recursive: true);
        if (gen != _generation) {
          return;
        }
        final File tmp = File(
          '${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
        );
        try {
          await tmp.writeAsBytes(bytes, flush: true);
          if (gen != _generation) {
            return;
          }
          bool existed = false;
          int oldLength = 0;
          bool statsUnknown = false;
          try {
            if (await target.exists()) {
              existed = true;
              try {
                oldLength = await target.length();
              } catch (_) {
                statsUnknown = true;
              }
            }
          } catch (_) {
            statsUnknown = true;
          }
          try {
            if (existed) {
              await target.delete();
            }
            await tmp.rename(target.path);
          } catch (_) {
            if (gen != _generation) {
              return;
            }
            statsUnknown = true;
            await target.writeAsBytes(bytes, flush: true);
          }
          if (gen != _generation) {
            await _deleteQuietly(target);
            return;
          }
          if (statsUnknown || _entryCount == null || _diskBytes == null) {
            await _scanDiskStats(dir, gen);
          } else if (existed) {
            final int updated = (_diskBytes ?? 0) - oldLength + bytes.length;
            _diskBytes = updated < 0 ? 0 : updated;
          } else {
            _entryCount = (_entryCount ?? 0) + 1;
            _diskBytes = (_diskBytes ?? 0) + bytes.length;
          }
          await _pruneIfNeeded(dir, gen);
        } finally {
          await _deleteQuietly(tmp);
        }
      });
    } catch (error) {
      debugPrint('[heic-thumb] 写缓存失败：$error');
      if (gen == _generation) {
        _entryCount = null;
        _diskBytes = null;
      }
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // 临时文件清理失败不影响主流程。
    }
  }

  Future<void> _pruneIfNeeded(Directory dir, int gen) async {
    if (gen != _generation || _pruning) {
      return;
    }
    final int? count = _entryCount;
    final int? bytes = _diskBytes;
    if (count != null &&
        bytes != null &&
        count <= maxEntries &&
        bytes <= maxDiskBytes) {
      return;
    }
    _pruning = true;
    try {
      final List<(File, DateTime, int)> entries = <(File, DateTime, int)>[];
      await for (final FileSystemEntity entity in dir.list(
        followLinks: false,
      )) {
        if (entity is File) {
          if (_isTempFile(entity)) {
            try {
              await entity.delete();
            } catch (_) {
              // 残留临时文件清理失败不影响淘汰。
            }
          } else if (_isCacheFile(entity)) {
            try {
              final FileStat stat = await entity.stat();
              entries.add((entity, stat.modified, stat.size));
            } catch (_) {
              // 单个文件 stat 失败时跳过。
            }
          }
        }
      }
      entries.sort(
        ((File, DateTime, int) a, (File, DateTime, int) b) =>
            a.$2.compareTo(b.$2),
      );
      int remainingCount = entries.length;
      int remainingBytes = 0;
      for (final (File, DateTime, int) entry in entries) {
        remainingBytes += entry.$3;
      }
      int index = 0;
      while (index < entries.length &&
          (remainingCount > maxEntries || remainingBytes > maxDiskBytes)) {
        if (gen != _generation) {
          return;
        }
        final (File file, DateTime _, int size) = entries[index++];
        try {
          await file.delete();
          remainingCount--;
          remainingBytes -= size;
        } catch (error) {
          debugPrint('[heic-thumb] 淘汰缩略图失败：$error');
        }
      }
      if (gen != _generation) {
        return;
      }
      _entryCount = remainingCount;
      _diskBytes = remainingBytes < 0 ? 0 : remainingBytes;
    } catch (error) {
      debugPrint('[heic-thumb] 清理缩略图失败：$error');
      if (gen == _generation) {
        _entryCount = null;
        _diskBytes = null;
      }
    } finally {
      _pruning = false;
    }
  }

  bool _isCacheFile(File file) => file.path.endsWith('.jpg');

  bool _isTempFile(File file) => file.path.contains('.jpg.tmp.');

  Future<T> _runLimited<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final Completer<void> waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    try {
      return await task();
    } finally {
      if (_waiters.isNotEmpty) {
        final Completer<void> next = _waiters.removeFirst();
        if (!next.isCompleted) {
          next.complete();
        }
      } else {
        _active--;
      }
    }
  }

  Uint8List? _memoryGet(String key) {
    final Uint8List? bytes = _memory.remove(key);
    if (bytes == null) {
      return null;
    }
    _memory[key] = bytes;
    return bytes;
  }

  void _memoryPut(String key, Uint8List bytes) {
    final Uint8List? old = _memory.remove(key);
    if (old != null) {
      _memoryBytes -= old.length;
    }
    _memory[key] = bytes;
    _memoryBytes += bytes.length;
    while (_memory.isNotEmpty &&
        (_memory.length > maxMemoryEntries || _memoryBytes > maxMemoryBytes)) {
      final String oldestKey = _memory.keys.first;
      final Uint8List oldest = _memory.remove(oldestKey)!;
      _memoryBytes -= oldest.length;
    }
  }

  String _cacheKey(String path, int modifiedMs, int size, int width) {
    final String raw = '$path|$modifiedMs|$size|$width';
    return sha1.convert(utf8.encode(raw)).toString();
  }
}
