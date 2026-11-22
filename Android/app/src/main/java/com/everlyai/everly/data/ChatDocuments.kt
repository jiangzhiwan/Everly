package com.everlyai.everly.data

import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.UUID
import java.util.zip.ZipFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONTokener

internal const val MAX_CHAT_DOCUMENTS = 4
internal const val MAX_DOCUMENT_BYTES = 25 * 1024 * 1024

internal enum class DocumentType(val mime: String, val part: String? = null) {
    TEXT("text/plain"), MARKDOWN("text/markdown"), JSON("application/json"), CSV("text/csv"), SOURCE("text/plain"),
    PDF("application/pdf"), DOCX("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "word/document.xml"),
    XLSX("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xl/workbook.xml"),
    PPTX("application/vnd.openxmlformats-officedocument.presentationml.presentation", "ppt/presentation.xml");

    companion object {
        fun from(filename: String, mime: String?): DocumentType? = when (filename.substringAfterLast('.', "").lowercase()) {
            "txt", "log" -> TEXT
            "md", "markdown" -> MARKDOWN
            "json" -> JSON
            "csv" -> CSV
            "pdf" -> PDF
            "docx" -> DOCX
            "xlsx" -> XLSX
            "pptx" -> PPTX
            "doc", "xls", "ppt", "zip" -> null
            "swift", "py", "js", "ts", "java", "kt", "go", "rs", "c", "h", "cpp", "rb", "sh" -> SOURCE
            else -> entries.firstOrNull { it.mime == mime }
        }
    }
}

internal enum class DocumentStatus { PENDING, READY, PARTIAL, UNREAD, FAILED }
internal data class ChatDocument(
    val id: String, val name: String, val size: Int, val type: DocumentType,
    val status: DocumentStatus = DocumentStatus.PENDING,
    val extractionRevision: Long = 0,
)
internal data class PendingChatDocument(val document: ChatDocument, val file: File) {
    fun discard() { file.delete() }
}
internal data class DocumentPassage(val location: String, val text: String)
internal data class DocumentExtraction(val passages: List<DocumentPassage>, val unreadPages: List<Int> = emptyList())
internal class DocumentTooLarge : IOException()

internal class ChatDocumentStore(private val resolver: ContentResolver, cache: File) {
    private val staging by lazy {
        File(cache, "chat-documents").apply {
            if (!isDirectory && !mkdirs()) throw IOException("Document cache unavailable")
            listFiles()?.forEach { if (it.isFile && it.name.startsWith("document-")) it.delete() }
        }
    }

    suspend fun prepare(uris: List<Uri>): List<PendingChatDocument> {
        require(uris.size <= MAX_CHAT_DOCUMENTS)
        val prepared = mutableListOf<PendingChatDocument>()
        try {
            withContext(Dispatchers.IO) {
                for (uri in uris) {
                    ensureActive()
                    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { if (it.moveToFirst()) it.getString(0) else null }
                        ?.trim()?.takeIf { it.isNotEmpty() && it.toByteArray().size <= 255 &&
                            it.none { char -> char == '/' || char == '\\' || char.isISOControl() } }
                        ?: throw IOException("Invalid filename")
                    val type = DocumentType.from(name, resolver.getType(uri)) ?: throw IOException("Unsupported document")
                    val file = temporaryFile()
                    try {
                        val size = file.outputStream().use { output ->
                            (resolver.openInputStream(uri) ?: throw IOException()).use { input ->
                                val buffer = ByteArray(64 * 1024)
                                var total = 0
                                while (true) {
                                    ensureActive()
                                    val count = input.read(buffer)
                                    if (count < 0) break
                                    total += count
                                    if (total > MAX_DOCUMENT_BYTES) throw DocumentTooLarge()
                                    output.write(buffer, 0, count)
                                }
                                total
                            }
                        }
                        if (size == 0) throw IOException("Empty document")
                        file.inputStream().use { input ->
                            if (type == DocumentType.PDF && !input.readPrefix("%PDF-")) throw IOException("Invalid PDF")
                        }
                        type.part?.let { part -> ZipFile(file).use { check(it.getEntry(part)?.isDirectory == false) } }
                        prepared.add(PendingChatDocument(ChatDocument(UUID.randomUUID().toString(), name, size, type), file))
                    } catch (failure: Exception) {
                        file.delete()
                        throw failure
                    }
                }
            }
            return prepared
        } catch (failure: Exception) {
            prepared.forEach(PendingChatDocument::discard)
            throw failure
        }
    }

    private fun temporaryFile(): File = File.createTempFile("document-", ".tmp", staging)

    suspend fun extractStored(
        document: ChatDocument, previous: DocumentExtraction?, copy: suspend (File) -> Unit,
    ): DocumentExtraction =
        withContext(Dispatchers.IO) {
            val file = temporaryFile()
            try {
                copy(file)
                extract(document, file, previous)
            } finally {
                file.delete()
            }
        }

    private suspend fun extract(document: ChatDocument, file: File, previous: DocumentExtraction?): DocumentExtraction {
        val context = currentCoroutineContext()
        val builder = PassageBuilder { context.ensureActive() }
        val unreadPages = when {
            document.type.part != null -> {
                readOfficeDocument(file, document.type, builder)
                emptyList()
            }
            document.type == DocumentType.PDF -> extractPdf(file, builder, previous)
            else -> {
                val text = decodeDocument(file.readBytes())
                if (document.type == DocumentType.JSON) {
                    val json = JSONTokener(text)
                    json.nextValue()
                    if (json.nextClean() != '\u0000') throw IOException("Invalid JSON")
                }
                if (document.type == DocumentType.CSV) readCsv(text, builder)
                else text.lineSequence().forEachIndexed { index, line -> builder.add(index + 1, "Line", line) }
                emptyList()
            }
        }
        return DocumentExtraction(builder.finish(), unreadPages)
    }
}

internal class PassageBuilder(private val checkCancellation: () -> Unit) {
    private val passages = mutableListOf<DocumentPassage>()
    private val buffer = StringBuilder()
    private var first = 0
    private var last = 0
    private var label = ""
    private var totalBytes = 0

    fun ensureActive() = checkCancellation()

    fun restore(passage: DocumentPassage) {
        checkCancellation()
        flush()
        countText(passage.text)
        addPassage(passage.location, passage.text)
    }

    fun add(unit: Int, kind: String, text: String, separate: Boolean = false) {
        checkCancellation()
        if (text.isBlank()) return
        countText(text)
        if (text.length > PASSAGE_LENGTH) {
            flush()
            var start = 0
            while (start < text.length) {
                var end = (start + PASSAGE_LENGTH).coerceAtMost(text.length)
                if (end < text.length && text[end].isLowSurrogate()) end--
                addPassage("$kind $unit", text.substring(start, end))
                start = end
            }
            return
        }
        if (separate || label != kind || buffer.length + text.length + 1 > PASSAGE_LENGTH) flush()
        if (buffer.isEmpty()) first = unit else buffer.append('\n')
        label = kind
        last = unit
        buffer.append(text)
        if (separate) flush()
    }

    fun finish(): List<DocumentPassage> {
        flush()
        return passages.toList()
    }

    private fun countText(text: String) {
        totalBytes += text.toByteArray().size + 1
        if (totalBytes > MAX_EXTRACTION_BYTES) throw DocumentTooLarge()
    }

    private fun flush() {
        if (buffer.isEmpty()) return
        val location = if (first == last) "$label $first" else "$label $first–$last"
        addPassage(location, buffer.toString())
        buffer.clear()
    }

    private fun addPassage(location: String, text: String) {
        if (passages.size >= 4_096) throw DocumentTooLarge()
        passages.add(DocumentPassage(location, text))
    }

    companion object {
        const val MAX_EXTRACTION_BYTES = 4 * 1024 * 1024
        private const val PASSAGE_LENGTH = 1_500
    }
}

private fun readCsv(text: String, passages: PassageBuilder) {
    val cells = mutableListOf<String>()
    val field = StringBuilder()
    var state = CsvField.START
    var row = 1
    var index = 0
    fun finishField() {
        if (cells.size >= 256) throw DocumentTooLarge()
        cells.add(field.toString())
        field.clear()
        state = CsvField.START
    }
    fun finishRow() {
        if (row > 50_000) throw DocumentTooLarge()
        finishField()
        val content = cells.mapIndexedNotNull { column, value ->
            value.takeIf { it.isNotBlank() }?.let { "[Column ${column + 1}]\n$it" }
        }.joinToString("\n")
        passages.add(row++, "CSV row", content, separate = true)
        cells.clear()
    }
    while (index < text.length) {
        if (index % 1024 == 0) passages.ensureActive()
        val char = text[index++]
        when {
            state == CsvField.QUOTED -> if (char == '"') state = CsvField.AFTER_QUOTE else field.append(char)
            char == ',' -> finishField()
            char == '\r' || char == '\n' -> {
                if (char == '\r' && text.getOrNull(index) == '\n') index++
                finishRow()
            }
            char == '"' && state == CsvField.AFTER_QUOTE -> { field.append(char); state = CsvField.QUOTED }
            char == '"' && state == CsvField.START -> state = CsvField.QUOTED
            state == CsvField.AFTER_QUOTE || char == '"' -> throw IOException("Invalid CSV field")
            else -> { field.append(char); state = CsvField.UNQUOTED }
        }
        if (field.length > 32_768) throw DocumentTooLarge()
    }
    if (state == CsvField.QUOTED) throw IOException("Unclosed CSV field")
    if (state != CsvField.START || cells.isNotEmpty()) finishRow()
}

private enum class CsvField { START, UNQUOTED, QUOTED, AFTER_QUOTE }

private fun InputStream.readPrefix(prefix: String): Boolean = prefix.all { read() == it.code }

private fun decodeDocument(bytes: ByteArray): String {
    fun starts(vararg signature: Int) = signature.indices.all { it < bytes.size && (bytes[it].toInt() and 255) == signature[it] }
    val (encoding, skip) = when {
        starts(0x00, 0x00, 0xFE, 0xFF) -> "UTF-32BE" to 4
        starts(0xFF, 0xFE, 0x00, 0x00) -> "UTF-32LE" to 4
        starts(0xFE, 0xFF) -> "UTF-16BE" to 2
        starts(0xFF, 0xFE) -> "UTF-16LE" to 2
        starts(0xEF, 0xBB, 0xBF) -> "UTF-8" to 3
        else -> "UTF-8" to 0
    }
    val text = try {
        Charset.forName(encoding).newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes, skip, bytes.size - skip)).toString()
    } catch (_: CharacterCodingException) {
        throw IOException("Invalid document encoding")
    }
    if (text.isBlank() || text.any { it.isISOControl() && it !in "\n\r\t\u000c" }) throw IOException("Invalid text document")
    if (text.toByteArray().size > PassageBuilder.MAX_EXTRACTION_BYTES) throw DocumentTooLarge()
    return text
}

