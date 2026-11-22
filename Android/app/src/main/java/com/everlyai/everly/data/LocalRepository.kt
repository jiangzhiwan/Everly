package com.everlyai.everly.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

internal class LocalRepository(context: Context, databaseName: String = "everly.db") :
    SQLiteOpenHelper(context, databaseName, null, 7) {
    override fun onConfigure(db: SQLiteDatabase) {
        db.setForeignKeyConstraintsEnabled(true)
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE characters (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, status TEXT NOT NULL, persona TEXT NOT NULL,
                scenario TEXT NOT NULL, first_message TEXT NOT NULL, example_dialogue TEXT NOT NULL,
                system_prompt TEXT NOT NULL, original_card TEXT, archived INTEGER NOT NULL DEFAULT 0,
                stage TEXT NOT NULL DEFAULT 'ACQUAINTED', relationship TEXT NOT NULL DEFAULT 'ACTIVE',
                created_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE conversations (
                id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE participants (
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                character_id TEXT NOT NULL REFERENCES characters(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, PRIMARY KEY (conversation_id, character_id)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE messages (
                id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                sender_id TEXT, sender TEXT NOT NULL, role TEXT NOT NULL, body TEXT NOT NULL,
                created_at INTEGER NOT NULL, kept INTEGER NOT NULL DEFAULT 0
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX messages_by_conversation ON messages(conversation_id, created_at)")
        upgradeGroupChat(db)
        upgradeMessageHistory(db)
        addChatImages(db)
        addChatDocuments(db)
        addDocumentExtractionRevision(db)
        db.execSQL("""
            CREATE TABLE moments (
                id TEXT PRIMARY KEY, body TEXT NOT NULL, visibility TEXT NOT NULL, created_at INTEGER NOT NULL,
                liked INTEGER NOT NULL DEFAULT 0, kept INTEGER NOT NULL DEFAULT 0
            )
        """.trimIndent())
        addSearchIndexes(db)
        db.execSQL("""
            CREATE TABLE model_configurations (
                capability TEXT PRIMARY KEY, base_url TEXT NOT NULL, model TEXT NOT NULL,
                api_key TEXT NOT NULL, enabled INTEGER NOT NULL
            )
        """.trimIndent())
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        check(oldVersion in 1..6 && newVersion == 7) { "Missing Everly database migration from $oldVersion to $newVersion" }
        if (oldVersion == 1) upgradeGroupChat(db)
        if (oldVersion <= 2) upgradeMessageHistory(db)
        if (oldVersion <= 3) addSearchIndexes(db)
        if (oldVersion <= 4) addChatImages(db)
        if (oldVersion <= 5) addChatDocuments(db)
        addDocumentExtractionRevision(db)
    }

    private fun addDocumentExtractionRevision(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE chat_documents ADD COLUMN extraction_revision INTEGER NOT NULL DEFAULT 0")
    }

    private fun addChatDocuments(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE chat_documents (
                id TEXT PRIMARY KEY, message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, name TEXT NOT NULL, type TEXT NOT NULL, size INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'PENDING', unread_pages TEXT NOT NULL DEFAULT '',
                UNIQUE(message_id, position)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE chat_document_chunks (
                document_id TEXT NOT NULL REFERENCES chat_documents(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, bytes BLOB NOT NULL, PRIMARY KEY(document_id, position)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE chat_document_passages (
                document_id TEXT NOT NULL REFERENCES chat_documents(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, location TEXT NOT NULL, body TEXT NOT NULL,
                PRIMARY KEY(document_id, position)
            )
        """.trimIndent())
    }

    private fun addChatImages(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE messages ADD COLUMN image_prompt TEXT")
        db.execSQL("ALTER TABLE messages ADD COLUMN image_source_id TEXT REFERENCES messages(id) ON DELETE SET NULL")
        db.execSQL("CREATE INDEX messages_by_image_source ON messages(image_source_id)")
        db.execSQL("""
            CREATE TABLE chat_images (
                id TEXT PRIMARY KEY, message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, mime TEXT NOT NULL, size INTEGER NOT NULL, thumbnail BLOB NOT NULL,
                UNIQUE(message_id, position)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE chat_image_chunks (
                image_id TEXT NOT NULL REFERENCES chat_images(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, bytes BLOB NOT NULL, PRIMARY KEY(image_id, position)
            )
        """.trimIndent())
    }

    private fun addSearchIndexes(db: SQLiteDatabase) {
        db.execSQL("CREATE INDEX messages_by_date_id ON messages(created_at, id)")
        db.execSQL("CREATE INDEX saved_moments_by_date_id ON moments(kept, created_at, id)")
    }

    private fun upgradeMessageHistory(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE conversations ADD COLUMN history_revision INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE messages ADD COLUMN body_revision INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE messages ADD COLUMN replaces_message_id TEXT")
        db.execSQL("""
            CREATE TABLE chat_excerpt_links (
                message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
                source_message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                source_body_revision INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX excerpt_links_by_source ON chat_excerpt_links(source_message_id)")
    }

    private fun upgradeGroupChat(db: SQLiteDatabase) {
        db.execSQL("ALTER TABLE conversations ADD COLUMN reply_mode TEXT NOT NULL DEFAULT 'AUTOMATIC'")
        db.execSQL("ALTER TABLE conversations ADD COLUMN selected_responder_id TEXT")
        db.execSQL("ALTER TABLE conversations ADD COLUMN settings_revision INTEGER NOT NULL DEFAULT 0")
        db.execSQL("""
            CREATE TABLE group_message_audience (
                message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                character_id TEXT NOT NULL,
                PRIMARY KEY (message_id, character_id)
            )
        """.trimIndent())
        // Android v1 had no membership edits. Its saved roster is the audience of its old group messages.
        db.execSQL("""
            INSERT INTO group_message_audience(message_id, character_id)
            SELECT m.id, p.character_id FROM messages m
            JOIN conversations c ON c.id = m.conversation_id
            JOIN participants p ON p.conversation_id = c.id
            WHERE c.kind = 'GROUP'
        """.trimIndent())
    }

    suspend fun snapshot(): LocalSnapshot = transaction {
        val characters = read("SELECT * FROM characters ORDER BY created_at, rowid", map = Cursor::toCharacter)
        val participation = read(
            "SELECT conversation_id, character_id FROM participants ORDER BY position",
        ) { string("conversation_id") to string("character_id") }.groupBy({ it.first }, { it.second })
        val conversations = read("""
            SELECT c.*, (SELECT m.body FROM messages m WHERE m.conversation_id = c.id
                ORDER BY m.created_at DESC, m.rowid DESC LIMIT 1) AS preview
            FROM conversations c ORDER BY pinned DESC, updated_at DESC, rowid DESC
        """.trimIndent()) {
            toConversation(participation[string("id")].orEmpty(), nullable("preview").orEmpty())
        }
        LocalSnapshot(
            characters, conversations,
            read("SELECT * FROM moments ORDER BY created_at DESC, rowid DESC") {
                Moment(string("id"), string("body"), MomentVisibility.valueOf(string("visibility")),
                    long("created_at"), boolean("liked"), boolean("kept"))
            },
            withAttachments(read("SELECT * FROM messages WHERE kept = 1 ORDER BY created_at DESC, rowid DESC", map = Cursor::toMessage)),
        )
    }

    suspend fun addCharacter(draft: CharacterDraft): String = transaction {
        val normalized = draft.copy(name = draft.name.trim())
        require(normalized.name.length in 1..100)
        val id = id()
        insertOrThrow("characters", null, values(
            "id" to id, "name" to normalized.name, "status" to normalized.status, "persona" to normalized.persona,
            "scenario" to normalized.scenario, "first_message" to normalized.firstMessage,
            "example_dialogue" to normalized.exampleDialogue, "system_prompt" to normalized.systemPrompt,
            "original_card" to normalized.originalCard,
            "created_at" to System.currentTimeMillis(),
        ))
        id
    }

    suspend fun archiveCharacter(id: String, archived: Boolean) = updateFlag("characters", id, "archived", archived)

    suspend fun relationship(id: String, status: RelationshipStatus) = transaction {
        update("characters", values("relationship" to status.name), "id = ?", arrayOf(id))
    }

    suspend fun addConversation(title: String, selectedIds: List<String>): String = transaction {
        val ids = selectedIds.distinct()
        require(ids.size in 1..8)
        val selected = ids.map { characterId ->
            read("SELECT * FROM characters WHERE id = ? AND archived = 0 AND relationship = 'ACTIVE'",
                arrayOf(characterId), Cursor::toCharacter).singleOrNull() ?: error("Character unavailable")
        }
        val kind = if (ids.size == 1) ConversationKind.DIRECT else ConversationKind.GROUP
        val now = System.currentTimeMillis()
        val id = id()
        val name = title.trim().ifEmpty { selected.joinToString(", ") { it.draft.name } }
        insertOrThrow("conversations", null, values("id" to id, "title" to name, "kind" to kind.name, "updated_at" to now))
        ids.forEachIndexed { index, character ->
            insertOrThrow("participants", null, values("conversation_id" to id, "character_id" to character, "position" to index))
        }
        if (kind == ConversationKind.DIRECT) {
            val character = selected.single()
            if (character.draft.firstMessage.isNotBlank()) {
                insertMessage(id, character.id, character.draft.name, ChatRole.ASSISTANT, character.draft.firstMessage, now)
            }
        }
        id
    }

    suspend fun historyPage(conversation: Conversation, before: MessageCursor? = null): MessagePage = transaction {
        validateConversation(conversation)
        val rows = historyRows(conversation.id, before, newer = false, limit = 51)
        val page = rows.take(50)
        MessagePage(withAttachments(page.asReversed().map { it.first }), page.lastOrNull()?.second.takeIf { rows.size > page.size })
    }

    suspend fun focusedHistory(
        conversationId: String, messageId: String, bodyRevision: Long, requireKept: Boolean = false,
    ): FocusedHistory? = transaction {
        val keptFilter = if (requireKept) "AND kept = 1" else ""
        val row = read("""
            SELECT *, rowid AS message_position FROM messages WHERE id = ? AND conversation_id = ? AND body_revision = ?
            $keptFilter
        """.trimIndent(), arrayOf(messageId, conversationId, bodyRevision.toString()), Cursor::toHistoryRow).singleOrNull()
            ?: return@transaction null
        val members = read("SELECT character_id FROM participants WHERE conversation_id = ? ORDER BY position", arrayOf(conversationId)) {
            string("character_id")
        }
        val conversation = read("SELECT * FROM conversations WHERE id = ?", arrayOf(conversationId)) {
            toConversation(members)
        }.singleOrNull() ?: return@transaction null
        val older = historyRows(conversationId, row.second, newer = false, limit = 24).asReversed().map { it.first }
        val newer = historyRows(conversationId, row.second, newer = true, limit = 24).map { it.first }
        FocusedHistory(conversation, messageId, withAttachments(older + row.first + newer))
    }

    suspend fun searchVisibleContent(
        query: SearchQuery, cursor: SearchCursor, localAuthor: String,
    ): SearchPage = withContext(Dispatchers.IO) {
        val needle = searchText(query.text.trim().take(SearchQuery.MAX_LENGTH))
        val range = query.dateRange(ZoneId.systemDefault())
        var next = cursor
        repeat(3) {
            ensureActive()
            val page = transaction {
                val (messages, messageStream) = searchStream(SearchKind.MESSAGE, query, range, next.messages, localAuthor)
                val (moments, momentStream) = searchStream(SearchKind.SAVED_MOMENT, query, range, next.moments, localAuthor)
                val hits = (messages + moments).filter { query.matches(it, needle) }.sortedWith(
                    compareByDescending<SearchHit> { it.createdAt }.thenByDescending { it.id },
                )
                SearchPage(hits, SearchCursor(messageStream, momentStream))
            }
            if (page.hits.isNotEmpty() || !page.next.hasMore) return@withContext page
            next = page.next
        }
        SearchPage(emptyList(), next)
    }

    suspend fun isSearchHitCurrent(hit: SearchHit, localAuthor: String): Boolean = withContext(Dispatchers.IO) {
        val rows = when (hit.kind) {
            SearchKind.MESSAGE -> readableDatabase.read("""
                $SEARCH_MESSAGES WHERE m.id = ? AND m.conversation_id = ?
            """.trimIndent(), arrayOf(hit.id, hit.conversationId.orEmpty()), Cursor::toMessageHit)
            SearchKind.IMAGE -> readableDatabase.read("""
                SELECT m.id AS hit_id, m.conversation_id, c.title, m.sender, m.body, m.created_at, m.body_revision,
                    a.id AS image_id, a.mime, a.size
                FROM messages m JOIN conversations c ON c.id = m.conversation_id JOIN chat_images a ON a.message_id = m.id
                WHERE m.id = ? AND m.conversation_id = ? AND a.id = ?
            """.trimIndent(), arrayOf(hit.id, hit.conversationId.orEmpty(), hit.image?.id.orEmpty())) {
                toMessageHit().copy(kind = SearchKind.IMAGE, image = toImage("image_id"))
            }
            SearchKind.DOCUMENT -> readableDatabase.read("""
                SELECT m.id AS hit_id, m.conversation_id, c.title, m.sender, m.body, m.created_at, m.body_revision,
                    d.id AS document_id, d.name
                FROM messages m JOIN conversations c ON c.id = m.conversation_id JOIN chat_documents d ON d.message_id = m.id
                WHERE m.id = ? AND m.conversation_id = ? AND d.id = ?
            """.trimIndent(), arrayOf(hit.id, hit.conversationId.orEmpty(), hit.documentId.orEmpty())) {
                toMessageHit().copy(kind = SearchKind.DOCUMENT, text = string("name"), documentId = string("document_id"))
            }
            SearchKind.SAVED_MOMENT -> readableDatabase.read("""
                $SEARCH_MOMENTS AND id = ?
            """.trimIndent(), arrayOf(hit.id)) { toMomentHit(localAuthor) }
        }
        rows.singleOrNull() == hit
    }

    suspend fun saveGroupSettings(conversation: Conversation, settings: GroupSettings): Conversation = transaction {
        check(conversation.kind == ConversationKind.GROUP)
        require(settings.title.isNotBlank())
        require(settings.characterIds.size >= 2 && settings.characterIds.distinct() == settings.characterIds)
        require(settings.replyMode != GroupReplyMode.SELECTED || settings.selectedResponderId in settings.characterIds)
        validateConversation(conversation)
        val available = read("SELECT id FROM characters WHERE archived = 0") { string("id") }.toSet()
        require(settings.characterIds.all { it in available })
        val updated = conversation.copy(
            title = settings.title.trim(),
            characterIds = settings.characterIds,
            replyMode = settings.replyMode,
            selectedResponderId = settings.selectedResponderId.takeIf { settings.replyMode == GroupReplyMode.SELECTED },
            settingsRevision = conversation.settingsRevision + 1,
            updatedAt = System.currentTimeMillis(),
        )
        update("conversations", values(
            "title" to updated.title, "reply_mode" to updated.replyMode.name,
            "selected_responder_id" to updated.selectedResponderId, "settings_revision" to updated.settingsRevision,
            "updated_at" to updated.updatedAt,
        ), "id = ?", arrayOf(conversation.id))
        delete("participants", "conversation_id = ?", arrayOf(conversation.id))
        settings.characterIds.forEachIndexed { position, characterId ->
            insertOrThrow("participants", null, values(
                "conversation_id" to conversation.id, "character_id" to characterId, "position" to position,
            ))
        }
        updated
    }

    suspend fun replyContext(conversation: Conversation, responderId: String? = null): ReplyContext = transaction {
        validateConversation(conversation)
        val characters = read("""
            SELECT c.* FROM participants p JOIN characters c ON c.id = p.character_id
            WHERE p.conversation_id = ? ORDER BY p.position
        """.trimIndent(), arrayOf(conversation.id), Cursor::toCharacter)
        if (responderId != null && characters.none { it.id == responderId && it.canReply }) throw ConversationChanged()
        val audienceFilter = conversation.audienceFilter()
        val history = read("""
            SELECT m.* FROM messages m WHERE m.conversation_id = ? $audienceFilter
            ORDER BY m.created_at DESC, m.rowid DESC LIMIT 40
        """.trimIndent(), arrayOf(conversation.id), Cursor::toMessage).asReversed()
        ReplyContext(characters, withAttachments(history))
    }

    suspend fun addMessage(
        conversation: Conversation, senderId: String?, sender: String, role: ChatRole, text: String,
        replacesMessageId: String? = null,
        images: List<PendingChatImage> = emptyList(), imagePrompt: String? = null, imageSourceId: String? = null,
        documents: List<PendingChatDocument> = emptyList(),
    ): String = transaction {
        require(text.isNotBlank() || images.isNotEmpty() || documents.isNotEmpty())
        require(images.size <= MAX_CHAT_IMAGES && documents.size <= MAX_CHAT_DOCUMENTS)
        require(documents.isEmpty() || (role == ChatRole.USER && images.isEmpty() && imagePrompt == null))
        validateConversation(conversation)
        if (senderId != null) validateResponder(conversation.id, senderId)
        if (imageSourceId != null) {
            val (source) = messageBoundary(conversation, imageSourceId)
            check(source.role == ChatRole.USER && source.imagePrompt != null)
        }
        val messageId = recordMessage(conversation.id, conversation.kind, senderId, sender, role, text,
            replacesMessageId = replacesMessageId, imagePrompt = imagePrompt, imageSourceId = imageSourceId)
        images.forEachIndexed { position, pending -> storeImage(messageId, position, pending) }
        documents.forEachIndexed { position, pending -> storeDocument(messageId, position, pending) }
        messageId
    }

    suspend fun editMessage(conversation: Conversation, messageId: String, text: String): Conversation = transaction {
        validateConversation(conversation)
        val (message, rowId) = messageBoundary(conversation, messageId)
        check(message.role == ChatRole.USER && message.senderId == null)
        require(text.isNotBlank() || documentsForMessages(listOf(messageId)).containsKey(messageId))
        deleteLaterMessages(conversation.id, message.createdAt, rowId)
        update("messages", values("body" to text, "body_revision" to message.bodyRevision + 1, "kept" to false, "image_prompt" to null),
            "id = ?", arrayOf(message.id))
        delete("chat_excerpt_links", "message_id = ? OR source_message_id = ?", arrayOf(message.id, message.id))
        advanceHistory(conversation)
    }

    suspend fun regenerateMessage(conversation: Conversation, messageId: String): Conversation = transaction {
        validateConversation(conversation)
        val (message, rowId) = messageBoundary(conversation, messageId)
        check(message.role == ChatRole.ASSISTANT)
        validateResponder(conversation.id, checkNotNull(message.senderId))
        message.imageSourceId?.let { sourceId ->
            val (source) = messageBoundary(conversation, sourceId)
            check(source.imagePrompt != null)
        }
        deleteLaterMessages(conversation.id, message.createdAt, rowId)
        delete("messages", "id = ?", arrayOf(message.id))
        advanceHistory(conversation)
    }

    suspend fun imagePrompt(conversation: Conversation, sourceId: String): String = transaction {
        validateConversation(conversation)
        val (message) = messageBoundary(conversation, sourceId)
        check(message.role == ChatRole.USER)
        checkNotNull(message.imagePrompt)
    }

    suspend fun deleteMessage(conversation: Conversation, messageId: String): Conversation = transaction {
        validateConversation(conversation)
        check(delete("messages", "conversation_id = ? AND id = ?", arrayOf(conversation.id, messageId)) == 1)
        advanceHistory(conversation)
    }

    suspend fun clearMessages(conversation: Conversation): Conversation = transaction {
        validateConversation(conversation)
        delete("messages", "conversation_id = ?", arrayOf(conversation.id))
        advanceHistory(conversation)
    }

    suspend fun imageThumbnail(imageId: String): ByteArray? = withContext(Dispatchers.IO) {
        readableDatabase.read("SELECT thumbnail FROM chat_images WHERE id = ?", arrayOf(imageId)) { getBlob(0) }.singleOrNull()
    }

    suspend fun imageBytes(image: ChatImage): ByteArray = withContext(Dispatchers.IO) {
        if (image.size !in 1..MAX_IMAGE_BYTES) throw IOException("Invalid image size")
        val output = ByteArrayOutputStream(image.size)
        readableDatabase.rawQuery(
            "SELECT bytes FROM chat_image_chunks WHERE image_id = ? ORDER BY position", arrayOf(image.id),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                ensureActive()
                val chunk = cursor.getBlob(0)
                if (output.size() + chunk.size > image.size) throw IOException("Invalid image size")
                output.write(chunk)
            }
        }
        if (output.size() != image.size) throw IOException("Image unavailable")
        output.toByteArray()
    }

    suspend fun copyDocument(document: ChatDocument, openOutput: () -> OutputStream) = withContext(Dispatchers.IO) {
        if (document.size !in 1..MAX_DOCUMENT_BYTES) throw IOException("Invalid document size")
        val db = readableDatabase
        db.rawQuery(
            "SELECT bytes FROM chat_document_chunks WHERE document_id = ? ORDER BY position", arrayOf(document.id),
        ).use { cursor ->
            if (!cursor.moveToFirst()) throw IOException("Document unavailable")
            openOutput().use { output ->
                var size = 0
                do {
                    ensureActive()
                    val chunk = cursor.getBlob(0)
                    size += chunk.size
                    if (size > document.size) throw IOException("Invalid document size")
                    output.write(chunk)
                } while (cursor.moveToNext())
                if (size != document.size) throw IOException("Document unavailable")
            }
        }
    }

    suspend fun documentPreview(documentId: String): List<DocumentPassage> = withContext(Dispatchers.IO) {
        readableDatabase.read("""
            SELECT location, body FROM chat_document_passages WHERE document_id = ?
            ORDER BY position LIMIT 16
        """.trimIndent(), arrayOf(documentId)) {
            DocumentPassage(string("location"), string("body"))
        }
    }

    suspend fun documentExtraction(document: ChatDocument): DocumentExtraction? = transaction {
        val pages = read("""
            SELECT unread_pages FROM chat_documents WHERE id = ? AND extraction_revision = ?
        """.trimIndent(), arrayOf(document.id, document.extractionRevision.toString())) {
            string("unread_pages").split(',').mapNotNull(String::toIntOrNull)
        }.singleOrNull() ?: return@transaction null
        val passages = read("""
            SELECT location, body FROM chat_document_passages WHERE document_id = ? ORDER BY position
        """.trimIndent(), arrayOf(document.id)) {
            DocumentPassage(string("location"), string("body"))
        }
        DocumentExtraction(passages, pages)
    }

    suspend fun saveDocumentExtraction(document: ChatDocument, result: DocumentExtraction?) = transaction {
        val status = when {
            result == null -> DocumentStatus.FAILED
            result.passages.isEmpty() && result.unreadPages.isEmpty() -> DocumentStatus.FAILED
            result.passages.isEmpty() -> DocumentStatus.UNREAD
            result.unreadPages.isNotEmpty() -> DocumentStatus.PARTIAL
            else -> DocumentStatus.READY
        }
        val updated = update("chat_documents",
            values("status" to status.name, "unread_pages" to result?.unreadPages.orEmpty().joinToString(","),
                "extraction_revision" to document.extractionRevision + 1),
            "id = ? AND extraction_revision = ?", arrayOf(document.id, document.extractionRevision.toString()))
        if (updated == 0) return@transaction
        delete("chat_document_passages", "document_id = ?", arrayOf(document.id))
        result?.passages?.forEachIndexed { index, passage ->
            insertOrThrow("chat_document_passages", null, values(
                "document_id" to document.id, "position" to index, "location" to passage.location, "body" to passage.text))
        }
    }

    suspend fun documentContext(conversation: Conversation, history: List<ChatMessage>): String = transaction {
        validateConversation(conversation)
        val request = history.lastOrNull { it.role == ChatRole.USER } ?: return@transaction ""
        val ids = history.asReversed().flatMap { it.documents }.take(8).map { it.id }
        if (ids.isEmpty()) return@transaction ""
        val placeholders = ids.joinToString(",") { "?" }
        val documents = read("""
            SELECT d.* FROM chat_documents d JOIN messages m ON m.id = d.message_id
            WHERE m.conversation_id = ? AND d.id IN ($placeholders) ${conversation.audienceFilter()}
            ORDER BY m.created_at DESC, m.rowid DESC, d.position
        """.trimIndent(), (listOf(conversation.id) + ids).toTypedArray()) {
            toDocument() to string("unread_pages")
        }
        buildDocumentContext(request.text, documents) { documentId, visit ->
            rawQuery("""
                SELECT location, body FROM chat_document_passages WHERE document_id = ? ORDER BY position
            """.trimIndent(), arrayOf(documentId)).use { cursor ->
                while (cursor.moveToNext()) visit(DocumentPassage(cursor.getString(0), cursor.getString(1)))
            }
        }
    }

    suspend fun prepareExcerpt(conversationId: String, messageId: String): ChatExcerptDraft = transaction {
        ChatExcerptDraft(id(), excerptSource(conversationId, messageId), excerptDestinations())
    }

    suspend fun publishExcerpt(
        draft: ChatExcerptDraft, destination: ExcerptDestination, excerpt: String, sender: String, attribution: String,
    ) = transaction {
        val original = excerptSource(draft.source.conversationId, draft.source.id)
        if (original.bodyRevision != draft.source.bodyRevision || original.text != draft.source.text ||
            original.sender != draft.source.sender || destination !in draft.destinations ||
            excerptDestinations(destination.id).singleOrNull() != destination
        ) throw ExcerptChanged()
        val text = draft.excerpt(excerpt) ?: throw ExcerptChanged()
        recordMessage(destination.id, ConversationKind.GROUP, null, sender, ChatRole.USER, "$attribution\n$text", draft.id)
        insertOrThrow("chat_excerpt_links", null, values(
            "message_id" to draft.id, "source_message_id" to original.id, "source_body_revision" to original.bodyRevision,
        ))
    }

    private fun SQLiteDatabase.messageBoundary(conversation: Conversation, messageId: String): Pair<ChatMessage, Long> =
        read("""
            SELECT m.*, m.rowid AS message_position FROM messages m WHERE m.conversation_id = ? AND m.id = ?
            ${conversation.audienceFilter()}
        """.trimIndent(), arrayOf(conversation.id, messageId)) {
            toMessage() to long("message_position")
        }.singleOrNull() ?: throw MessageAudienceChanged()

    private fun SQLiteDatabase.deleteLaterMessages(conversationId: String, createdAt: Long, rowId: Long) {
        val time = createdAt.toString()
        delete("messages", "conversation_id = ? AND (created_at > ? OR (created_at = ? AND rowid > ?))",
            arrayOf(conversationId, time, time, rowId.toString()))
    }

    private fun SQLiteDatabase.advanceHistory(conversation: Conversation): Conversation {
        val updated = conversation.copy(historyRevision = conversation.historyRevision + 1, updatedAt = System.currentTimeMillis())
        update("conversations", values("history_revision" to updated.historyRevision, "updated_at" to updated.updatedAt),
            "id = ?", arrayOf(conversation.id))
        return updated
    }

    private fun SQLiteDatabase.excerptSource(conversationId: String, messageId: String): ChatMessage = read("""
        SELECT m.* FROM messages m JOIN conversations c ON c.id = m.conversation_id
        JOIN participants p ON p.conversation_id = c.id AND p.position = 0
        WHERE c.id = ? AND c.kind = 'DIRECT' AND m.id = ?
          AND (SELECT COUNT(*) FROM participants WHERE conversation_id = c.id) = 1
          AND NOT EXISTS (SELECT 1 FROM chat_images WHERE message_id = m.id)
          AND NOT EXISTS (SELECT 1 FROM chat_documents WHERE message_id = m.id)
          AND ((m.role = 'USER' AND m.sender_id IS NULL) OR (m.role = 'ASSISTANT' AND m.sender_id = p.character_id))
    """.trimIndent(), arrayOf(conversationId, messageId), Cursor::toMessage)
        .singleOrNull()?.takeIf { it.text.isNotBlank() } ?: throw ExcerptChanged()

    private fun SQLiteDatabase.excerptDestinations(groupId: String? = null): List<ExcerptDestination> {
        val groupFilter = if (groupId == null) "" else "AND c.id = ?"
        return read("""
            SELECT c.id, c.title, p.character_id, ch.name FROM conversations c
            JOIN participants p ON p.conversation_id = c.id JOIN characters ch ON ch.id = p.character_id
            WHERE c.kind = 'GROUP' $groupFilter AND NOT EXISTS (
                SELECT 1 FROM participants member JOIN characters character ON character.id = member.character_id
                WHERE member.conversation_id = c.id AND character.archived = 1
            )
            ORDER BY c.updated_at DESC, c.id, p.position
        """.trimIndent(), groupId?.let { arrayOf(it) }) {
            Triple(string("id"), string("title"), ExcerptMember(string("character_id"), string("name")))
        }.groupBy { it.first }.mapNotNull { (id, rows) ->
            if (rows.size < 2) null else ExcerptDestination(id, rows.first().second, rows.map { it.third })
        }
    }

    private fun SQLiteDatabase.validateResponder(conversationId: String, senderId: String) {
        val active = read("""
            SELECT c.id FROM characters c JOIN participants p ON p.character_id = c.id
            WHERE p.conversation_id = ? AND c.id = ? AND c.archived = 0 AND c.relationship = 'ACTIVE'
        """.trimIndent(), arrayOf(conversationId, senderId)) { string("id") }
        if (active.isEmpty()) throw ConversationChanged()
    }

    private fun SQLiteDatabase.recordMessage(
        conversationId: String, kind: ConversationKind, senderId: String?, sender: String, role: ChatRole, text: String,
        messageId: String = id(), replacesMessageId: String? = null,
        imagePrompt: String? = null, imageSourceId: String? = null,
    ): String {
        val now = System.currentTimeMillis()
        insertMessage(conversationId, senderId, sender, role, text, now, messageId, replacesMessageId, imagePrompt, imageSourceId)
        if (kind == ConversationKind.GROUP) {
            execSQL("""
                INSERT INTO group_message_audience(message_id, character_id)
                SELECT ?, character_id FROM participants WHERE conversation_id = ?
            """.trimIndent(), arrayOf(messageId, conversationId))
        }
        update("conversations", values("updated_at" to now), "id = ?", arrayOf(conversationId))
        return messageId
    }

    private fun SQLiteDatabase.validateConversation(conversation: Conversation) {
        val revisions = read("SELECT settings_revision, history_revision FROM conversations WHERE id = ?", arrayOf(conversation.id)) {
            long("settings_revision") to long("history_revision")
        }.singleOrNull()
        if (revisions != (conversation.settingsRevision to conversation.historyRevision)) throw ConversationChanged()
    }

    suspend fun keepMessage(message: ChatMessage, kept: Boolean): Boolean = transaction {
        update("messages", values("kept" to kept), "id = ? AND body_revision = ?",
            arrayOf(message.id, message.bodyRevision.toString())) == 1
    }
    suspend fun pinConversation(id: String, pinned: Boolean) = updateFlag("conversations", id, "pinned", pinned)
    suspend fun deleteConversation(id: String) = transaction { delete("conversations", "id = ?", arrayOf(id)) }

    suspend fun addMoment(body: String, visibility: MomentVisibility) = transaction {
        val text = body.trim()
        require(text.length in 1..4000)
        insertOrThrow("moments", null, values(
            "id" to id(), "body" to text, "visibility" to visibility.name, "created_at" to System.currentTimeMillis(),
        ))
    }

    suspend fun keepMoment(id: String, kept: Boolean) = updateFlag("moments", id, "kept", kept)
    suspend fun likeMoment(id: String, liked: Boolean) = updateFlag("moments", id, "liked", liked)
    suspend fun deleteMoment(id: String) = transaction { delete("moments", "id = ?", arrayOf(id)) }

    suspend fun configuration(capability: ModelCapability): ModelConfiguration? = withContext(Dispatchers.IO) {
        readableDatabase.read("SELECT * FROM model_configurations WHERE capability = ?", arrayOf(capability.wire)) {
            ModelConfiguration(capability, string("base_url"), string("model"), string("api_key"), boolean("enabled"))
        }.singleOrNull()
    }

    suspend fun saveConfiguration(configuration: ModelConfiguration) = transaction {
        insertWithOnConflict("model_configurations", null, values(
            "capability" to configuration.capability.wire, "base_url" to configuration.baseUrl,
            "model" to configuration.model, "api_key" to configuration.key, "enabled" to configuration.enabled,
        ), SQLiteDatabase.CONFLICT_REPLACE)
    }

    private suspend fun updateFlag(table: String, id: String, field: String, value: Boolean) = transaction {
        update(table, values(field to value), "id = ?", arrayOf(id))
    }

    private suspend fun <T> transaction(block: SQLiteDatabase.() -> T): T = withContext(Dispatchers.IO) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val result = db.block()
            db.setTransactionSuccessful()
            result
        } finally {
            db.endTransaction()
        }
    }
}

private fun SQLiteDatabase.storeImage(messageId: String, position: Int, pending: PendingChatImage) {
    val image = pending.image
    insertOrThrow("chat_images", null, values("id" to image.id, "message_id" to messageId,
        "position" to position, "mime" to image.mime, "size" to image.size, "thumbnail" to pending.thumbnail))
    storeAttachmentChunks("chat_image_chunks", "image_id", image.id, pending.file, image.size)
}

private fun SQLiteDatabase.storeDocument(messageId: String, position: Int, pending: PendingChatDocument) {
    val document = pending.document
    require(document.size in 1..MAX_DOCUMENT_BYTES)
    insertOrThrow("chat_documents", null, values("id" to document.id, "message_id" to messageId,
        "position" to position, "name" to document.name, "size" to document.size, "type" to document.type.name))
    storeAttachmentChunks("chat_document_chunks", "document_id", document.id, pending.file, document.size)
}

private fun SQLiteDatabase.storeAttachmentChunks(table: String, column: String, id: String, file: File, size: Int) {
    // Keep each row small enough for Android's CursorWindow.
    file.inputStream().use { input ->
        val buffer = ByteArray(256 * 1024)
        var chunk = 0
        var total = 0
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            total += count
            check(total <= size)
            insertOrThrow(table, null, values(column to id,
                "position" to chunk++, "bytes" to buffer.copyOf(count)))
        }
        check(total == size)
    }
}

private fun SQLiteDatabase.withAttachments(messages: List<ChatMessage>): List<ChatMessage> {
    if (messages.isEmpty()) return messages
    val ids = messages.map { it.id }
    val photos = imagesForMessages(ids)
    val documents = documentsForMessages(ids)
    return messages.map { message ->
        if (message.id !in photos && message.id !in documents) message
        else message.copy(images = photos[message.id].orEmpty(), documents = documents[message.id].orEmpty())
    }
}

private fun SQLiteDatabase.documentsForMessages(ids: List<String>): Map<String, List<ChatDocument>> =
    ids.chunked(200).flatMap { batch ->
        val placeholders = batch.joinToString(",") { "?" }
        read("SELECT * FROM chat_documents WHERE message_id IN ($placeholders) ORDER BY position", batch.toTypedArray()) {
            string("message_id") to toDocument()
        }
    }.groupBy({ it.first }, { it.second })

private fun Cursor.toDocument() = ChatDocument(string("id"), string("name"), long("size").toInt(),
    DocumentType.valueOf(string("type")), DocumentStatus.valueOf(string("status")), long("extraction_revision"))

private fun SQLiteDatabase.imagesForMessages(ids: List<String>): Map<String, List<ChatImage>> =
    ids.chunked(200).flatMap { batch ->
        val placeholders = batch.joinToString(",") { "?" }
        read("SELECT id, message_id, mime, size FROM chat_images WHERE message_id IN ($placeholders) ORDER BY position",
            batch.toTypedArray()) {
            string("message_id") to toImage("id")
        }
    }.groupBy({ it.first }, { it.second })

private fun Cursor.toImage(idColumn: String) = ChatImage(string(idColumn), string("mime"), getInt(getColumnIndexOrThrow("size")))

private const val SEARCH_MESSAGES = """
    SELECT m.id AS hit_id, m.conversation_id, c.title, m.sender, m.body, m.created_at, m.body_revision
    FROM messages m JOIN conversations c ON c.id = m.conversation_id
"""

private const val SEARCH_MOMENTS = """
    SELECT id AS hit_id, body, created_at FROM moments WHERE kept = 1
"""

private fun SQLiteDatabase.searchStream(
    kind: SearchKind, query: SearchQuery, range: Pair<Long, Long>, stream: SearchStream, localAuthor: String,
): Pair<List<SearchHit>, SearchStream> {
    val attachments = query.kind == SearchKind.IMAGE || query.kind == SearchKind.DOCUMENT
    val matchesStream = query.kind == null || query.kind == kind || (kind == SearchKind.MESSAGE && attachments)
    if (stream.exhausted || !matchesStream ||
        (kind == SearchKind.MESSAGE && query.field == SearchField.EVENT)
    ) return emptyList<SearchHit>() to SearchStream(exhausted = true)

    val isMessage = kind == SearchKind.MESSAGE
    val dateColumn = if (isMessage) "m.created_at" else "created_at"
    val idColumn = if (isMessage) "m.id" else "id"
    val from = if (isMessage) "$SEARCH_MESSAGES WHERE" else "$SEARCH_MOMENTS AND"
    val attachmentFilter = when (query.kind) {
        SearchKind.IMAGE -> "AND EXISTS (SELECT 1 FROM chat_images WHERE message_id = m.id)"
        SearchKind.DOCUMENT -> "AND EXISTS (SELECT 1 FROM chat_documents WHERE message_id = m.id)"
        else -> ""
    }
    val cursor = stream.after
    val boundary = if (cursor == null) "" else
        "AND ($dateColumn < ? OR ($dateColumn = ? AND $idColumn < ?))"
    val args = arrayOf(range.first.toString(), range.second.toString()) + (cursor?.let {
        arrayOf(it.createdAt.toString(), it.createdAt.toString(), it.id)
    } ?: emptyArray())
    val batchSize = 48
    val rows = read("""
        $from $dateColumn >= ? AND $dateColumn < ? $boundary $attachmentFilter
        ORDER BY $dateColumn DESC, $idColumn DESC LIMIT ${batchSize + 1}
    """.trimIndent(), args) { if (isMessage) toMessageHit() else toMomentHit(localAuthor) }
    val batch = rows.take(batchSize)
    val next = if (rows.size > batchSize) {
        val last = batch.last()
        SearchStream(after = SearchPosition(last.createdAt, last.id))
    } else SearchStream(exhausted = true)
    val text = if (attachments) emptyList() else batch.filter { it.text.isNotBlank() }
    if (!isMessage || query.kind == SearchKind.MESSAGE) return text to next
    val ids = batch.map { it.id }
    val photos = if (query.kind != SearchKind.DOCUMENT) imagesForMessages(ids) else emptyMap()
    val files = if (query.kind != SearchKind.IMAGE) documentsForMessages(ids) else emptyMap()
    val images = batch.flatMap { row -> photos[row.id].orEmpty().map { row.copy(kind = SearchKind.IMAGE, image = it) } }
    val documents = batch.flatMap { row ->
        files[row.id].orEmpty().map { row.copy(kind = SearchKind.DOCUMENT, text = it.name, documentId = it.id) }
    }
    return (text + images + documents) to next
}

private fun Cursor.toMessageHit() = SearchHit(SearchKind.MESSAGE, string("hit_id"), string("conversation_id"),
    string("title"), string("sender"), string("body").trim(), long("created_at"), long("body_revision"))

private fun Cursor.toMomentHit(author: String) = SearchHit(SearchKind.SAVED_MOMENT, string("hit_id"), null,
    "", author, string("body").trim(), long("created_at"), 0)

private fun SQLiteDatabase.historyRows(
    conversationId: String, cursor: MessageCursor?, newer: Boolean, limit: Int,
): List<Pair<ChatMessage, MessageCursor>> {
    val direction = if (newer) "ASC" else "DESC"
    val operator = if (newer) ">" else "<"
    val boundary = if (cursor == null) "" else "AND (created_at $operator ? OR (created_at = ? AND rowid $operator ?))"
    val args = arrayOf(conversationId) + (cursor?.let {
        arrayOf(it.createdAt.toString(), it.createdAt.toString(), it.rowId.toString())
    } ?: emptyArray())
    return read("""
        SELECT *, rowid AS message_position FROM messages WHERE conversation_id = ? $boundary
        ORDER BY created_at $direction, rowid $direction LIMIT $limit
    """.trimIndent(), args, Cursor::toHistoryRow)
}

private fun Cursor.toHistoryRow(): Pair<ChatMessage, MessageCursor> =
    toMessage() to MessageCursor(long("created_at"), long("message_position"))

private fun Cursor.toConversation(characterIds: List<String>, preview: String = "") = Conversation(
    string("id"), string("title"), ConversationKind.valueOf(string("kind")), characterIds,
    boolean("pinned"), long("updated_at"), preview, GroupReplyMode.valueOf(string("reply_mode")),
    nullable("selected_responder_id"), long("settings_revision"), long("history_revision"),
)

private fun SQLiteDatabase.insertMessage(
    conversationId: String, senderId: String?, sender: String, role: ChatRole, body: String, now: Long,
    messageId: String = id(), replacesMessageId: String? = null,
    imagePrompt: String? = null, imageSourceId: String? = null,
): String {
    insertOrThrow("messages", null, values(
        "id" to messageId, "conversation_id" to conversationId, "sender_id" to senderId, "sender" to sender,
        "role" to role.name, "body" to body, "created_at" to now, "replaces_message_id" to replacesMessageId,
        "image_prompt" to imagePrompt, "image_source_id" to imageSourceId,
    ))
    return messageId
}

private fun Conversation.audienceFilter(): String = if (kind == ConversationKind.GROUP) """
    AND NOT EXISTS (
        SELECT 1 FROM participants p WHERE p.conversation_id = m.conversation_id
        AND NOT EXISTS (
            SELECT 1 FROM group_message_audience a
            WHERE a.message_id = m.id AND a.character_id = p.character_id
        )
    )
""".trimIndent() else ""

private fun id() = UUID.randomUUID().toString()

private fun Cursor.toCharacter() = Character(
    string("id"), CharacterDraft(
        string("name"), string("status"), string("persona"), string("scenario"),
        string("first_message"), string("example_dialogue"), string("system_prompt"), nullable("original_card"),
    ), boolean("archived"), RelationshipStage.valueOf(string("stage")), RelationshipStatus.valueOf(string("relationship")),
)

private fun Cursor.toMessage() = ChatMessage(
    string("id"), string("conversation_id"), nullable("sender_id"), string("sender"),
    ChatRole.valueOf(string("role")), string("body"), long("created_at"), boolean("kept"), long("body_revision"),
    imagePrompt = nullable("image_prompt"), imageSourceId = nullable("image_source_id"),
)

private fun Cursor.string(column: String): String = getString(getColumnIndexOrThrow(column))
private fun Cursor.nullable(column: String): String? = getString(getColumnIndexOrThrow(column))
private fun Cursor.long(column: String): Long = getLong(getColumnIndexOrThrow(column))
private fun Cursor.boolean(column: String): Boolean = long(column) != 0L

private fun <T> SQLiteDatabase.read(sql: String, args: Array<String>? = null, map: Cursor.() -> T): List<T> =
    rawQuery(sql, args).use { cursor ->
        buildList { while (cursor.moveToNext()) add(cursor.map()) }
    }

private fun values(vararg fields: Pair<String, Any?>): ContentValues = ContentValues().apply {
    fields.forEach { (key, value) ->
        when (value) {
            null -> putNull(key)
            is String -> put(key, value)
            is Long -> put(key, value)
            is Int -> put(key, value)
            is Boolean -> put(key, value)
            is ByteArray -> put(key, value)
            else -> error("Unsupported local database value")
        }
    }
}
