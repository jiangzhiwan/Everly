package com.everlyai.everly.data

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.util.Base64
import org.json.JSONObject

internal object CharacterCard {
    fun read(input: InputStream): CharacterDraft {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        while (output.size() <= MAX_FILE_BYTES) {
            val count = input.read(buffer)
            if (count < 0) break
            output.write(buffer, 0, count)
        }
        val bytes = output.toByteArray()
        require(bytes.size in 1..MAX_FILE_BYTES)
        val isPng = bytes.size >= signature.size && bytes.copyOf(signature.size).contentEquals(signature)
        val metadata = if (isPng) pngMetadata(bytes) else bytes
        val root = JSONObject(metadata.toString(Charsets.UTF_8))
        require(root.opt("spec") == "chara_card_v2")
        val content = root.getJSONObject("data")
        val name = content.text("name").trim()
        require(name.length in 1..100)
        return CharacterDraft(
            name = name, status = content.text("personality"), persona = content.text("description"),
            scenario = content.text("scenario"), firstMessage = content.text("first_mes"),
            exampleDialogue = content.text("mes_example"), systemPrompt = content.text("system_prompt"),
            originalCard = root.toString(),
        )
    }

    private fun pngMetadata(bytes: ByteArray): ByteArray {
        val input = ByteBuffer.wrap(bytes).apply { position(signature.size) }
        while (input.remaining() >= 12) {
            val length = input.int
            val type = ByteArray(4).also { input.get(it) }.toString(Charsets.US_ASCII)
            require(length >= 0 && length <= input.remaining() - 4)
            val start = input.position()
            val end = start + length
            if ((type == "tEXt" || type == "iTXt") && length <= MAX_METADATA_BYTES) {
                var offset = bytes.indexOfZero(start, end)
                val key = if (offset < 0) "" else bytes.copyOfRange(start, offset).toString(Charsets.UTF_8)
                if (key == "chara" || key == "ccv3") {
                    offset++
                    if (type == "iTXt") {
                        require(offset + 2 <= end && bytes[offset].toInt() == 0)
                        offset += 2
                        repeat(2) {
                            offset = bytes.indexOfZero(offset, end)
                            require(offset >= 0)
                            offset++
                        }
                    }
                    val text = bytes.copyOfRange(offset, end).toString(Charsets.UTF_8).trim()
                    return if (text.startsWith("{")) text.toByteArray() else
                        Base64.getDecoder().decode(text.filterNot(Char::isWhitespace))
                }
            }
            if (type == "IEND") break
            input.position(end + 4)
        }
        throw IOException("Character card metadata is missing")
    }

    private fun ByteArray.indexOfZero(start: Int, end: Int): Int {
        for (index in start until end) if (this[index].toInt() == 0) return index
        return -1
    }

    private fun JSONObject.text(key: String): String = (opt(key) as? String).orEmpty()

    private const val MAX_FILE_BYTES = 12 * 1024 * 1024
    private const val MAX_METADATA_BYTES = 1024 * 1024
    private val signature = byteArrayOf(0x89.toByte(), 80, 78, 71, 13, 10, 26, 10)
}
