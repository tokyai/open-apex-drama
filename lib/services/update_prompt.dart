import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:open_filex/open_filex.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/simple_markdown.dart';
import '../app_state/update_channel_prefs.dart';
import 'apk_installer.dart';
import 'mobile_release.dart';
import 'update_downloader.dart';
import 'update_notes.dart';
import 'update_service.dart';

/// 检查更新并按需弹窗。设置页 / 「我的」页共用（带反馈提示），启动时
/// 走 [silent]：失败、已是最新都静默，只有发现新版才弹窗。
///
/// 移动端使用独立整包清单。桌面端弹窗提供两种更新方式：
/// - 直连下载：应用内经国内中转链下载（启动后后台测速，按最快顺序；
///   默认 gh-proxy → xget → ghfast.top → 官方直链，见
///   [UpdateDownloader]），全部失败自动回退网页下载；
/// - 网页下载：打开浏览器到下载页（原行为）。
class UpdatePrompt {
  const UpdatePrompt._();

  static bool _busy = false;
  static const _ignored = 'update.ignoredMobileVersion';

  /// 返回本轮是否已占用更新弹窗，防止启动时再叠加核心更新。
  static Future<bool> check(
    BuildContext context, {
    required String currentVersion,
    bool silent = false,
  }) async {
    if (_busy) return true;
    if (!UpdateService.isSupported || currentVersion.isEmpty) return false;
    _busy = true;
    try {
      return await _check(context, currentVersion, silent);
    } finally {
      _busy = false;
    }
  }

  static Future<bool> _check(
    BuildContext context,
    String currentVersion,
    bool silent,
  ) async {
    UpdateInfo? update;
    String? error;
    try {
      update = await UpdateService.check(
        currentVersion,
        channel: updateChannelNotifier.value,
      );
    } on UpdateException catch (e) {
      error = e.message;
    } catch (_) {
      error = '网络异常，请稍后重试';
    }
    if (!context.mounted) {
      return false;
    }
    void snack(String message) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }

    if (error != null) {
      if (!silent) {
        snack('检查失败：$error');
      }
      return false;
    }
    if (update == null) {
      if (!silent) {
        snack('当前已是最新版本');
      }
      return false;
    }
    final mobile = update.mobile;
    if (mobile != null) {
      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {
        // 本机偏好不可用时仍允许下载安装。
      }
      if (silent && prefs?.getString(_ignored) == mobile.version) return false;
      if (!context.mounted ||
          (silent && ModalRoute.of(context)?.isCurrent == false)) {
        return false;
      }
      await _mobileDialog(context, mobile, prefs, snack);
      return true;
    }
    // macOS 不提供应用内「直连下载」：包是 zip，下载完只能用系统默认程序
    // 打开（资源管理器定位），而替换正在运行的 .app 需要先杀掉自己再起辅助
    // 进程——分发场景下不划算。macOS 直接给网页下载，用户自己拖进「应用
    // 程序」。同时这也绕开了 open_filex 没有 macOS 实现的问题。
    final bool inAppDownload = !Platform.isMacOS;
    // 正文里的下载徽章、链接与图片在弹窗里是噪音（弹窗自带下载按钮），
    // 统一整理成纯文字；整段被摘空时用兜底文案。
    final String notes = UpdateNotes.sanitize(update.notes);
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(
          update!.isPrerelease
              ? '发现新版本 v${update.version}（预发布）'
              : '发现新版本 v${update.version}',
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: SimpleMarkdown(
              notes.isEmpty ? '性能优化与问题修复。' : notes,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('稍后'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              launchUrl(
                Uri.parse(update!.downloadUrl),
                mode: LaunchMode.externalApplication,
              );
            },
            child: const Text('网页下载'),
          ),
          if (inAppDownload)
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _downloadInApp(context, update!, snack);
              },
              child: const Text('直连下载'),
            ),
        ],
      ),
    );
    return true;
  }

  static Future<void> _mobileDialog(
    BuildContext context,
    MobileRelease release,
    SharedPreferences? prefs,
    void Function(String) snack,
  ) async {
    final size = (release.size / 1048576).toStringAsFixed(1);
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('发现新版本 v${release.version}'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('安装包 $size MB'),
              const SizedBox(height: 12),
              SimpleMarkdown(release.notes),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, 'ignore'),
            child: const Text('忽略此版本'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('稍后提醒'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'install'),
            child: const Text('立即更新'),
          ),
        ],
      ),
    );
    if (action == 'ignore') {
      // 只影响自动检查，用户仍然可以在设置中主动更新。
      try {
        final saved = await prefs?.setString(_ignored, release.version);
        if (saved != true && context.mounted) snack('未能保存忽略设置');
      } catch (_) {
        if (context.mounted) snack('未能保存忽略设置');
      }
      return;
    }
    if (action != 'install' || !context.mounted) return;
    try {
      if (Platform.isIOS) {
        final opened = await launchUrl(
          release.url,
          mode: LaunchMode.externalApplication,
        );
        if (!opened && context.mounted) snack('无法启动 iOS 安装，请检查签名和系统设置');
        return;
      }
      await _installApk(context, release, snack);
    } catch (_) {
      if (context.mounted) snack('无法启动安装，请稍后重试');
    }
  }

  static Future<void> _installApk(
    BuildContext context,
    MobileRelease release,
    void Function(String) snack,
  ) async {
    final progress = ValueNotifier<double>(0);
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text('正在下载 v${release.version}'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, value, child) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: value),
                Text('${(value * 100).toStringAsFixed(0)}%'),
              ],
            ),
          ),
        ),
      ),
    );
    unawaited(navigator.push(route));
    final File apk;
    try {
      apk = await UpdateDownloader.downloadApk(
        release.url,
        release.sha256,
        release.size,
        onProgress: (value) => progress.value = value,
      );
    } catch (_) {
      if (context.mounted) snack('下载失败，请检查网络和存储空间后重试');
      return;
    } finally {
      if (route.isActive) navigator.removeRoute(route);
      progress.dispose();
    }
    if (!context.mounted) return;
    if (!await ApkInstaller.canInstall() &&
        !await ApkInstaller.openSettings()) {
      if (context.mounted) snack('请允许安装未知应用后重试，已下载的包会保留');
      return;
    }
    if (!context.mounted) return;
    final valid = await ApkInstaller.verify(
      apk.path,
      release.version,
      release.sha256,
    );
    if (!valid) {
      if (await apk.exists()) await apk.delete();
      if (context.mounted) snack('安装包完整性、版本或签名不匹配，已取消安装');
      return;
    }
    if (!context.mounted) return;
    final result = await OpenFilex.open(apk.path);
    if (context.mounted && result.type != ResultType.done) snack('无法打开系统安装器');
  }

  /// 应用内直连下载：进度对话框 → 落盘 → 拉起安装/打开；中转链全部
  /// 失败时回退网页下载。
  static Future<void> _downloadInApp(
    BuildContext context,
    UpdateInfo update,
    void Function(String message) snack,
  ) async {
    final ValueNotifier<double> progress = ValueNotifier<double>(0);
    final AlertDialog progressDialog = AlertDialog(
      title: Text('正在下载 v${update.version}'),
      content: ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (BuildContext context, double value, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            LinearProgressIndicator(value: value < 0 ? null : value),
            const SizedBox(height: 12),
            Text(
              value < 0
                  ? '连接中…（服务端未返回大小）'
                  : '${(value * 100).toStringAsFixed(0)}%',
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => progressDialog,
      ),
    );

    final String? path = await UpdateDownloader.download(
      update.downloadUrl,
      onProgress: (double value) => progress.value = value,
    );
    if (!context.mounted) {
      return;
    }
    Navigator.of(context, rootNavigator: true).pop(); // 关进度框

    if (path == null) {
      snack('直连下载失败，已为你打开网页下载');
      launchUrl(
        Uri.parse(update.downloadUrl),
        mode: LaunchMode.externalApplication,
      );
      return;
    }
    if (Platform.isLinux) {
      // Linux 没有「系统安装器」可交合：tar.gz 既不能像 APK 那样唤起
      // 安装界面，open_filex 也只会交给归档管理器。改由随包的
      // `data/update.sh` 替换安装目录，本进程退出后由它接着做完。
      await _installLinux(context, update, path, snack);
      return;
    }
    snack('下载完成，正在打开…');
    final OpenResult result = await OpenFilex.open(path);
    if (result.type != ResultType.done) {
      snack('无法自动打开安装包：${result.message}');
    }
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
      await launchUrl(
        Uri.parse(update.downloadUrl),
        mode: LaunchMode.externalApplication,
      );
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
      await Process.start('bash', <String>[
        scriptPath,
        staged,
        appDir,
        '$pid',
      ], mode: ProcessStartMode.detached);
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
