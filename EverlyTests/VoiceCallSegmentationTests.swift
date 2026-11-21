import AVFoundation
import os
import XCTest
@testable import Everly

final class VoiceCallSegmentationTests: XCTestCase {
    @MainActor
    func testSimulatorVoiceChatCaptureReceivesHardwareFrames() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SIMULATOR_CAPTURE"] == "1" else {
            throw XCTSkip("Run on an isolated simulator with microphone access granted.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try session.setActive(true)
        addTeardownBlock { @MainActor in
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        XCTAssertTrue(session.isInputAvailable)
        XCTAssertFalse(session.currentRoute.inputs.isEmpty)

        let engine = AVAudioEngine()
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            return XCTFail("The simulator did not expose a usable input format.")
        }
        let captured = expectation(description: "Received microphone frames")
        let received = OSAllocatedUnfairLock(initialState: false)
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            guard buffer.frameLength > 0 else { return }
            let isFirst = received.withLock { didReceive in
                guard !didReceive else { return false }
                didReceive = true
                return true
            }
            if isFirst { captured.fulfill() }
        }
        defer {
            input.removeTap(onBus: 0)
            engine.stop()
        }
        try engine.start()
        await fulfillment(of: [captured], timeout: 5)
    }

    @MainActor
    func testSimulatorProductionCallPlaysWhileCaptureIsActive() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SIMULATOR_CAPTURE"] == "1" else {
            throw XCTSkip("Run on the verified Duo simulator runtime with microphone access granted.")
        }
        let audio = SystemVoiceCallAudio()
        let capture = try audio.start()
        defer { audio.stop() }
        XCTAssertFalse(AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty)
        XCTAssertFalse(AVAudioSession.sharedInstance().currentRoute.outputs.isEmpty)
        let recording = try makePlaybackSample()
        let timeout = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(5))
                audio.stopPlayback()
            } catch is CancellationError {
                return
            }
        }
        defer { timeout.cancel() }
        let startedAt = ContinuousClock.now
        try await audio.play(SynthesizedSpeech(data: recording.data, mimeType: recording.mimeType))
        XCTAssertGreaterThanOrEqual(startedAt.duration(to: .now), .milliseconds(800))

        audio.stop()
        for try await _ in capture {
            // Buffered capture events may remain when the session stops.
        }
        XCTAssertThrowsError(try audio.setSpeakerEnabled(true))
    }

    @MainActor
    func testSimulatorCancellingPlaybackAllowsAnotherReply() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SIMULATOR_CAPTURE"] == "1" else {
            throw XCTSkip("Run on the verified Duo simulator runtime with microphone access granted.")
        }
        let audio = SystemVoiceCallAudio()
        _ = try audio.start()
        defer { audio.stop() }
        let recording = try makePlaybackSample()
        let speech = SynthesizedSpeech(data: recording.data, mimeType: recording.mimeType)
        let timeout = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(5))
                audio.stopPlayback()
            } catch is CancellationError {
                return
            }
        }
        defer { timeout.cancel() }

        let first = Task { try await audio.play(speech) }
        let deadline = ContinuousClock.now + .milliseconds(800)
        while audio.playbackPosition == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(audio.playbackPosition)
        first.cancel()
        do {
            try await first.value
            XCTFail("A cancelled playback unexpectedly completed.")
        } catch is CancellationError {
            XCTAssertNil(audio.playbackPosition)
            XCTAssertLessThan(ContinuousClock.now, deadline)
        }

        let replacementStart = ContinuousClock.now
        try await audio.play(speech)
        XCTAssertGreaterThanOrEqual(replacementStart.duration(to: .now), .milliseconds(800))
        XCTAssertNil(audio.playbackPosition)
    }

    @MainActor
    func testSimulatorAudioNotificationsEndBothStreamsAndAllowRedial() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SIMULATOR_CAPTURE"] == "1" else {
            throw XCTSkip("Run on the verified Duo simulator runtime with microphone access granted.")
        }
        let audio = SystemVoiceCallAudio()
        let session = AVAudioSession.sharedInstance()
        let recording = try makePlaybackSample()
        let speech = SynthesizedSpeech(data: recording.data, mimeType: recording.mimeType)
        let notifications: [(Notification, VoiceCallAudioError)] = [
            (Notification(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
            ]), .interrupted),
            (Notification(name: AVAudioSession.routeChangeNotification, object: session, userInfo: [
                AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            ]), .routeChanged),
            (Notification(name: AVAudioSession.mediaServicesWereResetNotification, object: nil), .interrupted)
        ]
        for (notification, expected) in notifications {
            let capture = try audio.start()
            defer { audio.stop() }
            let playback = Task { try await audio.play(speech) }
            let deadline = ContinuousClock.now + .milliseconds(750)
            while audio.playbackPosition == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNotNil(audio.playbackPosition)
            let timeout = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(3))
                    audio.stop()
                } catch is CancellationError {
                    return
                }
            }
            defer { timeout.cancel() }
            NotificationCenter.default.post(notification)
            do {
                try await playback.value
                XCTFail("The old reply finished after audio was interrupted.")
            } catch {
                XCTAssertEqual(error as? VoiceCallAudioError, expected)
            }
            do {
                for try await _ in capture {
                    // Consume any buffered events before the interruption.
                }
                XCTFail("Capture ended without reporting the interruption.")
            } catch {
                XCTAssertEqual(error as? VoiceCallAudioError, expected)
            }
            XCTAssertNil(audio.playbackPosition)
            XCTAssertThrowsError(try audio.setSpeakerEnabled(true))
        }
        _ = try audio.start()
        defer { audio.stop() }
        try audio.setSpeakerEnabled(true)
        try audio.setSpeakerEnabled(false)
    }

    @MainActor
    func testSimulatorPlaybackAdvancesAudioClock() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SIMULATOR_PLAYBACK"] == "1" else {
            throw XCTSkip("Run the system audio playback probe on an isolated simulator.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        addTeardownBlock { @MainActor in
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        XCTAssertFalse(session.currentRoute.outputs.isEmpty)
        let recording = try makePlaybackSample()
        let player = try AVAudioPlayer(data: recording.data)
        guard player.play() else { return XCTFail("The system player declined to start.") }
        defer { player.stop() }
        let deadline = ContinuousClock.now + .seconds(2)
        var observedProgress = false
        while player.isPlaying, ContinuousClock.now < deadline {
            observedProgress = observedProgress || player.currentTime > 0
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(observedProgress)
        XCTAssertFalse(player.isPlaying)
    }

    private func makePlaybackSample() throws -> RecordedVoice {
        let sampleRate = 16_000
        let samples = (0..<sampleRate).map { frame in
            Int16(sin(Double(frame) * 2 * .pi * 440 / Double(sampleRate)) * 1_000)
        }
        return try VoiceUtterance(samples: samples, sampleRate: sampleRate).recording()
    }

    func testRejectsImpulseAndFindsTwoUtterancesAcrossCaptureBuffers() throws {
        let sampleRate = 16_000
        var segmenter = try XCTUnwrap(VoiceTurnSegmenter(sampleRate: Double(sampleRate)))
        let window = 320
        var samples = Array(repeating: Float(0.002), count: window * 5)
        samples += Array(repeating: 0.25, count: window)
        samples += Array(repeating: 0.002, count: window * 12)
        samples += Array(repeating: 0.08, count: window * 15)
        samples += Array(repeating: 0.002, count: window * 25)
        samples += Array(repeating: 0.08, count: window * 12)
        samples += Array(repeating: 0, count: window * 25)
        var events: [VoiceTurnSegmenter.Event] = []
        let captureFrames = 509
        for offset in stride(from: 0, to: samples.count, by: captureFrames) {
            let chunk = Array(samples[offset..<min(offset + captureFrames, samples.count)])
            chunk.withUnsafeBufferPointer { segmenter.ingest($0) { events.append($0) } }
        }

        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events.first, .started)
        guard events.count == 4, case .finished(let first) = events[1],
              case .started = events[2], case .finished(let second) = events[3] else { return }
        XCTAssertGreaterThan(first.samples.count, second.samples.count)
        let recording = try first.recording()
        XCTAssertEqual(recording.mimeType, "audio/wav")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) } // Synthetic test fixture.
        try recording.data.write(to: url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, Int64(first.samples.count))
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.sampleRate, Double(sampleRate))
    }

    func testContinuousNoiseHasBoundedUtteranceAndMustPauseBeforeRestarting() throws {
        var segmenter = try XCTUnwrap(VoiceTurnSegmenter(sampleRate: 8_000))
        let loud = Array(repeating: Float(0.08), count: 160)
        let quiet = Array(repeating: Float.zero, count: 160)
        var events: [VoiceTurnSegmenter.Event] = []
        for _ in 0..<1_300 {
            loud.withUnsafeBufferPointer { segmenter.ingest($0) { events.append($0) } }
        }
        XCTAssertEqual(events.count, 2)
        guard events.count == 2, case .finished(let utterance) = events[1] else { return }
        XCTAssertLessThanOrEqual(utterance.samples.count, 24 * 8_000)
        for _ in 0..<24 {
            quiet.withUnsafeBufferPointer { segmenter.ingest($0) { events.append($0) } }
        }
        for _ in 0..<4 {
            loud.withUnsafeBufferPointer { segmenter.ingest($0) { events.append($0) } }
        }
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events.last, .started)
    }
}
