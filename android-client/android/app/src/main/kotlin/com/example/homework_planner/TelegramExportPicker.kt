package com.example.homework_planner

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract as Documents
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files

/** Makes only the chosen export and selected attachments readable to Dart. */
internal class TelegramExportPicker(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null
    private var tree: Uri? = null
    private var folder: File? = null

    fun register(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "choose" -> {
                    if (pending != null) {
                        result.error("busy", "A picker is already open", null)
                    } else {
                        try {
                            pending = result
                            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }, requestCode)
                        } catch (_: Exception) {
                            pending = null
                            result.error("unavailable", "Document picker unavailable", null)
                        }
                    }
                }
                "copyFiles" -> {
                    val root = folder
                    val access = tree
                    val args = call.arguments as? Map<*, *>
                    if (root == null || access == null || args?.get("directory") != root.path) {
                        result.error("expired", "Select the export folder again", null)
                    } else {
                        val paths = (args["paths"] as? List<*>)?.filterIsInstance<String>().orEmpty()
                        Thread {
                            var missed = 0
                            for (path in paths.distinct()) {
                                try {
                                    copy(access, root, path)
                                } catch (_: Exception) {
                                    missed++
                                }
                            }
                            activity.runOnUiThread { result.success(missed) }
                        }.start()
                    }
                }
                "release" -> {
                    val root = folder
                    if (root?.path == call.arguments) {
                        folder = null
                        tree = null
                        Thread { root?.deleteRecursively() }.start()
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun complete(request: Int, code: Int, data: Intent?): Boolean {
        if (request != requestCode) return false
        val callback = pending ?: return true
        pending = null
        val selected = data?.data
        if (code != Activity.RESULT_OK || selected == null) {
            callback.success(null)
            return true
        }
        Thread {
            var temporary: File? = null
            try {
                val root = Files.createTempDirectory(activity.cacheDir.toPath(), "telegram-export-").toFile()
                temporary = root
                copy(selected, root, "result.json")
                activity.runOnUiThread {
                    val previous = folder
                    tree = selected
                    folder = root
                    callback.success(root.path)
                    if (previous != null) Thread { previous.deleteRecursively() }.start()
                }
            } catch (_: Exception) {
                temporary?.deleteRecursively()
                activity.runOnUiThread { callback.error("invalid_export", "Could not read result.json in this folder", null) }
            }
        }.start()
        return true
    }

    private fun copy(tree: Uri, root: File, relative: String) {
        val segments = relative.replace('\\', '/').split('/')
        require(segments.none { it.isEmpty() || it == "." || it == ".." || '\u0000' in it })
        var current = Documents.getTreeDocumentId(tree)
        val resolver = activity.contentResolver
        val columns = arrayOf(Documents.Document.COLUMN_DOCUMENT_ID, Documents.Document.COLUMN_DISPLAY_NAME)
        for (segment in segments) {
            val children = Documents.buildChildDocumentsUriUsingTree(tree, current)
            current = resolver.query(children, columns, null, null, null)?.use { cursor ->
                var child: String? = null
                while (cursor.moveToNext()) {
                    if (cursor.getString(1) == segment) {
                        child = cursor.getString(0)
                        break
                    }
                }
                child
            } ?: throw IllegalArgumentException("Missing export document")
        }
        val input = Documents.buildDocumentUriUsingTree(tree, current)
        val destination = segments.fold(root) { parent, segment -> File(parent, segment) }
        destination.parentFile?.mkdirs()
        try {
            requireNotNull(resolver.openInputStream(input)).use { source ->
                destination.outputStream().use { target -> source.copyTo(target) }
            }
        } catch (exception: Exception) {
            destination.delete()
            throw exception
        }
    }

    companion object {
        private const val requestCode = 7521
    }
}
