package com.example.homework_planner

import android.content.Intent
import android.net.Uri
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val exportPicker by lazy { TelegramExportPicker(this) }

    @Deprecated("Required by Flutter's activity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!exportPicker.complete(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (packageName == "com.example.homework_planner.evaluation_fixture") {
            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        CollegeWebView.register(flutterEngine, applicationContext)
        TelegramStorage.register(flutterEngine, this)
        exportPicker.register(MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "homework_planner/telegram_export"))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "homework_planner/app_info")
            .setMethodCallHandler { call, result ->
                if (call.method == "version") {
                    val info = packageManager.getPackageInfo(packageName, 0)
                    @Suppress("DEPRECATION")
                    val code = if (android.os.Build.VERSION.SDK_INT >= 28)
                        info.longVersionCode else info.versionCode.toLong()
                    result.success(mapOf("version" to info.versionName, "build" to code))
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "homework_planner/source_links")
            .setMethodCallHandler { call, result ->
                val uri = (call.arguments as? String)?.let(Uri::parse)
                if (call.method != "telegram" || uri?.scheme != "https" ||
                    uri.host != "t.me" || uri.userInfo != null || uri.port !in listOf(-1, 443)) {
                    result.error("invalid_link", "Invalid Telegram link", null)
                } else {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, uri))
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("open_failed", "No app available", null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "homework_planner/attachments")
            .setMethodCallHandler { call, result ->
                if (call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val key = call.arguments as? String
                if (key == null || !Regex("^[a-f0-9]{64}(\\.[a-z0-9]{1,12})?$").matches(key)) {
                    result.error("invalid_attachment", "Invalid attachment", null)
                    return@setMethodCallHandler
                }
                Thread {
                    try {
                        val database = getDatabasePath("homework_planner.db")
                        val source = File("${database.path}.attachments", key)
                        val dir = File(cacheDir, "attachment-view")
                        dir.mkdirs()
                        val shared = File(dir, key)
                        if (!shared.isFile || shared.length() != source.length()) {
                            source.copyTo(shared, overwrite = true)
                        }
                        val uri = FileProvider.getUriForFile(this, "$packageName.attachments", shared)
                        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(shared.extension)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, mime ?: "application/octet-stream")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        runOnUiThread {
                            try {
                                startActivity(intent)
                                result.success(null)
                            } catch (_: Exception) {
                                result.error("open_failed", "No viewer available", null)
                            }
                        }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("open_failed", "Attachment unavailable", null) }
                    }
                }.start()
            }
    }
}
