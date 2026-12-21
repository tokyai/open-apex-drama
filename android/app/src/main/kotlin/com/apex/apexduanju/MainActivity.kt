package com.apex.apexduanju

import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 应用内更新：验证 APK，并在安装授权页返回后通知 Flutter。
 * 实际安装仍交给系统安装器（open_filex 拉起）。
 * 另有设备环境通道：区分安卓手机 / 平板与电视 / 盒子（电视遥控模式默认值）。
 */
class MainActivity : FlutterActivity() {
    private var coreRuntime: CoreRuntime? = null
    private var permissionResult: MethodChannel.Result? = null
    private var posters: HuangguoPosters? = null

    private companion object {
        const val INSTALL_PERMISSION = 7214
        const val CHANNEL = "apexduanju/install"
        const val DEVICE_CHANNEL = "apexduanju/device"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 注册验签和核心通道。只有选择远程线路且校验通过后才实例化 WebView。
        coreRuntime = CoreRuntime(this, flutterEngine.dartExecutor.binaryMessenger)
        // 只注册通道，实际浏览黄果时才创建海报组件。
        posters = HuangguoPosters(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canRequestPackageInstalls" -> result.success(canRequestPackageInstalls())
                    "openInstallSettings" -> openInstallSettings(result)
                    "verifyApk" -> verifyApk(call, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTv" -> result.success(isTvEnvironment())
                    "showKeyboard" -> result.success(showKeyboard())
                    "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    else -> result.notImplemented()
                }
            }
    }

    /** 解绑当前 Activity 的海报请求，避免复用引擎时持有旧页面。 */
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        permissionResult?.success(false)
        permissionResult = null
        coreRuntime?.dispose()
        coreRuntime = null
        posters?.dispose()
        posters = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /**
     * 电视类环境判定：Leanback 是 Android TV 认证设备的声明特性；杂牌盒子
     * 没过认证时，UiModeManager 报的 TELEVISION 兜底。两者取 OR。
     */
    private fun isTvEnvironment(): Boolean =
        packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            (getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager)
                ?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION

    /**
     * 强制调起系统软键盘（电视端，issue #135）：电视上输入框只聚焦不弹键盘，
     * 必须对当前焦点视图用 SHOW_FORCED 强行显示。返回是否成功显示。
     * 注意：必须在主线程调用，MethodChannel 回调本来就在主线程。
     */
    private fun showKeyboard(): Boolean {
        val view = currentFocus ?: window?.decorView?.rootView ?: return false
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE)
            as? InputMethodManager ?: return false
        return imm.showSoftInput(view, InputMethodManager.SHOW_FORCED)
    }

    /** Android 8.0 以下无按应用授权，一律视为已授权。 */
    private fun canRequestPackageInstalls(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            packageManager.canRequestPackageInstalls()

    // 授权结果异步返回，系统设置页可能不返回 RESULT_OK，必须重新查询实际权限。
    private fun openInstallSettings(result: MethodChannel.Result) {
        if (canRequestPackageInstalls() || permissionResult != null) {
            result.success(canRequestPackageInstalls())
            return
        }
        val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
        try {
            permissionResult = result
            startActivityForResult(intent, INSTALL_PERMISSION)
        } catch (_: android.content.ActivityNotFoundException) {
            permissionResult = null
            result.success(false)
        } catch (_: SecurityException) {
            permissionResult = null
            result.success(false)
        }
    }

    /** 仅接管安装授权请求，其他插件的回调继续交给 Flutter。 */
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != INSTALL_PERMISSION) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        permissionResult?.success(canRequestPackageInstalls())
        permissionResult = null
    }

    // 摘要和 APK 验签涉及大文件，在单次工作线程中完成，完成后线程退出。
    private fun verifyApk(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path") ?: return result.success(false)
        val version = call.argument<String>("version") ?: return result.success(false)
        val hash = call.argument<String>("sha256") ?: return result.success(false)
        Thread {
            val valid = try {
                matchesInstalledApp(File(path), version, hash)
            } catch (_: Exception) {
                // 缓存丢失、损坏或无法读取时都禁止安装。
                false
            }
            deliverVerification(result, valid)
        }.start()
    }

    private fun deliverVerification(result: MethodChannel.Result, valid: Boolean) {
        runOnUiThread { result.success(valid) }
    }

    // 固定正式签名，不接受来自更新服务器的签名白名单。旧系统也能读取 signatures。
    @Suppress("DEPRECATION")
    private fun matchesInstalledApp(file: File, version: String, hash: String): Boolean {
        if (file.canonicalFile.parentFile != cacheDir.canonicalFile || !file.name.endsWith(".apk")) return false
        if (CoreTrust.sha256(file) != hash) return false
        val flags = PackageManager.GET_SIGNATURES
        val installed = packageManager.getPackageInfo(packageName, flags)
        val candidate = packageManager.getPackageArchiveInfo(file.path, flags) ?: return false
        val signers = installed.signatures ?: return false
        val newSigners = candidate.signatures ?: return false
        return candidate.packageName == packageName && candidate.versionName == version &&
            candidate.versionCode > installed.versionCode && signers.isNotEmpty() &&
            signers.toSet() == newSigners.toSet()
    }
}
