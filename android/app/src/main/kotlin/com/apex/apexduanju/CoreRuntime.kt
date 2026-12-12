package com.apex.apexduanju

import android.app.Activity
import android.net.Uri
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream

/** 系统 WebView 只运行已验证的本地核心，不加入页面布局。作者：SHIXIAOYANG，2026/11/21。 */
class CoreRuntime(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "apexduanju/core_runtime")
    private var webView: WebView? = null
    @Volatile private var base: Uri? = null
    private var session = ""

    init {
        // MethodChannel 在 UI 线程分派，所有 WebView 操作都留在这个线程。
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "verify" -> verify(call, result)
                "digest" -> digest(call, result)
                "start" -> start(call, result)
                "evaluate" -> evaluate(call, result)
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        } catch (error: RuntimeException) {
            result.error("core_runtime", "系统本地核心运行环境不可用", null)
        }
    }

    // 验签完全由安装包内的 JCA 完成，下载的代码在此之前不能启动。
    private fun verify(call: MethodCall, result: MethodChannel.Result) {
        val key = call.argument<ByteArray>("key") ?: return result.success(false)
        val payload = call.argument<ByteArray>("payload") ?: return result.success(false)
        val signature = call.argument<ByteArray>("signature") ?: return result.success(false)
        try {
            val valid = CoreTrust.verify(key, payload, signature)
            result.success(valid)
        } catch (error: java.security.GeneralSecurityException) {
            result.error("core_signature", "设备不支持此验签方式或签名错误", null)
        }
    }

    // 文件仅由 Dart 在核心私有目录中选定。摘要计算在工作线程完成，避免阻塞首帧。
    private fun digest(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path") ?: return result.success(null)
        Thread {
            try {
                val digest = CoreTrust.sha256(java.io.File(path))
                activity.runOnUiThread { result.success(digest) }
            } catch (error: Exception) {
                activity.runOnUiThread { result.error("core_digest", "读取核心文件失败", null) }
            }
        }.start()
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        // 只允许应用自身的随机端口和秘密路径，不能让下载包打开远程网页。
        val address = Uri.parse(call.argument<String>("url") ?: "")
        val nextSession = call.argument<String>("session") ?: ""
        if (address.scheme != "http" || address.host != "localhost" ||
            address.port <= 0 || nextSession.isEmpty() || address.path != "/$nextSession/") {
            result.error("core_address", "本地核心入口无效", null)
            return
        }
        stop()
        base = address
        session = nextSession
        val view = WebView(activity)
        webView = view
        view.settings.javaScriptEnabled = true
        view.settings.allowFileAccess = false
        view.settings.allowContentAccess = false
        view.addJavascriptInterface(Bridge(nextSession), "JuheCore")
        view.webViewClient = Client()
        view.loadUrl(address.toString())
        result.success(null)
    }

    private fun evaluate(call: MethodCall, result: MethodChannel.Result) {
        // JS 参数已经由 Dart 的 JSON 编码器转义，不把业务字符串拼成可执行代码。
        val script = call.argument<String>("script")
        val view = webView
        if (view == null || script == null || script.length > 128 * 1024) {
            result.error("core_unavailable", "本地核心未就绪", null)
            return
        }
        view.evaluateJavascript(script, null)
        result.success(null)
    }

    private fun allowed(address: Uri): Boolean {
        val origin = base ?: return false
        return address.scheme == origin.scheme && address.host == origin.host &&
            address.port == origin.port && (address.path ?: "").startsWith(origin.path ?: "/")
    }

    private inner class Bridge(private val sourceSession: String) {
        /** 注解由系统 WebView 调用；只转交结果，不开放文件、网络或播放器方法。 */
        @JavascriptInterface
        fun postMessage(message: String) {
            if (message.length > 8 * 1024 * 1024) return
            activity.runOnUiThread {
                if (session == sourceSession && webView != null) {
                    channel.invokeMethod("event", mapOf("session" to sourceSession, "message" to message))
                }
            }
        }
    }

    private inner class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            return !allowed(request.url)
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            if (allowed(request.url)) return null
            return WebResourceResponse("text/plain", "UTF-8", ByteArrayInputStream(ByteArray(0)))
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (view == webView && request.isForMainFrame) failed()
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            if (view != webView) return true
            failed()
            stop()
            return true
        }
    }

    private fun failed() {
        channel.invokeMethod("event", mapOf("session" to session, "message" to "{\"type\":\"fatal\"}"))
    }

    private fun stop() {
        // 销毁 WebView 会结束这份 Wasm 及其定时器，不留旧核心在后台执行。
        webView?.stopLoading()
        webView?.removeJavascriptInterface("JuheCore")
        webView?.destroy()
        webView = null
        base = null
        session = ""
    }

    /** Activity 销毁时解除通道，避免旧核心跨 Activity 生命周期回写。 */
    fun dispose() {
        stop()
        channel.setMethodCallHandler(null)
    }
}
