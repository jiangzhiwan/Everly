import Foundation

enum MicrophoneAccessResult: Equatable, Sendable {
    case granted
    case denied
}

enum VoiceRecordingState: Equatable, Sendable {
    case idle
    case recording(startedAt: Date)
    case processing
}

struct RecordedVoice: Equatable, Sendable {
    let data: Data
    let mimeType: String
    let fileExtension: String
    let duration: TimeInterval
}

struct SpeechTranscription: Equatable, Sendable {
    let text: String
}

struct SynthesizedSpeech: Equatable, Sendable {
    let data: Data
    let mimeType: String
}

protocol MicrophoneAccessAuthorizing: Sendable {
    func requestAccess() async -> MicrophoneAccessResult
}

/// Owns the temporary recording file. Cancelling must remove all temporary data.
@MainActor
protocol VoiceRecording: AnyObject {
    var isRecording: Bool { get }
    func start() throws
    func finish() async throws -> RecordedVoice
    func cancel()
}

protocol SpeechTranscribing: Sendable {
    func transcribe(
        configuration: ModelServiceConfiguration,
        audio: RecordedVoice
    ) async throws -> SpeechTranscription
}

protocol SpeechSynthesizing: Sendable {
    func synthesize(
        configuration: ModelServiceConfiguration,
        text: String,
        voice: String
    ) async throws -> SynthesizedSpeech
}

protocol ChatAudioHandling: Sendable {
    func store(_ audio: RecordedVoice) async throws -> StoredMediaFile
    func store(_ speech: SynthesizedSpeech) async throws -> StoredMediaFile
    func data(relativePath: String) async throws -> Data
    func delete(relativePath: String) async throws
}

enum AudioPlaybackEvent: Equatable, Sendable {
    case finished
    case failed(String)
}

@MainActor
protocol AudioPlaying: AnyObject {
    var playingAttachmentID: String? { get }
    func play(data: Data, attachmentID: String, onEvent: @escaping @MainActor (AudioPlaybackEvent) -> Void) throws
    func stop()
}
