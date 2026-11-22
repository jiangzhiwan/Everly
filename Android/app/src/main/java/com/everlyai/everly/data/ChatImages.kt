package com.everlyai.everly.data

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

internal const val MAX_CHAT_IMAGES = 9
internal const val MAX_IMAGE_BYTES = 20 * 1024 * 1024

internal data class ChatImage(val id: String, val mime: String, val size: Int)
internal data class PendingChatImage(val image: ChatImage, val file: File, val thumbnail: ByteArray) {
    fun discard() { file.delete() }
}

internal class ChatImageStore(private val resolver: ContentResolver, private val cacheDir: File) {
    private val staging by lazy {
        File(cacheDir, "chat-drafts").apply {
            if (!isDirectory && !mkdirs()) throw IOException("Image cache unavailable")
            listFiles()?.filter { it.isFile && it.name.startsWith("chat-image-") }?.forEach { it.delete() }
        }
    }

    suspend fun prepare(uris: List<Uri>): List<PendingChatImage> {
        require(uris.size <= MAX_CHAT_IMAGES)
        val prepared = mutableListOf<PendingChatImage>()
        try {
            withContext(Dispatchers.IO) {
                for (uri in uris) {
                    ensureActive()
                    val bytes = (resolver.openInputStream(uri) ?: throw IOException()).use { it.readImageBytes() }
                    ensureActive()
                    prepared.add(stage(bytes))
                }
            }
            return prepared
        } catch (failure: Exception) {
            prepared.forEach(PendingChatImage::discard)
            throw failure
        }
    }

    suspend fun prepare(bytes: ByteArray): PendingChatImage {
        var prepared: PendingChatImage? = null
        try {
            return withContext(Dispatchers.IO) { stage(bytes).also { prepared = it } }
        } catch (failure: Exception) {
            prepared?.discard()
            throw failure
        }
    }

    private fun stage(bytes: ByteArray): PendingChatImage {
        require(bytes.isNotEmpty() && bytes.size <= MAX_IMAGE_BYTES)
        val mime = imageMime(bytes) ?: throw IOException("Unsupported image")
        val thumbnail = jpeg(bytes, 720, 82)
        val original = File.createTempFile("chat-image-", ".tmp", staging)
        try {
            original.writeBytes(bytes)
            return PendingChatImage(ChatImage(UUID.randomUUID().toString(), mime, bytes.size), original, thumbnail)
        } catch (failure: Exception) {
            original.delete()
            throw failure
        }
    }
}

private suspend fun InputStream.readImageBytes(): ByteArray {
    val context = currentCoroutineContext()
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(64 * 1024)
    while (true) {
        context.ensureActive()
        val count = read(buffer)
        if (count < 0) break
        if (output.size() + count > MAX_IMAGE_BYTES) throw IOException("Image too large")
        output.write(buffer, 0, count)
    }
    return output.toByteArray()
}

internal fun decodeImage(bytes: ByteArray, limit: Int): Bitmap {
    fun sample(width: Int, height: Int): Int {
        if (width !in 1..16_384 || height !in 1..16_384) throw IOException("Invalid image dimensions")
        var sample = 1
        while (maxOf(width, height) / sample > limit) sample *= 2
        return sample
    }
    if (Build.VERSION.SDK_INT >= 28) {
        val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
        return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetSampleSize(sample(info.size.width, info.size.height))
        }
    }
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    options.inSampleSize = sample(options.outWidth, options.outHeight)
    options.inJustDecodeBounds = false
    val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: throw IOException("Invalid image")
    return orientLegacyBitmap(bitmap, bytes)
}

private fun orientLegacyBitmap(bitmap: Bitmap, bytes: ByteArray): Bitmap {
    val orientation = try {
        ByteArrayInputStream(bytes).use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }
    } catch (_: IOException) {
        return bitmap
    }
    val transform = Matrix()
    when (orientation) {
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> transform.setScale(-1f, 1f)
        ExifInterface.ORIENTATION_ROTATE_180 -> transform.setRotate(180f)
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> transform.setScale(1f, -1f)
        ExifInterface.ORIENTATION_TRANSPOSE -> {
            transform.setRotate(90f)
            transform.postScale(-1f, 1f)
        }
        ExifInterface.ORIENTATION_ROTATE_90 -> transform.setRotate(90f)
        ExifInterface.ORIENTATION_TRANSVERSE -> {
            transform.setRotate(-90f)
            transform.postScale(-1f, 1f)
        }
        ExifInterface.ORIENTATION_ROTATE_270 -> transform.setRotate(-90f)
        else -> return bitmap
    }
    return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, transform, true).also {
        if (it !== bitmap) bitmap.recycle()
    }
}

internal fun jpeg(bytes: ByteArray, size: Int, quality: Int): ByteArray {
    val bitmap = decodeImage(bytes, size)
    try {
        return ByteArrayOutputStream().use {
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it)) throw IOException("Cannot encode image")
            it.toByteArray()
        }
    } finally {
        bitmap.recycle()
    }
}

private fun imageMime(bytes: ByteArray): String? {
    fun text(offset: Int, length: Int) = bytes.copyOfRange(offset, offset + length).toString(Charsets.US_ASCII)
    return when {
        bytes.size < 12 -> null
        bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte() -> "image/jpeg"
        bytes[0] == 0x89.toByte() && text(1, 3) == "PNG" -> "image/png"
        text(0, 4) == "RIFF" && text(8, 4) == "WEBP" -> "image/webp"
        text(0, 6) in listOf("GIF87a", "GIF89a") -> "image/gif"
        text(4, 4) == "ftyp" && text(8, 4) in listOf("heic", "heix", "hevc", "hevx", "mif1", "msf1") -> "image/heic"
        text(4, 4) == "ftyp" && text(8, 4) in listOf("avif", "avis") -> "image/avif"
        else -> null
    }
}
