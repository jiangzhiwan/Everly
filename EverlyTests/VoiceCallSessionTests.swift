import XCTest
@testable import Everly

@MainActor
final class VoiceCallSessionTests: XCTestCase {
    func testNewSpeechStopsPlaybackBeforeTheNextTurnAndIgnoresDuplicates() async throws {
        let audio = TestCallAudio()
        let turns = TestCallTurns()
        let session = VoiceCallSession(authorization: TestCallMicrophone(result: .granted), audio: audio)
        session.start(turns: turns)
        await waitFor { session.phase == .listening }
        audio.emitUtterance()
        await waitFor { session.phase == .responding && audio.playbacks == 1 }

        audio.emit(.started)
        await waitFor { session.phase == .interrupted }
        XCTAssertFalse(audio.isPlaying)
        audio.emit(.finished(TestCallAudio.utterance))
        audio.emit(.finished(TestCallAudio.utterance))
        await waitFor { audio.playbacks == 2 }
        XCTAssertEqual(turns.requests, 2)
        XCTAssertEqual(turns.completed, 0)
        audio.finishPlayback()
        await waitFor { session.phase == .listening }
        XCTAssertEqual(turns.completed, 1)
        session.end()
        XCTAssertEqual(session.phase, .ended)
        XCTAssertEqual(audio.stops, 1)
    }

    func testPermissionAndRouteErrorsReleaseAudio() async {
        let audio = TestCallAudio()
        let turns = TestCallTurns()
        let denied = VoiceCallSession(authorization: TestCallMicrophone(result: .denied), audio: audio)
        denied.start(turns: turns)
        await waitFor { denied.phase == .failed(EverlyError.microphonePermissionDenied.localizedDescription) }
        XCTAssertEqual(audio.starts, 0)

        let granted = VoiceCallSession(authorization: TestCallMicrophone(result: .granted), audio: audio)
        granted.start(turns: turns)
        await waitFor { granted.phase == .listening }
        audio.disconnect()
        await waitFor { granted.phase == .failed(VoiceCallAudioError.routeChanged.localizedDescription) }
        XCTAssertEqual(audio.starts, 1)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(turns.requests, 0)
    }

    func testInterruptionWhileRespondingDisplaysReasonAndDiscardsTheTurn() async {
        let audio = TestCallAudio()
        let turns = TestCallTurns()
        let session = VoiceCallSession(authorization: TestCallMicrophone(result: .granted), audio: audio)
        session.start(turns: turns)
        await waitFor { session.phase == .listening }
        audio.emitUtterance()
        await waitFor { session.phase == .responding && audio.isPlaying }

        audio.interruptPlaybackAndCapture()

        await waitFor { session.phase == .failed(VoiceCallAudioError.interrupted.localizedDescription) }
        XCTAssertFalse(session.isConnected)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(audio.stops, 1)
        XCTAssertEqual(turns.requests, 1)
        XCTAssertEqual(turns.completed, 0)
    }

    private func waitFor(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<250 {
            if predicate() { return }
            await Task.yield()
            do { try await Task.sleep(for: .milliseconds(4)) } catch { return }
        }
        XCTFail("Voice call did not reach the expected state.")
    }
}

struct TestCallMicrophone: MicrophoneAccessAuthorizing {
    let result: MicrophoneAccessResult
    func requestAccess() async -> MicrophoneAccessResult { result }
}

@MainActor
final class TestCallAudio: VoiceCallAudio {
    static let utterance = VoiceUtterance(samples: [1, 2, 3], sampleRate: 16_000)

    private var continuation: AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>.Continuation?
    private var playback: CheckedContinuation<Void, Error>?
    private let systemPlayback: SystemVoiceCallAudio?
    private var drainCapture: Task<Void, Never>?
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var playbacks = 0
    private(set) var lastSpeech: SynthesizedSpeech?
    var isPlaying: Bool { playback != nil || systemPlayback?.playbackPosition != nil }
    var hasStartedPlayback: Bool {
        if let systemPlayback { return (systemPlayback.playbackPosition ?? 0) > 0 }
        return isPlaying
    }

    init(systemPlayback: SystemVoiceCallAudio? = nil) {
        self.systemPlayback = systemPlayback
    }

    func start() throws -> AsyncThrowingStream<VoiceTurnSegmenter.Event, Error> {
        starts += 1
        let (stream, continuation) = AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>.makeStream()
        self.continuation = continuation
        if let systemPlayback {
            let capture = try systemPlayback.start()
            // Keep the engine active for duplex playback and discard ambient capture.
            drainCapture = Task {
                do {
                    for try await _ in capture {
                        try Task.checkCancellation()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        return stream
    }
    func setSpeakerEnabled(_ enabled: Bool) throws {
        try systemPlayback?.setSpeakerEnabled(enabled)
    }
    func play(_ speech: SynthesizedSpeech) async throws {
        playbacks += 1
        lastSpeech = speech
        if let systemPlayback {
            try await systemPlayback.play(speech)
            return
        }
        try await withCheckedThrowingContinuation { playback = $0 }
    }
    func finishPlayback() {
        let current = playback
        playback = nil
        current?.resume()
    }
    func stopPlayback() {
        systemPlayback?.stopPlayback()
        let current = playback
        playback = nil
        current?.resume(throwing: CancellationError())
    }
    func stop() {
        stops += 1
        drainCapture?.cancel()
        drainCapture = nil
        systemPlayback?.stop()
        stopPlayback()
        continuation?.finish()
        continuation = nil
    }
    func disconnect() { continuation?.finish(throwing: VoiceCallAudioError.routeChanged) }
    func interruptPlaybackAndCapture() {
        let current = playback
        playback = nil
        current?.resume(throwing: VoiceCallAudioError.interrupted)
        continuation?.finish(throwing: VoiceCallAudioError.interrupted)
    }
    func emit(_ event: VoiceTurnSegmenter.Event) { continuation?.yield(event) }
    func emitUtterance(_ utterance: VoiceUtterance? = nil) {
        emit(.started)
        emit(.finished(utterance ?? Self.utterance))
    }
}

@MainActor
private final class TestCallTurns: VoiceCallTurns {
    private(set) var requests = 0
    private(set) var completed = 0

    func prepare() throws { }
    func respond(
        to recording: RecordedVoice, beforeSpeech: @MainActor (SynthesizedSpeech) async throws -> Void
    ) async throws {
        requests += 1
        try await beforeSpeech(SynthesizedSpeech(data: Data([1]), mimeType: "audio/wav"))
        completed += 1
    }
}
