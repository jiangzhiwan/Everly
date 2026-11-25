import Foundation

extension MessagesFeatureViewModel {
    static let generatedImageMessageCode = "generated_image"

    struct CompletionRequest {
        let configuration: ModelServiceConfiguration?
        let capability: EverlyCloudCapability
        let messages: [ChatCompletionMessage]
    }

    func completionRequest(
        configurations: [ModelServiceConfiguration],
        prompt: [ChatCompletionMessage],
        latestUserMessage: EverlyMessage?,
        characterChatModelOverride: String?
    ) async throws -> CompletionRequest {
        var images: [ChatCompletionImage] = []
        if let latestUserMessage,
           let userIndex = prompt.lastIndex(where: { $0.role == .user && $0.sourceMessageID == latestUserMessage.id }) {
            var sources: [EverlyAttachment] = []
            for attachmentID in latestUserMessage.attachmentIDs {
                try Task.checkCancellation()
                guard let attachment = try attachmentRepository.attachment(id: attachmentID),
                      attachment.kind == .image, attachment.messageID == latestUserMessage.id,
                      attachment.momentID == nil else { continue }
                let data = try await imageService.data(relativePath: attachment.relativePath)
                sources.append(attachment)
                images.append(ChatCompletionImage(mimeType: attachment.mimeType, data: data))
            }
            try Task.checkCancellation()
            if !images.isEmpty {
                for attachment in sources {
                    guard try attachmentRepository.attachment(id: attachment.id) == attachment else {
                        throw CancellationError()
                    }
                }
                let configuration = try interactiveConfiguration(for: .vision, in: configurations)
                var messages = prompt
                let existing = messages[userIndex]
                messages[userIndex] = ChatCompletionMessage(
                    role: existing.role, content: existing.content,
                    images: images, sourceMessageID: existing.sourceMessageID
                )
                return CompletionRequest(configuration: configuration, capability: .vision, messages: messages)
            }
        }
        let configuration = try interactiveConfiguration(
            for: .chat, in: configurations, characterChatModelOverride: characterChatModelOverride
        )
        return CompletionRequest(configuration: configuration, capability: .chat, messages: prompt)
    }

    private func interactiveConfiguration(
        for capability: ModelCapability,
        in configurations: [ModelServiceConfiguration],
        characterChatModelOverride: String? = nil
    ) throws -> ModelServiceConfiguration? {
        do {
            return try ModelConfigurationResolver(configurations: configurations)
                .configuration(for: capability, characterChatModelOverride: characterChatModelOverride)
        } catch ModelServiceError.capabilityNotConfigured where cloudAI != nil {
            return nil
        }
    }

    func streamCompletion(_ request: CompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        try Task.checkCancellation()
        if let configuration = request.configuration {
            return chatClient.streamCompletion(configuration: configuration, messages: request.messages)
        }
        guard let cloudAI else { throw ModelServiceError.capabilityNotConfigured }
        return try await cloudAI.streamCloudChat(messages: request.messages, capability: request.capability)
    }

    func storeUserImages(
        _ images: [PendingChatImage],
        messageID: String
    ) async throws -> [EverlyAttachment] {
        guard images.count <= ChatImageLimits.maximumAttachmentsPerMessage else {
            throw EverlyError.invalidInput(AppLocalization.string("每条消息最多发送 9 张图片。"))
        }
        var storedAttachments: [EverlyAttachment] = []
        do {
            for image in images {
                let stored = try await imageService.store(image)
                let attachment = EverlyAttachment(
                    id: UUID().uuidString,
                    messageID: messageID,
                    momentID: nil,
                    kind: .image,
                    relativePath: stored.original.relativePath,
                    thumbnailRelativePath: stored.thumbnail.relativePath,
                    mimeType: stored.mimeType,
                    transcript: nil,
                    byteCount: stored.original.byteCount + stored.thumbnail.byteCount,
                    createdAt: .now
                )
                storedAttachments.append(attachment)
            }
            return storedAttachments
        } catch {
            try? await deleteStoredFiles(storedAttachments)
            throw error
        }
    }

    func deleteStoredFiles(_ attachments: [EverlyAttachment]) async throws {
        var deletionError: Error?
        for attachment in attachments {
            do {
                try await imageService.delete(
                    originalPath: attachment.relativePath,
                    thumbnailPath: attachment.thumbnailRelativePath
                )
            } catch {
                deletionError = deletionError ?? error
            }
        }
        if let deletionError { throw deletionError }
    }

    func deleteChatContent(
        scope: ChatContentDeletionScope,
        updating message: EverlyMessage? = nil
    ) async throws {
        let plan = try chatContentDeletionRepository.makePlan(scope: scope)
        let transaction = try await imageService.stageDeletion(relativePaths: plan.mediaRelativePaths.sorted())
        do {
            try Task.checkCancellation()
            try chatContentDeletionRepository.apply(plan, updating: message)
        } catch {
            do {
                try await imageService.rollbackDeletion(transaction)
            } catch {
                logger.error("Pending media deletion rollback requires recovery.")
            }
            throw error
        }
        do {
            try await imageService.commitDeletion(transaction)
        } catch {
            logger.error("Pending media deletion commit requires recovery.")
        }
    }

    func startImageGeneration(
        conversation: EverlyConversation,
        prompt: String,
        source: EverlyMessage
    ) throws {
        try validateGroupSource(source, in: conversation)
        guard let character = try imageResponder(conversation: conversation) else {
            throw EverlyError.invalidInput(AppLocalization.string("当前会话没有可生成图片的角色。"))
        }
        onInteractiveWorkStart?()
        let generationID = UUID()
        activeGenerationIDs[conversation.id] = generationID
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runImageGeneration(
                conversation: conversation,
                character: character,
                prompt: prompt,
                source: source,
                generationID: generationID
            )
        }
        taskStore.set(task, conversationID: conversation.id)
    }

    private func imageResponder(conversation: EverlyConversation) throws -> EverlyCharacter? {
        let participants = conversation.participantOrder.compactMap { characterRecords[$0] }
            .filter { !$0.isArchived }
        guard conversation.kind == .group else { return participants.first }
        return groupResponderSelector.responders(
            conversation: conversation,
            participants: participants,
            recentMessages: try sharedGroupHistory(for: conversation)
        ).first
    }

    private func runImageGeneration(
        conversation: EverlyConversation,
        character: EverlyCharacter,
        prompt: String,
        source: EverlyMessage,
        generationID: UUID
    ) async {
        do {
            let configurations = try modelConfigurationRepository.fetchConfigurations()
            let configuration = try interactiveConfiguration(for: .imageGeneration, in: configurations)
            if conversation.kind == .group {
                try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
                try validateGroupSource(source, in: conversation)
            }
            let generated: GeneratedImagePayload
            if let configuration {
                generated = try await imageGenerator.generateImage(configuration: configuration, prompt: prompt)
            } else if let cloudAI {
                generated = try await cloudAI.generateCloudImage(prompt: prompt)
            } else {
                throw ModelServiceError.capabilityNotConfigured
            }
            try Task.checkCancellation()
            guard activeGenerationIDs[conversation.id] == generationID else {
                throw CancellationError()
            }
            let prepared = try imageService.prepare(generated.data)
            try await persistGeneratedImage(
                prepared,
                conversation: conversation,
                character: character,
                source: source,
                generationID: generationID
            )
            finishGeneration(conversationID: conversation.id, generationID: generationID)
        } catch is CancellationError {
            guard activeGenerationIDs[conversation.id] == generationID else { return }
            finishGeneration(conversationID: conversation.id, generationID: generationID)
        } catch {
            guard activeGenerationIDs[conversation.id] == generationID else { return }
            generationErrors[conversation.id] = userMessage(for: error)
            finishGeneration(conversationID: conversation.id, generationID: generationID)
        }
    }

    private func persistGeneratedImage(
        _ image: PendingChatImage,
        conversation: EverlyConversation,
        character: EverlyCharacter,
        source: EverlyMessage,
        generationID: UUID
    ) async throws {
        let messageID = UUID().uuidString
        let stored = try await imageService.store(image)
        let attachment = EverlyAttachment(
            id: UUID().uuidString,
            messageID: messageID,
            momentID: nil,
            kind: .image,
            relativePath: stored.original.relativePath,
            thumbnailRelativePath: stored.thumbnail.relativePath,
            mimeType: stored.mimeType,
            transcript: nil,
            byteCount: stored.original.byteCount + stored.thumbnail.byteCount,
            createdAt: .now
        )
        do {
            try Task.checkCancellation()
            guard activeGenerationIDs[conversation.id] == generationID else {
                throw CancellationError()
            }
            if conversation.kind == .group {
                try validateGroupGeneration(conversation, characterID: character.id, generationID: generationID)
                try validateGroupSource(source, in: conversation)
            }
            let message = EverlyMessage(
                id: messageID,
                conversationID: conversation.id,
                senderID: character.id,
                senderName: character.name,
                role: .assistant,
                text: AppLocalization.string("已为你生成图片。"),
                status: .sent,
                errorCode: Self.generatedImageMessageCode,
                attachmentIDs: [attachment.id],
                replacesMessageID: nil,
                createdAt: .now,
                updatedAt: .now
            )
            let updatedConversation = try chatMediaMessageRepository.save(
                message: message,
                attachments: [attachment],
                marksRead: true
            )
            cacheConversation(updatedConversation)
            cache(message)
        } catch {
            try? await imageService.delete(
                originalPath: stored.original.relativePath,
                thumbnailPath: stored.thumbnail.relativePath
            )
            throw error
        }
    }
}
