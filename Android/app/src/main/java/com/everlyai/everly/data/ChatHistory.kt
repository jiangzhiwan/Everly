package com.everlyai.everly.data

import java.text.Normalizer
import java.time.LocalDate
import java.time.ZoneId

internal data class MessageCursor(val createdAt: Long, val rowId: Long)
internal data class MessagePage(val messages: List<ChatMessage>, val older: MessageCursor?)

internal data class FocusedHistory(
    val conversation: Conversation,
    val messageId: String,
    val messages: List<ChatMessage>,
)

internal enum class SearchKind { MESSAGE, IMAGE, DOCUMENT, SAVED_MOMENT }
internal enum class SearchField { ALL, PERSON, EVENT }

internal data class SearchQuery(
    val text: String,
    val kind: SearchKind? = null,
    val field: SearchField = SearchField.ALL,
    val day: LocalDate? = null,
) {
    fun dateRange(zone: ZoneId): Pair<Long, Long> = if (day == null) Long.MIN_VALUE to Long.MAX_VALUE else {
        day.atStartOfDay(zone).toInstant().toEpochMilli() to day.plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli()
    }

    fun matches(hit: SearchHit, needle: String): Boolean {
        val text = when (field) {
            SearchField.ALL -> listOf(hit.title, hit.author, hit.text).joinToString("\n")
            SearchField.PERSON -> hit.author
            SearchField.EVENT -> if (hit.kind == SearchKind.SAVED_MOMENT) hit.text else return false
        }
        return text.isNotBlank() && (needle.isEmpty() || searchText(text).contains(needle))
    }

    companion object {
        const val MAX_LENGTH = 256
    }
}

internal data class SearchHit(
    val kind: SearchKind,
    val id: String,
    val conversationId: String?,
    val title: String,
    val author: String,
    val text: String,
    val createdAt: Long,
    val bodyRevision: Long,
    val image: ChatImage? = null,
    val documentId: String? = null,
)

internal data class SearchPosition(val createdAt: Long, val id: String)
internal data class SearchStream(val after: SearchPosition? = null, val exhausted: Boolean = false)
internal data class SearchCursor(val messages: SearchStream = SearchStream(), val moments: SearchStream = SearchStream()) {
    val hasMore: Boolean get() = !messages.exhausted || !moments.exhausted
}

internal data class SearchPage(val hits: List<SearchHit>, val next: SearchCursor)

private val combiningMark = Regex("\\p{M}+")

internal fun searchText(value: String): String =
    Normalizer.normalize(value, Normalizer.Form.NFKD).lowercase().replace(combiningMark, "")
