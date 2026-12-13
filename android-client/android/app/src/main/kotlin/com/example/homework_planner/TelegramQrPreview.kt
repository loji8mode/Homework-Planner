package com.example.homework_planner

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import java.io.FileNotFoundException

/** A short-lived, read-only copy of the rendered QR for USB verification. */
class TelegramQrPreview : ContentProvider() {
    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val app = requireNotNull(context)
        if (mode != "r" || uri != previewUri(app) || Binder.getCallingUid() != shellUid) {
            throw FileNotFoundException("QR preview unavailable")
        }
        val png = synchronized(lock) { image } ?: throw FileNotFoundException("QR preview unavailable")
        return openPipeHelper(uri, "image/png", null, png) { pipe, _, _, _, bytes ->
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(pipe).use { it.write(bytes) }
            } catch (_: java.io.IOException) {
                // The USB reader can disconnect before consuming the image.
            }
        }
    }

    override fun getType(uri: Uri): String? = null
    override fun query(uri: Uri, columns: Array<out String>?, selection: String?,
        args: Array<out String>?, order: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?,
        args: Array<out String>?) = 0

    companion object {
        private const val shellUid = 2000
        private const val lifetimeMillis = 25_000L
        private val lock = Any()
        private val handler = Handler(Looper.getMainLooper())
        private var image: ByteArray? = null
        private var expiry: Runnable? = null

        private fun previewUri(context: Context): Uri =
            Uri.parse("content://${context.packageName}.telegram-qr/current")

        internal fun publish(context: Context, png: ByteArray) {
            val uri = previewUri(context)
            check(context.packageName.endsWith(".verification") &&
                context.packageManager.resolveContentProvider(uri.authority!!, 0) != null)
            require(png.size in 8..1_048_576)
            context.grantUriPermission("com.android.shell", uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            synchronized(lock) { image = png }
            expiry?.let(handler::removeCallbacks)
            expiry = Runnable { clear(context) }.also { handler.postDelayed(it, lifetimeMillis) }
        }

        internal fun clear(context: Context) {
            if (!context.packageName.endsWith(".verification")) return
            synchronized(lock) { image = null }
            expiry?.let(handler::removeCallbacks)
            expiry = null
            context.revokeUriPermission(previewUri(context), Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
}
