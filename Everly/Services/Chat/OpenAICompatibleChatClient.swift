import Foundation

/// URLSession stays behind a transport protocol and forwards cancellation to its byte task.
actor URLSessionServerSentEventTransport: ServerSentEventHTTPTransporting {
    private let session: URLSession
    private let redirectDelegate: SecureURLSessionDelegate

    init(timeout: TimeInterval = 90) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let delegate = SecureURLSessionDelegate(scope: .sameOrigin)
        redirectDelegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse {
        guard let url = request.url,
              NetworkEndpointPolicy.isAllowedRemoteURL(url) else {
            throw ModelServiceError.invalidBaseURL
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ModelServiceError.invalidResponse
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

        return ServerSentEventHTTPResponse(
            statusCode: httpResponse.statusCode,
            lines: lines
        )
    }
}

/// OpenAI-compatible streaming client that deliberately omits optional generation parameters.
struct OpenAICompatibleChatClient: UsageReportingChatCompletion {
    private enum Limits {
        static let maximumStreamBytes = 8 * 1_024 * 1_024
    }

    private let transport: any ServerSentEventHTTPTransporting
    private let maximumStreamBytes: Int

    init(
        transport: any ServerSentEventHTTPTransporting = URLSessionServerSentEventTransport(),
        maximumStreamBytes: Int = Limits.maximumStreamBytes
    ) {
        self.transport = transport
        self.maximumStreamBytes = maximumStreamBytes
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        streamCompletion(configuration: configuration, messages: messages, onUsage: { _ in })
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage],
        onUsage: @escaping @Sendable (ProviderTokenUsage) async -> Void
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(configuration: configuration, messages: messages)
                    let response = try await transport.stream(request)
                    try validate(statusCode: response.statusCode)

                    var receivedText = false
                    var receivedBytes = 0
                    var tokenUsage: ProviderTokenUsage?
                    for try await line in response.lines {
                        try Task.checkCancellation()
                        // AsyncLineSequence removes delimiters, so reserve two bytes for CRLF.
                        let lineBytes = line.utf8.count + 2
                        guard lineBytes <= maximumStreamBytes - receivedBytes else {
                            throw ModelServiceError.invalidResponse
                        }
                        receivedBytes += lineBytes
                        guard let event = try decodedEvent(from: line) else { continue }
                        switch event {
                        case .done:
                            guard receivedText else { throw ModelServiceError.invalidResponse }
                            if let tokenUsage { await onUsage(tokenUsage) }
                            continuation.finish()
                            return
                        case .chunk(let text, let usage):
                            if let usage { tokenUsage = usage }
                            guard !text.isEmpty else { continue }
                            receivedText = true
                            continuation.yield(text)
                        }
                    }
                    guard receivedText else { throw ModelServiceError.invalidResponse }
                    if let tokenUsage { await onUsage(tokenUsage) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as ModelServiceError {
                    continuation.finish(throwing: error)
                } catch let error as URLError {
                    if error.code == .cancelled {
                        continuation.finish(throwing: CancellationError())
                    } else {
                        continuation.finish(throwing: mappedNetworkError(error))
                    }
                } catch {
                    continuation.finish(throwing: ModelServiceError.networkUnavailable)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeRequest(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) throws -> URLRequest {
        let baseURL = try ModelServiceEndpointValidator.validatedBaseURL(configuration.baseURL)
        let endpoint = baseURL
            .appendingPathComponent("chat")
            .appendingPathComponent("completions")
        let body = OpenAIChatCompletionRequestDTO(
            model: configuration.modelName,
            messages: messages.map(OpenAIChatMessageDTO.init),
            stream: true
        )
        let encodedBody: Data
        do {
            encodedBody = try JSONEncoder().encode(body)
        } catch {
            throw ModelServiceError.invalidResponse
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = HTTPMethod.post.rawValue
        request.httpBody = encodedBody
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func decodedEvent(from line: String) throws -> StreamEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else { return nil }
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst("data:".count)
            .trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]" else { return .done }
        guard let data = payload.data(using: .utf8) else {
            throw ModelServiceError.decodingFailed
        }

        let event: OpenAIChatCompletionChunkDTO
        do {
            event = try JSONDecoder().decode(OpenAIChatCompletionChunkDTO.self, from: data)
        } catch {
            throw ModelServiceError.decodingFailed
        }
        if let code = event.error?.code {
            throw mappedProviderError(code: code)
        }
        return .chunk(event.choices?.first?.delta.content ?? "", event.usage?.value)
    }

    private func validate(statusCode: Int) throws {
        switch statusCode {
        case 200..<300: return
        case 401: throw ModelServiceError.authenticationFailed
        case 403: throw ModelServiceError.accessDenied
        case 404: throw ModelServiceError.endpointNotFound
        case 429: throw ModelServiceError.rateLimited
        case 500..<600: throw ModelServiceError.serviceUnavailable
        default: throw ModelServiceError.httpStatus(statusCode)
        }
    }

    private func mappedProviderError(code: String) -> ModelServiceError {
        switch code.lowercased() {
        case "invalid_api_key", "authentication_error": .authenticationFailed
        case "model_not_found", "not_found_error": .modelUnavailable
        case "rate_limit_exceeded", "insufficient_quota": .rateLimited
        default: .serviceUnavailable
        }
    }

    private func mappedNetworkError(_ error: URLError) -> ModelServiceError {
        switch error.code {
        case .cancelled: .networkUnavailable
        case .timedOut: .timedOut
        default: .networkUnavailable
        }
    }
}

private enum StreamEvent {
    case chunk(String, ProviderTokenUsage?)
    case done
}

private struct OpenAIChatCompletionRequestDTO: Encodable {
    let model: String
    let messages: [OpenAIChatMessageDTO]
    let stream: Bool
}

private struct OpenAIChatMessageDTO: Encodable {
    let role: String
    let content: OpenAIChatContentDTO

    init(_ message: ChatCompletionMessage) {
        role = message.role.rawValue
        if message.images.isEmpty {
            content = .text(message.content)
        } else {
            content = .parts(
                [OpenAIChatContentPartDTO(text: message.content)]
                    + message.images.map(OpenAIChatContentPartDTO.init)
            )
        }
    }
}

private enum OpenAIChatContentDTO: Encodable {
    case text(String)
    case parts([OpenAIChatContentPartDTO])

    func encode(to encoder: Encoder) throws {
        switch self {
        case .text(let text):
            var container = encoder.singleValueContainer()
            try container.encode(text)
        case .parts(let parts):
            var container = encoder.singleValueContainer()
            try container.encode(parts)
        }
    }
}

private struct OpenAIChatContentPartDTO: Encodable {
    let type: String
    let text: String?
    let imageURL: OpenAIChatImageURLDTO?

    init(text: String) {
        type = "text"
        self.text = text
        imageURL = nil
    }

    init(_ image: ChatCompletionImage) {
        type = "image_url"
        text = nil
        imageURL = OpenAIChatImageURLDTO(
            url: "data:\(image.mimeType);base64,\(image.data.base64EncodedString())"
        )
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
    }
}

private struct OpenAIChatImageURLDTO: Encodable {
    let url: String
}

private struct OpenAIChatCompletionChunkDTO: Decodable {
    let choices: [OpenAIChatChoiceDTO]?
    let error: OpenAIChatErrorDTO?

    // Ignore optional incompatible usage metadata from otherwise valid streams.
    var usage: OpenAIChatUsageDTO?

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        choices = try fields.decodeIfPresent([OpenAIChatChoiceDTO].self, forKey: .choices)
        error = try fields.decodeIfPresent(OpenAIChatErrorDTO.self, forKey: .error)
        do {
            usage = try fields.decodeIfPresent(OpenAIChatUsageDTO.self, forKey: .usage)
        } catch {
            usage = nil
        }
    }

    private enum CodingKeys: String, CodingKey { case choices, error, usage }
}

private struct OpenAIChatUsageDTO: Decodable {
    let promptTokens: Int
    let completionTokens: Int

    private enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
    }

    var value: ProviderTokenUsage? { ProviderTokenUsage(input: promptTokens, output: completionTokens) }
}

private struct OpenAIChatChoiceDTO: Decodable {
    let delta: OpenAIChatDeltaDTO
}

private struct OpenAIChatDeltaDTO: Decodable {
    let content: String?
}

private struct OpenAIChatErrorDTO: Decodable {
    let code: String
}
