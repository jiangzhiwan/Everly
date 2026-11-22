package com.everlyai.everly

import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.graphics.Rect
import android.net.Uri
import android.util.Base64
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import com.everlyai.everly.chat.GroupResponderSelector
import com.everlyai.everly.chat.VisionInput
import com.everlyai.everly.chat.imageGenerationPrompt
import com.everlyai.everly.cloud.CloudFailure
import com.everlyai.everly.cloud.CloudIssue
import com.everlyai.everly.data.ChatMessage
import com.everlyai.everly.data.ChatDocument
import com.everlyai.everly.data.ChatRole
import com.everlyai.everly.data.Conversation
import com.everlyai.everly.data.ConversationChanged
import com.everlyai.everly.data.ConversationKind
import com.everlyai.everly.data.FocusedHistory
import com.everlyai.everly.data.DocumentStatus
import com.everlyai.everly.data.DocumentType
import com.everlyai.everly.data.DocumentTooLarge
import com.everlyai.everly.data.GroupReplyMode
import com.everlyai.everly.data.MessageAudienceChanged
import com.everlyai.everly.data.MessageCursor
import com.everlyai.everly.data.MAX_CHAT_IMAGES
import com.everlyai.everly.data.MAX_CHAT_DOCUMENTS
import com.everlyai.everly.data.ModelCapability
import com.everlyai.everly.data.PendingChatImage
import com.everlyai.everly.data.PendingChatDocument
import com.everlyai.everly.data.jpeg
import com.everlyai.everly.design.messageId
import java.util.UUID
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext

internal class ChatScreen(
    private val home: HomeScreen,
    private val scope: CoroutineScope,
    private var conversation: Conversation,
    draft: ChatDraft,
    private val editGroup: (Conversation, ChatDraft) -> Unit,
    private val focusedHistory: FocusedHistory? = null,
    private val showLatest: () -> Unit = {},
) {
    private val design = home.design
    private val context = home.context
    private val store = home.repository
    private val imageViews = ChatImageViews(home, scope)
    private val pendingImages = draft.images.toMutableList()
    private val pendingDocuments = draft.documents.toMutableList()
    private val tray = design.column()
    private var previewJob: Job? = null
    private var trayJob: Job? = null
    private var pickingPhotos = false
    private var pickingDocuments = false
    private var processingDocument = false
    private val messagesColumn = home.paddedColumn()
    private val scroll = ScrollView(context).apply {
        isFillViewport = true
        addView(messagesColumn, FrameLayout.LayoutParams(-1, -2))
    }
    private val writing = home.input(R.string.composer, draft.text).apply {
        setSingleLine(false)
        minLines = 1
        maxLines = 3
        imeOptions = EditorInfo.IME_ACTION_NONE
        filters = arrayOf(android.text.InputFilter.LengthFilter(16_000))
    }
    private val sendButton = design.button(R.string.send, prominent = true, action = ::send)
    private val addPhoto = design.button(R.string.chat_photo, action = ::showPhotoOptions)
    private val addDocument = design.button(R.string.chat_add_document, action = ::pickDocuments)
    private val stop = design.button(R.string.stop) { generation?.cancel() }.apply { visibility = View.GONE }
    private val retry = design.button(R.string.retry) { generate() }.apply { visibility = View.GONE }
    private val feedback = design.label("", 14f, tint = design.destructive).apply {
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private var generation: Job? = null
    private var openingGroupEditor = false
    private var historyChanging = false
    private var loadingOlder = false
    private var initialLoadComplete = false
    private var messages = focusedHistory?.messages.orEmpty()
    private var older: MessageCursor? = null
    private var loadedOlder = false
    private var canRetry = false
    private var pendingResponders: ArrayDeque<String>? = null
    private var replacesMessageId: String? = null
    private var imageSourceId: String? = null

    val view: View = design.column().apply {
        val action = if (focusedHistory == null) design.button(R.string.conversation_details, action = ::conversationActions)
            else design.button(R.string.latest_messages, action = showLatest)
        addView(action,
            LinearLayout.LayoutParams(-2, -2).apply { gravity = Gravity.END })
        addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        if (focusedHistory != null) return@apply
        val bottom = home.surface()
        val media = LinearLayout(context).apply {
            addView(addPhoto)
            addView(addDocument)
        }
        val actions = LinearLayout(context).apply { gravity = Gravity.BOTTOM }
        actions.addView(writing, LinearLayout.LayoutParams(0, -2, 1f))
        actions.addView(sendButton, LinearLayout.LayoutParams(-2, -2))
        actions.addView(stop, LinearLayout.LayoutParams(-2, -2))
        design.add(bottom, feedback)
        design.add(bottom, retry)
        design.add(bottom, tray)
        design.add(bottom, media)
        design.add(bottom, actions)
        design.add(this, bottom)
    }

    init {
        if (focusedHistory != null) {
            renderMessages(target = focusedHistory.messageId)
        } else {
            updateComposer()
            renderTray()
            scope.coroutineContext[Job]?.invokeOnCompletion {
                pendingImages.forEach(PendingChatImage::discard)
                pendingDocuments.forEach(PendingChatDocument::discard)
            }
            writing.addTextChangedListener(onChange { updateComposer() })
            scope.launch {
                try {
                    reload()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    showError(R.string.operation_failed)
                }
                initialLoadComplete = true
                updateComposer()
            }
        }
    }

    private fun send() {
        val text = writing.text.toString().trim()
        if (text.isNotEmpty() || pendingImages.isNotEmpty() || pendingDocuments.isNotEmpty()) generate(text)
    }

    private fun showPhotoOptions() {
        val actions = arrayOf(R.string.chat_photo, R.string.take_chat_photo, R.string.generate_chat_image)
        AlertDialog.Builder(context).setItems(actions.map(context::getText).toTypedArray()) { _, index ->
            when (actions[index]) {
                R.string.chat_photo -> pickPhotos(ChatPhotoSource.GALLERY)
                R.string.take_chat_photo -> pickPhotos(ChatPhotoSource.CAMERA)
                R.string.generate_chat_image -> showImagePrompt()
            }
        }.show()
    }

    private fun showImagePrompt() {
        val field = home.input(R.string.chat_image_prompt_required, multiline = true).apply {
            filters = arrayOf(android.text.InputFilter.LengthFilter(16_000))
        }
        val content = home.paddedColumn().apply { design.add(this, field) }
        val dialog = AlertDialog.Builder(context).setTitle(R.string.generate_chat_image).setView(content)
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.generate_chat_image, null).create()
        dialog.setOnShowListener {
            val action = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
            action.isEnabled = field.text.isNotBlank()
            field.addTextChangedListener(onChange { action.isEnabled = it.isNotBlank() })
            action.setOnClickListener {
                val prompt = field.text.toString().trim()
                if (prompt.isNotEmpty()) {
                    dialog.dismiss()
                    generate(prompt, forceImage = true)
                }
            }
        }
        dialog.show()
    }

    private fun pickPhotos(source: ChatPhotoSource) {
        if (!addPhoto.isEnabled) return
        pickingPhotos = true
        updateComposer()
        home.pickChatPhotos(source) { selection ->
            if (!scope.isActive) {
                selection.release()
                return@pickChatPhotos
            }
            val job = scope.launch {
                val prepared = mutableListOf<PendingChatImage>()
                try {
                    if (selection.uris.size > MAX_CHAT_IMAGES - pendingImages.size) {
                        showError(R.string.chat_images_limit)
                        return@launch
                    }
                    prepared.addAll(home.app.chatImages.prepare(selection.uris))
                    ensureActive()
                    if (prepared.isNotEmpty()) {
                        pendingImages.addAll(prepared)
                        prepared.clear()
                        feedback.visibility = View.GONE
                        renderTray()
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    showError(R.string.chat_invalid_image)
                } finally {
                    prepared.forEach(PendingChatImage::discard)
                    pickingPhotos = false
                    updateComposer()
                }
            }
            job.invokeOnCompletion { selection.release() }
        }
    }

    private fun renderTray() {
        trayJob?.cancel()
        tray.removeAllViews()
        if (pendingImages.isNotEmpty()) {
            val job = SupervisorJob(scope.coroutineContext[Job]).also { trayJob = it }
            val owner = CoroutineScope(scope.coroutineContext + job)
            design.add(tray, imageViews.pendingImages(pendingImages, owner) { image ->
                if (generation == null && !pickingPhotos && pendingImages.remove(image)) {
                    image.discard()
                    renderTray()
                    updateComposer()
                }
            })
        }
        for (pending in pendingDocuments) {
            val document = pending.document
            val row = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
            row.addView(design.label(document.name, 14f), LinearLayout.LayoutParams(0, -2, 1f))
            row.addView(design.button(R.string.delete) {
                if (generation == null && !pickingDocuments && pendingDocuments.remove(pending)) {
                    pending.discard()
                    renderTray()
                    updateComposer()
                }
            })
            design.add(tray, row)
        }
    }

    private fun pickDocuments() {
        if (!addDocument.isEnabled) return
        pickingDocuments = true
        updateComposer()
        home.pickChatDocuments { uris ->
            if (!scope.isActive) return@pickChatDocuments
            scope.launch {
                val prepared = mutableListOf<PendingChatDocument>()
                try {
                    if (uris.distinct().size > MAX_CHAT_DOCUMENTS - pendingDocuments.size) {
                        showError(R.string.chat_documents_limit)
                        return@launch
                    }
                    prepared.addAll(home.app.chatDocuments.prepare(uris.distinct()))
                    ensureActive()
                    if (prepared.isNotEmpty()) {
                        pendingDocuments.addAll(prepared)
                        prepared.clear()
                        feedback.visibility = View.GONE
                        renderTray()
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: DocumentTooLarge) {
                    showError(R.string.chat_document_too_large)
                } catch (_: Exception) {
                    showError(R.string.chat_invalid_document)
                } finally {
                    prepared.forEach(PendingChatDocument::discard)
                    pickingDocuments = false
                    updateComposer()
                }
            }
        }
    }

    private fun conversationActions() {
        if (historyChanging || openingGroupEditor || loadingOlder || pickingPhotos || pickingDocuments || processingDocument) return
        val actions = buildList {
            if (conversation.kind == ConversationKind.GROUP) add(R.string.edit_group to ::openGroupEditor)
            add(R.string.clear_messages to ::confirmClear)
        }
        AlertDialog.Builder(context).setTitle(conversation.title)
            .setItems(actions.map { context.getText(it.first) }.toTypedArray()) { _, index -> actions[index].second() }
            .show()
    }

    private fun confirmClear() {
        confirm(R.string.clear_messages_confirmation, R.string.clear_messages) {
            changeHistory { store.clearMessages(conversation) }
        }
    }

    private fun openGroupEditor() {
        if (openingGroupEditor || historyChanging || pickingPhotos || pickingDocuments || processingDocument) return
        openingGroupEditor = true
        updateComposer()
        scope.launch {
            generation?.cancelAndJoin()
            val draft = ChatDraft(writing.text.toString(), pendingImages.toList(), pendingDocuments.toList())
            pendingImages.clear()
            pendingDocuments.clear()
            editGroup(conversation, draft)
        }
    }

    private fun generate(newText: String? = null, forceImage: Boolean = false) {
        if (generation != null || !initialLoadComplete || openingGroupEditor || historyChanging || loadingOlder ||
            pickingPhotos || pickingDocuments || processingDocument) return
        if (newText == null && !canRetry) return
        feedback.visibility = View.GONE
        val job = scope.launch(start = kotlinx.coroutines.CoroutineStart.LAZY) {
            try {
                if (newText != null) {
                    val members = store.replyContext(conversation).participants
                    val selected = conversation.selectedResponderId
                    if (members.none { it.canReply && (conversation.replyMode != GroupReplyMode.SELECTED || it.id == selected) }) {
                        showError(R.string.relationship_paused)
                        return@launch
                    }
                    ensureActive()
                    withContext(NonCancellable) {
                        val documents = if (forceImage) emptyList() else pendingDocuments.toList()
                        val photos = if (forceImage || documents.isNotEmpty()) emptyList() else pendingImages.toList()
                        val prompt = when {
                            forceImage -> newText
                            photos.isNotEmpty() || documents.isNotEmpty() -> null
                            else -> imageGenerationPrompt(newText)
                        }
                        val sent = store.addMessage(conversation, null, home.chatSenderName(), ChatRole.USER, newText,
                            images = photos, imagePrompt = prompt, documents = documents)
                        pendingResponders = null
                        replacesMessageId = null
                        imageSourceId = sent.takeIf { prompt != null }
                        canRetry = true
                        if (!forceImage) {
                            photos.forEach(PendingChatImage::discard)
                            pendingImages.removeAll(photos.toSet())
                            documents.forEach(PendingChatDocument::discard)
                            pendingDocuments.removeAll(documents.toSet())
                            renderTray()
                            if (writing.text.toString().trim() == newText) writing.setText("")
                        }
                    }
                    reload()
                }
                if (imageSourceId == null) {
                    val pending = store.replyContext(conversation).history.lastOrNull { it.role == ChatRole.USER }
                        ?.documents.orEmpty().filter { it.status == DocumentStatus.PENDING }
                    if (pending.isNotEmpty()) {
                        pending.forEach { extractDocument(it) }
                        reload()
                    }
                }
                val responders = pendingResponders ?: ArrayDeque(
                    GroupResponderSelector.select(conversation, store.replyContext(conversation))
                        .let { if (imageSourceId == null) it else it.take(1) }.map { it.id },
                ).also { pendingResponders = it }
                if (responders.isEmpty()) {
                    canRetry = false
                    showError(R.string.relationship_paused)
                    return@launch
                }
                val sourceId = imageSourceId
                val firstReply = store.replyContext(conversation, responders.first())
                val latestUser = firstReply.history.lastOrNull { it.role == ChatRole.USER }
                val vision = if (sourceId == null) visionInput(latestUser) else null
                val configuration = when {
                    sourceId != null -> store.configuration(ModelCapability.IMAGE_GENERATION)
                    vision != null -> store.configuration(ModelCapability.VISION) ?: store.configuration(ModelCapability.CHAT)
                    else -> store.configuration(ModelCapability.CHAT)
                }
                val session = when {
                    configuration?.enabled == true -> null
                    home.isDebugGuest -> throw CloudFailure(CloudIssue.AUTH_REQUIRED)
                    else -> home.app.session.activeSession()
                }
                if (sourceId != null) {
                    val responder = firstReply.participants.first { it.id == responders.first() }
                    val prompt = store.imagePrompt(conversation, sourceId)
                    val bytes = withContext(Dispatchers.Default) { home.app.chat.generateImage(configuration, session, prompt) }
                    val caption = context.getString(R.string.chat_image_generated)
                    val image = home.app.chatImages.prepare(bytes)
                    try {
                        ensureActive()
                        withContext(NonCancellable) {
                            store.addMessage(conversation, responder.id, responder.draft.name, ChatRole.ASSISTANT, caption,
                                replacesMessageId, images = listOf(image), imageSourceId = sourceId)
                            canRetry = false
                        }
                    } finally {
                        image.discard()
                    }
                    reload()
                    return@launch
                }
                while (responders.isNotEmpty()) {
                    val responder = responders.first()
                    val reply = store.replyContext(conversation, responder)
                    val character = reply.participants.first { it.id == responder }
                    val group = reply.participants.takeIf { conversation.kind == ConversationKind.GROUP }
                    val output = StringBuilder()
                    val live = addBubble(character.draft.name, "", ChatRole.ASSISTANT)
                    val input = vision?.takeIf { image -> reply.history.any { it.id == image.messageId } }
                    val excerpts = store.documentContext(conversation, reply.history)
                    home.app.chat.stream(configuration, session, character, reply.history, UUID.randomUUID(), group, input, excerpts)
                        .flowOn(Dispatchers.IO)
                        .collect { delta ->
                            output.append(delta)
                            live.text = output
                            toBottom()
                        }
                    ensureActive()
                    withContext(NonCancellable) {
                        store.addMessage(conversation, character.id, character.draft.name, ChatRole.ASSISTANT, output.toString(), replacesMessageId)
                        responders.removeFirst()
                        canRetry = responders.isNotEmpty()
                    }
                    reload()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: CloudFailure) {
                showError(failure.issue.messageId())
            } catch (_: ConversationChanged) {
                canRetry = false
                showError(R.string.operation_failed)
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            } finally {
                generation = null
                renderMessages()
                updateComposer()
                if (!home.isDebugGuest) home.app.session.refreshAccount()
            }
        }
        generation = job
        updateComposer()
        job.start()
    }

    private fun changeHistory(
        resend: Boolean = false, replacing: ChatMessage? = null, change: suspend () -> Conversation,
    ) {
        if (historyChanging || openingGroupEditor || loadingOlder || !initialLoadComplete || processingDocument) return
        historyChanging = true
        updateComposer()
        scope.launch {
            var applied = false
            try {
                generation?.cancelAndJoin()
                conversation = change()
                pendingResponders = replacing?.senderId?.let { ArrayDeque(listOf(it)) }
                replacesMessageId = replacing?.id
                imageSourceId = replacing?.imageSourceId
                canRetry = resend
                loadedOlder = false
                older = null
                messages = emptyList()
                renderMessages()
                applied = true
                feedback.visibility = View.GONE
                reload()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: MessageAudienceChanged) {
                showError(R.string.message_audience_changed)
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            } finally {
                historyChanging = false
                updateComposer()
            }
            if (applied && resend) generate()
        }
    }

    private suspend fun reload() {
        val page = store.historyPage(conversation)
        val previousFirst = messages.indexOfFirst { it.id == page.messages.firstOrNull()?.id }
        if (loadedOlder && previousFirst >= 0) {
            messages = messages.take(previousFirst) + page.messages
        } else {
            older = page.older
            loadedOlder = false
            messages = page.messages
        }
        renderMessages()
    }

    private suspend fun visionInput(message: ChatMessage?): VisionInput? {
        if (message == null || message.images.isEmpty()) return null
        val urls = message.images.map { image ->
            val bytes = store.imageBytes(image)
            withContext(Dispatchers.Default) { "data:image/jpeg;base64,${Base64.encodeToString(jpeg(bytes, 1280, 80), Base64.NO_WRAP)}" }
        }
        return VisionInput(message.id, urls)
    }

    private suspend fun extractDocument(document: ChatDocument) {
        val continuing = document.type == DocumentType.PDF &&
            (document.status == DocumentStatus.PARTIAL || document.status == DocumentStatus.UNREAD)
        val previous = if (continuing) store.documentExtraction(document) ?: return else null
        val result = try {
            home.app.chatDocuments.extractStored(document, previous) { file ->
                store.copyDocument(document) { file.outputStream() }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        if (result != null || previous == null) store.saveDocumentExtraction(document, result)
        else showError(R.string.operation_failed)
    }

    private fun previewDocument(document: ChatDocument) {
        scope.launch {
            try {
                val passages = store.documentPreview(document.id)
                val content = home.paddedColumn()
                design.add(content, design.label(context.getText(document.status.title()), 14f, tint = design.muted))
                passages.forEach { passage ->
                    design.add(content, design.label(passage.location, 14f, bold = true), top = 12)
                    design.add(content, design.label(passage.text).apply { setTextIsSelectable(true) }, top = 4)
                }
                val dialog = AlertDialog.Builder(context).setTitle(document.name).setView(home.scroll(content))
                    .setNegativeButton(R.string.cancel, null)
                    .setPositiveButton(R.string.chat_save_document) { _, _ -> saveDocument(document) }
                if (focusedHistory == null && generation == null && !processingDocument) {
                    val action = when (document.status) {
                        DocumentStatus.PENDING, DocumentStatus.FAILED -> R.string.chat_retry_document
                        DocumentStatus.PARTIAL, DocumentStatus.UNREAD -> R.string.chat_continue_document
                        DocumentStatus.READY -> null
                    }
                    if (action != null) dialog.setNeutralButton(action) { _, _ -> retryDocument(document) }
                }
                dialog.show()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                home.toast(R.string.operation_failed)
            }
        }
    }

    private fun retryDocument(document: ChatDocument) {
        if (processingDocument || generation != null || openingGroupEditor || historyChanging || loadingOlder) return
        processingDocument = true
        updateComposer()
        scope.launch {
            try {
                extractDocument(document)
                reload()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            } finally {
                processingDocument = false
                updateComposer()
            }
        }
    }

    private fun saveDocument(document: ChatDocument) {
        home.saveChatDocument(document.name, document.type.mime) { uri ->
            if (uri == null || !scope.isActive) return@saveChatDocument
            scope.launch {
                try {
                    store.copyDocument(document) {
                        context.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("Document target unavailable")
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    home.toast(R.string.operation_failed)
                }
            }
        }
    }

    private fun loadOlder() {
        val cursor = older ?: return
        if (generation != null || historyChanging || openingGroupEditor || loadingOlder) return
        loadingOlder = true
        updateComposer()
        scope.launch {
            try {
                val anchor = messages.firstOrNull()?.id
                val page = store.historyPage(conversation, cursor)
                messages = page.messages + messages
                older = page.older
                loadedOlder = true
                renderMessages(target = anchor)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            } finally {
                loadingOlder = false
                updateComposer()
            }
        }
    }

    private fun renderMessages(target: String? = null, scrollToBottom: Boolean = target == null && focusedHistory == null) {
        previewJob?.cancel()
        val job = SupervisorJob(scope.coroutineContext[Job]).also { previewJob = it }
        val owner = CoroutineScope(scope.coroutineContext + job)
        messagesColumn.removeAllViews()
        if (older != null) design.add(messagesColumn, design.button(R.string.older_messages, action = ::loadOlder))
        var targetBubble: View? = null
        messages.forEach { message ->
            val label = addBubble(message.sender, message.text, message.role)
            val bubble = label.parent as LinearLayout
            if (message.text.isBlank()) label.visibility = View.GONE
            if (message.images.isNotEmpty()) design.add(bubble, imageViews.messageImages(message.images, owner), top = 6)
            message.documents.forEach { document ->
                val labelText = context.getString(R.string.chat_document_card, document.name,
                    android.text.format.Formatter.formatShortFileSize(context, document.size.toLong()), context.getText(document.status.title()))
                design.add(bubble, design.button(labelText) { previewDocument(document) }, top = 6)
            }
            if (message.id == focusedHistory?.messageId) bubble.background = design.rounded(design.surfaceStrong, design.rose)
            if (message.id == target) targetBubble = bubble
            val sender = bubble.getChildAt(0)
            bubble.setOnLongClickListener { messageActions(message); true }
            sender.setOnClickListener { messageActions(message) }
        }
        targetBubble?.let { bubble ->
            scroll.post {
                if (bubble.parent !== messagesColumn) return@post
                val bounds = Rect()
                bubble.getDrawingRect(bounds)
                scroll.offsetDescendantRectToMyCoords(bubble, bounds)
                scroll.scrollTo(0, bounds.top - design.dp(8))
            }
        }
        if (scrollToBottom) toBottom()
    }

    private fun messageActions(message: ChatMessage) {
        if (historyChanging || openingGroupEditor || loadingOlder) return
        val actions = buildList<Pair<Int, () -> Unit>> {
            if (message.text.isNotBlank()) add(R.string.copy_message to {
                context.getSystemService(ClipboardManager::class.java)
                    ?.setPrimaryClip(ClipData.newPlainText(message.sender, message.text))
            })
            add((if (message.kept) R.string.unkeep else R.string.keep) to { keep(message) })
            if (focusedHistory != null) return@buildList
            if (conversation.kind == ConversationKind.DIRECT && message.text.isNotBlank() &&
                message.images.isEmpty() && message.documents.isEmpty()) {
                add(R.string.forward_excerpt to { showExcerptDialog(home, scope, message) })
            }
            if (message.role == ChatRole.USER) {
                add(R.string.edit_and_resend to { editMessage(message) })
            } else if (message.images.isEmpty() || message.imageSourceId != null) {
                add(R.string.regenerate_message to {
                    confirm(R.string.regenerate_confirmation, R.string.regenerate_message) {
                        changeHistory(resend = true, replacing = message) { store.regenerateMessage(conversation, message.id) }
                    }
                })
            }
            add(R.string.delete_message to {
                confirm(R.string.delete_message_confirmation, R.string.delete_message) {
                    changeHistory { store.deleteMessage(conversation, message.id) }
                }
            })
        }
        AlertDialog.Builder(context).setItems(actions.map { context.getText(it.first) }.toTypedArray()) { _, index ->
            actions[index].second()
        }.show()
    }

    private fun keep(message: ChatMessage) {
        scope.launch {
            try {
                val saved = store.keepMessage(message, !message.kept)
                if (saved && !historyChanging) {
                    messages = messages.map {
                        if (it.id == message.id && it.bodyRevision == message.bodyRevision) it.copy(kept = !message.kept) else it
                    }
                    if (generation == null) renderMessages(scrollToBottom = false)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                showError(R.string.operation_failed)
            }
        }
    }

    private fun editMessage(message: ChatMessage) {
        val input = home.input(R.string.composer, message.text, multiline = true)
        input.filters = arrayOf(android.text.InputFilter.LengthFilter(16_000))
        val content = home.paddedColumn()
        design.add(content, input)
        design.add(content, design.label(context.getText(R.string.edit_message_confirmation)), top = 12)
        val dialog = AlertDialog.Builder(context).setTitle(R.string.edit_and_resend).setView(home.scroll(content))
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.send, null).create()
        dialog.setOnShowListener {
            val send = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
            send.isEnabled = input.text.isNotBlank() || message.documents.isNotEmpty()
            input.addTextChangedListener(onChange { send.isEnabled = it.isNotBlank() || message.documents.isNotEmpty() })
            send.setOnClickListener {
                val text = input.text.toString().trim()
                if (text.isNotEmpty() || message.documents.isNotEmpty()) {
                    dialog.dismiss()
                    changeHistory(resend = true) { store.editMessage(conversation, message.id, text) }
                }
            }
        }
        dialog.show()
    }

    private fun confirm(message: Int, action: Int, onConfirm: () -> Unit) {
        AlertDialog.Builder(context).setMessage(message).setNegativeButton(R.string.cancel, null)
            .setPositiveButton(action) { _, _ -> onConfirm() }.show()
    }

    private fun addBubble(sender: String, body: CharSequence, role: ChatRole): android.widget.TextView {
        val bubble = home.surface().apply {
            background = design.rounded(if (role == ChatRole.USER) design.surfaceStrong else design.surface)
        }
        design.add(bubble, design.label(sender, 13f, bold = true, tint = design.muted))
        val label = design.label(body).apply { setTextIsSelectable(true) }
        design.add(bubble, label, top = 4)
        val margin = design.dp(34)
        messagesColumn.addView(bubble, LinearLayout.LayoutParams(-2, -2).apply {
            gravity = if (role == ChatRole.USER) Gravity.END else Gravity.START
            topMargin = design.dp(10)
            if (role == ChatRole.USER) marginStart = margin else marginEnd = margin
        })
        return label
    }

    private fun updateComposer() {
        val sending = generation != null
        sendButton.visibility = if (sending) View.GONE else View.VISIBLE
        stop.visibility = if (sending) View.VISIBLE else View.GONE
        val busy = sending || openingGroupEditor || historyChanging || loadingOlder || pickingPhotos || pickingDocuments || processingDocument
        retry.visibility = if (busy || !canRetry) View.GONE else View.VISIBLE
        sendButton.isEnabled = initialLoadComplete && !busy &&
            (writing.text.isNotBlank() || pendingImages.isNotEmpty() || pendingDocuments.isNotEmpty())
        addPhoto.isEnabled = initialLoadComplete && !busy && pendingImages.size < MAX_CHAT_IMAGES
        addDocument.isEnabled = initialLoadComplete && !busy && pendingDocuments.size < MAX_CHAT_DOCUMENTS
    }

    private fun showError(message: Int) {
        feedback.setText(message)
        feedback.visibility = View.VISIBLE
    }

    private fun toBottom() = scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
}

internal data class ChatDraft(
    val text: String = "",
    val images: List<PendingChatImage> = emptyList(),
    val documents: List<PendingChatDocument> = emptyList(),
) {
    fun discard() {
        images.forEach(PendingChatImage::discard)
        documents.forEach(PendingChatDocument::discard)
    }
}

private fun DocumentStatus.title() = when (this) {
    DocumentStatus.PENDING -> R.string.chat_document_pending
    DocumentStatus.READY -> R.string.chat_document_ready
    DocumentStatus.PARTIAL -> R.string.chat_document_partial
    DocumentStatus.UNREAD -> R.string.chat_document_unread
    DocumentStatus.FAILED -> R.string.chat_document_failed
}
internal enum class ChatPhotoSource { GALLERY, CAMERA }
internal data class ChatPhotoSelection(val uris: List<Uri>, val release: () -> Unit = {})
