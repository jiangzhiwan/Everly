import Foundation
import Observation

@MainActor
@Observable
final class MessagesFeatureViewModel {
    enum StreamingLimits {
        static let persistenceCharacterInterval = 32
    }

    let conversationRepository: any ConversationRepository
    let attachmentRepository: any AttachmentRepository
    let chatContentDeletionRepository: any ChatContentDeletionRepository
    let chatMediaMessageRepository: any ChatMediaMessageRepository
    let documentAttachmentRepository: any DocumentAttachmentRepository
    var onCompletedReply: ((String, String) -> Void)?
    let documentImportService: any DocumentImporting
    let documentExcerptSelector: DocumentExcerptSelector
    let mediaStore: any MediaStoring
    let characterRepository: any CharacterRepository
    let memoryRepository: any MemoryRepository
    let confirmedRelationships: any ConfirmedRelationshipRepository
    let profileRepository: any ProfileRepository
    let modelConfigurationRepository: any ModelConfigurationRepository
    let cloudAI: (any CloudChatServing)?
    let chatClient: any ChatCompletionStreaming
    let imageGenerator: any ImageGenerating
    let imageService: any ChatImageHandling
    let imageIntentDetector: any ImageGenerationIntentDetecting
    let audioService: any ChatAudioHandling
    let speechTranscriber: any SpeechTranscribing
    let speechSynthesizer: any SpeechSynthesizing
    let audioPlayer: any AudioPlaying
    let promptBuilder: any DirectChatPromptBuilding
    let groupPromptBuilder: any GroupChatPromptBuilding
    let groupResponderSelector: any GroupResponderSelecting
    let insightMaintainer: any ConversationInsightMaintaining
    let lifeContextProvider: any LifeContextProviding
    let logger: any AppLogging
    var onInteractiveWorkStart: (@MainActor () -> Void)?

    var hasInteractiveWork: Bool {
        !activeGenerationIDs.isEmpty || !voiceSubmissionTasks.isEmpty || !documentTasks.isEmpty
    }

    var conversationRecords: [String: EverlyConversation] = [:]
    var messageRecords: [String: [EverlyMessage]] = [:]
    private var olderHistoryCursors: [String: ConversationHistoryCursor] = [:]
    private var messageOverviews: [String: ConversationMessageOverview] = [:]
    var characterRecords: [String: EverlyCharacter] = [:]
    let taskStore = ChatGenerationTaskStore()
    let insightTaskStore = ChatGenerationTaskStore()
    var voiceSubmissionTasks: [String: (id: UUID, task: Task<Void, Error>)] = [:]
    var activeGenerationIDs: [String: UUID] = [:]
    var activeAssistantMessageIDs: [String: String] = [:]
    var voiceRecordingState: VoiceRecordingState = .idle
    var playingAudioAttachmentID: String?
    var audioPlaybackRequestID: UUID?
    struct DocumentTask {
        let id: UUID
        var attachmentID: String?
        var progress: DocumentProcessingProgress = .parsing
        let task: Task<Void, Error>
    }

    var documentTasks: [String: DocumentTask] = [:]

    var documentProgress: [String: DocumentProcessingProgress] {
        documentTasks.values.reduce(into: [:]) { result, operation in
            if let attachmentID = operation.attachmentID {
                result[attachmentID] = operation.progress
            }
        }
    }

    private(set) var conversations: [ConversationSummary] = []
    var messagesByConversation: [String: [ChatMessage]] = [:]
    var loadState: FeatureLoadState = .idle
    var generationErrors: [String: String] = [:]
    var voiceErrors: [String: String] = [:]
    var insightRevision = 0
    var hasGroupChatAccess: @MainActor () -> Bool = { true }

    init(
        conversationRepository: any ConversationRepository,
        attachmentRepository: any AttachmentRepository,
        chatContentDeletionRepository: any ChatContentDeletionRepository,
        chatMediaMessageRepository: any ChatMediaMessageRepository,
        characterRepository: any CharacterRepository,
        memoryRepository: any MemoryRepository,
        confirmedRelationships: any ConfirmedRelationshipRepository,
        profileRepository: any ProfileRepository,
        modelConfigurationRepository: any ModelConfigurationRepository,
        chatClient: any ChatCompletionStreaming,
        imageGenerator: any ImageGenerating = OpenAICompatibleImageGenerator(),
        cloudAI: (any CloudChatServing)? = nil,
        imageService: any ChatImageHandling,
        audioService: (any ChatAudioHandling)? = nil,
        documentAttachmentRepository: (any DocumentAttachmentRepository)? = nil,
        documentImportService: any DocumentImporting = DocumentImportService(),
        documentExcerptSelector: DocumentExcerptSelector = DocumentExcerptSelector(),
        mediaStore: (any MediaStoring)? = nil,
        speechTranscriber: any SpeechTranscribing = OpenAICompatibleSpeechTranscriber(),
        speechSynthesizer: any SpeechSynthesizing = OpenAICompatibleSpeechSynthesizer(),
        audioPlayer: (any AudioPlaying)? = nil,
        imageIntentDetector: any ImageGenerationIntentDetecting = ImageGenerationIntentDetector(),
        insightMaintainer: any ConversationInsightMaintaining,
        lifeContextProvider: (any LifeContextProviding)? = nil,
        promptBuilder: any DirectChatPromptBuilding = DirectChatPromptBuilder(),
        groupPromptBuilder: any GroupChatPromptBuilding = GroupChatPromptBuilder(),
        groupResponderSelector: any GroupResponderSelecting = GroupResponderSelector(),
        logger: any AppLogging = NullLogger()
    ) {
        self.conversationRepository = conversationRepository
        self.attachmentRepository = attachmentRepository
        self.chatContentDeletionRepository = chatContentDeletionRepository
        self.chatMediaMessageRepository = chatMediaMessageRepository
        self.documentAttachmentRepository = documentAttachmentRepository
            ?? (chatMediaMessageRepository as? any DocumentAttachmentRepository)
            ?? UnavailableDocumentAttachmentRepository()
        self.documentImportService = documentImportService
        self.documentExcerptSelector = documentExcerptSelector
        self.mediaStore = mediaStore ?? UnavailableMediaStore()
        self.characterRepository = characterRepository
        self.memoryRepository = memoryRepository
        self.confirmedRelationships = confirmedRelationships
        self.profileRepository = profileRepository
        self.modelConfigurationRepository = modelConfigurationRepository
        self.cloudAI = cloudAI
        self.chatClient = chatClient
        self.imageGenerator = imageGenerator
        self.imageService = imageService
        self.audioService = audioService ?? ChatAudioService(mediaStore: UnavailableMediaStore())
        self.speechTranscriber = speechTranscriber
        self.speechSynthesizer = speechSynthesizer
        self.audioPlayer = audioPlayer ?? SystemAudioPlayer()
        self.imageIntentDetector = imageIntentDetector
        self.insightMaintainer = insightMaintainer
        self.lifeContextProvider = lifeContextProvider ?? EmptyLifeContextProvider()
        self.promptBuilder = promptBuilder
        self.groupPromptBuilder = groupPromptBuilder
        self.groupResponderSelector = groupResponderSelector
        self.logger = logger
    }

    func load() {
        loadState = .loading
        do {
            let characters = try characterRepository.fetchCharacters(includeArchived: true)
            characterRecords = Dictionary(uniqueKeysWithValues: characters.map { ($0.id, $0) })
            let storedConversations = try conversationRepository.fetchConversations()
            conversationRecords = Dictionary(uniqueKeysWithValues: storedConversations.map { ($0.id, $0) })
            let loadedIDs = messageRecords.keys.filter { conversationRecords[$0] != nil }
            messageRecords = messageRecords.filter { conversationRecords[$0.key] != nil }
            messagesByConversation = messagesByConversation.filter { conversationRecords[$0.key] != nil }
            olderHistoryCursors = olderHistoryCursors.filter { conversationRecords[$0.key] != nil }
            messageOverviews = try Dictionary(uniqueKeysWithValues: storedConversations.map { conversation in
                let overview = try conversationRepository.fetchMessageOverview(
                    conversationID: conversation.id, lastReadAt: conversation.lastReadAt
                )
                return (conversation.id, overview)
            })
            for id in loadedIDs where !isGenerating(conversationID: id) {
                try refreshHistory(conversationID: id)
            }
            rebuildPresentation()
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func conversation(id: String) -> ConversationSummary? {
        conversations.first { $0.id == id }
    }

    func messages(conversationID: String) -> [ChatMessage] {
        if let messages = messagesByConversation[conversationID] { return messages }
        do {
            return presentationMessages(try conversationRepository.fetchHistoryPage(
                conversationID: conversationID, before: nil, limit: ConversationHistoryPage.defaultSize
            ).messages)
        } catch {
            logger.error("Unable to read latest conversation page.")
            return []
        }
    }

    func prepareHistory(conversationID: String) throws {
        guard messageRecords[conversationID] == nil else { return }
        try refreshHistory(conversationID: conversationID)
    }

    func focusedHistory(_ focus: ConversationHistoryFocus) throws -> [ChatMessage] {
        guard let messages = try conversationRepository.fetchHistory(around: focus) else {
            throw EverlyError.itemNotFound
        }
        return presentationMessages(messages)
    }

    func hasOlderHistory(conversationID: String) -> Bool {
        olderHistoryCursors[conversationID] != nil
    }

    func loadOlderHistory(conversationID: String) throws {
        guard let cursor = olderHistoryCursors[conversationID] else { return }
        let page = try conversationRepository.fetchHistoryPage(
            conversationID: conversationID, before: cursor, limit: ConversationHistoryPage.defaultSize
        )
        let current = messageRecords[conversationID] ?? []
        let currentIDs = Set(current.map(\.id))
        let older = page.messages.filter { !currentIDs.contains($0.id) }
        messageRecords[conversationID] = older + current
        messagesByConversation[conversationID] = presentationMessages(older) + (messagesByConversation[conversationID] ?? [])
        olderHistoryCursors[conversationID] = page.olderCursor
    }

    func releaseHistory(conversationID: String) {
        messageRecords.removeValue(forKey: conversationID)
        messagesByConversation.removeValue(forKey: conversationID)
        olderHistoryCursors.removeValue(forKey: conversationID)
    }

    private func refreshHistory(conversationID: String) throws {
        let page = try conversationRepository.fetchHistoryPage(
            conversationID: conversationID, before: nil, limit: ConversationHistoryPage.defaultSize
        )
        messageRecords[conversationID] = page.messages
        olderHistoryCursors[conversationID] = page.olderCursor
        messagesByConversation[conversationID] = presentationMessages(page.messages)
    }

    func isGenerating(conversationID: String) -> Bool {
        activeGenerationIDs[conversationID] != nil
    }

    func generationError(conversationID: String) -> String? {
        generationErrors[conversationID]
    }

    func clearGenerationError(conversationID: String) {
        generationErrors[conversationID] = nil
    }

    func openOrCreateDirectConversation(person: PersonSummary) throws -> String {
        if let conversation = conversationRecords.values.first(where: {
            $0.kind == .direct && $0.participantIDs == [person.id]
        }) {
            try markRead(conversationID: conversation.id)
            return conversation.id
        }

        let now = Date.now
        let conversation = EverlyConversation(
            id: UUID().uuidString,
            title: person.name,
            kind: .direct,
            participantIDs: [person.id],
            participantOrder: [person.id],
            groupReplyMode: .automatic,
            selectedResponderID: person.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try conversationRepository.save(conversation)

        if let character = try characterRepository.character(id: person.id) {
            characterRecords[character.id] = character
            let opening = character.firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !opening.isEmpty {
                try conversationRepository.save(EverlyMessage(
                    id: UUID().uuidString,
                    conversationID: conversation.id,
                    senderID: character.id,
                    senderName: character.name,
                    role: .assistant,
                    text: opening,
                    status: .sent,
                    errorCode: nil,
                    attachmentIDs: [],
                    replacesMessageID: nil,
                    createdAt: now,
                    updatedAt: now
                ))
            }
        }
        load()
        return conversation.id
    }

    func requireGroupChatAccess() throws {
        guard hasGroupChatAccess() else { throw SubscriptionFeature.groupChat }
    }

    func requireConversationWriteAccess(_ conversationID: String) throws {
        guard !hasGroupChatAccess() else { return }
        if try conversationRepository.conversation(id: conversationID)?.kind == .group {
            throw SubscriptionFeature.groupChat
        }
    }

    func createGroup(participants: [PersonSummary]) throws -> String {
        try requireGroupChatAccess()
        let participantIDs = uniqueIDs(participants.map(\.id))
        guard participantIDs.count >= 2 else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊至少需要两名角色。"))
        }
        let activeIDs = Set(try characterRepository.fetchCharacters(includeArchived: false).map(\.id))
        guard participantIDs.allSatisfy(activeIDs.contains) else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊成员不存在或已归档。"))
        }
        if let existing = conversationRecords.values.first(where: {
            $0.kind == .group && Set($0.participantIDs) == Set(participantIDs)
        }) {
            try markRead(conversationID: existing.id)
            return existing.id
        }

        let now = Date.now
        let conversation = EverlyConversation(
            id: UUID().uuidString,
            title: participantIDs.compactMap { id in
                participants.first(where: { $0.id == id })?.name
            }.joined(separator: AppLocalization.string("group_name_separator")),
            kind: .group,
            participantIDs: participantIDs,
            participantOrder: participantIDs,
            groupReplyMode: .automatic,
            selectedResponderID: nil,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try conversationRepository.save(conversation)
        load()
        return conversation.id
    }

    func groupSettings(conversationID: String) -> GroupConversationSettings? {
        guard let conversation = conversationRecords[conversationID], conversation.kind == .group else {
            return nil
        }
        return GroupConversationSettings(
            title: conversation.title,
            participantIDs: conversation.participantOrder,
            replyMode: conversation.groupReplyMode,
            selectedResponderID: conversation.selectedResponderID
        )
    }

    func updateGroup(
        conversationID: String,
        settings: GroupConversationSettings
    ) throws {
        try requireGroupChatAccess()
        guard var conversation = try conversationRepository.conversation(id: conversationID),
              conversation.kind == .group else {
            throw EverlyError.itemNotFound
        }
        let title = settings.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊名称不能为空。"))
        }
        let participantIDs = uniqueIDs(settings.participantIDs)
        guard participantIDs.count >= 2 else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊至少需要两名角色。"))
        }
        let activeIDs = Set(try characterRepository.fetchCharacters(includeArchived: false).map(\.id))
        guard participantIDs.allSatisfy(activeIDs.contains) else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊成员不存在或已归档。"))
        }
        let selectedResponderID = settings.replyMode == .selected
            ? settings.selectedResponderID
            : nil
        if settings.replyMode == .selected,
           selectedResponderID.map(participantIDs.contains) != true {
            throw EverlyError.invalidInput(AppLocalization.string("请选择一名群聊回复角色。"))
        }

        cancelConversationTasks(conversationID: conversationID)
        voiceErrors[conversationID] = nil
        conversation.title = title
        conversation.participantIDs = participantIDs
        conversation.participantOrder = participantIDs
        conversation.groupReplyMode = settings.replyMode
        conversation.selectedResponderID = selectedResponderID
        conversation.updatedAt = .now
        try conversationRepository.save(conversation)
        conversationRecords[conversationID] = conversation
        rebuildPresentation()
    }

    func sendMessage(_ text: String, conversationID: String, user: PersonSummary, stableMessageID: String? = nil, peachGiftID: Int? = nil) throws {
        try requireConversationWriteAccess(conversationID)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }
        guard let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }

        try prepareHistory(conversationID: conversationID)
        if let stableMessageID {
            let history = try conversationRepository.fetchMessages(conversationID: conversationID)
            if var existing = history.first(where: { $0.id == stableMessageID }) {
                if existing.status != .sent {
                    existing.status = .sent
                    try persistAndCache(existing)
                }
                if history.last?.id == stableMessageID, !isGenerating(conversationID: conversationID) {
                    try updateConversation(conversation, activityDate: existing.createdAt, marksRead: true)
                    try startResponseGeneration(conversationID: conversationID, replacingMessageID: nil)
                }
                return
            }
        }
        cancelConversationTasks(conversationID: conversationID)
        generationErrors[conversationID] = nil
        let now = Date.now
        var userMessage = EverlyMessage(
            id: stableMessageID ?? UUID().uuidString,
            conversationID: conversationID,
            senderID: user.id,
            senderName: user.name,
            role: .user,
            text: trimmedText,
            status: stableMessageID == nil ? .sending : .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now,
            peachGiftID: peachGiftID
        )
        try persistAndCache(userMessage)
        if stableMessageID == nil {
            userMessage.status = .sent
            try persistAndCache(userMessage)
        }
        try updateConversation(conversation, activityDate: now, marksRead: true)

        try startResponseGeneration(conversationID: conversationID, replacingMessageID: nil)
    }

    func sendMessage(
        _ text: String,
        images: [PendingChatImage],
        forceImageGeneration: Bool,
        conversationID: String,
        user: PersonSummary
    ) async throws {
        try requireConversationWriteAccess(conversationID)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || !images.isEmpty else { return }
        if forceImageGeneration, trimmedText.isEmpty {
            throw EverlyError.invalidInput(AppLocalization.string("请输入图片描述。"))
        }
        if images.isEmpty,
           !forceImageGeneration,
           imageIntentDetector.prompt(in: trimmedText) == nil {
            try sendMessage(trimmedText, conversationID: conversationID, user: user)
            return
        }

        guard let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        try prepareHistory(conversationID: conversationID)
        cancelConversationTasks(conversationID: conversationID)
        generationErrors[conversationID] = nil
        let now = Date.now
        let messageID = UUID().uuidString
        let attachments = try await storeUserImages(images, messageID: messageID)
        let userMessage = EverlyMessage(
            id: messageID,
            conversationID: conversationID,
            senderID: user.id,
            senderName: user.name,
            role: .user,
            text: trimmedText,
            status: .sent,
            errorCode: nil,
            attachmentIDs: attachments.map(\.id),
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )
        do {
            try Task.checkCancellation()
            try validateGroupAudience(conversation)
            let updatedConversation = try chatMediaMessageRepository.save(
                message: userMessage,
                attachments: attachments,
                marksRead: true
            )
            conversationRecords[updatedConversation.id] = updatedConversation
            cache(userMessage)
        } catch {
            try? await deleteStoredFiles(attachments)
            throw error
        }

        if images.isEmpty,
           let prompt = forceImageGeneration ? trimmedText : imageIntentDetector.prompt(in: trimmedText) {
            try startImageGeneration(conversation: conversation, prompt: prompt, source: userMessage)
        } else {
            try startResponseGeneration(conversationID: conversationID, replacingMessageID: nil)
        }
    }

    /// Posting a calendar card records the event locally without starting a model turn.
    func sendChatEvent(
        _ event: ChatEvent, title: String, images: [PendingChatImage],
        conversationID: String, user: PersonSummary
    ) async throws {
        try requireConversationWriteAccess(conversationID)
        guard let title = ChatEvent.normalizedTitle(title) else {
            throw EverlyError.invalidInput(AppLocalization.string("请输入不超过 200 字的事件标题。"))
        }
        guard !isGenerating(conversationID: conversationID),
              !isHandlingDocument(conversationID: conversationID),
              let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        try prepareHistory(conversationID: conversationID)
        try Task.checkCancellation()
        let messageID = UUID().uuidString
        let attachments = try await storeUserImages(images, messageID: messageID)
        do {
            try Task.checkCancellation()
            try validateGroupAudience(conversation)
            let now = Date.now
            let message = EverlyMessage(
                id: messageID, conversationID: conversationID, senderID: user.id, senderName: user.name,
                role: .user, text: title, status: .sent, errorCode: nil,
                attachmentIDs: attachments.map(\.id), replacesMessageID: nil,
                createdAt: now, updatedAt: now
            )
            let updated = try chatMediaMessageRepository.save(
                event: event, message: message, attachments: attachments, expectedConversation: conversation
            )
            cacheConversation(updated)
            cache(message)
        } catch {
            do {
                try await deleteStoredFiles(attachments)
            } catch {
                logger.error("Unable to clean up uncommitted chat event media.")
            }
            throw error
        }
    }

    func prepareImage(_ data: Data) throws -> PendingChatImage {
        try imageService.prepare(data)
    }

    func imageData(attachmentID: String, thumbnail: Bool) async throws -> Data {
        guard let attachment = try attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .image else {
            throw EverlyError.mediaFileMissing
        }
        let path = thumbnail
            ? attachment.thumbnailRelativePath ?? attachment.relativePath
            : attachment.relativePath
        return try await imageService.data(relativePath: path)
    }

    func stopGeneration(conversationID: String) {
        cancelConversationTasks(conversationID: conversationID)
    }

    func retryFailedResponse(messageID: String, conversationID: String) throws {
        try requireConversationWriteAccess(conversationID)
        guard let message = storedMessage(id: messageID, conversationID: conversationID),
              message.role == .assistant,
              message.status == .failed else {
            throw EverlyError.itemNotFound
        }
        cancelConversationTasks(conversationID: conversationID)
        try conversationRepository.deleteMessage(id: messageID)
        try reloadMessages(conversationID: conversationID)
        generationErrors[conversationID] = nil
        voiceErrors[conversationID] = nil
        try startResponseGeneration(
            conversationID: conversationID,
            replacingMessageID: message.replacesMessageID,
            forcedResponderID: message.senderID
        )
    }

    func regenerateResponse(messageID: String, conversationID: String) async throws {
        try requireConversationWriteAccess(conversationID)
        guard let message = storedMessage(id: messageID, conversationID: conversationID),
              message.role == .assistant else {
            throw EverlyError.itemNotFound
        }
        cancelConversationTasks(conversationID: conversationID)
        let imageSource = message.errorCode == Self.generatedImageMessageCode
            ? messageRecords[conversationID]?
                .last(where: { $0.role == .user && $0.createdAt < message.createdAt })
            : nil
        let imageConversation = try imageSource.flatMap { _ in try conversationRepository.conversation(id: conversationID) }
        if let imageSource, let imageConversation {
            try validateGroupSource(imageSource, in: imageConversation)
        }
        try await deleteChatContent(scope: .branch(
            conversationID: conversationID,
            boundary: message.createdAt,
            includesBoundary: true
        ))
        try reloadMessages(conversationID: conversationID)
        generationErrors[conversationID] = nil
        voiceErrors[conversationID] = nil
        if let imageSource, let imageConversation {
            try startImageGeneration(conversation: imageConversation, prompt: imageSource.text, source: imageSource)
            return
        }
        try startResponseGeneration(
            conversationID: conversationID,
            replacingMessageID: message.id,
            forcedResponderID: message.senderID
        )
    }

    func editUserMessageAndResend(
        messageID: String,
        text: String,
        conversationID: String
    ) async throws {
        try requireConversationWriteAccess(conversationID)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("消息不能为空。"))
        }
        guard var message = storedMessage(id: messageID, conversationID: conversationID),
              message.role == .user else {
            throw EverlyError.itemNotFound
        }

        cancelConversationTasks(conversationID: conversationID)
        message.text = trimmed
        message.status = .sent
        message.errorCode = nil
        message.updatedAt = .now
        try await deleteChatContent(
            scope: .branch(
                conversationID: conversationID,
                boundary: message.createdAt,
                includesBoundary: false
            ),
            updating: message
        )
        try reloadMessages(conversationID: conversationID)
        generationErrors[conversationID] = nil
        voiceErrors[conversationID] = nil
        try startResponseGeneration(conversationID: conversationID, replacingMessageID: nil)
    }

    func deleteMessage(messageID: String, conversationID: String) async throws {
        cancelConversationTasks(conversationID: conversationID)
        stopAudioPlaybackIfDeleting(messageID: messageID)
        try await deleteChatContent(scope: .message(
            conversationID: conversationID,
            messageID: messageID
        ))
        try reloadMessages(conversationID: conversationID)
        try touchConversation(conversationID: conversationID)
    }

    func clearConversation(conversationID: String) async throws {
        cancelConversationTasks(conversationID: conversationID)
        stopAudioPlayback()
        try await deleteChatContent(scope: .allMessages(conversationID: conversationID))
        try reloadMessages(conversationID: conversationID)
        try touchConversation(conversationID: conversationID)
        generationErrors[conversationID] = nil
    }

    func deleteConversation(conversationID: String) async throws {
        cancelConversationTasks(conversationID: conversationID)
        stopAudioPlayback()
        try await deleteChatContent(scope: .conversation(conversationID))
        conversationRecords[conversationID] = nil
        releaseHistory(conversationID: conversationID)
        messageOverviews[conversationID] = nil
        generationErrors[conversationID] = nil
        rebuildPresentation()
    }

    func setPinned(_ isPinned: Bool, conversationID: String) throws {
        guard var conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        conversation.isPinned = isPinned
        try conversationRepository.save(conversation)
        conversationRecords[conversation.id] = conversation
        rebuildPresentation()
    }

    func markRead(conversationID: String) throws {
        guard var conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        conversation.lastReadAt = .now
        try conversationRepository.save(conversation)
        conversationRecords[conversation.id] = conversation
        rebuildConversationPresentation(id: conversationID)
    }

    func cancelAllGenerations() {
        Array(activeGenerationIDs.keys).forEach(cancelGeneration)
    }

    func cancelAllTasks() {
        cancelAllGenerations()
        insightTaskStore.cancelAll()
        voiceSubmissionTasks.values.forEach { $0.task.cancel() }
        voiceSubmissionTasks.removeAll()
        Array(documentTasks.keys).forEach(cancelDocumentTask)
        stopAudioPlayback()
        voiceRecordingState = .idle
    }

    func storedMessage(id: String, conversationID: String) -> EverlyMessage? {
        messageRecords[conversationID]?.first { $0.id == id }
    }

    func persistAndCache(_ message: EverlyMessage) throws {
        try conversationRepository.save(message)
        cache(message)
    }

    func cache(_ message: EverlyMessage) {
        var records = messageRecords[message.conversationID] ?? []
        if let index = records.firstIndex(where: { $0.id == message.id }) {
            records[index] = message
        } else {
            records.append(message)
        }
        records.sort {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
        messageRecords[message.conversationID] = records
        messagesByConversation[message.conversationID] = presentationMessages(records)
        rebuildConversationPresentation(id: message.conversationID)
    }

    func cacheConversation(_ conversation: EverlyConversation) {
        conversationRecords[conversation.id] = conversation
    }

    private func reloadMessages(conversationID: String) throws {
        try refreshHistory(conversationID: conversationID)
        rebuildConversationPresentation(id: conversationID)
    }

    private func updateConversation(
        _ conversation: EverlyConversation,
        activityDate: Date,
        marksRead: Bool
    ) throws {
        var updated = conversation
        updated.updatedAt = activityDate
        if marksRead { updated.lastReadAt = activityDate }
        try conversationRepository.save(updated)
        conversationRecords[updated.id] = updated
        rebuildConversationPresentation(id: updated.id)
        sortConversationSummaries()
    }

    func touchConversation(
        conversationID: String,
        at date: Date = .now,
        marksRead: Bool = false
    ) throws {
        guard var conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        conversation.updatedAt = date
        if marksRead { conversation.lastReadAt = date }
        try conversationRepository.save(conversation)
        conversationRecords[conversation.id] = conversation
        rebuildConversationPresentation(id: conversation.id)
        sortConversationSummaries()
    }

    func rebuildPresentation() {
        conversations = conversationRecords.values
            .sorted { left, right in
                if left.isPinned != right.isPinned { return left.isPinned }
                return left.updatedAt > right.updatedAt
            }
            .map { presentation(for: $0) }
        for (conversationID, records) in messageRecords {
            messagesByConversation[conversationID] = presentationMessages(records)
        }
    }

    func rebuildConversationPresentation(id: String) {
        guard let conversation = conversationRecords[id] else { return }
        do {
            let persisted = try conversationRepository.fetchMessageOverview(
                conversationID: id, lastReadAt: conversation.lastReadAt
            )
            let liveLatest = messageRecords[id]?.last
            let latest = liveLatest?.id == persisted.latest?.id ? liveLatest : persisted.latest
            messageOverviews[id] = ConversationMessageOverview(latest: latest, unreadCount: persisted.unreadCount)
        } catch {
            logger.error("Unable to refresh the conversation preview.")
        }
        let summary = presentation(for: conversation)
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index] = summary
        } else {
            conversations.append(summary)
        }
    }

    private func sortConversationSummaries() {
        conversations.sort { left, right in
            if left.isPinned != right.isPinned { return left.isPinned }
            let leftDate = conversationRecords[left.id]?.updatedAt ?? .distantPast
            let rightDate = conversationRecords[right.id]?.updatedAt ?? .distantPast
            return leftDate == rightDate ? left.id < right.id : leftDate > rightDate
        }
    }

    private func presentation(for conversation: EverlyConversation) -> ConversationSummary {
        let participants = conversation.participantIDs.compactMap { characterRecords[$0] }
        return DomainPresentationMapper.conversation(
            from: conversation,
            overview: messageOverviews[conversation.id] ?? ConversationMessageOverview(latest: nil, unreadCount: 0),
            participants: participants
        )
    }

    func safeFailureCode(for error: Error) -> String {
        if error is InteractionContentPolicy.BlockedRequest { return "content_boundary" }
        if error is ModelServiceError { return "model_service_error" }
        if error is EverlyError { return "local_error" }
        return "generation_error"
    }

    func userMessage(for error: Error) -> String {
        if error is SupabaseError, let cloudAI { return cloudAI.friendlyMessage(for: error) }
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return ModelServiceError.networkUnavailable.localizedDescription
    }

    func presentationMessages(_ messages: [EverlyMessage]) -> [ChatMessage] {
        let attachmentsByMessage = messages.reduce(into: [String: [EverlyAttachment]]()) { result, message in
            result[message.id] = message.attachmentIDs.compactMap { id -> EverlyAttachment? in
                guard let attachment = try? attachmentRepository.attachment(id: id),
                      attachment.messageID == message.id, attachment.momentID == nil else { return nil }
                return attachment
            }
        }
        var formats: [String: DocumentFormat] = [:]
        var filenames: [String: String] = [:]
        var extractions: [String: DocumentExtraction] = [:]
        for attachment in attachmentsByMessage.values.joined() where attachment.kind == .file {
            let metadata = try? documentAttachmentRepository.document(attachmentID: attachment.id)
            if let metadata {
                formats[attachment.id] = metadata.format
                filenames[attachment.id] = metadata.originalFilename
            }
            if let extraction = try? documentAttachmentRepository.extraction(attachmentID: attachment.id) {
                extractions[attachment.id] = extraction
            }
        }
        DomainPresentationMapper.documentFormats = formats
        DomainPresentationMapper.documentFilenames = filenames
        DomainPresentationMapper.documentExtractions = extractions
        defer {
            DomainPresentationMapper.documentFormats = [:]
            DomainPresentationMapper.documentFilenames = [:]
            DomainPresentationMapper.documentExtractions = [:]
        }
        let events: [String: ChatEvent]
        do {
            events = try conversationRepository.chatEvents(for: messages)
        } catch {
            logger.error("Unable to load event metadata. Showing source messages.")
            events = [:]
        }
        return messages.map { message in
            DomainPresentationMapper.message(
                from: message, attachments: attachmentsByMessage[message.id] ?? [], event: events[message.id]
            )
        }
    }

    private func uniqueIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
