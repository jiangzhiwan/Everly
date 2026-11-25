import Foundation
import Observation

enum VoiceCallPhase: Equatable {
    case idle, preparing, listening, processing, responding, interrupted, ended, failed(String)
}

@MainActor
protocol VoiceCallTurns: AnyObject {
    func prepare() throws
    func respond(to recording: RecordedVoice, beforeSpeech: @MainActor (SynthesizedSpeech) async throws -> Void) async throws
}

@MainActor
@Observable
final class VoiceCallSession {
    private struct PendingTurn {
        let session: UUID
        let turn: UUID
        let utterance: VoiceUtterance
        let acceptedAt: ContinuousClock.Instant
    }

    private(set) var phase: VoiceCallPhase = .idle
    private(set) var speakerEnabled = false

    private let authorization: any MicrophoneAccessAuthorizing
    private let audio: any VoiceCallAudio
    private var preparationTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var turnTask: Task<Void, Never>?
    private var sessionID: UUID?
    private var isApplicationActive = true
    private var hasMicrophoneGrant = false
    private var latestTurnID: UUID?
    private var isCollecting = false
    private var pending: PendingTurn?
    private var onConnected: ((UUID) -> Void)?
    private var turns: (any VoiceCallTurns)?
    private let logger = SafeLogger(category: "VoiceCall")

    init(authorization: any MicrophoneAccessAuthorizing, audio: any VoiceCallAudio) {
        self.authorization = authorization
        self.audio = audio
    }

    var isConnected: Bool {
        switch phase {
        case .listening, .processing, .responding, .interrupted: true
        default: false
        }
    }

    @discardableResult
    func start(turns: any VoiceCallTurns, onConnected: ((UUID) -> Void)? = nil) -> Bool {
        guard sessionID == nil, isApplicationActive else { return false }
        let id = UUID()
        sessionID = id
        self.turns = turns
        self.onConnected = onConnected
        phase = .preparing
        speakerEnabled = false
        preparationTask = Task { [weak self, authorization] in
            guard self?.sessionID == id, !Task.isCancelled else { return }
            do {
                try turns.prepare()
                let access = await authorization.requestAccess()
                guard let self, sessionID == id, !Task.isCancelled else { return }
                guard access == .granted else { throw EverlyError.microphonePermissionDenied }
                preparationTask = nil
                hasMicrophoneGrant = true
                startCaptureIfReady()
            } catch {
                if let self, sessionID == id, !Task.isCancelled { fail(error) }
            }
        }
        return true
    }

    func setApplicationActive(_ isActive: Bool) {
        isApplicationActive = isActive
        if isActive {
            startCaptureIfReady()
        } else if isConnected {
            end()
        }
    }

    private func startCaptureIfReady() {
        // The system permission prompt may leave the scene inactive when access returns.
        guard isApplicationActive, phase == .preparing, hasMicrophoneGrant, let id = sessionID else { return }
        do {
            let input = try audio.start()
            phase = .listening
            onConnected?(id)
            onConnected = nil
            captureTask = Task { [weak self] in
                guard let self else { return }
                do {
                    for try await event in input {
                        guard sessionID == id, !Task.isCancelled else { return }
                        receive(event, session: id)
                    }
                    if sessionID == id, !Task.isCancelled { finish(as: .ended) }
                } catch {
                    if sessionID == id, !Task.isCancelled { fail(error) }
                }
            }
        } catch {
            fail(error)
        }
    }

    func end() {
        guard sessionID != nil else { return }
        finish(as: .ended)
    }

    func toggleSpeaker() {
        guard isConnected else { return }
        do {
            try audio.setSpeakerEnabled(!speakerEnabled)
            speakerEnabled.toggle()
        } catch {
            fail(error)
        }
    }

    private func receive(_ event: VoiceTurnSegmenter.Event, session: UUID) {
        switch event {
        case .started:
            guard !isCollecting else { return }
            isCollecting = true
            let isInterrupting = phase == .processing || phase == .responding
            pending = nil
            latestTurnID = UUID()
            turnTask?.cancel()
            audio.stopPlayback()
            phase = isInterrupting ? .interrupted : .listening
        case .finished(let utterance):
            guard isCollecting, let turn = latestTurnID else { return }
            isCollecting = false
            pending = PendingTurn(session: session, turn: turn, utterance: utterance, acceptedAt: .now)
            phase = .processing
            startPendingTurn()
        }
    }

    private func startPendingTurn() {
        guard turnTask == nil, let next = pending, let turns, isCurrent(next.session, next.turn) else { return }
        pending = nil
        turnTask = Task { [weak self] in
            guard let self else { return }
            defer {
                // The slot remains owned until the cancelled task unwinds.
                turnTask = nil
                startPendingTurn()
            }
            do {
                let prepareAudio = Task.detached(priority: .userInitiated) { try next.utterance.recording() }
                let recording = try await withTaskCancellationHandler {
                    try await prepareAudio.value
                } onCancel: {
                    prepareAudio.cancel()
                }
                try requireCurrent(next.session, next.turn)
                try await turns.respond(to: recording) { speech in
                    try self.requireCurrent(next.session, next.turn)
                    self.phase = .responding
                    let elapsed = next.acceptedAt.duration(to: .now)
                    self.logger.info("Call requested playback end_of_utterance_to_play_request_ms=\(Int(elapsed / .milliseconds(1)))")
                    try await self.audio.play(speech)
                    try self.requireCurrent(next.session, next.turn)
                    self.phase = .processing
                }
                try requireCurrent(next.session, next.turn)
                phase = .listening
            } catch is CancellationError {
                if isCurrent(next.session, next.turn), !Task.isCancelled { finish(as: .ended) }
            } catch {
                if isCurrent(next.session, next.turn), !Task.isCancelled { fail(error) }
            }
        }
    }

    private func isCurrent(_ session: UUID, _ turn: UUID) -> Bool {
        sessionID == session && latestTurnID == turn
    }

    private func requireCurrent(_ session: UUID, _ turn: UUID) throws {
        guard isCurrent(session, turn), !Task.isCancelled else { throw CancellationError() }
    }

    private func fail(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription
            ?? AppLocalization.string("语音通话暂时无法继续。")
        finish(as: .failed(message))
    }

    private func finish(as newPhase: VoiceCallPhase) {
        sessionID = nil
        hasMicrophoneGrant = false
        latestTurnID = nil
        isCollecting = false
        pending = nil
        turns = nil
        onConnected = nil
        preparationTask?.cancel()
        preparationTask = nil
        captureTask?.cancel()
        captureTask = nil
        turnTask?.cancel()
        audio.stop()
        phase = newPhase
    }
}
