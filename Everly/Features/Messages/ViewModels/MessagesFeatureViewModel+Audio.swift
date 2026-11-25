import Foundation

extension MessagesFeatureViewModel {
    func voiceError(conversationID: String) -> String? {
        voiceErrors[conversationID]
    }

    func clearVoiceError(conversationID: String) {
        voiceErrors[conversationID] = nil
    }

    func setGeneratesVoiceReplies(_ isEnabled: Bool, conversationID: String) throws {
        guard var conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        conversation.generatesVoiceReplies = isEnabled
        conversation.updatedAt = .now
        try conversationRepository.save(conversation)
        conversationRecords[conversationID] = conversation
        rebuildPresentation()
    }

    func markRecordingStarted() {
        voiceRecordingState = .recording(startedAt: .now)
    }

    func markRecordingProcessing() {
        voiceRecordingState = .processing
    }

    func markRecordingCancelled() {
        voiceRecordingState = .idle
    }

    func sendVoiceMessage(
        _ audio: RecordedVoice,
        conversationID: String,
        user: PersonSummary
    ) async throws {
        try requireConversationWriteAccess(conversationID)
        onInteractiveWorkStart?()
        cancelConversationTasks(conversationID: conversationID)
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.performVoiceMessageSend(audio, conversationID: conversationID, user: user)
        }
        voiceSubmissionTasks[conversationID] = (taskID, task)
        defer {
            if voiceSubmissionTasks[conversationID]?.id == taskID {
                voiceSubmissionTasks[conversationID] = nil
            }
            voiceRecordingState = .idle
        }
        try await task.value
    }

    func toggleAudioPlayback(attachmentID: String) async throws {
        if playingAudioAttachmentID == attachmentID {
            stopAudioPlayback()
            return
        }
        audioPlaybackRequestID = nil
        if playingAudioAttachmentID != nil {
            audioPlayer.stop()
            playingAudioAttachmentID = nil
        }
        let requestID = UUID()
        audioPlaybackRequestID = requestID
        defer {
            if audioPlaybackRequestID == requestID {
                audioPlaybackRequestID = nil
            }
        }
        guard let attachment = try attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .audio else {
            throw EverlyError.mediaFileMissing
        }
        let data = try await audioService.data(relativePath: attachment.relativePath)
        try Task.checkCancellation()
        guard audioPlaybackRequestID == requestID else { throw CancellationError() }
        try audioPlayer.play(data: data, attachmentID: attachmentID) { [weak self] event in
            guard let self else { return }
            self.playingAudioAttachmentID = nil
            if case .failed(let message) = event,
               let messageID = attachment.messageID,
               let conversationID = self.conversationID(messageID: messageID) {
                self.voiceErrors[conversationID] = message
            }
        }
        playingAudioAttachmentID = attachmentID
    }

    func stopAudioPlayback() {
        audioPlaybackRequestID = nil
        audioPlayer.stop()
        playingAudioAttachmentID = nil
    }

    func stopAudioPlaybackIfDeleting(messageID: String) {
        guard let playingAudioAttachmentID,
              storedMessageWithAttachment(playingAudioAttachmentID)?.id == messageID else { return }
        stopAudioPlayback()
    }

    private func storedMessageWithAttachment(_ attachmentID: String) -> EverlyMessage? {
        messageRecords.values.lazy.flatMap { $0 }.first { $0.attachmentIDs.contains(attachmentID) }
    }

    private func conversationID(messageID: String) -> String? {
        messageRecords.values.lazy.flatMap { $0 }.first { $0.id == messageID }?.conversationID
    }

    private func performVoiceMessageSend(
        _ audio: RecordedVoice,
        conversationID: String,
        user: PersonSummary
    ) async throws {
        guard let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }
        try prepareHistory(conversationID: conversationID)
        generationErrors[conversationID] = nil
        voiceErrors[conversationID] = nil
        let configurations = try modelConfigurationRepository.fetchConfigurations()
        let configuration = try ModelConfigurationResolver(configurations: configurations)
            .configuration(for: .speechRecognition)
        let transcription = try await speechTranscriber.transcribe(configuration: configuration, audio: audio)
        try Task.checkCancellation()
        let messageID = UUID().uuidString
        let stored = try await audioService.store(audio)
        let now = Date.now
        let attachment = EverlyAttachment(
            id: UUID().uuidString,
            messageID: messageID,
            momentID: nil,
            kind: .audio,
            relativePath: stored.relativePath,
            thumbnailRelativePath: nil,
            mimeType: audio.mimeType,
            transcript: transcription.text,
            byteCount: stored.byteCount,
            createdAt: now
        )
        let message = EverlyMessage(
            id: messageID,
            conversationID: conversationID,
            senderID: user.id,
            senderName: user.name,
            role: .user,
            text: transcription.text,
            status: .sent,
            errorCode: nil,
            attachmentIDs: [attachment.id],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )
        do {
            try Task.checkCancellation()
            try validateGroupAudience(conversation)
            let updatedConversation = try chatMediaMessageRepository.save(
                message: message,
                attachments: [attachment],
                marksRead: true
            )
            conversationRecords[conversationID] = updatedConversation
            cache(message)
        } catch {
            try? await audioService.delete(relativePath: stored.relativePath)
            throw error
        }
        try startResponseGeneration(conversationID: conversation.id, replacingMessageID: nil)
    }
}

actor UnavailableMediaStore: MediaStoring {
    func save(_ data: Data, kind: AttachmentKind, fileExtension: String) async throws -> StoredMediaFile {
        throw EverlyError.storageUnavailable
    }


    func data(for relativePath: String) async throws -> Data { throw EverlyError.storageUnavailable }
    func delete(relativePath: String) async throws { throw EverlyError.storageUnavailable }
    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction {
        throw EverlyError.storageUnavailable
    }

    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws {
        throw EverlyError.storageUnavailable
    }

    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws {
        throw EverlyError.storageUnavailable
    }

    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction] { [] }
    func storageUsage(kind: AttachmentKind?) async throws -> Int64 { 0 }
    func removeOrphanedFiles(keeping relativePaths: Set<String>) async throws { }
}

/// A fallback for compositions without document support; document sending reports it clearly.
@MainActor
final class UnavailableDocumentAttachmentRepository: DocumentAttachmentRepository {
    func document(attachmentID: String) throws -> DocumentAttachmentMetadata? { nil }
    func authorizedDocument(scope: DocumentIndexScope) throws -> DocumentAttachmentMetadata? { nil }
    func extraction(attachmentID: String) throws -> DocumentExtraction? { nil }
    func indexSnapshot(scope: DocumentIndexScope) throws -> DocumentIndexSnapshot? { nil }
    func isCurrentIndexSource(_ snapshot: DocumentIndexSnapshot) throws -> Bool { false }
    func saveIndex(_ payload: Data, for snapshot: DocumentIndexSnapshot) throws {
        throw EverlyError.persistenceFailed
    }
    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        documents: [DocumentAttachmentMetadata],
        marksRead: Bool
    ) throws -> EverlyConversation {
        throw EverlyError.storageUnavailable
    }

    func save(extraction: DocumentExtraction) throws {
        throw EverlyError.storageUnavailable
    }
}
