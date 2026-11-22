package com.everlyai.everly.data

import android.icu.text.BreakIterator

internal data class ExcerptDestination(val id: String, val title: String, val members: List<ExcerptMember>)
internal data class ExcerptMember(val id: String, val name: String)

internal data class ChatExcerptDraft(
    val id: String,
    val source: ChatMessage,
    val destinations: List<ExcerptDestination>,
) {
    fun preview(): String = source.text.take(characterLimit(source.text))

    fun excerpt(input: String): String? {
        val text = input.trim()
        return text.takeIf { it.isNotEmpty() && it in source.text && characterLimit(it) == it.length }
    }

    private fun characterLimit(text: String): Int {
        val breaks = BreakIterator.getCharacterInstance().apply { setText(text) }
        val offset = breaks.next(MAX_CHARACTERS)
        return if (offset == BreakIterator.DONE) text.length else offset
    }

    companion object {
        const val MAX_CHARACTERS = 500
    }
}
