package com.example.kitchentable

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

class AttachmentExporter(private val activity: Activity) {
    private val request = 50922
    private var waiting: Pair<MethodCall, MethodChannel.Result>? = null

    fun save(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 29 &&
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            if (waiting != null) return result.error("busy", null, null)
            waiting = call to result
            activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), request)
            return
        }
        write(call, result)
    }

    fun permission(code: Int, grants: IntArray): Boolean {
        if (code != request) return false
        val (call, result) = waiting ?: return true
        waiting = null
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) write(call, result)
        else result.error("permission", null, null)
        return true
    }

    fun cancel() {
        waiting?.second?.success(false)
        waiting = null
    }

    private fun write(call: MethodCall, result: MethodChannel.Result) {
        Thread {
            try {
                val photo = call.method == "savePhoto"
                val id = UUID.fromString(call.argument<String>("id")).toString()
                val prefix = if (photo) "image" else "file"
                val source = File(activity.filesDir, "chat-photos/$prefix-$id")
                require(source.isFile && source.length() > 0)
                val name = if (photo) {
                    val extension = call.argument<String>("extension")
                    require(extension in setOf("jpg", "png", "webp"))
                    "IMG_${System.currentTimeMillis()}.$extension"
                } else requireNotNull(call.argument<String>("name"))
                require(name.isNotBlank() && name != "." && name != ".." && '/' !in name && '\\' !in name)
                val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                    name.substringAfterLast('.', "").lowercase()
                ) ?: "application/octet-stream"
                val directory = if (photo) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS
                if (Build.VERSION.SDK_INT >= 29) {
                    val collection = if (photo) MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                        else MediaStore.Downloads.EXTERNAL_CONTENT_URI
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                        put(MediaStore.MediaColumns.MIME_TYPE, type)
                        put(MediaStore.MediaColumns.RELATIVE_PATH, directory)
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    val resolver = activity.contentResolver
                    val uri = requireNotNull(resolver.insert(collection, values))
                    try {
                        requireNotNull(resolver.openOutputStream(uri)).use { output ->
                            source.inputStream().use { it.copyTo(output) }
                        }
                        values.clear()
                        values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                        check(resolver.update(uri, values, null, null) == 1)
                    } catch (error: Exception) {
                        resolver.delete(uri, null, null)
                        throw error
                    }
                } else {
                    saveLegacy(source, directory, name, type)
                }
                activity.runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.error("write", null, null) }
            }
        }.start()
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(source: File, directory: String, name: String, type: String) {
        val root = Environment.getExternalStoragePublicDirectory(directory)
        check(root.isDirectory || root.mkdirs())
        val split = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        val target = (0..999).asSequence().map { n ->
            File(root, if (n == 0) name else name.take(split) + " ($n)" + name.substring(split))
        }.first { it.createNewFile() }
        try {
            target.outputStream().use { output -> source.inputStream().use { it.copyTo(output) } }
        } catch (error: Exception) {
            target.delete()
            throw error
        }
        MediaScannerConnection.scanFile(activity, arrayOf(target.path), arrayOf(type), null)
    }
}
