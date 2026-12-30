package com.example.kitchentable

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

// The stored filename is a UUID without an extension. Viewers can query the
// provider for the MIME type again instead of using the launch intent's type.
class ChatDocumentProvider : FileProvider() {
    override fun getType(uri: Uri): String {
        val ext = uri.getQueryParameter("extension") ?: return "application/octet-stream"
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }
}

class DocumentPicker(private val activity: Activity) {
    private val request = 50921
    private val limit = 20 * 1024 * 1024
    private var pending: MethodChannel.Result? = null

    fun pick(result: MethodChannel.Result) {
        if (pending != null) return result.error("busy", null, null)
        pending = result
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), request)
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.error("unavailable", null, null)
        }
    }

    fun cancel() {
        pending?.success(null)
        pending = null
    }

    fun handle(code: Int, status: Int, data: Intent?): Boolean {
        if (code != request) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            result.success(null)
            return true
        }
        Thread {
            try {
                val resolver = activity.contentResolver
                var name = activity.localized("Файл", "File")
                var size = -1L
                resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                    if (it.moveToFirst()) {
                        val label = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val length = it.getColumnIndex(OpenableColumns.SIZE)
                        if (label >= 0 && !it.isNull(label)) name = it.getString(label)
                        if (length >= 0 && !it.isNull(length)) size = it.getLong(length)
                    }
                }
                require(size <= limit)
                val bytes = requireNotNull(resolver.openInputStream(uri)).use { input ->
                    val output = java.io.ByteArrayOutputStream(if (size > 0) size.toInt() else 8192)
                    val block = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(block)
                        if (count < 0) break
                        require(output.size() + count <= limit)
                        output.write(block, 0, count)
                    }
                    output.toByteArray()
                }
                activity.runOnUiThread { result.success(mapOf("name" to name, "bytes" to bytes)) }
            } catch (_: IllegalArgumentException) {
                activity.runOnUiThread { result.error("size", null, null) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.error("read", null, null) }
            }
        }.start()
        return true
    }
}

fun registerDocuments(activity: Activity, picker: DocumentPicker, exporter: AttachmentExporter, messenger: BinaryMessenger) {
    MethodChannel(messenger, "kitchentable/documents").setMethodCallHandler { call, result ->
        if (call.method == "pick") {
            picker.pick(result)
            return@setMethodCallHandler
        }
        if (call.method == "savePhoto" || call.method == "saveDocument") {
            exporter.save(call, result)
            return@setMethodCallHandler
        }
        if (call.method != "open") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        try {
            val id = UUID.fromString(call.argument<String>("id")).toString()
            val name = requireNotNull(call.argument<String>("name"))
            require(name.isNotBlank() && '/' !in name && '\\' !in name)
            val file = File(activity.filesDir, "chat-photos/file-$id")
            require(file.isFile)
            val ext = name.substringAfterLast('.', "").lowercase()
            val viewable = ext in setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "ods", "odt", "odp",
                "txt", "rtf", "csv", "jpeg", "jpg", "png", "webp", "heic", "gif", "mp4", "mp3", "m4a", "wav", "zip", "rar", "7z")
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.documents", file, name)
                .buildUpon().appendQueryParameter("extension", if (viewable) ext else "").build()
            val type = activity.contentResolver.getType(uri) ?: "application/octet-stream"
            if (viewable) {
                try {
                    activity.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                    result.success(null)
                    return@setMethodCallHandler
                } catch (_: ActivityNotFoundException) {
                    // Offer export if there is no viewer for this format.
                }
            }
            val share = Intent(Intent.ACTION_SEND).apply {
                this.type = type
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(Intent.createChooser(share, activity.localized("Сохранить или поделиться", "Save or share")))
            result.success(null)
        } catch (_: Exception) {
            result.error("unavailable", "Cannot open document", null)
        }
    }
}
