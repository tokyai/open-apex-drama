package com.apex.apexduanju

import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Collections
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 图片通道（apexduanju/image）：后台线程把 HEIC 封面解码成 JPEG 缩略图，
 * 避免 Flutter 的 AndroidImageGenerator 在 UI 线程等 HEVC 头解码。
 * 单独成类便于 instrumentation 测试通道行为与 onDestroy 清理。
 */
class HeicImageChannel(
    private val executor: ExecutorService = Executors.newFixedThreadPool(2),
    private val mainHandler: Handler = Handler(Looper.getMainLooper()),
    private val decoder: (String, Int) -> ByteArray? = { path, width ->
        HeicDecoder.decodeToJpeg(path, width)
    },
) {
    private val pendingResults =
        Collections.synchronizedSet(mutableSetOf<MethodChannel.Result>())
    @Volatile
    private var disposed = false

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            when (call.method) {
                "isHeicSupported" -> result.success(false)
                "decodeHeic" -> safeSuccess(result, null)
                else -> result.notImplemented()
            }
            return
        }
        when (call.method) {
            "isHeicSupported" -> result.success(
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P,
            )
            "decodeHeic" -> {
                val path = call.argument<String>("path")
                val targetWidth = call.argument<Int>("targetWidth")
                    ?: HeicDecoder.DEFAULT_TARGET_WIDTH
                if (path.isNullOrEmpty()) {
                    safeSuccess(result, null)
                    return
                }
                decodeHeicAsync(path, targetWidth, result)
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
        executor.shutdownNow()
        val pending: List<MethodChannel.Result>
        synchronized(pendingResults) {
            pending = pendingResults.toList()
            pendingResults.clear()
        }
        for (result in pending) {
            safeSuccess(result, null)
        }
    }

    /**
     * 在后台线程解码 HEIC 并压缩成 JPEG；结果切回主线程回调。
     * API < 28 系统不支持 HEIF，直接返回 null（Dart 侧保持渐变占位）。
     */
    private fun decodeHeicAsync(
        path: String,
        targetWidth: Int,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            safeSuccess(result, null)
            return
        }
        pendingResults.add(result)
        try {
            executor.execute {
                val bytes = try {
                    decoder(path, targetWidth)
                } catch (error: OutOfMemoryError) {
                    Log.w(TAG, "decodeHeic OOM: $path")
                    null
                } catch (error: Throwable) {
                    Log.w(TAG, "decodeHeic failed: $path", error)
                    null
                }
                val posted = mainHandler.post {
                    if (pendingResults.remove(result)) {
                        safeSuccess(result, bytes)
                    }
                }
                if (!posted && pendingResults.remove(result)) {
                    safeSuccess(result, null)
                }
            }
        } catch (error: Throwable) {
            val removed = pendingResults.remove(result)
            Log.w(TAG, "decodeHeic rejected: ${error.message}")
            if (removed) {
                safeSuccess(result, null)
            }
        }
    }

    private fun safeSuccess(result: MethodChannel.Result, value: Any?) {
        try {
            result.success(value)
        } catch (error: Exception) {
            Log.w(TAG, "decodeHeic result dropped: ${error.message}")
        }
    }

    private companion object {
        const val TAG = "ApexMainActivity"
    }
}
