import Foundation

struct OpenAICompatibleSpeechTranscriber: SpeechTranscribing, Sendable {
    private let requestPerformer: any OpenAIRequestPerforming

    init(requestPerformer: any OpenAIRequestPerforming = OpenAICompatibleAPIClient()) {
        self.requestPerformer = requestPerformer
    }

    func transcribe(
        configuration: ModelServiceConfiguration,
        audio: RecordedVoice
    ) async throws -> SpeechTranscription {
        let boundary = "EverlyBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let body = MultipartFormData(boundary: boundary)
            .addingText(name: "model", value: configuration.modelName)
            .addingFile(
                name: "file",
                fileName: "recording.\(audio.fileExtension)",
                mimeType: audio.mimeType,
                data: audio.data
            )
            .data
        let responseData = try await requestPerformer.perform(
            OpenAIAPIRequest(
                path: "audio/transcriptions",
                method: .post,
                body: body,
                contentType: "multipart/form-data; boundary=\(boundary)"
            ),
            baseURL: configuration.baseURL,
            apiKey: configuration.apiKey
        )
        let response: SpeechTranscriptionResponseDTO
        do {
            response = try JSONDecoder().decode(SpeechTranscriptionResponseDTO.self, from: responseData)
        } catch {
            throw ModelServiceError.decodingFailed
        }
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ModelServiceError.invalidResponse }
        return SpeechTranscription(text: text)
    }
}

struct OpenAICompatibleSpeechSynthesizer: SpeechSynthesizing, Sendable {
    private let requestPerformer: any OpenAIRequestPerforming

    init(requestPerformer: any OpenAIRequestPerforming = OpenAICompatibleAPIClient()) {
        self.requestPerformer = requestPerformer
    }

    func synthesize(
        configuration: ModelServiceConfiguration,
        text: String,
        voice: String
    ) async throws -> SynthesizedSpeech {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { throw ModelServiceError.invalidResponse }
        guard !trimmedVoice.isEmpty else { throw EverlyError.ttsVoiceRequired }
        let body: Data
        do {
            body = try JSONEncoder().encode(SpeechSynthesisRequestDTO(
                model: configuration.modelName,
                input: trimmedText,
                voice: trimmedVoice
            ))
        } catch {
            throw ModelServiceError.invalidResponse
        }
        let data = try await requestPerformer.perform(
            OpenAIAPIRequest(
                path: "audio/speech",
                method: .post,
                body: body,
                contentType: "application/json",
                accept: "audio/*"
            ),
            baseURL: configuration.baseURL,
            apiKey: configuration.apiKey
        )
        guard !data.isEmpty, let mimeType = detectedMIMEType(data) else {
            throw ModelServiceError.invalidResponse
        }
        return SynthesizedSpeech(data: data, mimeType: mimeType)
    }

    private func detectedMIMEType(_ data: Data) -> String? {
        if data.starts(with: [0x52, 0x49, 0x46, 0x46]) { return "audio/wav" }
        if data.starts(with: [0x4F, 0x67, 0x67, 0x53]) { return "audio/ogg" }
        if data.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "audio/webm" }
        if data.starts(with: [0x49, 0x44, 0x33])
            || (data.count >= 2 && data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) {
            return "audio/mpeg"
        }
        if data.count >= 8,
           String(data: data[4..<8], encoding: .ascii) == "ftyp" {
            return "audio/mp4"
        }
        return nil
    }
}

private struct SpeechTranscriptionResponseDTO: Decodable {
    let text: String
}

private struct SpeechSynthesisRequestDTO: Encodable {
    let model: String
    let input: String
    let voice: String
}

private struct MultipartFormData {
    let boundary: String
    private(set) var data = Data()

    func addingText(name: String, value: String) -> MultipartFormData {
        var copy = self
        copy.append("--\(boundary)\r\n")
        copy.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        copy.append("\(value)\r\n")
        return copy
    }

    func addingFile(name: String, fileName: String, mimeType: String, data: Data) -> MultipartFormData {
        var copy = self
        copy.append("--\(boundary)\r\n")
        copy.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n")
        copy.append("Content-Type: \(mimeType)\r\n\r\n")
        copy.data.append(data)
        copy.append("\r\n--\(boundary)--\r\n")
        return copy
    }

    private mutating func append(_ value: String) {
        if let encoded = value.data(using: .utf8) {
            data.append(encoded)
        }
    }
}
