package com.apex.apexduanju

import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Rational
import android.util.Log
import android.view.inputmethod.InputMethodManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 应用内更新：验证 APK，并在安装授权页返回后通知 Flutter。
 * 实际安装仍交给系统安装器（open_filex 拉起）。
 * 另有设备环境通道：区分安卓手机 / 平板与电视 / 盒子（电视遥控模式默认值）。
 * 另有亮度通道（issue #175）：播放页横屏左半屏竖滑调本窗口亮度。
 * 另有图片通道（apexduanju/image）：后台线程把 HEIC 封面解码成 JPEG 缩略图，
 * 避免 Flutter 的 AndroidImageGenerator 在 UI 线程等 HEVC 头解码。
 */
class MainActivity : FlutterActivity() {
    private var coreRuntime: CoreRuntime? = null
    private var permissionResult: MethodChannel.Result? = null
    private var posters: HuangguoPosters? = null

    private companion object {
        const val INSTALL_PERMISSION = 7214
        const val TAG = "ApexMainActivity"
        const val CHANNEL = "apexduanju/install"
        const val DEVICE_CHANNEL = "apexduanju/device"
        const val PICTURE_IN_PICTURE_CHANNEL = "apexduanju/picture_in_picture"
        const val SCREEN_CHANNEL = "apexduanju/screen"
        const val IMAGE_CHANNEL = "apexduanju/image"
    }

    private val imageChannel = HeicImageChannel()
    private var imageMethodChannel: MethodChannel? = null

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
                    "isSurfaceCompatDevice" -> result.success(isSurfaceCompatDevice())
                    "setForceSurfaceTexture" -> {
                        setForceSurfaceProducerGlTextures(
                            call.argument<Boolean>("enabled") == true,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PICTURE_IN_PICTURE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "enter") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                    !packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                ) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                val width = call.argument<Double>("width")?.toInt()?.coerceAtLeast(1) ?: 16
                val height = call.argument<Double>("height")?.toInt()?.coerceAtLeast(1) ?: 9
                try {
                    val params = PictureInPictureParams.Builder()
                        .setAspectRatio(Rational(width, height))
                        .build()
                    result.success(enterPictureInPictureMode(params))
                } catch (_: IllegalArgumentException) {
                    result.success(enterPictureInPictureMode())
                } catch (_: SecurityException) {
                    result.success(false)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCREEN_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBrightness" -> result.success(currentScreenBrightness())
                    "setBrightness" -> {
                        val value = call.argument<Double>("value")?.toFloat()
                        if (value != null) {
                            setWindowBrightness(value.coerceIn(0f, 1f))
                        }
                        result.success(null)
                    }
                    "resetBrightness" -> {
                        // -1 表示跟随系统；退出播放页时复位，避免残留到其他页面。
                        setWindowBrightness(-1f)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        imageMethodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, IMAGE_CHANNEL)
                .also { it.setMethodCallHandler(imageChannel::handle) }
    }

    override fun onDestroy() {
        imageMethodChannel?.setMethodCallHandler(null)
        imageMethodChannel = null
        imageChannel.dispose()
        super.onDestroy()
    }

    /**
     * 忽略切后台的 TRIM_MEMORY_UI_HIDDEN（20），避免 Flutter 清空 ImageCache
     * 导致返回时整页封面重新解码卡顿（issue #179）；真正的低内存档仍转发。
     */
    override fun onTrimMemory(level: Int) {
        if (level == ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) {
            return
        }
        super.onTrimMemory(level)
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
     * 本窗口当前有效亮度（issue #175）：窗口属性已设过（>= 0）直接返回，
     * 否则读系统亮度换算；读不到（个别 ROM 限制）返回 null，Dart 侧兜底。
     */
    private fun currentScreenBrightness(): Float? {
        val windowBrightness = window?.attributes?.screenBrightness ?: -1f
        if (windowBrightness >= 0f) {
            return windowBrightness
        }
        return try {
            val systemBrightness = Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
            )
            systemBrightness / 255f
        } catch (e: Exception) {
            null
        }
    }

    /** 设置本窗口亮度并生效到窗口（issue #175）。 */
    private fun setWindowBrightness(value: Float) {
        val lp = window?.attributes ?: return
        lp.screenBrightness = value
        window.attributes = lp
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
     * 视频输出兼容名单（issue #150）：名单机型的厂商 OMX 解码器向
     * Flutter 默认的 ImageReader Surface 分配输出缓冲失败（报 -1010），
     * 播放器回退软解或起播失败；走 SurfaceTexture 分支后正常。只放有
     * 同类故障实测记录的机型，新增机型在此追加并注明依据：
     * - oneday/MIBOX4（Mi Box S 一代，issue #150 本地报告者实测）；
     * - sabrina（Chromecast with Google TV 4K，Amlogic awesome2，
     *   flutter/flutter#155355；该机型无公开确切的 MODEL 值，
     *   DEVICE 代号本身唯一，故只按 DEVICE 匹配）；
     * - NOH-AN01 / ALN-AL00（华为 Mate 40 Pro / Mate 60 Pro，海思
     *   解码器对 ImageReader/AHB 表面协商缓冲被拒，
     *   flutter/flutter#188560、#195782）；
     * - BRT-AN00（华为系电视，issue #158：1080p 黑屏无声、720p 正常，
     *   报告者未附日志）。反馈环境串取自 ro.build.display.id 而非
     *   MODEL 记录，故除 MODEL 外也按 DISPLAY 前缀匹配。该机系统
     *   版本为 Android 11（API 30），掉在 Flutter 自带华为豁免
     *   （仅 ≤API 29）之外，症状与海思解码器缓冲协商失败同类，
     *   但归类未经本机日志证实；若与非海思机型同码，误命中仅多
     *   一层 GL 上传，可在设置里手动关闭。
     * 放在原生侧是让 Dart 侧探测保持无平台细节。
     */
    private fun isSurfaceCompatDevice(): Boolean =
        (Build.DEVICE == "oneday" && Build.MODEL == "MIBOX4") ||
            Build.DEVICE == "sabrina" ||
            Build.MODEL == "NOH-AN01" ||
            Build.MODEL == "ALN-AL00" ||
            Build.MODEL == "BRT-AN00" ||
            Build.DISPLAY.startsWith("BRT-AN00")

    /**
     * 置位 Flutter 引擎的 SurfaceProducer 全局开关：true 时此后创建的
     * SurfaceProducer 走 SurfaceTexture 分支（已创建的实例不受影响）。
     * 必须编译期直引、不能用反射：release 构建经 R8 混淆后引擎类与
     * 字段都被改名（issue #150 二轮复测实证：类名变 `e`、字段变 `i`，
     * 按原名反射找不到字段且异常被吞），直引则由编译器在构建期
     * 绑定、上游改名时构建直接失败而非静默失效。
     */
    private fun setForceSurfaceProducerGlTextures(enabled: Boolean) {
        FlutterRenderer.debugForceSurfaceProducerGlTextures = enabled
        Log.i(TAG, "forceSurfaceProducerGlTextures=$enabled")
    }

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
