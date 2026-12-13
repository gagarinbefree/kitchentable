package com.example.kitchentable

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File

// Sample the middle of the circular crop. A bright border or a single hot pixel
// should not turn an otherwise black frame into the poster.
internal fun hasVisibleCenter(pixels: IntArray, side: Int): Boolean {
    val start = side / 4
    val end = side - start
    var lit = 0
    for (y in start until end) for (x in start until end) {
        val rgb = pixels[y * side + x]
        val brightness = 3 * (rgb shr 16 and 255) + 6 * (rgb shr 8 and 255) + (rgb and 255)
        if (brightness >= 240) lit++
    }
    return lit * 10 >= (end - start) * (end - start)
}

private fun poster(file: File): ByteArray? {
    val decoder = MediaMetadataRetriever()
    try {
        decoder.setDataSource(file.absolutePath)
        val duration = decoder.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
            ?.toLongOrNull() ?: return null
        for (percent in listOf(10, 30, 50, 70, 90)) {
            val timeUs = duration * 10 * percent
            val mode = MediaMetadataRetriever.OPTION_CLOSEST
            val frame = (if (Build.VERSION.SDK_INT >= 27) {
                decoder.getScaledFrameAtTime(timeUs, mode, 480, 480)
            } else decoder.getFrameAtTime(timeUs, mode)) ?: continue
            try {
                val side = minOf(frame.width, frame.height)
                val crop = Bitmap.createBitmap(frame, (frame.width - side) / 2, (frame.height - side) / 2, side, side)
                val small = Bitmap.createScaledBitmap(crop, 16, 16, true)
                val pixels = IntArray(256)
                small.getPixels(pixels, 0, 16, 0, 0, 16, 16)
                if (small !== crop) small.recycle()
                try {
                    if (hasVisibleCenter(pixels, 16)) {
                        val out = ByteArrayOutputStream()
                        if (crop.compress(Bitmap.CompressFormat.JPEG, 83, out)) return out.toByteArray()
                    }
                } finally {
                    if (crop !== frame) crop.recycle()
                }
            } finally {
                frame.recycle()
            }
        }
        return null
    } finally {
        decoder.release()
    }
}

fun registerRoundPosters(messenger: BinaryMessenger, cache: File) {
    MethodChannel(messenger, "kitchentable/round-poster", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, result ->
        if (call.method != "extract") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        val path = call.arguments as? String
        val bytes = try {
            val file = path?.let { File(it).canonicalFile }
            if (file != null && file.parentFile?.parentFile == cache.canonicalFile &&
                file.parentFile?.name?.startsWith("round-") == true &&
                file.name in setOf("message.mp4", "message.webm")) poster(file) else null
        } catch (_: Exception) {
            null // Unsupported decoders still allow normal playback.
        }
        result.success(bytes)
    }
}
