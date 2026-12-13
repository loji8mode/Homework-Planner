package com.example.homework_planner

import android.content.Context
import android.net.Uri
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal object CollegeWebView {
    private const val host = "college.example.com"
    private const val origin = "https://$host"

    private fun allowed(uri: Uri): Boolean =
        uri.scheme == "https" && uri.host == host &&
            (uri.port == -1 || uri.port == 443) && uri.userInfo == null

    fun register(engine: FlutterEngine, appContext: Context) {
        // Do not expose authenticated WebView state through DevTools in debug APKs.
        WebView.setWebContentsDebuggingEnabled(false)
        engine.platformViewsController.registry.registerViewFactory(
            "homework_planner/college_login",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
                    val web = WebView(context)
                    val viewBridge = MethodChannel(engine.dartExecutor.binaryMessenger,
                        "homework_planner/college_view/$viewId")
                    viewBridge.setMethodCallHandler { call, result ->
                        when (call.method) {
                            "reload" -> {
                                web.reload()
                                result.success(null)
                            }
                            "togglePassword" -> {
                                if (web.url?.let(Uri::parse)?.let(::allowed) != true) {
                                    result.success(null)
                                } else {
                                    // Change the visual field type only. Credentials stay in the form.
                                    web.evaluateJavascript("""
                                        (() => {
                                            const field = document.querySelector('input[type=password], input[data-hp-password]');
                                            if (!field) return null;
                                            field.setAttribute('data-hp-password', '');
                                            field.type = field.type === 'password' ? 'text' : 'password';
                                            return field.type === 'text';
                                        })()
                                    """.trimIndent()) { value ->
                                        result.success(when (value) {
                                            "true" -> true
                                            "false" -> false
                                            else -> null
                                        })
                                    }
                                }
                            }
                            else -> result.notImplemented()
                        }
                    }
                    web.settings.apply {
                        javaScriptEnabled = true
                        domStorageEnabled = true
                        allowFileAccess = false
                        allowContentAccess = false
                        mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                        javaScriptCanOpenWindowsAutomatically = false
                    }
                    CookieManager.getInstance().apply {
                        setAcceptCookie(true)
                        setAcceptThirdPartyCookies(web, false)
                    }
                    // No Javascript bridge or credential extraction on the login view.
                    web.webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                            request.isForMainFrame && !allowed(request.url)

                        private var failed = false

                        override fun onPageStarted(view: WebView, url: String, icon: android.graphics.Bitmap?) {
                            failed = false
                            viewBridge.invokeMethod("loading", null)
                        }

                        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                            if (request.isForMainFrame) {
                                failed = true
                                viewBridge.invokeMethod("error", null)
                            }
                        }

                        override fun onPageFinished(view: WebView, url: String) {
                            if (!failed) viewBridge.invokeMethod("loaded", null)
                            CookieManager.getInstance().flush()
                        }
                    }
                    val page = (args as? String)?.let(Uri::parse)?.takeIf(::allowed)
                    web.loadUrl(page?.toString() ?: "$origin/")
                    return object : PlatformView {
                        override fun getView(): View = web
                        override fun dispose() {
                            viewBridge.setMethodCallHandler(null)
                            web.stopLoading()
                            web.destroy()
                        }
                    }
                }
            }
        )
        MethodChannel(engine.dartExecutor.binaryMessenger, "homework_planner/college_session")
            .setMethodCallHandler { call, result ->
                val cookies = CookieManager.getInstance()
                if (call.method == "userAgent") {
                    result.success(WebSettings.getDefaultUserAgent(appContext))
                    return@setMethodCallHandler
                }
                if (call.method == "clear") {
                    // This is the app's WebView cookie store, not the user's browser.
                    WebStorage.getInstance().deleteOrigin(origin)
                    cookies.removeAllCookies {
                        cookies.flush()
                        result.success(null)
                    }
                    return@setMethodCallHandler
                }
                val url = call.argument<String>("url")
                if (url == null || !allowed(Uri.parse(url))) {
                    result.error("invalid_origin", "Only the college HTTPS origin is permitted.", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "read" -> result.success(cookies.getCookie(url))
                    "write" -> {
                        val header = call.argument<String>("value")
                        if (header == null) {
                            result.error("invalid_cookie", "No cookie supplied.", null)
                        } else {
                            cookies.setCookie(url, header) {
                                cookies.flush()
                                result.success(null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
