import Foundation
import UniformTypeIdentifiers

struct ChatAudioService: ChatAudioHandling, Sendable {
    private enum Limits {
        static let maximumBytes = 25 * 1_024 * 1_024
    }

    private let mediaStore: any MediaStoring

    init(mediaStore: any MediaStoring) {
        self.mediaStore = mediaStore
    }

    func store(_ audio: RecordedVoice) async throws -> StoredMediaFile {
        try validate(data: audio.data, mimeType: audio.mimeType)
        return try await mediaStore.save(audio.data, kind: .audio, fileExtension: audio.fileExtension)
    }

    func store(_ speech: SynthesizedSpeech) async throws -> StoredMediaFile {
        try validate(data: speech.data, mimeType: speech.mimeType)
        let fileExtension = UTType(mimeType: speech.mimeType)?.preferredFilenameExtension
            ?? Self.fallbackExtension(for: speech.mimeType)
        return try await mediaStore.save(speech.data, kind: .audio, fileExtension: fileExtension)
    }

    func data(relativePath: String) async throws -> Data {
        try await mediaStore.data(for: relativePath)
    }

    func delete(relativePath: String) async throws {
        try await mediaStore.delete(relativePath: relativePath)
    }

    private func validate(data: Data, mimeType: String) throws {
        let normalized = mimeType.lowercased()
        guard !data.isEmpty,
              data.count <= Limits.maximumBytes,
              normalized.hasPrefix("audio/") else {
            throw EverlyError.invalidAudioData
        }
    }

    private static func fallbackExtension(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "audio/mpeg": "mp3"
        case "audio/wav", "audio/x-wav": "wav"
        case "audio/ogg": "ogg"
        case "audio/webm": "webm"
        default: "m4a"
        }
    }
}
