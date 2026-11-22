package com.everlyai.everly.chat

import com.everlyai.everly.data.Character
import com.everlyai.everly.data.ChatRole
import com.everlyai.everly.data.Conversation
import com.everlyai.everly.data.ConversationKind
import com.everlyai.everly.data.GroupReplyMode
import com.everlyai.everly.data.ReplyContext

internal object GroupResponderSelector {
    private val word = Regex("[\\p{L}\\p{N}]+").toPattern()
    private val groupAddresses = listOf("大家", "你们", "你們", "各位", "everyone", "everybody", "all of you")

    fun select(conversation: Conversation, context: ReplyContext): List<Character> {
        val available = context.participants.filter(Character::canReply)
        if (conversation.kind == ConversationKind.DIRECT || available.isEmpty()) return available
        return when (conversation.replyMode) {
            GroupReplyMode.EVERYONE -> available
            GroupReplyMode.SELECTED -> available.filter { it.id == conversation.selectedResponderId }
            GroupReplyMode.AUTOMATIC -> automatic(available, context)
        }
    }

    private fun automatic(participants: List<Character>, context: ReplyContext): List<Character> {
        val recent = context.history.takeLast(24)
        val userText = recent.lastOrNull { it.role == ChatRole.USER }?.text.orEmpty().lowercase()
        val userTerms = terms(userText)
        val lastReplyOffsets = mutableMapOf<String, Int>()
        recent.asReversed().forEachIndexed { offset, message ->
            if (message.role == ChatRole.ASSISTANT) {
                message.senderId?.let { lastReplyOffsets.putIfAbsent(it, offset) }
            }
        }
        val scored = participants.map { character ->
            val draft = character.draft
            val name = draft.name.trim().lowercase()
            val named = name.isNotEmpty() && name in userText
            val profileTerms = terms(listOf(draft.name, draft.status, draft.persona, draft.scenario).joinToString(" "))
            Candidate(character, named, userTerms.count { it in profileTerms }, lastReplyOffsets[character.id] ?: Int.MAX_VALUE)
        }.sortedWith(compareByDescending<Candidate> { it.named }.thenByDescending { it.overlap }.thenByDescending { it.offset })
        val namedCount = scored.count { it.named }
        val count = when {
            namedCount > 0 -> namedCount
            groupAddresses.any { it in userText } -> participants.size
            else -> scored.count { it.overlap > 0 }.coerceAtLeast(1)
        }
        return scored.take(count.coerceAtMost(3)).map { it.character }
    }

    private fun terms(text: String): Set<String> = buildSet {
        val match = word.matcher(text.lowercase())
        while (match.find()) {
            val chunk = match.group()
            add(chunk)
            var start = 0
            while (start < chunk.length) {
                val next = chunk.offsetByCodePoints(start, 1)
                if (next == chunk.length) break
                add(chunk.substring(start, chunk.offsetByCodePoints(next, 1)))
                start = next
            }
        }
    }

    private data class Candidate(val character: Character, val named: Boolean, val overlap: Int, val offset: Int)
}
