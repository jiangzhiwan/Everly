package com.everlyai.everly.data

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import java.io.File
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine
import kotlin.math.ceil

internal suspend fun extractPdf(file: File, builder: PassageBuilder, previous: DocumentExtraction?): List<Int> {
    val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    val renderer = try {
        PdfRenderer(descriptor)
    } catch (failure: Exception) {
        descriptor.close()
        throw failure
    }
    return renderer.use { pdf ->
        if (pdf.pageCount == 0) throw IOException("Empty PDF")
        if (pdf.pageCount > 200) throw DocumentTooLarge()
        val unread = (previous?.unreadPages ?: (1..pdf.pageCount).toList()).toMutableSet()
        val batch = unread.take(20).toSet()
        unread.removeAll(batch)
        val previousOcr = previous?.passages.orEmpty()
            .filter { it.location.startsWith("OCR page ") }
            .groupBy { it.location.removePrefix("OCR page ").toIntOrNull() }
        val recognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        try {
            for (number in 1..pdf.pageCount) {
                builder.ensureActive()
                if (Build.VERSION.SDK_INT < 35 && number !in batch) {
                    previousOcr[number].orEmpty().forEach(builder::restore)
                    continue
                }
                pdf.openPage(number - 1).use { page ->
                    val layer = if (Build.VERSION.SDK_INT >= 35) {
                        page.textContents.joinToString("\n") { it.text }.trim()
                    } else ""
                    builder.add(number, "Page", layer, separate = true)
                    previousOcr[number].orEmpty().forEach(builder::restore)
                    if (number in batch) {
                        val text = recognizePdfPage(page, recognizer)
                        builder.ensureActive()
                        if (text == null) {
                            unread.add(number)
                        } else if (normalizedPdfText(text) != normalizedPdfText(layer)) {
                            builder.add(number, "OCR page", text, separate = true)
                        }
                    }
                }
            }
        } finally {
            recognizer.close()
        }
        unread.toList()
    }
}

private suspend fun recognizePdfPage(page: PdfRenderer.Page, recognizer: TextRecognizer): String? {
    if (page.width <= 0 || page.height <= 0) return null
    val scale = minOf(2048f / maxOf(page.width, page.height), 3f)
    val width = ceil(page.width * scale).toInt().coerceAtLeast(1)
    val height = ceil(page.height * scale).toInt().coerceAtLeast(1)
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    try {
        bitmap.eraseColor(Color.WHITE)
        val matrix = Matrix().apply { setScale(scale, scale) }
        page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
        // The recognizer holds the bitmap until its task completes, even if the chat is closed.
        return suspendCoroutine { continuation ->
            recognizer.process(InputImage.fromBitmap(bitmap, 0)).addOnCompleteListener({ it.run() }) { task ->
                continuation.resume(if (task.isSuccessful) task.result.text.trim() else null)
            }
        }
    } finally {
        bitmap.recycle()
    }
}

private fun normalizedPdfText(text: String): String = text.filterNot(Char::isWhitespace).lowercase()
