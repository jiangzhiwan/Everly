import Foundation

extension MessagesFeatureViewModel {
    func startResponseGeneration(
        conversationID: String,
        replacingMessageID: String?,
        forcedResponderID: String? = nil
    ) throws {
        guard let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        try requireConversationWriteAccess(conversationID)
        onInteractiveWorkStart?()
        switch conversation.kind {
        case .direct:
            try startDirectGeneration(
                conversationID: conversationID,
                replacingMessageID: replacingMessageID
            )
        case .group:
            try startGroupGeneration(
                conversation: conversation,
                replacingMessageID: replacingMessageID,
                forcedResponderID: forcedResponderID
            )
        }
    }

    private func startDirectGeneration(
        conversationID: String,
        replacingMessageID: String?
    ) throws {
        guard let conversation = try conversationRepository.conversation(id: conversationID),
              conversation.kind == .direct,
              let characterID = conversation.participantOrder.first,
              let character = try characterRepository.character(id: characterID),
              !character.isArchived else {
            throw EverlyError.itemNotFound
        }

        let now = Date.now
        let assistant = EverlyMessage(
            id: UUID().uuidString,
            conversationID: conversationID,
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: "",
            status: .sending,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: replacingMessageID,
            createdAt: now,
            updatedAt: now,
            usesParagraphBubbles: true
        )
        try persistAndCache(assistant)

        let generationID = UUID()
        activeGenerationIDs[conversationID] = generationID
        activeAssistantMessageIDs[conversationID] = assistant.id
        characterRecords[character.id] = character
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDirectGeneration(
                conversation: conversation,
                character: character,
                assistantMessage: assistant,
                generationID: generationID
            )
        }
        taskStore.set(task, conversationID: conversationID)
    }

    private func startGroupGeneration(
        conversation: EverlyConversation,
        replacingMessageID: String?,
        forcedResponderID: String?
    ) throws {
        let participants = conversation.participantOrder.compactMap { characterRecords[$0] }
            .filter { !$0.isArchived }
        let responders: [EverlyCharacter]
        if let forcedResponderID {
            responders = participants.filter { $0.id == forcedResponderID }
        } else {
            responders = groupResponderSelector.responders(
                conversation: conversation,
                participants: participants,
                recentMessages: try sharedGroupHistory(for: conversation)
            )
        }
        guard !responders.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("当前群聊没有可回复的角色。"))
        }

        let generationID = UUID()
        activeGenerationIDs[conversation.id] = generationID
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runGroupGeneration(
                conversation: conversation,
                participants: participants,
                responders: responders,
                replacingMessageID: replacingMessageID,
                generationID: generationID
            )
        }
        taskStore.set(task, conversationID: conversation.id)
    }

    private func runGroupGeneration(
        conversation: EverlyConversation,
        participants: [EverlyCharacter],
        responders: [EverlyCharacter],
        replacingMessageID: String?,
        generationID: UUID
    ) async {
        var summaryResponderID: String?
        var lastError: Error?

        for character in responders {
            guard activeGenerationIDs[conversation.id] == generationID else { return }
            do {
                try await generateGroupResponse(
                    conversation: conversation,
                    participants: participants,
                    character: character,
                    replacingMessageID: replacingMessageID,
                    generationID: generationID
                )
                summaryResponderID = summaryResponderID ?? character.id
            } catch is CancellationError {
                guard activeGenerationIDs[conversation.id] == generationID else { return }
                if let assistantID = activeAssistantMessageIDs[conversation.id],
                   let assistant = storedMessage(id: assistantID, conversationID: conversation.id) {
                    finalizeCancelledMessage(assistant, conversationID: conversation.id)
                }
                finishGeneration(conversationID: conversation.id, generationID: generationID)
                return
            } catch {
                guard activeGenerationIDs[conversation.id] == generationID else { return }
                lastError = error
                markActiveGroupResponseFailed(
                    error: error,
                    conversationID: conversation.id
                )
            }
        }

        guard activeGenerationIDs[conversation.id] == generationID else { return }
        if let lastError {
            generationErrors[conversation.id] = userMessage(for: lastError)
        }
        finishGeneration(conversationID: conversation.id, generationID: generationID)
        if let summaryResponderID {
            scheduleInsightMaintenance(conversationID: conversation.id, characterID: summaryResponderID)
        }
    }

    private func generateGroupResponse(
        conversation: EverlyConversation,
        participants: [EverlyCharacter],
        character: EverlyCharacter,
        replacingMessageID: String?,
        generationID: UUID
    ) async throws {
        try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
        var assistant = EverlyMessage(
            id: UUID().uuidString,
            conversationID: conversation.id,
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: "",
            status: .sending,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: replacingMessageID,
            createdAt: .now,
            updatedAt: .now,
            usesParagraphBubbles: true
        )
        try persistAndCache(assistant)
        activeAssistantMessageIDs[conversation.id] = assistant.id

        let configurations = try modelConfigurationRepository.fetchConfigurations()
        async let lifeDataSummary = lifeContextProvider.currentSummary()
        let history = try sharedGroupHistory(for: conversation)
        let audience = Set(conversation.participantIDs)
        let digestID = ConversationDigest.groupSummaryID(conversationID: conversation.id, participantIDs: audience)
        let digest = try conversationRepository.fetchDigests(conversationID: conversation.id).first { $0.id == digestID }
        let documentContext = try await documentChatContext(conversationID: conversation.id, messages: history)
        let context = GroupChatContext(
            conversationID: conversation.id,
            character: character,
            participants: participants,
            audience: audience,
            conversationMessages: history,
            summary: digest,
            userProfile: try profileRepository.fetchProfile(),
            lifeDataSummary: await lifeDataSummary,
            documentContext: documentContext?.context
        )
        let prompt = ChatReplyParagraphs.applyingInstructions(to: groupPromptBuilder.messages(context: context))
        let request = try await completionRequest(
            configurations: configurations,
            prompt: prompt,
            latestUserMessage: history.last { $0.role == .user },
            characterChatModelOverride: character.chatModelOverride
        )
        try validateDocumentChatContext(documentContext)
        try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
        let liveDigest = try conversationRepository.fetchDigests(conversationID: conversation.id).first { $0.id == digestID }
        guard try sharedGroupHistory(for: conversation) == history, liveDigest == digest else {
            throw CancellationError()
        }
        let stream = try await streamCompletion(request)
        var lastPersistedCharacterCount = 0

        for try await delta in stream {
            try Task.checkCancellation()
            guard activeGenerationIDs[conversation.id] == generationID else {
                throw CancellationError()
            }
            assistant.text.append(delta)
            assistant.updatedAt = .now
            cache(assistant)
            if assistant.text.count - lastPersistedCharacterCount >= StreamingLimits.persistenceCharacterInterval {
                try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
                try conversationRepository.save(assistant)
                lastPersistedCharacterCount = assistant.text.count
            }
        }

        try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
        guard !assistant.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelServiceError.invalidResponse
        }
        assistant.status = .sent
        assistant.errorCode = nil
        assistant.updatedAt = .now
        try persistAndCache(assistant)
        onCompletedReply?(assistant.id, character.id)
        try touchConversation(
            conversationID: conversation.id,
            at: assistant.updatedAt,
            marksRead: true
        )
        try await addVoiceReplyIfEnabled(
            conversation: conversation,
            character: character,
            message: assistant
        )
        activeAssistantMessageIDs[conversation.id] = nil
    }

    func sharedGroupHistory(for conversation: EverlyConversation) throws -> [EverlyMessage] {
        let ids = Set((messageRecords[conversation.id] ?? []).map(\.id))
        return try conversationRepository.fetchSharedGroupMessages(
            conversationID: conversation.id, participantIDs: Set(conversation.participantIDs), candidateIDs: ids
        )
    }

    func validateGroupGeneration(
        _ conversation: EverlyConversation, characterID: String, generationID: UUID
    ) throws {
        try Task.checkCancellation()
        try validateGroupAudience(conversation)
        guard activeGenerationIDs[conversation.id] == generationID, conversation.participantIDs.contains(characterID),
              let character = try characterRepository.character(id: characterID), !character.isArchived
        else { throw CancellationError() }
    }

    /// Checks the recipients again after media preparation or other suspension.
    func validateGroupAudience(_ conversation: EverlyConversation) throws {
        guard conversation.kind == .group else { return }
        try requireGroupChatAccess()
        guard let live = try conversationRepository.conversation(id: conversation.id), live.kind == .group,
              Set(live.participantIDs) == Set(conversation.participantIDs)
        else { throw CancellationError() }
    }

    func validateGroupSource(_ message: EverlyMessage, in conversation: EverlyConversation) throws {
        guard conversation.kind == .group else { return }
        try requireGroupChatAccess()
        let authorized = try conversationRepository.fetchSharedGroupMessages(
            conversationID: conversation.id, participantIDs: Set(conversation.participantIDs), candidateIDs: [message.id]
        )
        guard authorized == [message] else { throw CancellationError() }
    }

    private func markActiveGroupResponseFailed(error: Error, conversationID: String) {
        guard let assistantID = activeAssistantMessageIDs.removeValue(forKey: conversationID),
              var assistant = storedMessage(id: assistantID, conversationID: conversationID) else {
            return
        }
        assistant.status = .failed
        assistant.errorCode = safeFailureCode(for: error)
        assistant.updatedAt = .now
        do {
            try persistAndCache(assistant)
            try touchConversation(
                conversationID: conversationID,
                at: assistant.updatedAt,
                marksRead: true
            )
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    private func runDirectGeneration(
        conversation: EverlyConversation,
        character: EverlyCharacter,
        assistantMessage: EverlyMessage,
        generationID: UUID
    ) async {
        var assistant = assistantMessage
        var lastPersistedCharacterCount = 0

        do {
            let configurations = try modelConfigurationRepository.fetchConfigurations()
            let relationship = try confirmedRelationships.state(characterID: character.id)
            async let lifeDataSummary = lifeContextProvider.currentSummary()
            let history = messageRecords[conversation.id] ?? []
            let documentContext = try await documentChatContext(conversationID: conversation.id, messages: history)
            let context = DirectChatContext(
                character: character,
                conversationMessages: history,
                digests: try conversationRepository.fetchDigests(conversationID: conversation.id),
                memories: try memoryRepository.fetchMemories(characterID: character.id),
                userProfile: try profileRepository.fetchProfile(),
                lifeDataSummary: await lifeDataSummary,
                documentContext: documentContext?.context,
                relationship: relationship
            )
            let prompt = ChatReplyParagraphs.applyingInstructions(to: promptBuilder.messages(context: context))
            let request = try await completionRequest(
                configurations: configurations,
                prompt: prompt,
                latestUserMessage: history.last { $0.role == .user && $0.status == .sent },
                characterChatModelOverride: character.chatModelOverride
            )
            try validateDocumentChatContext(documentContext)
            guard activeGenerationIDs[conversation.id] == generationID else { throw CancellationError() }
            try validateDirectRelationship(relationship)
            let stream = try await streamCompletion(request)

            for try await delta in stream {
                try Task.checkCancellation()
                guard activeGenerationIDs[conversation.id] == generationID else { return }
                assistant.text.append(delta)
                assistant.updatedAt = .now

                if assistant.text.count - lastPersistedCharacterCount >= StreamingLimits.persistenceCharacterInterval {
                    try validateDirectRelationship(relationship)
                    try conversationRepository.save(assistant)
                    lastPersistedCharacterCount = assistant.text.count
                }
                cache(assistant)
            }

            guard activeGenerationIDs[conversation.id] == generationID else { return }
            try validateDirectRelationship(relationship)
            guard !assistant.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ModelServiceError.invalidResponse
            }
            assistant.status = .sent
            assistant.errorCode = nil
            assistant.updatedAt = .now
            try persistAndCache(assistant)
            onCompletedReply?(assistant.id, character.id)
            try touchConversation(
                conversationID: conversation.id,
                at: assistant.updatedAt,
                marksRead: true
            )
            try await addVoiceReplyIfEnabled(
                conversation: conversation,
                character: character,
                message: assistant
            )
            finishGeneration(conversationID: conversation.id, generationID: generationID)
            scheduleInsightMaintenance(
                conversationID: conversation.id,
                characterID: character.id
            )
        } catch is CancellationError {
            guard activeGenerationIDs[conversation.id] == generationID else { return }
            finalizeCancelledMessage(assistant, conversationID: conversation.id)
            finishGeneration(conversationID: conversation.id, generationID: generationID)
        } catch {
            guard activeGenerationIDs[conversation.id] == generationID else { return }
            assistant.status = .failed
            assistant.errorCode = safeFailureCode(for: error)
            assistant.updatedAt = .now
            do {
                try persistAndCache(assistant)
                try touchConversation(
                    conversationID: conversation.id,
                    at: assistant.updatedAt,
                    marksRead: true
                )
            } catch {
                loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
            }
            generationErrors[conversation.id] = userMessage(for: error)
            finishGeneration(conversationID: conversation.id, generationID: generationID)
        }
    }

    private func validateDirectRelationship(_ previous: ConfirmedRelationship) throws {
        let current = try confirmedRelationships.state(characterID: previous.characterID)
        guard current.availability == previous.availability, current.kind == previous.kind else {
            throw CancellationError()
        }
    }

    func relationshipDidChange(characterID: String) {
        for conversation in conversationRecords.values
        where conversation.kind == .direct && conversation.participantIDs == [characterID] {
            cancelGeneration(conversationID: conversation.id)
            insightTaskStore.cancel(prefix: insightTaskPrefix(conversationID: conversation.id))
        }
    }

    func cancelGeneration(conversationID: String) {
        guard activeGenerationIDs[conversationID] != nil else { return }
        activeGenerationIDs[conversationID] = nil
        taskStore.cancel(conversationID: conversationID)
        if let assistantID = activeAssistantMessageIDs.removeValue(forKey: conversationID),
           let assistant = storedMessage(id: assistantID, conversationID: conversationID) {
            finalizeCancelledMessage(assistant, conversationID: conversationID)
        }
    }

    func cancelConversationTasks(conversationID: String) {
        cancelGeneration(conversationID: conversationID)
        insightTaskStore.cancel(prefix: insightTaskPrefix(conversationID: conversationID))
        voiceSubmissionTasks[conversationID]?.task.cancel()
        voiceSubmissionTasks[conversationID] = nil
        cancelDocumentTask(conversationID: conversationID)
    }

    private func addVoiceReplyIfEnabled(
        conversation: EverlyConversation,
        character: EverlyCharacter,
        message: EverlyMessage
    ) async throws {
        guard conversation.generatesVoiceReplies else { return }
        do {
            let configurations = try modelConfigurationRepository.fetchConfigurations()
            let configuration = try ModelConfigurationResolver(configurations: configurations)
                .configuration(for: .speechSynthesis)
            guard let voice = character.ttsVoice?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !voice.isEmpty else {
                throw EverlyError.ttsVoiceRequired
            }
            let speech = try await speechSynthesizer.synthesize(
                configuration: configuration,
                text: message.text,
                voice: voice
            )
            try Task.checkCancellation()
            let stored = try await audioService.store(speech)
            let attachment = EverlyAttachment(
                id: UUID().uuidString,
                messageID: message.id,
                momentID: nil,
                kind: .audio,
                relativePath: stored.relativePath,
                thumbnailRelativePath: nil,
                mimeType: speech.mimeType,
                transcript: nil,
                byteCount: stored.byteCount,
                createdAt: .now
            )
            let updatedMessage: EverlyMessage
            do {
                try Task.checkCancellation()
                updatedMessage = try chatMediaMessageRepository.append(
                    attachment: attachment,
                    to: message.id
                )
            } catch {
                try? await audioService.delete(relativePath: stored.relativePath)
                throw error
            }
            cache(updatedMessage)
            if try profileRepository.fetchSettings().autoplayVoice {
                do {
                    try await toggleAudioPlayback(attachmentID: attachment.id)
                } catch {
                    voiceErrors[conversation.id] = userMessage(for: error)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            voiceErrors[conversation.id] = userMessage(for: error)
        }
    }

    private func scheduleInsightMaintenance(conversationID: String, characterID: String) {
        let taskID = UUID()
        let taskKey = insightTaskPrefix(conversationID: conversationID)
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.insightTaskStore.remove(
                    conversationID: taskKey,
                    matching: taskID
                )
            }
            do {
                let changed = try await self.insightMaintainer.process(
                    conversationID: conversationID,
                    characterID: characterID
                )
                try Task.checkCancellation()
                if changed { self.insightRevision += 1 }
            } catch is CancellationError {
            } catch {
                self.logger.error("Conversation insight maintenance failed.")
            }
        }
        insightTaskStore.set(task, conversationID: taskKey, identifier: taskID)
    }

    private func insightTaskPrefix(conversationID: String) -> String {
        "\(conversationID)|"
    }

    private func finalizeCancelledMessage(_ message: EverlyMessage, conversationID: String) {
        if message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? conversationRepository.deleteMessage(id: message.id)
            messageRecords[conversationID]?.removeAll { $0.id == message.id }
            messagesByConversation[conversationID] = presentationMessages(
                messageRecords[conversationID] ?? []
            )
            rebuildConversationPresentation(id: conversationID)
            return
        }
        var updated = message
        updated.updatedAt = .now
        updated.status = .sent
        updated.errorCode = nil
        try? persistAndCache(updated)
    }

    func finishGeneration(conversationID: String, generationID: UUID) {
        guard activeGenerationIDs[conversationID] == generationID else { return }
        activeGenerationIDs[conversationID] = nil
        activeAssistantMessageIDs[conversationID] = nil
        taskStore.remove(conversationID: conversationID)
    }
}

/// Cancels retained tasks even when its MainActor owner is released.
final class ChatGenerationTaskStore: @unchecked Sendable {
    private struct Entry {
        let identifier: UUID?
        let task: Task<Void, Never>
    }

    private let lock = NSLock()
    private var tasks: [String: Entry] = [:]

    deinit {
        lock.lock()
        let retainedTasks = tasks.values.map(\.task)
        tasks.removeAll()
        lock.unlock()
        retainedTasks.forEach { $0.cancel() }
    }

    func set(_ task: Task<Void, Never>, conversationID: String) {
        set(task, conversationID: conversationID, identifier: nil)
    }

    func set(_ task: Task<Void, Never>, conversationID: String, identifier: UUID?) {
        lock.lock()
        let replacedTask = tasks.updateValue(
            Entry(identifier: identifier, task: task),
            forKey: conversationID
        )?.task
        lock.unlock()
        replacedTask?.cancel()
    }

    func cancel(conversationID: String) {
        lock.lock()
        let task = tasks.removeValue(forKey: conversationID)?.task
        lock.unlock()
        task?.cancel()
    }

    func cancel(prefix: String) {
        lock.lock()
        let matchingKeys = tasks.keys.filter { $0.hasPrefix(prefix) }
        let retainedTasks = matchingKeys.compactMap { tasks.removeValue(forKey: $0)?.task }
        lock.unlock()
        retainedTasks.forEach { $0.cancel() }
    }

    func remove(conversationID: String) {
        lock.lock()
        tasks.removeValue(forKey: conversationID)
        lock.unlock()
    }

    func remove(conversationID: String, matching identifier: UUID) {
        lock.lock()
        if tasks[conversationID]?.identifier == identifier {
            tasks.removeValue(forKey: conversationID)
        }
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let retainedTasks = tasks.values.map(\.task)
        tasks.removeAll()
        lock.unlock()
        retainedTasks.forEach { $0.cancel() }
    }
}
