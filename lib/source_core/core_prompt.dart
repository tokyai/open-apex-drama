// 作者：SHIXIAOYANG，2026/12/12。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'core_bundle.dart';
import 'core_update.dart';

/// 仅已接入本机运行环境的平台展示核心更新入口。
bool get coreUpdatesSupported =>
    defaultTargetPlatform == TargetPlatform.android;

/// 首帧后静默检查和用户手动检查共用入口，下载前提示核心版本及实际文件大小。
Future<void> checkCoreUpdate(
  BuildContext context, {
  bool silent = false,
}) async {
  if (!coreUpdatesSupported) return;
  var confirmed = false;
  Future<bool> confirm(CoreBundle bundle) async {
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    var bytes = 0;
    for (final name in CoreBundle.requiredFiles) {
      bytes += bundle.files[name]!.size;
    }
    final size = (bytes / 1048576).toStringAsFixed(1);
    confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('发现远程核心更新'),
            content: Text(
              '${bundle.coreVersion} · $size MB\n下载并验证后，下次启动使用。已选择本地源的片源保持不变。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('稍后'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('下载核心'),
              ),
            ],
          ),
        ) ??
        false;
    return confirmed;
  }

  String message;
  try {
    message = await sourceCore.check(confirm);
  } on CoreBundleException catch (error) {
    message = error.message;
  } catch (error) {
    debugPrint('核心检查失败（${error.runtimeType}）');
    message = '核心检查或验证失败，当前线路保持不变';
  }
  if (!context.mounted || (silent && !confirmed)) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
