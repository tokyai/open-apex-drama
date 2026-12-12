package com.apex.apexduanju

import android.app.Activity
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebMessage
import android.webkit.WebMessagePort
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayInputStream

/** 用官网公开页面的海报组件读取已签发的图片，与其他片源隔离。移植自 jihuiduanju，SHIXIAOYANG，2026/12/12。 */
class HuangguoPosters(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "apexduanju/huangguo_posters")
    private val handler = Handler(Looper.getMainLooper())
    private val pending = linkedMapOf<Int, Poster>()
    private val origin = Uri.parse("https://huangguodrama.io")
    private val page = "https://huangguodrama.io/ai-duanju/"
    // 与 Dart 的 usesSourcePoster 保持一致，只放行黄果列表实际使用的图片域名。
    private val imageHosts = setOf(
        "pic.hfdqcn.cn", "pic.qnlycc.cn", "new.qnlycc.cn", "image.qnlycc.cn", "pic.aluxvl.cn", "new2.qnlycc.cn"
    )
    private var view: WebView? = null
    private var port: WebMessagePort? = null
    private var ready = false
    private var sequence = 0
    private val closeIdle = Runnable { close() }
    private val startupTimeout = Runnable { close() }

    private class Poster(val url: String, val reply: MethodChannel.Result, var timeout: Runnable? = null)

    init {
        // Flutter 只传入待显示的黄果图片地址，返回限尺寸的 JPEG；网页没有访问原生方法的接口。
        channel.setMethodCallHandler { call, reply ->
            val url = call.arguments as? String
            if (call.method == "load" && url != null && url.length <= 8192 && isImage(Uri.parse(url))) {
                enqueue(url, reply)
            } else {
                reply.error("poster_request", "黄果封面地址无效", null)
            }
        }
    }

    private fun isImage(address: Uri): Boolean {
        return address.scheme == "https" && address.host in imageHosts &&
            address.port in listOf(-1, 443) && address.userInfo == null && address.fragment == null
    }

    private fun enqueue(url: String, reply: MethodChannel.Result) {
        // 限制过快滚动积累的请求；Flutter 的图片缓存共用轮播、列表和预取请求。
        if (pending.size >= 80) {
            reply.error("poster_busy", "黄果封面加载繁忙", null)
            return
        }
        handler.removeCallbacks(closeIdle)
        pending[++sequence] = Poster(url, reply)
        try {
            if (view == null) open()
            sendPending()
        } catch (_: RuntimeException) {
            close()
        }
    }

    private fun open() {
        // 只加载官网分类页和图片组件；与本地核心、文件、播放器均无桥接。
        val browser = WebView(activity)
        view = browser
        browser.settings.javaScriptEnabled = true
        browser.settings.allowFileAccess = false
        browser.settings.allowContentAccess = false
        browser.webViewClient = BrowserClient()
        handler.postDelayed(startupTimeout, 20000)
        browser.loadUrl(page)
    }

    private inner class BrowserClient : WebViewClient() {
        override fun shouldOverrideUrlLoading(browser: WebView, request: WebResourceRequest): Boolean =
            request.url.toString() != page

        override fun shouldInterceptRequest(browser: WebView, request: WebResourceRequest): WebResourceResponse? {
            val address = request.url
            val path = address.path.orEmpty()
            val renderer = address.scheme == "https" && address.authority == origin.authority &&
                (address.toString() == page || path.startsWith("/static/web/js/plugins/crypto-") || path == "/static/web/js/lib/crypto.js")
            if (request.method == "GET" && (renderer || isImage(address))) return null
            return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(byteArrayOf()))
        }

        override fun onPageFinished(browser: WebView, url: String) {
            if (browser !== view || url != page || port != null) return
            // use 在读取完成后关闭 APK 资源。网页只收到用于回传图片的消息端口。
            val script = activity.assets.open("huangguo_posters.js").bufferedReader().use { it.readText() }
            browser.evaluateJavascript(script) {
                if (browser === view && browser.url == page && port == null) connect(browser)
            }
        }

        override fun onReceivedError(browser: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (browser === view && request.isForMainFrame) close()
        }

        override fun onRenderProcessGone(browser: WebView, detail: RenderProcessGoneDetail): Boolean {
            if (browser === view) close()
            return true
        }
    }

    private fun connect(browser: WebView) {
        val ports = browser.createWebMessageChannel()
        val localPort = ports[0]
        port = localPort
        localPort.setWebMessageCallback(object : WebMessagePort.WebMessageCallback() {
            override fun onMessage(sender: WebMessagePort, message: WebMessage) {
                if (port !== localPort) return
                val data = message.data ?: return
                if (data == "ready") {
                    handler.removeCallbacks(startupTimeout)
                    ready = true
                    sendPending()
                    return
                }
                // 每条回复只能完成一个已发出的请求，编码与消息长度在解码前校验。
                val split = data.indexOf(':')
                if (split !in 1..10) return
                val id = data.substring(0, split).toIntOrNull() ?: return
                if (pending[id]?.timeout == null) return
                finish(id, decodePoster(data, split))
            }
        })
        browser.postWebMessage(WebMessage("apex-posters", arrayOf(ports[1])), origin)
    }

    // 非法回包和图片加载失败一样交还占位图，其他请求继续。
    private fun decodePoster(data: String, split: Int): ByteArray? {
        if (data.length > 768 * 1024 || data.length <= split + 1) return null
        return try {
            Base64.decode(data.substring(split + 1), Base64.NO_WRAP)
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    private fun sendPending() {
        if (!ready) return
        var available = 3 - pending.values.count { it.timeout != null }
        for ((id, poster) in pending) {
            if (available == 0) break
            if (poster.timeout != null) continue
            // 官网工作线程并发加载最多三张；超时后释放名额，让下一张可以继续。
            val timeout = Runnable { finish(id, null) }
            poster.timeout = timeout
            handler.postDelayed(timeout, 20000)
            port?.postMessage(WebMessage(JSONObject().put("id", id).put("url", poster.url).toString()))
            available--
        }
    }

    private fun finish(id: Int, bytes: ByteArray?) {
        val poster = pending.remove(id) ?: return
        poster.timeout?.let(handler::removeCallbacks)
        if (bytes != null && bytes.size >= 3 && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte()) {
            poster.reply.success(bytes)
        } else {
            poster.reply.error("poster_image", "黄果封面暂不可用", null)
        }
        if (pending.isEmpty()) handler.postDelayed(closeIdle, 30000) else sendPending()
    }

    private fun close() {
        // 页面空闲、加载失败或 Activity 关闭时结束所有等待，并允许下次重新打开。
        handler.removeCallbacksAndMessages(null)
        ready = false
        port?.close()
        port = null
        val browser = view
        view = null
        browser?.destroy()
        for (poster in pending.values) poster.reply.error("poster_closed", "黄果封面组件未就绪", null)
        pending.clear()
    }

    /** 解除通道，防止 Activity 销毁后持有系统 WebView。 */
    fun dispose() {
        channel.setMethodCallHandler(null)
        close()
    }
}
