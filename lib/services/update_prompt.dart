import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/simple_markdown.dart';
import '../app_state/update_channel_prefs.dart';
import 'apk_installer.dart';
import 'mobile_release.dart';
import 'update_downloader.dart';
import 'update_in_app.dart';
import 'update_notes.dart';
import 'update_service.dart';

/// 检查更新并按需弹窗。设置页 / 「我的」页共用（带反馈提示），启动时
/// 走 [silent]：失败、已是最新都静默，只有发现新版才弹窗。
///
/// 移动端使用独立整包清单。GitHub Release 弹窗按平台提供以下方式：
/// - 直连下载：应用内经国内中转链下载并通过完整性校验（见
///   [UpdateDownloader] / [UpdateInApp]），拿不到可信的包时回退网页下载；
/// - 网页下载：打开浏览器到下载页（原行为）。
/// - iOS 侧载直装：探测到 SideStore / AltStore 已安装时把 IPA 直链
///   递给它（`<scheme>://install?url=…`），由工具下载、签名、安装；
///   未安装或地址不是 IPA 直链时不展示该按钮。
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
    // iOS 同理不给「直连下载」（应用内下载完也装不上）：包是未签名 IPA，
    // 只能用 AltStore / SideStore 等工具侧载。检测到工具已安装时改递
    // 直装 scheme，由工具自己下载、签名、安装；没装则只给网页下载。
    final bool inAppDownload = !Platform.isMacOS && !Platform.isIOS;
    final String? sideloadScheme = Platform.isIOS
        ? await _detectSideloadScheme()
        : null;
    final String? sideloadUrl = buildSideloadInstallUrl(
      scheme: sideloadScheme,
      downloadUrl: update.downloadUrl,
    );
    if (!context.mounted) {
      return false;
    }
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
              UpdateInApp.openWeb(update!.downloadUrl);
            },
            child: const Text('网页下载'),
          ),
          if (inAppDownload)
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                UpdateInApp.start(context, update!, snack);
              },
              child: const Text('直连下载'),
            ),
          if (sideloadUrl != null)
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _openSideloadInstall(
                  context,
                  sideloadUrl,
                  update!.downloadUrl,
                  snack,
                );
              },
              child: Text(
                sideloadScheme == 'sidestore'
                    ? '用 SideStore 安装'
                    : '用 AltStore 安装',
              ),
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

  /// 探测 iOS 上已安装的侧载工具（SideStore 优先，其次 AltStore）。
  /// 探测需 Info.plist 的 `LSApplicationQueriesSchemes` 声明这两个
  /// scheme（见 ios/Runner/Info.plist），未声明时 `canLaunchUrl` 恒假。
  /// 探测异常（无通道的测试环境等）按未安装处理，不阻断弹窗。
  static Future<String?> _detectSideloadScheme() async {
    bool sideStoreInstalled = false;
    bool altStoreInstalled = false;
    try {
      sideStoreInstalled = await canLaunchUrl(Uri.parse('sidestore://'));
    } on Object {
      sideStoreInstalled = false;
    }
    try {
      altStoreInstalled = await canLaunchUrl(Uri.parse('altstore://'));
    } on Object {
      altStoreInstalled = false;
    }
    return pickSideloadScheme(
      sideStoreInstalled: sideStoreInstalled,
      altStoreInstalled: altStoreInstalled,
    );
  }

  /// 两个工具都装了时优先 SideStore：设备端运行，不需要电脑常驻
  /// AltServer；其次 AltStore；都没装返回 null。
  static String? pickSideloadScheme({
    required bool sideStoreInstalled,
    required bool altStoreInstalled,
  }) {
    if (sideStoreInstalled) {
      return 'sidestore';
    }
    if (altStoreInstalled) {
      return 'altstore';
    }
    return null;
  }

  /// 仅测试用：暴露 [pickSideloadScheme]（探测走平台通道，宿主机测不到）。
  @visibleForTesting
  static String? pickSideloadSchemeForTest({
    required bool sideStoreInstalled,
    required bool altStoreInstalled,
  }) => pickSideloadScheme(
    sideStoreInstalled: sideStoreInstalled,
    altStoreInstalled: altStoreInstalled,
  );

  /// 拼侧载工具的直装链接 `<scheme>://install?url=<IPA 直链>`。
  /// scheme 为空（未探测到工具）或下载地址不是 IPA 直链（如回落到
  /// Release 页面）时返回 null，由调用方隐藏直装按钮。
  static String? buildSideloadInstallUrl({
    required String? scheme,
    required String downloadUrl,
  }) {
    if (scheme == null || scheme.isEmpty) {
      return null;
    }
    final Uri? uri = Uri.tryParse(downloadUrl);
    if (uri == null || !uri.path.toLowerCase().endsWith('.ipa')) {
      return null;
    }
    return '$scheme://install?url=${Uri.encodeComponent(downloadUrl)}';
  }

  /// 仅测试用：暴露 [buildSideloadInstallUrl]。
  @visibleForTesting
  static String? buildSideloadInstallUrlForTest({
    required String? scheme,
    required String downloadUrl,
  }) => buildSideloadInstallUrl(scheme: scheme, downloadUrl: downloadUrl);

  /// 唤起侧载工具直装：工具自己下载 IPA 并用用户 Apple ID 签名安装，
  /// 本应用拿不到安装结果。唤起失败回退网页下载。
  static Future<void> _openSideloadInstall(
    BuildContext context,
    String installUrl,
    String downloadUrl,
    void Function(String message) snack,
  ) async {
    bool opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(installUrl),
        mode: LaunchMode.externalApplication,
      );
    } on Object {
      opened = false;
    }
    if (!context.mounted || opened) {
      return;
    }
    snack('打开侧载工具失败，已为你打开网页下载');
    UpdateInApp.openWeb(downloadUrl);
  }
}
