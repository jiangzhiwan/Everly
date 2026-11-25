import Foundation

/// Runs a single authorized direct conversation through the STT, chat and TTS services.
@MainActor
final class VoiceCallConversationTurns: VoiceCallTurns {
    private enum Limits {
        static let maximumTranscriptCharacters = 4_000
        static let maximumReplyCharacters = 800
        static let maximumSpeechBytes = 6 * 1_024 * 1_024
    }

    private struct Scope {
        let character: EverlyCharacter
        let relationship: ConfirmedRelationship
    }

    private struct Services {
        let transcription: ModelServiceConfiguration
        let chat: ModelServiceConfiguration
        let speech: ModelServiceConfiguration
        let voice: String
    }

    private let conversationID: String
    private let user: PersonSummary
    private let feature: MessagesFeatureViewModel
    private let hasCallAccess: @MainActor () -> Bool
    private let logger = SafeLogger(category: "VoiceCall")

    init(
        conversationID: String, user: PersonSummary, feature: MessagesFeatureViewModel,
        hasCallAccess: @escaping @MainActor () -> Bool = { true }
    ) {
        self.conversationID = conversationID
        self.user = user
        self.feature = feature
        self.hasCallAccess = hasCallAccess
    }

    func prepare() throws {
        let scope = try readScope()
        _ = try services(for: scope.character)
    }

    func respond(to recording: RecordedVoice, beforeSpeech: @MainActor (SynthesizedSpeech) async throws -> Void) async throws {
        let scope = try readScope()
        let services = try services(for: scope.character)
        let transcriptionStart = ContinuousClock.now
        let transcript = try await feature.speechTranscriber.transcribe(configuration: services.transcription, audio: recording)
        try requireScope(scope)
        let transcriptionTime = transcriptionStart.duration(to: .now)
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Limits.maximumTranscriptCharacters else {
            throw ModelServiceError.invalidResponse
        }
        let original = try await feature.audioService.store(recording)
        do {
            try requireScope(scope)
            let message = makeMessage(text: text, role: .user, senderID: user.id, senderName: user.name)
            try save(message, audio: original, mimeType: recording.mimeType, transcript: text)
        } catch {
            await removeUncommittedAudio(original)
            throw error
        }

        let history = try feature.conversationRepository.fetchHistoryPage(
            conversationID: conversationID, before: nil, limit: ConversationHistoryPage.defaultSize
        ).messages
        let context = DirectChatContext(
            character: scope.character,
            conversationMessages: history.filter { $0.role != .assistant || $0.senderID == scope.character.id },
            digests: try feature.conversationRepository.fetchDigests(conversationID: conversationID),
            memories: try feature.memoryRepository.fetchMemories(characterID: scope.character.id),
            userProfile: try feature.profileRepository.fetchProfile(),
            lifeDataSummary: nil,
            relationship: scope.relationship
        )
        let promptBuilder = feature.promptBuilder
        let assemblePrompt = Task.detached(priority: .userInitiated) { promptBuilder.messages(context: context) }
        var prompt = await withTaskCancellationHandler {
            await assemblePrompt.value
        } onCancel: {
            assemblePrompt.cancel()
        }
        if let system = prompt.first, system.role == .system {
            prompt[0] = ChatCompletionMessage(
                role: .system,
                content: "This is a live voice conversation. Use brief, natural spoken sentences.\n" + system.content
            )
        }
        try requireScope(scope)
        let chatStart = ContinuousClock.now
        let stream = feature.chatClient.streamCompletion(configuration: services.chat, messages: prompt)
        var firstTextTime: Duration?
        var reply = ""
        for try await delta in stream {
            try Task.checkCancellation()
            if firstTextTime == nil, !delta.isEmpty {
                firstTextTime = chatStart.duration(to: .now)
            }
            let remaining = Limits.maximumReplyCharacters - reply.count
            if delta.count > remaining {
                reply.append(contentsOf: delta.prefix(remaining))
                reply.append("…")
                break
            }
            reply.append(delta)
        }
        reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, let firstTextTime else { throw ModelServiceError.invalidResponse }
        try requireScope(scope)
        let speechStart = ContinuousClock.now
        let chatTime = chatStart.duration(to: speechStart)
        let speech = try await feature.speechSynthesizer.synthesize(configuration: services.speech, text: reply, voice: services.voice)
        guard !speech.data.isEmpty, speech.data.count <= Limits.maximumSpeechBytes else {
            throw EverlyError.invalidAudioData
        }
        try requireScope(scope)
        let speechTime = speechStart.duration(to: .now)
        logger.info(
            "Call service latency stt_ms=\(milliseconds(transcriptionTime)) "
                + "chat_first_text_ms=\(milliseconds(firstTextTime)) chat_total_ms=\(milliseconds(chatTime)) "
                + "tts_ms=\(milliseconds(speechTime))"
        )
        try await beforeSpeech(speech)
        try requireScope(scope)
        let rendered = try await feature.audioService.store(speech)
        do {
            try requireScope(scope)
            let message = makeMessage(
                text: reply, role: .assistant, senderID: scope.character.id, senderName: scope.character.name
            )
            try save(message, audio: rendered, mimeType: speech.mimeType, transcript: nil)
        } catch {
            await removeUncommittedAudio(rendered)
            throw error
        }
    }

    private func milliseconds(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }

    private func readScope() throws -> Scope {
        guard hasCallAccess() else { throw SubscriptionFeature.voiceCall }
        guard let conversation = try feature.conversationRepository.conversation(id: conversationID),
              conversation.kind == .direct, conversation.participantIDs.count == 1,
              let characterID = conversation.participantIDs.first,
              let character = try feature.characterRepository.character(id: characterID), !character.isArchived else {
            throw EverlyError.itemNotFound
        }
        return Scope(
            character: character,
            relationship: try feature.confirmedRelationships.state(characterID: character.id)
        )
    }

    private func requireScope(_ previous: Scope) throws {
        try Task.checkCancellation()
        let live = try readScope()
        guard live.character.id == previous.character.id,
              live.relationship.availability == previous.relationship.availability,
              live.relationship.kind == previous.relationship.kind else { throw CancellationError() }
    }

    private func services(for character: EverlyCharacter) throws -> Services {
        let resolver = ModelConfigurationResolver(configurations: try feature.modelConfigurationRepository.fetchConfigurations())
        guard let voice = character.ttsVoice?.trimmingCharacters(in: .whitespacesAndNewlines), !voice.isEmpty else {
            throw EverlyError.ttsVoiceRequired
        }
        let transcription = try resolver.configuration(for: .speechRecognition)
        let chat = try resolver.configuration(for: .chat, characterChatModelOverride: character.chatModelOverride)
        let speech = try resolver.configuration(for: .speechSynthesis)
        for configuration in [transcription, chat, speech] {
            _ = try ModelServiceEndpointValidator.validatedBaseURL(configuration.baseURL)
        }
        return Services(transcription: transcription, chat: chat, speech: speech, voice: voice)
    }

    private func makeMessage(text: String, role: ChatRole, senderID: String, senderName: String) -> EverlyMessage {
        let now = Date.now
        return EverlyMessage(
            id: UUID().uuidString, conversationID: conversationID, senderID: senderID,
            senderName: senderName, role: role, text: text, status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: now, updatedAt: now
        )
    }

    private func save(
        _ message: EverlyMessage, audio: StoredMediaFile, mimeType: String, transcript: String?
    ) throws {
        var message = message
        let attachment = EverlyAttachment(
            id: UUID().uuidString, messageID: message.id, momentID: nil, kind: .audio,
            relativePath: audio.relativePath, thumbnailRelativePath: nil,
            mimeType: mimeType,
            transcript: transcript, byteCount: audio.byteCount, createdAt: message.createdAt
        )
        message.attachmentIDs = [attachment.id]
        let conversation = try feature.chatMediaMessageRepository.save(message: message, attachments: [attachment], marksRead: true)
        feature.cacheConversation(conversation)
        feature.cache(message)
    }

    private func removeUncommittedAudio(_ audio: StoredMediaFile) async {
        do {
            try await feature.audioService.delete(relativePath: audio.relativePath)
        } catch {
            feature.logger.error("Unable to delete uncommitted call audio.")
        }
    }
}
