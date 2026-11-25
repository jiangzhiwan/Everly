import Foundation

/// The cloud AI gateway client. Charges credits per call; the upstream key
/// lives only on the server.
struct EverlyCloudCapability: Hashable, Sendable {
    let rawValue: String

    static let chat = EverlyCloudCapability(rawValue: "chat")
    static let vision = EverlyCloudCapability(rawValue: "vision")
    static let image = EverlyCloudCapability(rawValue: "image")
}

/// Transport for streaming gateway responses: status code first, then SSE
/// lines, with cancellation wired through to the URL session task.
protocol EverlyCloudStreamTransporting: Sendable {
    func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse
    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse
}

actor EverlyCloudStreamTransport: EverlyCloudStreamTransporting {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse {
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SupabaseError.invalidResponse
        }

        let lines = AsyncThrowingStream<String, Error> { continuation in
            let reader = Task {
                do {
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }

        return ServerSentEventHTTPResponse(statusCode: httpResponse.statusCode, lines: lines)
    }

    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse {
        do {
            let (data, response) = try await session.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            return SupabaseTransportResponse(data: data, statusCode: statusCode)
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch is URLError {
            throw SupabaseError.networkUnavailable
        }
    }
}

@MainActor
protocol CloudChatServing {
    func streamCloudChat(
        messages: [ChatCompletionMessage], capability: EverlyCloudCapability
    ) async throws -> AsyncThrowingStream<String, Error>
    func generateCloudImage(prompt: String) async throws -> GeneratedImagePayload
    func friendlyMessage(for error: Error) -> String
}

/// Chat and image generation through the per-call billing gateway.
final class EverlyCloudChatService {
    private enum Limits {
        static let maximumStreamBytes = 8 * 1_024 * 1_024
        static let maximumResponseBytes = 32 * 1_024 * 1_024
    }

    private let transport: any EverlyCloudStreamTransporting

    init(transport: any EverlyCloudStreamTransporting = EverlyCloudStreamTransport()) {
        self.transport = transport
    }

    // MARK: - Requests

    private func makeRequest(
        capability: EverlyCloudCapability,
        accessToken: String,
        requestID: String,
        body: [String: Any?]
    ) throws -> URLRequest {
        guard var components = URLComponents(
            url: SupabaseConfiguration.functionURL("ai-gateway"),
            resolvingAgainstBaseURL: false
        ) else { throw SupabaseError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "cap", value: capability.rawValue)]
        guard let url = components.url else { throw SupabaseError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(requestID, forHTTPHeaderField: "x-everly-request-id")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Provider-neutral message → OpenAI wire format.
    private static func wireMessages(_ messages: [ChatCompletionMessage]) -> [[String: Any?]] {
        messages.map { message in
            let textPart: [String: Any] = [
                "type": "text",
                "text": message.content.isEmpty ? " " : message.content,
            ]
            let imageParts: [[String: Any]] = message.images.map { image in
                [
                    "type": "image_url",
                    "image_url": ["url": "data:\(image.mimeType);base64,\(image.data.base64EncodedString())"],
                ]
            }
            let contentValue: Any
            if imageParts.isEmpty {
                contentValue = message.content.isEmpty ? " " : message.content
            } else {
                contentValue = [textPart] + imageParts
            }
            return ["role": message.role.rawValue, "content": contentValue]
        }
    }

    private static func decodeError(_ response: SupabaseTransportResponse) -> SupabaseError {
        gatewayError(fromBody: String(decoding: response.data, as: UTF8.self), status: response.statusCode)
    }

    // MARK: - Chat / vision streaming

    func streamChat(
        messages: [ChatCompletionMessage],
        model: String?,
        capability: EverlyCloudCapability,
        accessToken: String,
        requestID: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var body: [String: Any?] = [
                        "messages": Self.wireMessages(messages),
                        "stream": true,
                    ]
                    if let model, !model.isEmpty { body["model"] = model }

                    let request = try makeRequest(
                        capability: capability,
                        accessToken: accessToken,
                        requestID: requestID,
                        body: body
                    )
                    let response = try await transport.stream(request)
                    guard response.statusCode != 401 else {
                        throw SupabaseError.authenticationRequired
                    }
                    guard (200..<300).contains(response.statusCode) else {
                        // Buffer the error body to surface the gateway's code.
                        var errorText = ""
                        for try await line in response.lines {
                            errorText += line
                            if errorText.count > 2_000 { break }
                        }
                        throw Self.gatewayError(fromBody: errorText, status: response.statusCode)
                    }

                    var receivedText = false
                    var receivedBytes = 0
                    for try await line in response.lines {
                        try Task.checkCancellation()
                        let lineBytes = line.utf8.count + 2
                        guard lineBytes <= Limits.maximumStreamBytes - receivedBytes else {
                            throw SupabaseError.invalidResponse
                        }
                        receivedBytes += lineBytes

                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" {
                            guard receivedText else { throw SupabaseError.invalidResponse }
                            continuation.finish()
                            return
                        }
                        if let envelope = try? JSONDecoder().decode(GatewayErrorEnvelope.self, from: Data(payload.utf8)) {
                            throw Self.mapGatewayError(envelope.error, status: 502)
                        }
                        guard let delta = Self.deltaContent(fromPayload: payload) else { continue }
                        guard !delta.isEmpty else { continue }
                        receivedText = true
                        continuation.yield(delta)
                    }
                    throw SupabaseError.invalidResponse
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as SupabaseError {
                    continuation.finish(throwing: error)
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch is URLError {
                    continuation.finish(throwing: SupabaseError.networkUnavailable)
                } catch {
                    continuation.finish(throwing: SupabaseError.invalidResponse)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Extracts `.choices[0].delta.content` from one SSE payload.
    static func deltaContent(fromPayload payload: String) -> String? {
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first,
              let delta = first["delta"] as? [String: Any] else { return nil }
        // The delta may carry content, or only a role on the first chunk.
        if let content = delta["content"] as? String { return content }
        return ""
    }

    private static func gatewayError(fromBody body: String, status: Int) -> SupabaseError {
        let data = Data(body.utf8)
        let decoder = JSONDecoder()
        let payload = (try? decoder.decode(GatewayErrorEnvelope.self, from: data))?.error
            ?? (try? decoder.decode(SupabaseErrorPayload.self, from: data))
        return mapGatewayError(payload, status: status)
    }

    private struct GatewayErrorEnvelope: Decodable {
        let error: SupabaseErrorPayload
    }

    private static func mapGatewayError(_ payload: SupabaseErrorPayload?, status: Int) -> SupabaseError {
        switch status {
        case 402: return .insufficientCredits
        case 409: return .duplicateRequest
        case 413: return .requestTooLarge
        default: return SupabaseError.from(rpcMessage: payload?.code ?? payload?.message ?? "", status: status)
        }
    }

    // MARK: - Image generation

    func generateImage(
        prompt: String,
        model: String?,
        accessToken: String,
        requestID: String
    ) async throws -> GeneratedImagePayload {
        var body: [String: Any?] = ["prompt": prompt]
        if let model, !model.isEmpty { body["model"] = model }

        let request = try makeRequest(
            capability: .image,
            accessToken: accessToken,
            requestID: requestID,
            body: body
        )
        let result = try await transport.send(request)
        guard result.succeeded else { throw Self.decodeError(result) }

        guard let object = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any],
              let data = object["data"] as? [[String: Any]],
              let first = data.first else {
            throw SupabaseError.invalidResponse
        }
        if let b64 = first["b64_json"] as? String, let bytes = Data(base64Encoded: b64) {
            guard bytes.count <= Limits.maximumResponseBytes else {
                throw SupabaseError.invalidResponse
            }
            return GeneratedImagePayload(data: bytes, mimeType: "image/png")
        }
        throw SupabaseError.invalidResponse
    }
}
