import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import 'apk_installer.dart';
import 'external_link.dart';
import 'update_downloader.dart';
import 'update_integrity.dart';
import 'update_manifest.dart' show UpdateTarget;
import 'update_service.dart';

/// 应用内直连下载的整条流程：进度对话框 → 落盘并通过完整性校验 →
/// 交给平台安装 / 打开；拿不到可信的包时回退网页下载。
class UpdateInApp {
  const UpdateInApp._();

  static Future<void> start(
    BuildContext context,
    UpdateInfo update,
    void Function(String message) snack,
  ) async {
    // 资产没匹配上时 downloadUrl 是发布页：下回来的是 HTML，直接走网页。
    if (!UpdateIntegrity.isReleaseAsset(update.downloadUrl)) {
      snack('这个版本没有可直连的安装包，已为你打开网页下载');
      openWeb(update.downloadUrl);
      return;
    }
    final ValueNotifier<double> progress = ValueNotifier<double>(0);
    final ValueNotifier<UpdatePhase> phase = ValueNotifier<UpdatePhase>(
      UpdatePhase.downloading,
    );
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _progressDialog(update, progress, phase),
      ),
    );

    final String? path = await UpdateDownloader.download(
      update.downloadUrl,
      // GitHub 给了摘要就按它验；没有则由下载器要求两家独立来源一致。
      expectedSha256: update.sha256,
      onProgress: (double value) => progress.value = value,
      onPhase: (UpdatePhase value) => phase.value = value,
    );
    if (!context.mounted) {
      return;
    }
    Navigator.of(context, rootNavigator: true).pop(); // 关进度框
    await _installDownloaded(context, update, path, snack);
  }

  static AlertDialog _progressDialog(
    UpdateInfo update,
    ValueNotifier<double> progress,
    ValueNotifier<UpdatePhase> phase,
  ) {
    return AlertDialog(
      title: ValueListenableBuilder<UpdatePhase>(
        valueListenable: phase,
        builder: (BuildContext context, UpdatePhase value, _) => Text(
          value == UpdatePhase.verifying
              ? '正在校验 v${update.version}'
              : '正在下载 v${update.version}',
        ),
      ),
      content: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (BuildContext context, double value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            LinearProgressIndicator(value: value < 0 ? null : value),
            const SizedBox(height: 12),
            Text(
              value < 0 ? '连接中…（服务端未返回大小）' : '${(value * 100).toStringAsFixed(0)}%',
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  /// 下载结果的处理：没拿到包（下载失败或没通过校验）回退网页下载；拿到了
  /// 还要确认文件名是本平台该版本的约定命名，再交给平台安装流程。
  static Future<void> _installDownloaded(
    BuildContext context,
    UpdateInfo update,
    String? path,
    void Function(String message) snack,
  ) async {
    if (path == null) {
      snack('直连下载失败或未通过完整性校验，已为你打开网页下载');
      openWeb(update.downloadUrl);
      return;
    }
    final bool openable = UpdateDownloader.isOpenablePackage(
      path,
      version: update.version,
      target: UpdateTarget.current(
        isWindows: Platform.isWindows,
        isMacos: Platform.isMacOS,
        isLinux: Platform.isLinux,
        isIos: Platform.isIOS,
      ),
    );
    if (!openable) {
      snack('安装包不符合发布约定，已取消安装并为你打开网页下载');
      openWeb(update.downloadUrl);
      return;
    }
    if (Platform.isLinux) {
      // Linux 没有「系统安装器」可交合：tar.gz 既不能像 APK 那样唤起
      // 安装界面，open_filex 也只会交给归档管理器。改由随包的
      // `data/update.sh` 替换安装目录，本进程退出后由它接着做完。
      await _installLinux(context, update, path, snack);
      return;
    }
    // Android 未授予「安装未知应用」时，系统会静默拦下安装器
    // （open_filex 仍返回 done），所以必须先查授权并引导去设置。
    if (Platform.isAndroid && !await ApkInstaller.canInstall()) {
      final bool opened = await ApkInstaller.openSettings();
      snack(
        opened
            ? '请先允许「安装未知应用」，返回后再次点击更新即可安装已下载的包'
            : '请到系统设置中允许本应用安装未知应用后重试',
      );
      return;
    }
    snack('下载完成，正在打开…');
    // Android：APK 拉起系统安装器；Windows：用系统默认方式打开
    // （zip 资源管理器可定位，后续发安装器 exe 后即为直接运行安装）。
    final OpenResult result = await OpenFilex.open(path);
    if (result.type != ResultType.done) {
      snack('无法自动打开安装包：${result.message}');
    }
  }

  /// 用系统浏览器打开更新相关的外部地址。地址在 [UpdateService] 已过
  /// 白名单，这里再挡一次 scheme：只有 http / https 才交给系统。
  static void openWeb(String url) {
    final Uri? uri = externalUri(url);
    if (uri == null) {
      return;
    }
    unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
  }

  /// 更新脚本的位置：`<安装目录>/data/update.sh`，由
  /// `linux/CMakeLists.txt` 装进 bundle 的 `data/`。手动解压运行与装到
  /// `~/.local/opt` 两种装法下，它都在可执行文件的兄弟目录里。
  static String linuxUpdateScriptPath(String appDir) =>
      '$appDir${Platform.pathSeparator}data'
      '${Platform.pathSeparator}update.sh';

  /// 下载好的 tar.gz 先拷到安装目录里：update.sh 只做同文件系统的
  /// rename，替换才是原子的（跨文件系统的 mv 是「先复制再删」，中途
  /// 崩溃会留下半个目录）。
  static String linuxStagedTarballPath(String appDir) =>
      '$appDir${Platform.pathSeparator}apexduanju.update.tar.gz';

  /// Linux 应用内更新：确认 → 拷包 → 起 `update.sh`（detached）→ 自己退出。
  ///
  /// 关键顺序：脚本先校验、解压到暂存目录，再等本进程退出，最后才做
  /// 两次 rename。所以「包坏了 / 磁盘满了 / 目录没权限」都发生在旧版本
  /// 还完好的时候，用户重开应用仍是原来的版本。
  static Future<void> _installLinux(
    BuildContext context,
    UpdateInfo update,
    String tarballPath,
    void Function(String message) snack,
  ) async {
    final String appDir = File(Platform.resolvedExecutable).parent.path;
    final String scriptPath = linuxUpdateScriptPath(appDir);

    Future<void> webFallback(String message) async {
      if (context.mounted) {
        snack(message);
      }
      openWeb(update.downloadUrl);
    }

    if (!await File(scriptPath).exists()) {
      // 裁剪构建（或本功能上线前的旧包）没有更新脚本，只能退回网页下载。
      await webFallback('未找到更新脚本，已为你打开网页下载');
      return;
    }
    if (!context.mounted) {
      return;
    }
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('重启并安装更新'),
        content: const Text('应用将关闭，安装完成后会自动重新打开。收藏与观看记录不受影响。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('安装'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    final String staged = linuxStagedTarballPath(appDir);
    try {
      await File(tarballPath).copy(staged);
    } catch (_) {
      // 装到 /opt 之类需要提权的位置时会走到这里。
      await webFallback('安装目录不可写，已为你打开网页下载');
      return;
    }
    try {
      // detached：本进程马上要退出，脚本必须活下来接管后续步骤。
      await Process.start(
        'bash',
        <String>[scriptPath, staged, appDir, '$pid'],
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      await webFallback('无法启动更新程序，已为你打开网页下载');
      return;
    }
    if (context.mounted) {
      snack('正在安装更新，应用即将重启…');
    }
    // 先关窗让引擎正常收尾；万一这版 embedder 不理会关窗、或关窗后进程
    // 还挂着，1.5 秒后强制退出兜底——脚本要等本进程 pid 消失才动手。
    SystemNavigator.pop();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    exit(0);
  }
}
