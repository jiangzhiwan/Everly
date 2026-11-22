package com.everlyai.everly.data

import android.util.Xml
import java.io.IOException
import java.util.zip.ZipFile
import org.xmlpull.v1.XmlPullParser

internal fun readOfficeDocument(file: java.io.File, type: DocumentType, passages: PassageBuilder) {
    ZipFile(file).use { zip ->
        if (zip.size() > 2_000) throw DocumentTooLarge()
        val office = OfficeArchive(zip, passages)
        when (type) {
            DocumentType.DOCX -> office.word()
            DocumentType.XLSX -> office.workbook()
            DocumentType.PPTX -> office.presentation()
            else -> error("Office document required")
        }
    }
}

private class OfficeArchive(private val zip: ZipFile, private val passages: PassageBuilder) {
    private var bytesRead = 0

    fun word() {
        var paragraph = 0
        var row = 0
        var tables = 0
        var paragraphDepth = -1
        val body = StringBuilder()
        val cell = StringBuilder()
        val cells = mutableListOf<String>()
        walk("word/document.xml") { xml, start ->
            if (!xml.namespace.endsWith("wordprocessingml/2006/main") &&
                !xml.namespace.endsWith("ooxml/wordprocessingml/main")) return@walk
            when (xml.name) {
                "tbl" -> tables += if (start) 1 else -1
                "p" -> if (start) {
                    if (tables <= 1) paragraphDepth = xml.depth
                } else if (paragraphDepth == xml.depth) {
                    paragraphDepth = -1
                    if (tables == 0) {
                        if (body.isNotBlank()) passages.add(++paragraph, "Paragraph", body.toString())
                        body.clear()
                    } else if (tables == 1 && cell.isNotEmpty()) cell.append('\n')
                }
                "t", "tab", "br" -> if (start && tables <= 1 && paragraphDepth >= 0) {
                    val buffer = if (tables == 0) body else cell
                    buffer.append(when (xml.name) {
                        "t" -> xml.nextText()
                        "tab" -> "\t"
                        else -> "\n"
                    })
                }
                "tc" -> if (!start && tables == 1) {
                    cell.toString().trimEnd().takeIf { it.isNotBlank() }?.let(cells::add)
                    cell.clear()
                }
                "tr" -> if (!start && tables == 1) {
                    passages.add(++row, "Table row", cells.joinToString(" | "), separate = true)
                    cells.clear()
                }
            }
        }
    }

    fun workbook() {
        val part = "xl/workbook.xml"
        val sheets = mutableListOf<Pair<String, String>>()
        walk(part) { xml, start ->
            if (start && xml.name == "sheet") {
                if (sheets.size >= 256) throw DocumentTooLarge()
                sheets.add(xml.relationshipId() to xml.attribute("name").orEmpty())
            }
        }
        val relationships = relationships(part)
        val strings = mutableListOf<String>()
        val shared = relationships.values.firstOrNull { it.kind == "sharedStrings" }?.path ?: "xl/sharedStrings.xml"
        if (zip.getEntry(shared) != null) {
            val text = StringBuilder()
            var item = false
            var phonetic = false
            walk(shared) { xml, start ->
                when (xml.name) {
                    "si" -> {
                        item = start
                        if (!start) {
                            if (strings.size >= 100_000) throw DocumentTooLarge()
                            strings.add(text.toString())
                            text.clear()
                        }
                    }
                    "rPh" -> phonetic = start
                    "t" -> if (start && item && !phonetic) text.append(xml.nextText())
                }
            }
        }
        sheets.forEachIndexed { index, (relationship, name) ->
            val path = relationships[relationship]?.takeIf { it.kind == "worksheet" }?.path ?: invalidOffice()
            val label = "Sheet ${index + 1}${if (name.isBlank()) "" else " ($name)"}, Row"
            worksheet(path, label, strings)
        }
    }

    private fun worksheet(path: String, label: String, strings: List<String>) {
        var row = 0
        var column = ""
        var type: String? = null
        var inCell = false
        var phonetic = false
        val cell = StringBuilder()
        val cells = StringBuilder()
        walk(path) { xml, start ->
            when (xml.name) {
                "row" -> if (start) {
                    row = xml.attribute("r")?.toIntOrNull()?.takeIf { it > 0 } ?: (row + 1)
                } else {
                    passages.add(row, label, cells.toString(), separate = true)
                    cells.clear()
                }
                "c" -> if (start) {
                    inCell = true
                    type = xml.attribute("t")
                    column = xml.attribute("r").orEmpty().takeWhile { it in 'A'..'Z' }
                } else {
                    inCell = false
                    val raw = cell.toString()
                    val value = when (type) {
                        "s" -> raw.trim().toIntOrNull()?.let(strings::getOrNull).orEmpty()
                        "b" -> when (raw.trim()) {
                            "1" -> "TRUE"
                            "0" -> "FALSE"
                            else -> raw
                        }
                        else -> raw
                    }
                    if (value.isNotBlank()) {
                        if (cells.isNotEmpty()) cells.append('\n')
                        if (column.isNotBlank()) cells.append("[Column ").append(column).append("]\n")
                        cells.append(value)
                        if (cells.length > PassageBuilder.MAX_EXTRACTION_BYTES) throw DocumentTooLarge()
                    }
                    cell.clear()
                }
                "rPh" -> phonetic = start
                "v", "t" -> if (start && inCell && !phonetic) cell.append(xml.nextText())
            }
        }
    }

    fun presentation() {
        val part = "ppt/presentation.xml"
        val slides = mutableListOf<String>()
        walk(part) { xml, start ->
            if (start && xml.name == "sldId") {
                if (slides.size >= 500) throw DocumentTooLarge()
                slides.add(xml.relationshipId())
            }
        }
        val relationships = relationships(part)
        slides.forEachIndexed { index, id ->
            val path = relationships[id]?.takeIf { it.kind == "slide" }?.path ?: invalidOffice()
            val text = StringBuilder()
            var paragraphDepth = -1
            walk(path) { xml, start ->
                if (!xml.namespace.endsWith("drawingml/2006/main") &&
                    !xml.namespace.endsWith("ooxml/drawingml/main")) return@walk
                when (xml.name) {
                    "p" -> if (start) paragraphDepth = xml.depth else if (paragraphDepth == xml.depth) {
                        paragraphDepth = -1
                        if (text.isNotEmpty() && text.last() != '\n') text.append('\n')
                    }
                    "t" -> if (start && paragraphDepth >= 0) text.append(xml.nextText())
                    "br" -> if (start && paragraphDepth >= 0) text.append('\n')
                }
            }
            passages.add(index + 1, "Slide", text.toString().trimEnd(), separate = true)
        }
    }

    private data class Relationship(val kind: String, val path: String)

    private fun relationships(part: String): Map<String, Relationship> = buildMap {
        val directory = part.substringBeforeLast('/')
        val path = "$directory/_rels/${part.substringAfterLast('/')}.rels"
        if (zip.getEntry(path) == null) return@buildMap
        walk(path) { xml, start ->
            if (start && xml.name == "Relationship" && !xml.attribute("TargetMode").equals("External", ignoreCase = true)) {
                val id = xml.attribute("Id") ?: invalidOffice()
                val kind = xml.attribute("Type")?.substringAfterLast('/') ?: invalidOffice()
                if (kind in setOf("worksheet", "sharedStrings", "slide")) {
                    val target = normalizeTarget(directory, xml.attribute("Target") ?: invalidOffice())
                    if (put(id, Relationship(kind, target)) != null) invalidOffice()
                }
            }
        }
    }

    private fun walk(path: String, visit: (XmlPullParser, Boolean) -> Unit) {
        val entry = zip.getEntry(path)?.takeUnless { it.isDirectory } ?: invalidOffice()
        val remaining = minOf(32 * 1024 * 1024, 48 * 1024 * 1024 - bytesRead)
        if (entry.size !in 1L..remaining.toLong()) throw DocumentTooLarge()
        val bytes = zip.getInputStream(entry).use { input ->
            val expected = ByteArray(entry.size.toInt())
            var offset = 0
            while (offset < expected.size) {
                passages.ensureActive()
                val count = input.read(expected, offset, minOf(65_536, expected.size - offset))
                if (count <= 0) invalidOffice()
                offset += count
            }
            if (input.read() != -1) throw DocumentTooLarge()
            expected
        }
        bytesRead += bytes.size
        val xml = Xml.newPullParser().apply {
            setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
            setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL, false)
            setInput(bytes.inputStream(), null)
        }
        var tokens = 0
        while (true) {
            if (++tokens % 256 == 0) passages.ensureActive()
            when (xml.nextToken()) {
                XmlPullParser.END_DOCUMENT -> return
                XmlPullParser.DOCDECL -> invalidOffice()
                XmlPullParser.START_TAG -> {
                    if (xml.depth > 128) throw DocumentTooLarge()
                    visit(xml, true)
                }
                XmlPullParser.END_TAG -> visit(xml, false)
            }
        }
    }
}

private fun normalizeTarget(directory: String, target: String): String {
    val uri = try { java.net.URI(target) } catch (_: java.net.URISyntaxException) { invalidOffice() }
    if (uri.isAbsolute || uri.rawAuthority != null || uri.rawQuery != null || uri.rawFragment != null) invalidOffice()
    val path = uri.path ?: invalidOffice()
    if (path.isBlank() || path.any { it == '\\' || it.isISOControl() }) invalidOffice()
    val parts = mutableListOf<String>()
    for (part in (if (path.startsWith('/')) path else "$directory/$path").split('/')) {
        when (part) {
            "", "." -> Unit
            ".." -> if (parts.isEmpty()) invalidOffice() else parts.removeAt(parts.lastIndex)
            else -> parts.add(part)
        }
    }
    return parts.joinToString("/").takeIf { it.endsWith(".xml") } ?: invalidOffice()
}

private fun XmlPullParser.attribute(name: String): String? = getAttributeValue(null, name)

private fun XmlPullParser.relationshipId(): String =
    getAttributeValue("http://schemas.openxmlformats.org/officeDocument/2006/relationships", "id")
        ?: getAttributeValue("http://purl.oclc.org/ooxml/officeDocument/relationships", "id")
        ?: invalidOffice()

private fun invalidOffice(): Nothing = throw IOException("Invalid Office document")
