import AVFoundation
import Foundation
import os

enum VoiceCallAudioError: Error, LocalizedError {
    case inputUnavailable
    case interrupted
    case routeChanged
    case captureOverrun

    var errorDescription: String? {
        switch self {
        case .inputUnavailable: AppLocalization.string("当前音频设备无法开启语音通话。")
        case .interrupted: AppLocalization.string("通话被系统中断。")
        case .routeChanged: AppLocalization.string("音频设备已变更，请重新拨打。")
        case .captureOverrun: AppLocalization.string("通话音频处理超时，请重新拨打。")
        }
    }
}

/// Owns the microphone and playback together for the entire call.
@MainActor
protocol VoiceCallAudio: AnyObject {
    func start() throws -> AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>
    func setSpeakerEnabled(_ enabled: Bool) throws
    func play(_ speech: SynthesizedSpeech) async throws
    func stopPlayback()
    func stop()
}

@MainActor
final class SystemVoiceCallAudio: VoiceCallAudio {
    private typealias Capture = AsyncThrowingStream<VoiceTurnSegmenter.Event, Error>

    private struct Playback {
        let id: UUID
        let player: AVAudioPlayer
        let delegate: PlaybackDelegate
        let completion: CheckedContinuation<Void, Error>
    }

    private final class PlaybackDelegate: NSObject, AVAudioPlayerDelegate {
        private let onFinish: @MainActor @Sendable (Bool) -> Void

        init(onFinish: @escaping @MainActor @Sendable (Bool) -> Void) {
            self.onFinish = onFinish
        }

        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            reportCompletion(success: flag)
        }

        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
            reportCompletion(success: false)
        }

        private func reportCompletion(success: Bool) {
            Task { @MainActor [onFinish] in onFinish(success) }
        }
    }

    private let logger: any AppLogging
    private var engine: AVAudioEngine?
    private var playback: Playback?
    private var inputEvents: Capture.Continuation?
    private var observers: [NSObjectProtocol] = []
    private var ownsSession = false
    private var captureID: UUID?

    init(logger: any AppLogging = NullLogger()) {
        self.logger = logger
    }

    var playbackPosition: TimeInterval? {
        guard let player = playback?.player, player.isPlaying else { return nil }
        return player.currentTime
    }

    func start() throws -> AsyncThrowingStream<VoiceTurnSegmenter.Event, Error> {
        stop()
        #if targetEnvironment(simulator)
        let runtime = ProcessInfo.processInfo.operatingSystemVersion
        // The standard 27.2 runtime can abort the process during RemoteIO startup.
        // The Duo runtime has a separate build with working voice-processing input.
        let isAffectedVersion = runtime.majorVersion == 27 && runtime.minorVersion == 2
        let isVerifiedDuoRuntime = ProcessInfo.processInfo.operatingSystemVersionString.hasSuffix("(Build 24B91016s)")
        guard !isAffectedVersion || isVerifiedDuoRuntime else {
            throw VoiceCallAudioError.inputUnavailable
        }
        #endif
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try session.setActive(true)
            ownsSession = true
            guard session.isInputAvailable, !session.currentRoute.inputs.isEmpty,
                  session.inputNumberOfChannels > 0 else {
                throw VoiceCallAudioError.inputUnavailable
            }
            let captureEngine = AVAudioEngine()
            let input = captureEngine.inputNode
            let hardwareFormat = input.inputFormat(forBus: 0)
            guard hardwareFormat.channelCount > 0, hardwareFormat.sampleRate > 0 else {
                throw VoiceCallAudioError.inputUnavailable
            }
            try input.setVoiceProcessingEnabled(true)
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
                  let initial = VoiceTurnSegmenter(sampleRate: format.sampleRate) else {
                throw VoiceCallAudioError.inputUnavailable
            }

            let segmenter = OSAllocatedUnfairLock(initialState: initial)
            let (stream, events) = Capture.makeStream(bufferingPolicy: .bufferingOldest(4))
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                guard let samples = buffer.floatChannelData?.pointee else {
                    events.finish(throwing: VoiceCallAudioError.inputUnavailable)
                    return
                }
                let channel = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
                segmenter.withLockUnchecked { detector in
                    detector.ingest(channel) { event in
                        if case .dropped = events.yield(event) {
                            events.finish(throwing: VoiceCallAudioError.captureOverrun)
                        }
                    }
                }
            }
            engine = captureEngine
            inputEvents = events
            try captureEngine.start()
            let id = UUID()
            captureID = id
            observeAudioChanges(session: session, engine: captureEngine, captureID: id)
            return stream
        } catch {
            stop()
            throw VoiceCallAudioError.inputUnavailable
        }
    }

    func setSpeakerEnabled(_ enabled: Bool) throws {
        guard ownsSession else { throw VoiceCallAudioError.inputUnavailable }
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
        } catch {
            throw VoiceCallAudioError.routeChanged
        }
    }

    func play(_ speech: SynthesizedSpeech) async throws {
        try Task.checkCancellation()
        guard ownsSession, !speech.data.isEmpty else { throw EverlyError.audioPlaybackFailed }
        stopPlayback()

        let audio: AVAudioPlayer
        do {
            audio = try AVAudioPlayer(data: speech.data)
        } catch {
            throw EverlyError.audioPlaybackFailed
        }
        let id = UUID()
        let delegate = PlaybackDelegate { [weak self] succeeded in
            self?.finishPlayback(id: id, error: succeeded ? nil : EverlyError.audioPlaybackFailed)
        }
        audio.delegate = delegate
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                playback = Playback(id: id, player: audio, delegate: delegate, completion: continuation)
                if !audio.play() { finishPlayback(id: id, error: EverlyError.audioPlaybackFailed) }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finishPlayback(id: id, error: CancellationError()) }
        }
    }

    func stopPlayback() {
        stopPlayback(throwing: CancellationError())
    }

    private func stopPlayback(throwing error: any Error) {
        guard let id = playback?.id else { return }
        finishPlayback(id: id, error: error)
    }

    func stop() {
        releaseAudio(interruption: nil)
    }

    private func releaseAudio(interruption: VoiceCallAudioError?) {
        captureID = nil
        // Capture and playback may each be waiting when the route fails.
        // Both must receive the interruption before the session resolves it.
        if let interruption {
            inputEvents?.finish(throwing: interruption)
            stopPlayback(throwing: interruption)
        } else {
            inputEvents?.finish()
            stopPlayback()
        }
        inputEvents = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        if ownsSession {
            ownsSession = false
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                logger.error("Unable to release the call audio session.")
            }
        }
    }

    private func finishPlayback(id: UUID, error: Error?) {
        guard let pending = playback, pending.id == id else { return }
        playback = nil
        pending.player.delegate = nil
        if let error {
            pending.player.stop()
            pending.completion.resume(throwing: error)
        } else {
            pending.completion.resume()
        }
    }

    private func observeAudioChanges(session: AVAudioSession, engine: AVAudioEngine, captureID: UUID) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: nil
        ) { [weak self] notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                self?.interrupt(.interrupted, captureID: captureID)
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // Discard the old audio objects. The next user-initiated call creates a new session.
            Task { @MainActor in
                self?.interrupt(.interrupted, captureID: captureID)
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: nil
        ) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in
                self?.interrupt(.routeChanged, captureID: captureID)
            }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                self.interrupt(.routeChanged, captureID: captureID)
            }
        })
    }

    private func interrupt(_ error: VoiceCallAudioError, captureID: UUID) {
        guard captureID == self.captureID else { return }
        releaseAudio(interruption: error)
    }
}
