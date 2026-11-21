import Foundation

protocol ModelDiscovering: Sendable {
    func discoverModels(baseURL: String, apiKey: String) async throws -> [DiscoveredModel]
}

struct OpenAIAPIRequest: Sendable {
    let path: String
    let method: HTTPMethod
    let body: Data?
    let contentType: String?
    let accept: String

    init(
        path: String,
        method: HTTPMethod,
        body: Data? = nil,
        contentType: String? = nil,
        accept: String = "application/json"
    ) {
        self.path = path
        self.method = method
        self.body = body
        self.contentType = contentType
        self.accept = accept
    }
}

protocol OpenAIRequestPerforming: ModelDiscovering {
    func perform(
        _ request: OpenAIAPIRequest,
        baseURL: String,
        apiKey: String
    ) async throws -> Data
}

/// Provider-neutral client for the subset common to OpenAI-compatible services.
struct OpenAICompatibleAPIClient: OpenAIRequestPerforming, Sendable {
    private let transport: any HTTPTransporting
    private let decoder: JSONDecoder

    init(transport: any HTTPTransporting = URLSessionHTTPTransport()) {
        self.transport = transport
        decoder = JSONDecoder()
    }

    func discoverModels(baseURL: String, apiKey: String) async throws -> [DiscoveredModel] {
        let data = try await perform(
            OpenAIAPIRequest(path: "models", method: .get),
            baseURL: baseURL,
            apiKey: apiKey
        )
        let response: OpenAIModelsResponseDTO
        do {
            response = try decoder.decode(OpenAIModelsResponseDTO.self, from: data)
        } catch {
            throw ModelServiceError.decodingFailed
        }

        let models = response.data.compactMap { item -> DiscoveredModel? in
            let identifier = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty else { return nil }
            return DiscoveredModel(id: identifier, owner: item.ownedBy)
        }
        return Array(Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values)
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    func perform(
        _ request: OpenAIAPIRequest,
        baseURL: String,
        apiKey: String
    ) async throws -> Data {
        let endpoint = try endpointURL(baseURL: baseURL, path: request.path)
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        urlRequest.setValue(request.accept, forHTTPHeaderField: "Accept")
        if let contentType = request.contentType {
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            urlRequest.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let response = try await transport.send(urlRequest)
            try validate(statusCode: response.statusCode, data: response.data)
            return response.data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ModelServiceError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw ModelServiceError.timedOut
            default:
                throw ModelServiceError.networkUnavailable
            }
        } catch {
            throw ModelServiceError.networkUnavailable
        }
    }

    private func endpointURL(baseURL: String, path: String) throws -> URL {
        let validatedBaseURL = try ModelServiceEndpointValidator.validatedBaseURL(baseURL)
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedPath.isEmpty else { throw ModelServiceError.invalidBaseURL }
        return validatedBaseURL.appendingPathComponent(trimmedPath)
    }

    private func validate(statusCode: Int, data: Data) throws {
        if let code = try? decoder.decode(OpenAIErrorResponseDTO.self, from: data).error.code {
            switch code.lowercased() {
            case "invalid_api_key", "authentication_error":
                throw ModelServiceError.authenticationFailed
            case "model_not_found", "not_found_error":
                throw ModelServiceError.modelUnavailable
            case "rate_limit_exceeded", "insufficient_quota":
                throw ModelServiceError.rateLimited
            default:
                break
            }
        }

        switch statusCode {
        case 200..<300:
            return
        case 401:
            throw ModelServiceError.authenticationFailed
        case 403:
            throw ModelServiceError.accessDenied
        case 404:
            throw ModelServiceError.endpointNotFound
        case 429:
            throw ModelServiceError.rateLimited
        case 500..<600:
            throw ModelServiceError.serviceUnavailable
        default:
            throw ModelServiceError.httpStatus(statusCode)
        }
    }
}

private struct OpenAIModelsResponseDTO: Decodable {
    let data: [OpenAIModelDTO]
}

private struct OpenAIModelDTO: Decodable {
    let id: String
    let ownedBy: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case ownedBy = "owned_by"
    }
}

private struct OpenAIErrorResponseDTO: Decodable {
    let error: OpenAIErrorDTO
}

private struct OpenAIErrorDTO: Decodable {
    let code: String
}
