// 黄果封面沿用 jihuiduanju 的公开页面海报组件。SHIXIAOYANG，2026/12/12。
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/drama.dart';
import 'source.dart';

/// 只接管黄果的专用海报，普通 JPEG 和其他片源继续走原有磁盘缓存。
bool usesSourcePoster(Drama drama) {
  if (!SourceId.belongsTo(drama.id, DramaSource.huangguoai)) return false;
  final uri = Uri.tryParse(drama.coverUrl);
  const hosts = {
    'pic.hfdqcn.cn',
    'pic.qnlycc.cn',
    'image.qnlycc.cn',
    'new.qnlycc.cn',
    'pic.aluxvl.cn',
    'new2.qnlycc.cn',
  };
  return uri != null && uri.scheme == 'https' && hosts.contains(uri.host);
}

/// 官网渲染组件仅在 Android 注册，其他平台保留 PosterArtwork 的原有渐变占位。
class SourcePoster extends StatelessWidget {
  const SourcePoster({super.key, required this.drama});
  final Drama drama;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const SizedBox.shrink();
    }
    return Image(
      image: _HuangguoPoster(drama),
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }
}

class _HuangguoPoster extends ImageProvider<String> {
  const _HuangguoPoster(this.drama);
  final Drama drama;
  static const _channel = MethodChannel('apexduanju/huangguo_posters');

  // 按剧集缓存已显示的海报，临时图片参数不进入缓存键。
  @override
  Future<String> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(drama.id);

  @override
  ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _read(key, decode), scale: 1);

  Future<ui.Codec> _read(String key, ImageDecoderCallback decode) async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>(
        'load',
        drama.coverUrl,
      );
      if (bytes == null || bytes.isEmpty) throw const FormatException('黄果封面为空');
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // 失败不缓存，换页后可用新海报地址重试。
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }
}
