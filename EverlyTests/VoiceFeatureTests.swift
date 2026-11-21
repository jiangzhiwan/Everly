import AVFoundation
import Foundation
import XCTest
@testable import Everly

final class SpeechServiceRequestTests: XCTestCase {
    func testSTTUsesMultipartModelAndAudioWithoutGenerationParameters() async throws {
        let performer = VoiceRequestPerformer(response: Data(#"{"text":"  转写结果  "}"#.utf8))
        let transcriber = OpenAICompatibleSpeechTranscriber(requestPerformer: performer)
        let audio = voiceRecording()

        let result = try await transcriber.transcribe(
            configuration: voiceConfiguration(.speechRecognition, model: "stt-model"),
            audio: audio
        )

        XCTAssertEqual(result.text, "转写结果")
        let capturedRequest = await performer.request()
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.path, "audio/transcriptions")
        XCTAssertTrue(request.contentType?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = try XCTUnwrap(request.body)
        let bodyText = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(bodyText.contains("name=\"model\""))
        XCTAssertTrue(bodyText.contains("stt-model"))
        XCTAssertTrue(bodyText.contains("name=\"file\"; filename=\"recording.m4a\""))
        XCTAssertFalse(bodyText.contains("temperature"))
        XCTAssertFalse(bodyText.contains("language"))
        XCTAssertTrue(body.contains(audio.data))
    }

    func testTTSUsesOnlyModelInputAndVoiceAndRejectsInvalidAudio() async throws {
        let performer = VoiceRequestPerformer(response: mp3Fixture())
        let synthesizer = OpenAICompatibleSpeechSynthesizer(requestPerformer: performer)

        let result = try await synthesizer.synthesize(
            configuration: voiceConfiguration(.speechSynthesis, model: "tts-model"),
            text: "你好",
            voice: "warm"
        )

        XCTAssertEqual(result.mimeType, "audio/mpeg")
        let capturedRequest = await performer.request()
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.path, "audio/speech")
        XCTAssertEqual(request.accept, "audio/*")
        let bodyData = try XCTUnwrap(request.body)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: String])
        XCTAssertEqual(Set(body.keys), ["model", "input", "voice"])
        XCTAssertEqual(body["model"], "tts-model")
        XCTAssertEqual(body["input"], "你好")
        XCTAssertEqual(body["voice"], "warm")

        let invalid = OpenAICompatibleSpeechSynthesizer(
            requestPerformer: VoiceRequestPerformer(response: Data("not audio".utf8))
        )
        do {
            _ = try await invalid.synthesize(
                configuration: voiceConfiguration(.speechSynthesis, model: "tts-model"),
                text: "失败",
                voice: "warm"
            )
            XCTFail("Expected invalid audio response")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .invalidResponse)
        }
    }
}

@MainActor
final class VoiceMessageFlowTests: XCTestCase {
    func testLiveCallServicesCompleteNextTurnAfterSimulatedBargeIn() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let chatURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let chatModel = environment["EVERLY_LIVE_TEST_MODEL"],
              let audioURL = environment["EVERLY_LIVE_TEST_AUDIO_URL"],
              let recognitionModel = environment["EVERLY_LIVE_TEST_STT_MODEL"],
              let synthesisModel = environment["EVERLY_LIVE_TEST_TTS_MODEL"],
              let voice = environment["EVERLY_LIVE_TEST_TTS_VOICE"] else {
            throw XCTSkip("Configure the opt-in loopback chat and speech providers.")
        }
        guard [chatURL, audioURL].allSatisfy({ URLComponents(string: $0)?.host == "127.0.0.1" }) else {
            return XCTFail("The live test must target isolated loopback providers.")
        }
        var chat = voiceConfiguration(.chat, model: chatModel)
        chat.baseURL = chatURL
        var recognition = voiceConfiguration(.speechRecognition, model: recognitionModel)
        recognition.baseURL = audioURL
        var synthesis = voiceConfiguration(.speechSynthesis, model: synthesisModel)
        synthesis.baseURL = audioURL
        let synthesizer = OpenAICompatibleSpeechSynthesizer()
        let fixture = try makeFixture(
            transcriber: OpenAICompatibleSpeechTranscriber(), synthesizer: synthesizer,
            chatClient: OpenAICompatibleChatClient()
        )
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture, voice: voice)
        for configuration in [chat, recognition, synthesis] {
            try fixture.dependencies.modelConfigurationRepository.save(configuration)
        }
        let useSystemPlayback = environment["EVERLY_TEST_SIMULATOR_CAPTURE"] == "1"
        let systemPlayback = useSystemPlayback ? SystemVoiceCallAudio() : nil
        let authorization: any MicrophoneAccessAuthorizing = useSystemPlayback
            ? MicrophoneAccessService() : TestCallMicrophone(result: .granted)
        let audio = TestCallAudio(systemPlayback: systemPlayback)
        let session = VoiceCallSession(authorization: authorization, audio: audio)
        let turns = VoiceCallConversationTurns(conversationID: conversationID, user: voiceUser, feature: fixture.viewModel)
        let samples = ["The lighthouse is near the harbor.", "Could we visit the museum tomorrow?"]
        var turnsFromPCM: [[VoiceTurnSegmenter.Event]] = []
        for (index, text) in samples.enumerated() {
            let speech = try await synthesizer.synthesize(configuration: synthesis, text: text, voice: voice)
            let url = fixture.rootURL.appendingPathComponent("call-sample-\(index).wav")
            try speech.data.write(to: url)
            let source = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
            let capacity = try XCTUnwrap(AVAudioFrameCount(exactly: source.length))
            guard capacity > 0, Double(capacity) <= source.processingFormat.sampleRate * 25 else {
                return XCTFail("Expected a bounded call audio sample.")
            }
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: capacity))
            try source.read(into: buffer)
            let channel = try XCTUnwrap(buffer.int16ChannelData?[0])
            let sampleRate = source.processingFormat.sampleRate
            var segmenter = try XCTUnwrap(VoiceTurnSegmenter(sampleRate: sampleRate))
            let frames = Int(buffer.frameLength)
            var pcm = (0..<frames).map { Float(channel[$0]) / Float(Int16.max) }
            pcm.append(contentsOf: repeatElement(0, count: Int(sampleRate * 0.6)))
            // Add deterministic, low-level noise in the last turn, including the trailing pause.
            if index == samples.indices.last {
                for offset in pcm.indices {
                    pcm[offset] += offset.isMultiple(of: 2) ? 0.002 : -0.002
                }
            }
            var events: [VoiceTurnSegmenter.Event] = []
            pcm.withUnsafeBufferPointer { samples in
                for offset in stride(from: 0, to: samples.count, by: 1_024) {
                    let chunk = UnsafeBufferPointer(rebasing: samples[offset..<min(offset + 1_024, samples.count)])
                    segmenter.ingest(chunk) { events.append($0) }
                }
            }
            guard events.count == 2, events.first == .started, case .finished = events.last else {
                return XCTFail("The injected PCM did not produce one complete voice turn.")
            }
            turnsFromPCM.append(events)
        }
        session.start(turns: turns)
        defer { session.end() }
        await waitUntil(timeout: 5) { session.phase == .listening }
        if useSystemPlayback {
            session.toggleSpeaker()
            XCTAssertTrue(session.speakerEnabled)
        }
        let firstUtteranceEnd = ContinuousClock.now
        turnsFromPCM[0].forEach(audio.emit)
        await waitUntilAsync(timeout: 65) {
            if audio.playbacks == 1, audio.hasStartedPlayback { return true }
            try? await Task.sleep(for: .milliseconds(20)) // The test owns this polling interval.
            return false
        }
        guard audio.isPlaying else { return XCTFail("The first call turn did not reach playback.") }
        let firstPlaybackLatency = firstUtteranceEnd.duration(to: .now)
        audio.emit(turnsFromPCM[1][0])
        await waitUntil { session.phase == .interrupted }
        XCTAssertFalse(audio.isPlaying)
        let secondUtteranceEnd = ContinuousClock.now
        audio.emit(turnsFromPCM[1][1])
        await waitUntilAsync(timeout: 65) {
            if audio.playbacks == 2, audio.hasStartedPlayback { return true }
            try? await Task.sleep(for: .milliseconds(20)) // The test owns this polling interval.
            return false
        }
        let speech = try XCTUnwrap(audio.lastSpeech)
        XCTAssertGreaterThan(try AVAudioPlayer(data: speech.data).duration, 0)
        if useSystemPlayback {
            let secondPlaybackLatency = secondUtteranceEnd.duration(to: .now)
            SafeLogger(category: "VoiceCallQA").info(
                "Audio clock advanced first_ms=\(Int(firstPlaybackLatency / .milliseconds(1))) second_ms=\(Int(secondPlaybackLatency / .milliseconds(1)))"
            )
        } else {
            audio.finishPlayback()
        }
        await waitUntil(timeout: 30) { session.phase == .listening }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.map(\.role), [.user, .user, .assistant])
        XCTAssertTrue(messages.first?.text.localizedCaseInsensitiveContains("lighthouse") == true)
        XCTAssertTrue(messages.dropFirst().first?.text.localizedCaseInsensitiveContains("museum") == true)
        XCTAssertTrue(messages.allSatisfy { $0.status == .sent && $0.attachmentIDs.count == 1 })
    }

    func testLiveSpeechEndpointsTranscribeAndPersistDecodableVoiceReplies() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_AUDIO_URL"],
              let recognitionModel = environment["EVERLY_LIVE_TEST_STT_MODEL"],
              let synthesisModel = environment["EVERLY_LIVE_TEST_TTS_MODEL"],
              let voice = environment["EVERLY_LIVE_TEST_TTS_VOICE"] else {
            throw XCTSkip("Configure the opt-in loopback speech provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        var recognition = voiceConfiguration(.speechRecognition, model: recognitionModel)
        recognition.baseURL = baseURL
        var synthesis = voiceConfiguration(.speechSynthesis, model: synthesisModel)
        synthesis.baseURL = baseURL

        let synthesizer = OpenAICompatibleSpeechSynthesizer()
        let text = "The lighthouse is near the harbor."
        let sample = try await synthesizer.synthesize(configuration: synthesis, text: text, voice: voice)
        XCTAssertEqual(sample.mimeType, "audio/wav")
        let length = try AVAudioPlayer(data: sample.data).duration
        XCTAssertGreaterThan(length, 0)
        let input = RecordedVoice(data: sample.data, mimeType: sample.mimeType, fileExtension: "wav", duration: length)

        let fixture = try makeFixture(
            transcriber: OpenAICompatibleSpeechTranscriber(), synthesizer: synthesizer,
            chatClient: VoiceChatClient(reply: "I can see the lights from here.")
        )
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture, voice: voice, enablesVoiceReplies: true)
        try fixture.dependencies.modelConfigurationRepository.save(recognition)
        try fixture.dependencies.modelConfigurationRepository.save(synthesis)
        try await fixture.viewModel.sendVoiceMessage(input, conversationID: conversationID, user: voiceUser)

        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while fixture.viewModel.isGenerating(conversationID: conversationID), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.map(\.status), [.sent, .sent])
        let transcript = try XCTUnwrap(messages.first?.text.lowercased())
        XCTAssertTrue(transcript.contains("lighthouse"))
        XCTAssertTrue(transcript.contains("harbor") || transcript.contains("harbour"))

        let attachments = fixture.dependencies.attachmentRepository
        let inputID = try XCTUnwrap(messages.first?.attachmentIDs.first)
        let savedInput = try XCTUnwrap(attachments.attachment(id: inputID))
        XCTAssertTrue(savedInput.transcript?.lowercased() == transcript)
        let original = try await fixture.dependencies.mediaStore.data(for: savedInput.relativePath)
        XCTAssertTrue(original == sample.data)
        let replyID = try XCTUnwrap(messages.last?.attachmentIDs.first)
        let reply = try XCTUnwrap(attachments.attachment(id: replyID))
        let audio = try await fixture.dependencies.mediaStore.data(for: reply.relativePath)
        XCTAssertGreaterThan(try AVAudioPlayer(data: audio).duration, 0)
    }

    func testVoiceMessageStoresOriginalAndTranscriptAndUsesChatNotVision() async throws {
        let transcriber = VoiceTranscriberStub(result: .success("今天很好"))
        let chatClient = VoiceChatClient(reply: "听起来不错")
        let fixture = try makeFixture(transcriber: transcriber, chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture)

        try await fixture.viewModel.sendVoiceMessage(
            voiceRecording(),
            conversationID: conversationID,
            user: voiceUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        let attachments = try fixture.dependencies.attachmentRepository.fetchAttachments()
        XCTAssertEqual(messages.map(\.text), ["今天很好", "听起来不错"])
        XCTAssertEqual(attachments.count, 1)
        XCTAssertEqual(attachments.first?.kind, .audio)
        XCTAssertEqual(attachments.first?.transcript, "今天很好")
        let stored = try XCTUnwrap(attachments.first)
        let storedAudio = try await fixture.dependencies.mediaStore.data(for: stored.relativePath)
        XCTAssertEqual(storedAudio, voiceRecording().data)
        XCTAssertEqual(chatClient.modelNames, ["chat-model"])
        XCTAssertEqual(chatClient.lastUserText, "今天很好")
        XCTAssertEqual(chatClient.lastUserImageCount, 0)
    }

    func testSTTFailureAndCancellationCreateNoMessageOrMedia() async throws {
        let failedFixture = try makeFixture(
            transcriber: VoiceTranscriberStub(result: .failure(.serviceUnavailable))
        )
        defer { failedFixture.cleanup() }
        let failedConversationID = try seedDirectConversation(fixture: failedFixture)

        do {
            try await failedFixture.viewModel.sendVoiceMessage(
                voiceRecording(),
                conversationID: failedConversationID,
                user: voiceUser
            )
            XCTFail("Expected STT failure")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .serviceUnavailable)
        }
        XCTAssertEqual(try failedFixture.dependencies.conversationRepository.fetchMessages(conversationID: failedConversationID), [])
        XCTAssertEqual(try failedFixture.dependencies.attachmentRepository.fetchAttachments(), [])
        let failedAudioUsage = try await failedFixture.dependencies.mediaStore.storageUsage(kind: .audio)
        XCTAssertEqual(failedAudioUsage, 0)

        let suspended = VoiceTranscriberStub(result: .suspended)
        let cancelledFixture = try makeFixture(transcriber: suspended)
        defer { cancelledFixture.cleanup() }
        let cancelledConversationID = try seedDirectConversation(fixture: cancelledFixture)
        let task = Task {
            try await cancelledFixture.viewModel.sendVoiceMessage(
                voiceRecording(),
                conversationID: cancelledConversationID,
                user: voiceUser
            )
        }
        await waitUntilAsync { await suspended.callCount() == 1 }
        cancelledFixture.viewModel.cancelConversationTasks(conversationID: cancelledConversationID)
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }
        XCTAssertEqual(try cancelledFixture.dependencies.conversationRepository.fetchMessages(conversationID: cancelledConversationID), [])
        let cancelledAudioUsage = try await cancelledFixture.dependencies.mediaStore.storageUsage(kind: .audio)
        XCTAssertEqual(cancelledAudioUsage, 0)
    }

    func testTTSUsesCharacterVoiceAndPersistsAudioWhenEnabled() async throws {
        let synthesizer = VoiceSynthesizerStub(result: .success(SynthesizedSpeech(
            data: mp3Fixture(),
            mimeType: "audio/mpeg"
        )))
        let player = AudioPlayerStub()
        let fixture = try makeFixture(synthesizer: synthesizer, audioPlayer: player)
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(
            fixture: fixture,
            voice: "character-voice",
            enablesVoiceReplies: true
        )
        try fixture.dependencies.modelConfigurationRepository.save(
            voiceConfiguration(.speechSynthesis, model: "tts-model")
        )
        var settings = EverlyAppSettings.defaults
        settings.autoplayVoice = true
        try fixture.dependencies.profileRepository.save(settings)

        try fixture.viewModel.sendMessage("讲句话", conversationID: conversationID, user: voiceUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let requests = await synthesizer.requests()
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.model, "tts-model")
        XCTAssertEqual(request.text, "文字回复")
        XCTAssertEqual(request.voice, "character-voice")
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        let assistant = try XCTUnwrap(messages.last)
        XCTAssertEqual(assistant.status, .sent)
        XCTAssertEqual(assistant.text, "文字回复")
        XCTAssertEqual(assistant.attachmentIDs.count, 1)
        let attachment = try XCTUnwrap(try fixture.dependencies.attachmentRepository.attachment(id: assistant.attachmentIDs[0]))
        XCTAssertEqual(attachment.kind, .audio)
        XCTAssertEqual(player.playedAttachmentIDs, [attachment.id])
    }

    func testTTSFailureOrMissingVoiceKeepsSuccessfulTextReply() async throws {
        let failedSynthesizer = VoiceSynthesizerStub(result: .failure(.rateLimited))
        let fixture = try makeFixture(synthesizer: failedSynthesizer)
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(
            fixture: fixture,
            voice: "warm",
            enablesVoiceReplies: true
        )
        try fixture.dependencies.modelConfigurationRepository.save(
            voiceConfiguration(.speechSynthesis, model: "tts-model")
        )

        try fixture.viewModel.sendMessage("继续", conversationID: conversationID, user: voiceUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.last?.text, "文字回复")
        XCTAssertEqual(messages.last?.status, .sent)
        XCTAssertEqual(messages.last?.attachmentIDs, [])
        XCTAssertEqual(fixture.viewModel.voiceError(conversationID: conversationID), ModelServiceError.rateLimited.localizedDescription)

        let missingVoiceFixture = try makeFixture()
        defer { missingVoiceFixture.cleanup() }
        let missingVoiceConversationID = try seedDirectConversation(
            fixture: missingVoiceFixture,
            voice: nil,
            enablesVoiceReplies: true
        )
        try missingVoiceFixture.dependencies.modelConfigurationRepository.save(
            voiceConfiguration(.speechSynthesis, model: "tts-model")
        )
        try missingVoiceFixture.viewModel.sendMessage("继续", conversationID: missingVoiceConversationID, user: voiceUser)
        await waitUntil { !missingVoiceFixture.viewModel.isGenerating(conversationID: missingVoiceConversationID) }
        XCTAssertEqual(
            missingVoiceFixture.viewModel.voiceError(conversationID: missingVoiceConversationID),
            EverlyError.ttsVoiceRequired.localizedDescription
        )
    }

    func testManualPlaybackTogglesAndMissingFileFails() async throws {
        let player = AudioPlayerStub()
        let fixture = try makeFixture(audioPlayer: player)
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture)
        let message = voiceMessage(id: "audio-message", conversationID: conversationID, attachmentID: "audio-attachment")
        try fixture.dependencies.conversationRepository.save(message)
        let stored = try await fixture.dependencies.mediaStore.save(mp3Fixture(), kind: .audio, fileExtension: "mp3")
        try fixture.dependencies.attachmentRepository.save(voiceAttachment(
            id: "audio-attachment",
            messageID: message.id,
            path: stored.relativePath
        ))
        fixture.viewModel.load()

        try await fixture.viewModel.toggleAudioPlayback(attachmentID: "audio-attachment")
        XCTAssertEqual(fixture.viewModel.playingAudioAttachmentID, "audio-attachment")
        XCTAssertEqual(player.playedAttachmentIDs, ["audio-attachment"])
        try await fixture.viewModel.toggleAudioPlayback(attachmentID: "audio-attachment")
        XCTAssertNil(fixture.viewModel.playingAudioAttachmentID)
        XCTAssertEqual(player.stopCount, 2)

        try await fixture.dependencies.mediaStore.delete(relativePath: stored.relativePath)
        do {
            try await fixture.viewModel.toggleAudioPlayback(attachmentID: "audio-attachment")
            XCTFail("Expected missing media")
        } catch {
            XCTAssertEqual(error as? EverlyError, .mediaFileMissing)
        }
    }

    func testCancellingTasksWhileAudioLoadsPreventsLatePlayback() async throws {
        let audioService = SuspendedChatAudioService()
        let player = AudioPlayerStub()
        let fixture = try makeFixture(audioService: audioService, audioPlayer: player)
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture)
        let message = voiceMessage(
            id: "delayed-audio-message",
            conversationID: conversationID,
            attachmentID: "delayed-audio-attachment"
        )
        try fixture.dependencies.conversationRepository.save(message)
        try fixture.dependencies.attachmentRepository.save(voiceAttachment(
            id: "delayed-audio-attachment",
            messageID: message.id,
            path: "audio/delayed.mp3"
        ))
        fixture.viewModel.load()

        let playback = Task {
            try await fixture.viewModel.toggleAudioPlayback(attachmentID: "delayed-audio-attachment")
        }
        await waitUntilAsync { await audioService.hasPendingRead() }
        fixture.viewModel.cancelAllTasks()
        await audioService.resolveRead(with: mp3Fixture())

        do {
            try await playback.value
            XCTFail("Expected playback request cancellation")
        } catch is CancellationError {
        }
        XCTAssertTrue(player.playedAttachmentIDs.isEmpty)
        XCTAssertNil(fixture.viewModel.playingAudioAttachmentID)
    }

    func testConversationVoiceOptionPersists() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let conversationID = try seedDirectConversation(fixture: fixture)

        try fixture.viewModel.setGeneratesVoiceReplies(true, conversationID: conversationID)

        XCTAssertEqual(try fixture.dependencies.conversationRepository.conversation(id: conversationID)?.generatesVoiceReplies, true)
        XCTAssertEqual(fixture.viewModel.conversation(id: conversationID)?.generatesVoiceReplies, true)
    }

    private func makeFixture(
        transcriber: any SpeechTranscribing = VoiceTranscriberStub(result: .success("转写")),
        synthesizer: any SpeechSynthesizing = VoiceSynthesizerStub(result: .success(SynthesizedSpeech(data: mp3Fixture(), mimeType: "audio/mpeg"))),
        audioService: (any ChatAudioHandling)? = nil,
        audioPlayer: AudioPlayerStub? = nil,
        chatClient: any ChatCompletionStreaming = VoiceChatClient(reply: "文字回复")
    ) throws -> VoiceFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyVoiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let resolvedAudioPlayer = audioPlayer ?? AudioPlayerStub()
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            chatCompletion: chatClient,
            speechTranscriber: transcriber,
            speechSynthesizer: synthesizer,
            audioPlayer: resolvedAudioPlayer
        )
        return VoiceFixture(
            dependencies: dependencies,
            viewModel: MessagesFeatureViewModel(
                conversationRepository: dependencies.conversationRepository,
                attachmentRepository: dependencies.attachmentRepository,
                chatContentDeletionRepository: dependencies.chatContentDeletionRepository,
                chatMediaMessageRepository: dependencies.chatMediaMessageRepository,
                characterRepository: dependencies.characterRepository,
                memoryRepository: dependencies.memoryRepository,
                confirmedRelationships: dependencies.confirmedRelationshipRepository,
                profileRepository: dependencies.profileRepository,
                modelConfigurationRepository: dependencies.modelConfigurationRepository,
                chatClient: chatClient,
                imageService: dependencies.chatImageService,
                audioService: audioService ?? dependencies.chatAudioService,
                speechTranscriber: transcriber,
                speechSynthesizer: synthesizer,
                audioPlayer: resolvedAudioPlayer,
                insightMaintainer: VoiceInsightMaintainerStub()
            ),
            rootURL: rootURL
        )
    }

    private func seedDirectConversation(
        fixture: VoiceFixture,
        voice: String? = nil,
        enablesVoiceReplies: Bool = false
    ) throws -> String {
        let character = voiceCharacter(ttsVoice: voice)
        try fixture.dependencies.characterRepository.save(character)
        try fixture.dependencies.modelConfigurationRepository.save(
            voiceConfiguration(.chat, model: "chat-model")
        )
        try fixture.dependencies.modelConfigurationRepository.save(
            voiceConfiguration(.speechRecognition, model: "stt-model")
        )
        fixture.viewModel.load()
        let conversationID = try fixture.viewModel.openOrCreateDirectConversation(person: voicePerson(character))
        if enablesVoiceReplies {
            try fixture.viewModel.setGeneratesVoiceReplies(true, conversationID: conversationID)
        }
        return conversationID
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { await Task.yield() }
        XCTAssertTrue(condition())
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        var matches = await condition()
        while !matches, Date() < deadline {
            await Task.yield()
            matches = await condition()
        }
        XCTAssertTrue(matches)
    }
}

@MainActor
final class MicrophonePermissionFlowTests: XCTestCase {
    func testDeniedPermissionDoesNotStartRecorder() async throws {
        let recorder = VoiceRecorderStub()
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyVoicePermissionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            microphoneAccessAuthorizer: MicrophoneAuthorizerStub(result: .denied),
            voiceRecorder: recorder
        )
        let viewModel = AppShellViewModel(dependencies: dependencies)
        viewModel.messagePath = [.conversation("permission-test")]

        let started = await viewModel.startVoiceRecording(conversationID: "permission-test")

        XCTAssertFalse(started)
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertEqual(viewModel.presentedError, EverlyError.microphonePermissionDenied.localizedDescription)
    }

    func testLeavingConversationWhilePermissionIsPendingDoesNotStartRecorder() async throws {
        let recorder = VoiceRecorderStub()
        let authorizer = SuspendedMicrophoneAuthorizer()
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyVoicePermissionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            microphoneAccessAuthorizer: authorizer,
            voiceRecorder: recorder
        )
        let viewModel = AppShellViewModel(dependencies: dependencies)
        viewModel.messagePath = [.conversation("permission-test")]

        let request = Task { await viewModel.startVoiceRecording(conversationID: "permission-test") }
        await waitUntilAsync { await authorizer.hasRequestedAccess() }
        viewModel.popMessageRoute()
        await authorizer.resolve(.granted)

        let didStart = await request.value
        XCTAssertFalse(didStart)
        XCTAssertEqual(recorder.startCount, 0)
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        var matches = await condition()
        while !matches, Date() < deadline {
            await Task.yield()
            matches = await condition()
        }
        XCTAssertTrue(matches)
    }
}

private actor VoiceRequestPerformer: OpenAIRequestPerforming {
    private let response: Data
    private var captured: OpenAIAPIRequest?

    init(response: Data) { self.response = response }
    func discoverModels(baseURL: String, apiKey: String) async throws -> [DiscoveredModel] { [] }
    func perform(_ request: OpenAIAPIRequest, baseURL: String, apiKey: String) async throws -> Data {
        captured = request
        return response
    }
    func request() -> OpenAIAPIRequest? { captured }
}

private actor VoiceTranscriberStub: SpeechTranscribing {
    enum Result { case success(String), failure(ModelServiceError), suspended }
    private let result: Result
    private var calls = 0
    init(result: Result) { self.result = result }
    func transcribe(configuration: ModelServiceConfiguration, audio: RecordedVoice) async throws -> SpeechTranscription {
        calls += 1
        switch result {
        case .success(let text): return SpeechTranscription(text: text)
        case .failure(let error): throw error
        case .suspended:
            try await Task.sleep(for: .seconds(30))
            throw ModelServiceError.timedOut
        }
    }
    func callCount() -> Int { calls }
}

private actor VoiceSynthesizerStub: SpeechSynthesizing {
    struct Request { let model: String; let text: String; let voice: String }
    enum Result { case success(SynthesizedSpeech), failure(ModelServiceError) }
    private let result: Result
    private var storedRequests: [Request] = []
    init(result: Result) { self.result = result }
    func synthesize(configuration: ModelServiceConfiguration, text: String, voice: String) async throws -> SynthesizedSpeech {
        storedRequests.append(Request(model: configuration.modelName, text: text, voice: voice))
        switch result {
        case .success(let speech): return speech
        case .failure(let error): throw error
        }
    }
    func requests() -> [Request] { storedRequests }
}

private actor SuspendedChatAudioService: ChatAudioHandling {
    private var readContinuation: CheckedContinuation<Data, Never>?

    func store(_ audio: RecordedVoice) async throws -> StoredMediaFile {
        throw EverlyError.storageUnavailable
    }

    func store(_ speech: SynthesizedSpeech) async throws -> StoredMediaFile {
        throw EverlyError.storageUnavailable
    }

    func data(relativePath: String) async throws -> Data {
        await withCheckedContinuation { continuation in
            readContinuation = continuation
        }
    }

    func delete(relativePath: String) async throws { }

    func hasPendingRead() -> Bool { readContinuation != nil }

    func resolveRead(with data: Data) {
        let continuation = readContinuation
        readContinuation = nil
        continuation?.resume(returning: data)
    }
}

private final class VoiceChatClient: ChatCompletionStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private let reply: String
    private var models: [String] = []
    private var userText = ""
    private var userImageCount = 0
    init(reply: String = "文字回复") { self.reply = reply }
    var modelNames: [String] { lock.withLock { models } }
    var lastUserText: String { lock.withLock { userText } }
    var lastUserImageCount: Int { lock.withLock { userImageCount } }
    func streamCompletion(configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage]) -> AsyncThrowingStream<String, Error> {
        lock.withLock {
            models.append(configuration.modelName)
            userText = messages.last(where: { $0.role == .user })?.content ?? ""
            userImageCount = messages.last(where: { $0.role == .user })?.images.count ?? 0
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(reply)
            continuation.finish()
        }
    }
}

@MainActor
private final class AudioPlayerStub: AudioPlaying {
    private(set) var playingAttachmentID: String?
    private(set) var playedAttachmentIDs: [String] = []
    private(set) var stopCount = 0
    func play(data: Data, attachmentID: String, onEvent: @escaping @MainActor (AudioPlaybackEvent) -> Void) throws {
        stop()
        playingAttachmentID = attachmentID
        playedAttachmentIDs.append(attachmentID)
    }
    func stop() {
        stopCount += 1
        playingAttachmentID = nil
    }
}

@MainActor
private final class VoiceRecorderStub: VoiceRecording {
    private(set) var startCount = 0
    var isRecording = false
    func start() throws { startCount += 1; isRecording = true }
    func finish() async throws -> RecordedVoice { isRecording = false; return voiceRecording() }
    func cancel() { isRecording = false }
}

private struct MicrophoneAuthorizerStub: MicrophoneAccessAuthorizing {
    let result: MicrophoneAccessResult
    func requestAccess() async -> MicrophoneAccessResult { result }
}

private actor SuspendedMicrophoneAuthorizer: MicrophoneAccessAuthorizing {
    private var continuation: CheckedContinuation<MicrophoneAccessResult, Never>?

    func requestAccess() async -> MicrophoneAccessResult {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func hasRequestedAccess() -> Bool { continuation != nil }

    func resolve(_ result: MicrophoneAccessResult) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
private final class VoiceInsightMaintainerStub: ConversationInsightMaintaining {
    func process(conversationID: String, characterID: String) async throws -> Bool { false }
}

private struct VoiceFixture {
    let dependencies: AppDependencies
    let viewModel: MessagesFeatureViewModel
    let rootURL: URL
    func cleanup() { try? FileManager.default.removeItem(at: rootURL) }
}

private let voiceUser = PersonSummary(
    id: EverlyUserProfile.currentUserID,
    name: "我",
    shortName: "我",
    status: "",
    relationship: "",
    note: "",
    avatarStyle: .graphite,
    isOnline: true
)

private func voiceRecording() -> RecordedVoice {
    RecordedVoice(data: Data("recorded-audio".utf8), mimeType: "audio/mp4", fileExtension: "m4a", duration: 1)
}

private func mp3Fixture() -> Data {
    Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00])
}

private func voiceConfiguration(_ capability: ModelCapability, model: String) -> ModelServiceConfiguration {
    ModelServiceConfiguration(
        capability: capability,
        baseURL: "https://example.com/v1",
        apiKey: "",
        modelName: model,
        isEnabled: true,
        followsChatConfiguration: false,
        updatedAt: .now
    )
}

private func voiceCharacter(ttsVoice: String?) -> EverlyCharacter {
    EverlyCharacter(
        id: "voice-character",
        name: "语音角色",
        avatarPath: nil,
        status: "在线",
        persona: "自然交流",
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
        ttsVoice: ttsVoice,
        proactiveMessagesEnabled: false,
        proactiveMinimumHours: 8,
        proactiveMaximumHours: 24,
        nextProactiveMessageAt: nil,
        momentsEnabled: true,
        momentMinimumHours: 8,
        momentMaximumHours: 24,
        nextMomentAt: nil,
        createdAt: .now,
        updatedAt: .now
    )
}

private func voicePerson(_ character: EverlyCharacter) -> PersonSummary {
    PersonSummary(
        id: character.id,
        name: character.name,
        shortName: "语",
        status: character.status,
        relationship: "初识",
        note: character.persona,
        avatarStyle: .mint,
        isOnline: true
    )
}

private func voiceMessage(id: String, conversationID: String, attachmentID: String) -> EverlyMessage {
    EverlyMessage(
        id: id,
        conversationID: conversationID,
        senderID: EverlyUserProfile.currentUserID,
        senderName: "我",
        role: .user,
        text: "转写",
        status: .sent,
        errorCode: nil,
        attachmentIDs: [attachmentID],
        replacesMessageID: nil,
        createdAt: .now,
        updatedAt: .now
    )
}

private func voiceAttachment(id: String, messageID: String, path: String) -> EverlyAttachment {
    EverlyAttachment(
        id: id,
        messageID: messageID,
        momentID: nil,
        kind: .audio,
        relativePath: path,
        thumbnailRelativePath: nil,
        mimeType: "audio/mpeg",
        transcript: "转写",
        byteCount: Int64(mp3Fixture().count),
        createdAt: .now
    )
}
