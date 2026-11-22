package com.everlyai.everly.data

internal enum class RelationshipStage { ACQUAINTED, FRIEND, CLOSE, BEST_FRIEND }
internal enum class RelationshipStatus { ACTIVE, PAUSED, ENDED }
internal enum class ConversationKind { DIRECT, GROUP }
internal enum class GroupReplyMode { AUTOMATIC, SELECTED, EVERYONE }
internal enum class ChatRole(val wire: String) { USER("user"), ASSISTANT("assistant") }
internal enum class MomentVisibility { EVERYONE, CLOSE_RELATIONSHIPS, PRIVATE_ONLY }
internal enum class ModelCapability(val wire: String) {
    CHAT("chat"), VISION("vision"), IMAGE_GENERATION("imageGeneration"),
    SPEECH_RECOGNITION("speechRecognition"), SPEECH_SYNTHESIS("speechSynthesis")
}

internal data class CharacterDraft(
    val name: String,
    val status: String = "",
    val persona: String = "",
    val scenario: String = "",
    val firstMessage: String = "",
    val exampleDialogue: String = "",
    val systemPrompt: String = "",
    val originalCard: String? = null,
)

internal data class Character(
    val id: String, val draft: CharacterDraft, val archived: Boolean,
    val stage: RelationshipStage, val relationship: RelationshipStatus,
) {
    val canReply: Boolean get() = !archived && relationship == RelationshipStatus.ACTIVE
}

internal data class Conversation(
    val id: String, val title: String, val kind: ConversationKind, val characterIds: List<String>,
    val pinned: Boolean, val updatedAt: Long, val preview: String,
    val replyMode: GroupReplyMode = GroupReplyMode.AUTOMATIC,
    val selectedResponderId: String? = null,
    val settingsRevision: Long = 0,
    val historyRevision: Long = 0,
)

internal data class GroupSettings(
    val title: String,
    val characterIds: List<String>,
    val replyMode: GroupReplyMode,
    val selectedResponderId: String?,
)

internal data class ReplyContext(val participants: List<Character>, val history: List<ChatMessage>)

internal class ConversationChanged : IllegalStateException()
internal class MessageAudienceChanged : IllegalStateException()
internal class ExcerptChanged : IllegalStateException()

internal data class ChatMessage(
    val id: String, val conversationId: String, val senderId: String?, val sender: String,
    val role: ChatRole, val text: String, val createdAt: Long, val kept: Boolean,
    val bodyRevision: Long = 0,
    val images: List<ChatImage> = emptyList(),
    val imagePrompt: String? = null,
    val imageSourceId: String? = null,
    val documents: List<ChatDocument> = emptyList(),
)

internal data class Moment(
    val id: String, val body: String, val visibility: MomentVisibility, val createdAt: Long,
    val liked: Boolean, val kept: Boolean,
)

internal data class ModelConfiguration(
    val capability: ModelCapability, val baseUrl: String, val model: String, val key: String, val enabled: Boolean,
)

internal data class LocalSnapshot(
    val characters: List<Character> = emptyList(),
    val conversations: List<Conversation> = emptyList(),
    val moments: List<Moment> = emptyList(),
    val keptMessages: List<ChatMessage> = emptyList(),
)
