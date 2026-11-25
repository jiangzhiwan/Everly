import Foundation

struct UITestingCharacterCardFetcher: CharacterCardRemoteFetching {
    func fetch(_ request: URLRequest, maximumBytes: Int) async throws -> RemoteCharacterCardResponse {
        guard let url = request.url,
              url.host == "example.com",
              url.path == "/character.json" else {
            throw CharacterCardError.invalidURL
        }
        let data = Data("""
        {"spec":"chara_card_v2","spec_version":"2.0","data":{"name":"Imported Character","description":"Works at a bookshop","personality":"Curious","scenario":"","first_mes":"","mes_example":""}}
        """.utf8)
        guard data.count <= maximumBytes else { throw CharacterCardError.fileTooLarge }
        return RemoteCharacterCardResponse(data: data, statusCode: 200, contentType: "application/json", finalURL: url)
    }
}

struct UITestingChatCompletionClient: ChatCompletionStreaming, Sendable {
    enum Behavior: Sendable {
        case success
        case failure
        case suspended
        case scrolling
        case characterDraft
    }

    let behavior: Behavior

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            switch behavior {
            case .failure:
                continuation.finish(throwing: ModelServiceError.serviceUnavailable)
            case .success:
                continuation.yield("这是本地")
                continuation.yield("测试回复")
                continuation.finish()
            case .suspended:
                continuation.yield("（他抬眼看着你）第一句已经发出。")
                continuation.yield("第二句也到了！\n")
                continuation.yield("\n")
                continuation.yield("群聊部分回复")
            case .scrolling:
                let task = Task {
                    do {
                        for index in 1...60 {
                            continuation.yield("流式测试第 \(index) 段。\n\n")
                            try await Task.sleep(for: .milliseconds(240))
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            case .characterDraft:
                let revising = messages.last?.content.contains("Fixture Librarian") == true
                continuation.yield(revising
                    ? #"{"name":"Revised Librarian"}"#
                    : #"{"name":"Fixture Librarian","age":28,"occupation":"Librarian"}"#)
                continuation.finish()
            }
        }
    }
}

struct UITestingImageGenerator: ImageGenerating, Sendable {
    func generateImage(
        configuration: ModelServiceConfiguration,
        prompt: String
    ) async throws -> GeneratedImagePayload {
        guard let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=") else {
            throw ModelServiceError.invalidResponse
        }
        return GeneratedImagePayload(data: data, mimeType: "image/png")
    }
}

struct UITestingMomentInteractionPlanner: MomentInteractionPlanning, Sendable {
    func plan(
        candidateIDs: [String],
        maximumActions: Int,
        prioritizesComment: Bool
    ) -> [PlannedMomentAction] {
        []
    }
}

@MainActor
final class UITestingCityLocationService: CityLocationServicing {
    var authorizationStatus: LifeDataAuthorizationStatus { .authorized }

    func requestAuthorization() async -> LifeDataAuthorizationStatus { .authorized }

    func currentCity() async throws -> CityLocation? {
        CityLocation(city: "杭州", latitude: 30.27415, longitude: 120.15515)
    }
}

actor UITestingWeatherService: WeatherServicing {
    func currentWeather(at location: CityLocation) async throws -> WeatherSnapshot {
        WeatherSnapshot(
            temperatureCelsius: 22,
            weatherCode: 1,
            observedAt: .now,
            isCachedFallback: false
        )
    }
}

@MainActor
final class UITestingCalendarService: CalendarServicing {
    var authorizationStatus: LifeDataAuthorizationStatus { .authorized }

    func requestAuthorization() async -> LifeDataAuthorizationStatus { .authorized }

    func upcomingEvents(referenceDate: Date) async throws -> [CalendarEventSummary] {
        [CalendarEventSummary(
            title: "UI 日程",
            startDate: referenceDate.addingTimeInterval(3_600),
            endDate: referenceDate.addingTimeInterval(7_200)
        )]
    }
}

@MainActor
final class UITestingHealthSummaryService: HealthSummaryServicing {
    var authorizationStatus: LifeDataAuthorizationStatus { .authorized }

    func requestAuthorization() async -> LifeDataAuthorizationStatus { .authorized }

    func todaySummary(referenceDate: Date) async throws -> HealthDaySummary {
        HealthDaySummary(
            stepCount: 8_000,
            sleepMinutes: 450,
            workoutCount: 1,
            workoutMinutes: 35
        )
    }
}

struct UITestingMicrophoneAuthorizer: MicrophoneAccessAuthorizing, Sendable {
    func requestAccess() async -> MicrophoneAccessResult { .granted }
}

@MainActor
final class UITestingVoiceRecorder: VoiceRecording {
    private(set) var isRecording = false

    func start() throws { isRecording = true }

    func finish() async throws -> RecordedVoice {
        guard isRecording else { throw EverlyError.audioRecordingFailed }
        isRecording = false
        return RecordedVoice(
            data: Data("ui-recorded-audio".utf8),
            mimeType: "audio/mp4",
            fileExtension: "m4a",
            duration: 1
        )
    }

    func cancel() { isRecording = false }
}

struct UITestingSpeechTranscriber: SpeechTranscribing, Sendable {
    func transcribe(
        configuration: ModelServiceConfiguration,
        audio: RecordedVoice
    ) async throws -> SpeechTranscription {
        SpeechTranscription(text: "UI 语音转写")
    }
}

struct UITestingSpeechSynthesizer: SpeechSynthesizing, Sendable {
    var usesPlayableAudio = false

    func synthesize(
        configuration: ModelServiceConfiguration,
        text: String,
        voice: String
    ) async throws -> SynthesizedSpeech {
        if usesPlayableAudio {
            let sampleRate = 16_000
            // The audio probe reaches AVAudioPlayer. Silence avoids feeding the reply back into the mic.
            let utterance = VoiceUtterance(samples: Array(repeating: 0, count: sampleRate / 4), sampleRate: sampleRate)
            let recording = try utterance.recording()
            return SynthesizedSpeech(data: recording.data, mimeType: recording.mimeType)
        }
        return SynthesizedSpeech(
            data: Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00]),
            mimeType: "audio/mpeg"
        )
    }
}

@MainActor
final class UITestingVoiceCallAudio: VoiceCallAudio {
    private var events: AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>.Continuation?

    func start() throws -> AsyncThrowingStream<VoiceTurnSegmenter.Event, Error> {
        let (stream, continuation) = AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>.makeStream()
        events = continuation
        let samples = Array(repeating: Int16(800), count: 4_800)
        continuation.yield(.started)
        continuation.yield(.finished(VoiceUtterance(samples: samples, sampleRate: 16_000)))
        return stream
    }

    func setSpeakerEnabled(_ enabled: Bool) throws { }
    func play(_ speech: SynthesizedSpeech) async throws { try Task.checkCancellation() }
    func stopPlayback() { }
    func stop() {
        events?.finish()
        events = nil
    }
}

@MainActor
final class UITestingAudioPlayer: AudioPlaying {
    private(set) var playingAttachmentID: String?

    func play(
        data: Data,
        attachmentID: String,
        onEvent: @escaping @MainActor (AudioPlaybackEvent) -> Void
    ) throws {
        playingAttachmentID = attachmentID
    }

    func stop() { playingAttachmentID = nil }
}

@MainActor
extension AppDependencies {
    func seedChatUITestFixture() throws {
        let now = Date.now
        let character = EverlyCharacter(
            id: "ui-test-character",
            name: "测试角色",
            avatarPath: nil,
            status: "在线",
            persona: "用于 UI 自动化的本地角色",
            scenario: "测试会话",
            firstMessage: "欢迎开始测试。",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.blue.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: "ui-voice",
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now
        )
        try characterRepository.save(character)
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-test-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: now
        ))
        try conversationRepository.save(EverlyConversation(
            id: "ui-test-conversation",
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try conversationRepository.save(EverlyMessage(
            id: "ui-test-opening",
            conversationID: "ui-test-conversation",
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: character.firstMessage,
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        ))
        try memoryRepository.save(EverlyMemory(
            id: "ui-test-memory",
            characterID: character.id,
            conversationID: "ui-test-conversation",
            kind: .event,
            title: "一起完成测试",
            detail: "这是一条只读的本地测试记忆。",
            occurredAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try memoryRepository.save(EverlyRelationship(
            id: "ui-test-relationship",
            characterID: character.id,
            stage: .close,
            closeness: 72,
            updatedAt: now
        ))
    }

    func seedRelationshipOverviewUITestFixture() throws {
        let now = Date.now
        let characterID = "ui-test-character"
        let conversationID = "ui-test-conversation"
        let occurrence = LocalWorkOccurrence(kind: .lifeEvent, scopeID: characterID, dueAt: now)
        try characterActivityRepository.save(CharacterLifeEvent(
            id: occurrence.id, characterID: characterID, kind: .daily,
            title: "Reading at the park", summary: "Read a chapter outdoors.",
            sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
        ))
        let source = EverlyMessage(
            id: "ui-shared-experience", conversationID: conversationID,
            senderID: EverlyUserProfile.currentUserID, senderName: "用户", role: .user,
            text: "我们一起完成了第一次徒步。", status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: now, updatedAt: now
        )
        try conversationRepository.save(source)
        let proposalID = UUID()
        try confirmedRelationshipRepository.apply(
            .propose(id: proposalID, kind: .confidant, by: .character), characterID: characterID, at: now
        )
        let state = try confirmedRelationshipRepository.apply(
            .respond(proposalID: proposalID, accept: true, by: .user), characterID: characterID, at: now
        )
        try conversationInsightMutationRepository.apply(ConversationInsightMutation(
            memoriesToSave: [], memoryIDsToDelete: [], digestToSave: nil,
            growth: ConversationGrowthMutation(
                conversationID: conversationID, state: state,
                observations: [ExtractedGrowthObservation(
                    messageID: source.id, signal: RelationshipGrowthSignal.sharedMilestone.rawValue, quote: source.text
                )]
            )
        ))
    }

    func seedUnreadGroupForChatListUITestFixture() throws {
        try seedGroupChatUITestFixture()
        guard var group = try conversationRepository.conversation(id: "ui-test-group"),
              let senderID = group.participantIDs.first else { throw EverlyError.itemNotFound }
        let lastActivity = Date.now.addingTimeInterval(-60)
        group.createdAt = lastActivity
        group.updatedAt = lastActivity
        group.lastReadAt = lastActivity.addingTimeInterval(-1)
        try conversationRepository.save(group)
        try conversationRepository.save(EverlyMessage(
            id: "ui-unread-group-message", conversationID: group.id,
            senderID: senderID, senderName: "UI 角色一", role: .assistant,
            text: "Group update", status: .sent, errorCode: nil, attachmentIDs: [], replacesMessageID: nil,
            createdAt: lastActivity, updatedAt: lastActivity
        ))
    }

    /// The history fixtures exercise paging, dated sections and jumps to older messages.
    func seedHistoryPagingUITestFixture(messagesPerConversation: Int) throws {
        let now = Date.now
        let character = EverlyCharacter(
            id: "ui-paging-character",
            name: "分页角色",
            avatarPath: nil,
            status: "在线",
            persona: "用于历史分页 UI 验收的本地角色",
            scenario: "回看聊天记录",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.mint.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: false,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now.addingTimeInterval(-3600 * 96),
            updatedAt: now
        )
        try characterRepository.save(character)
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-paging-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: now
        ))
        for (conversationIndex, title) in ["分页会话甲", "分页会话乙"].enumerated() {
            try conversationRepository.save(EverlyConversation(
                id: "ui-paging-conversation-\(conversationIndex)",
                title: title,
                kind: .direct,
                participantIDs: [character.id],
                participantOrder: [character.id],
                groupReplyMode: .automatic,
                selectedResponderID: character.id,
                generatesVoiceReplies: false,
                isPinned: false,
                lastReadAt: now,
                createdAt: now.addingTimeInterval(-3600 * 96),
                updatedAt: now.addingTimeInterval(-Double(conversationIndex))
            ))
            for messageIndex in 0..<messagesPerConversation {
                let date = now.addingTimeInterval(-Double(messageIndex * 5 + conversationIndex * 3))
                    .addingTimeInterval(-3600 * 24 * Double(messageIndex / 30))
                let role: ChatRole = messageIndex % 2 == 0 ? .user : .assistant
                try conversationRepository.save(EverlyMessage(
                    id: "ui-paging-\(conversationIndex)-\(messageIndex)",
                    conversationID: "ui-paging-conversation-\(conversationIndex)",
                    senderID: role == .user ? EverlyUserProfile.currentUserID : character.id,
                    senderName: role == .user ? "测试用户" : character.name,
                    role: role,
                    text: "第 \(conversationIndex + 1) 站第 \(messageIndex + 1) 条：回看历史消息的内容。",
                    status: .sent,
                    errorCode: nil,
                    attachmentIDs: [],
                    replacesMessageID: nil,
                    createdAt: date,
                    updatedAt: date
                ))
            }
        }
    }

    func seedImageUITestFixture() throws {
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .imageGeneration,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-image-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
    }

    func seedLongContentUITestFixture() throws {
        let now = Date.now.addingTimeInterval(60)
        let character = EverlyCharacter(
            id: "ui-long-character",
            name: "这是一个用于验证窄屏长名称不会遮挡操作按钮的角色名称",
            avatarPath: nil,
            status: "在线",
            persona: "用于长内容 UI 验收的本地角色",
            scenario: "窄屏布局测试",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: false,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now
        )
        try characterRepository.save(character)
        try conversationRepository.save(EverlyConversation(
            id: "ui-long-conversation",
            title: "这是一个非常长的会话标题 Long conversation title for narrow screens",
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: true,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try conversationRepository.save(EverlyMessage(
            id: "ui-long-message",
            conversationID: "ui-long-conversation",
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: "这是一段用于验证窄屏自动换行的超长消息。It mixes English, 中文 and 1234567890 without hiding the composer or conversation controls. 第二行仍然需要完整显示，并保持气泡、头像和时间布局互不遮挡。",
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        ))

        for index in 0..<18 {
            try conversationRepository.save(EverlyConversation(
                id: "ui-long-list-\(index)",
                title: "用于验证上下滚动的会话 \(index)",
                kind: .direct,
                participantIDs: [character.id],
                participantOrder: [character.id],
                groupReplyMode: .automatic,
                selectedResponderID: character.id,
                generatesVoiceReplies: false,
                isPinned: false,
                lastReadAt: now,
                createdAt: now.addingTimeInterval(-Double(index + 1)),
                updatedAt: now.addingTimeInterval(-Double(index + 1))
            ))
        }
    }

    func seedVoiceUITestFixture() throws {
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .speechRecognition,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-stt-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .speechSynthesis,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-tts-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
    }

    func seedGroupChatUITestFixture() throws {
        let now = Date.now
        let characters = [
            makeGroupUITestCharacter(id: "ui-group-one", name: "UI 角色一", style: .rose, now: now),
            makeGroupUITestCharacter(id: "ui-group-two", name: "UI 角色二", style: .blue, now: now),
            makeGroupUITestCharacter(id: "ui-group-three", name: "UI 角色三", style: .mint, now: now),
            makeGroupUITestCharacter(id: "ui-group-four", name: "UI 角色四", style: .amber, now: now)
        ]
        for character in characters {
            try characterRepository.save(character)
        }
        try modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "ui-group-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: now
        ))
        let memberIDs = Array(characters.prefix(3).map(\.id))
        try conversationRepository.save(EverlyConversation(
            id: "ui-test-group",
            title: "UI 测试群聊",
            kind: .group,
            participantIDs: memberIDs,
            participantOrder: memberIDs,
            groupReplyMode: .everyone,
            selectedResponderID: nil,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        ))
    }

    func seedMomentUITestFixture() throws {
        let now = Date.now
        let character = EverlyCharacter(
            id: "ui-moment-character",
            name: "动态角色",
            avatarPath: nil,
            status: "在线",
            persona: "用于动态 UI 自动化的角色",
            scenario: "日常",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.mint.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: false,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now
        )
        try characterRepository.save(character)
        try momentRepository.save(EverlyMoment(
            id: "ui-test-moment",
            authorID: character.id,
            text: "角色发布的测试动态",
            visibility: .everyone,
            city: "杭州",
            mood: "开心",
            imageAttachmentIDs: [],
            isGenerated: true,
            createdAt: now,
            updatedAt: now
        ))
        try momentRepository.save(EverlyMomentComment(
            id: "ui-test-moment-comment",
            momentID: "ui-test-moment",
            authorID: character.id,
            text: "欢迎来互动",
            replyingToCommentID: nil,
            replyingToAuthorID: nil,
            createdAt: now
        ))
    }

    private func makeGroupUITestCharacter(
        id: String,
        name: String,
        style: AvatarStyle,
        now: Date
    ) -> EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: name,
            avatarPath: nil,
            status: "在线",
            persona: "用于 UI 自动化的群聊角色",
            scenario: "群聊测试",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: style.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now
        )
    }
}
