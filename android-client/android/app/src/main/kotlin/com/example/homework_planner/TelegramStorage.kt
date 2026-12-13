package com.example.homework_planner

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object TelegramStorage {
    private const val alias = "homework_planner.telegram.config.v1"
    private const val ivSize = 12

    fun register(engine: FlutterEngine, activity: Activity) {
        val privateDir = activity.noBackupFilesDir
        val config = AtomicFile(File(privateDir, "telegram-config.v1"))
        val session = File(privateDir, "telegram-session")
        val rebuiltSession = File(privateDir, "telegram-session-rebuilt")
        var telegramProtected = false
        var evaluationProtected = false
        fun updateProtection() {
            if (telegramProtected || evaluationProtected) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "homework_planner/telegram")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "readConfig" -> result.success(read(config))
                        "writeConfig" -> {
                            write(config, requireNotNull(call.arguments as? String))
                            result.success(null)
                        }
                        "deleteConfig" -> {
                            config.delete()
                            keyStore().deleteEntry(alias)
                            result.success(null)
                        }
                        "sessionDirectory" -> {
                            val target = if (call.arguments == true) rebuiltSession else session
                            check(target.isDirectory || target.mkdirs())
                            result.success(target.absolutePath)
                        }
                        "deleteSession" -> {
                            check(session.deleteRecursively())
                            check(rebuiltSession.deleteRecursively())
                            result.success(null)
                        }
                        "protectScreen" -> {
                            telegramProtected = call.arguments == true
                            updateProtection()
                            result.success(null)
                        }
                        "protectEvaluation" -> {
                            evaluationProtected = call.arguments == true
                            updateProtection()
                            result.success(null)
                        }
                        "evaluationDirectory" -> result.success(privateDir.absolutePath)
                        "publishQrPreview" -> {
                            TelegramQrPreview.publish(activity.applicationContext, requireNotNull(call.arguments as? ByteArray))
                            result.success(null)
                        }
                        "clearQrPreview" -> {
                            TelegramQrPreview.clear(activity.applicationContext)
                            result.success(null)
                        }
                        "openFragment" -> {
                            val uri = Uri.parse(requireNotNull(call.arguments as? String))
                            check(uri.scheme == "https" && uri.host == "fragment.com" &&
                                uri.userInfo == null && (uri.port == -1 || uri.port == 443))
                            activity.startActivity(Intent(Intent.ACTION_VIEW, uri).apply {
                                addCategory(Intent.CATEGORY_BROWSABLE)
                            })
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("telegram_storage_failed", "Telegram secure storage is unavailable.", null)
                }
            }
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun read(file: AtomicFile): String? {
        val bytes = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return null
        }
        check(bytes.size in (ivSize + 16)..4096)
        val key = keyStore().getKey(alias, null) as SecretKey
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, ivSize))
        return cipher.doFinal(bytes, ivSize, bytes.size - ivSize).toString(Charsets.UTF_8)
    }

    private fun write(file: AtomicFile, value: String) {
        val plaintext = value.toByteArray(Charsets.UTF_8)
        require(plaintext.size <= 1024)
        val key = keyStore().getKey(alias, null) as? SecretKey
            ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(
                    KeyGenParameterSpec.Builder(
                        alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build(),
                )
                generateKey()
            }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        check(cipher.iv.size == ivSize)
        val bytes = cipher.iv + cipher.doFinal(plaintext)
        plaintext.fill(0)
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }
}
