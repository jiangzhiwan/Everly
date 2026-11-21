import Foundation
import ImageIO
import UniformTypeIdentifiers

protocol GeneratedImageDownloading: Sendable {
    func download(from url: URL) async throws -> GeneratedImagePayload
}

actor URLSessionGeneratedImageDownloader: GeneratedImageDownloading {
    private enum Limits {
        static let maximumBytes = 20 * 1_024 * 1_024
    }

    private let session: URLSession
    private let downloadPolicy: any MediaDownloadPolicyProviding
    private let redirectDelegate: SecureURLSessionDelegate

    init(
        timeout: TimeInterval = 90,
        downloadPolicy: any MediaDownloadPolicyProviding = MediaDownloadPolicy()
    ) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let delegate = SecureURLSessionDelegate(scope: .anyValidatedOrigin)
        redirectDelegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.downloadPolicy = downloadPolicy
    }

    func download(from url: URL) async throws -> GeneratedImagePayload {
        try validate(url: url)
        var request = URLRequest(url: url)
        request.setValue("image/*, application/octet-stream;q=0.8", forHTTPHeaderField: "Accept")
        downloadPolicy.configure(&request)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  let finalURL = httpResponse.url else {
                throw ModelServiceError.invalidResponse
            }
            try validate(url: finalURL)
            guard 200..<300 ~= httpResponse.statusCode else {
                throw ModelServiceError.httpStatus(httpResponse.statusCode)
            }
            if let expectedLength = httpResponse.value(forHTTPHeaderField: "Content-Length"),
               let byteCount = Int(expectedLength),
               byteCount > Limits.maximumBytes {
                throw ModelServiceError.invalidResponse
            }
            var data = Data()
            data.reserveCapacity(min(Limits.maximumBytes, 256 * 1_024))
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < Limits.maximumBytes else {
                    throw ModelServiceError.invalidResponse
                }
                data.append(byte)
            }
            guard !data.isEmpty else { throw ModelServiceError.invalidResponse }
            let headerType = httpResponse.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";", maxSplits: 1)
                .first
                .map(String.init)?
                .lowercased()
            let detectedType = Self.detectedMIMEType(data)
            guard let mimeType = detectedType,
                  headerType == nil
                    || headerType == "application/octet-stream"
                    || headerType?.hasPrefix("image/") == true else {
                throw ModelServiceError.invalidResponse
            }
            return GeneratedImagePayload(data: data, mimeType: mimeType)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ModelServiceError {
            throw error
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw ModelServiceError.timedOut }
            throw ModelServiceError.networkUnavailable
        } catch {
            throw ModelServiceError.networkUnavailable
        }
    }

    private func validate(url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              (scheme == "https" || (scheme == "http" && NetworkEndpointPolicy.isLocalNetworkHost(host))) else {
            throw ModelServiceError.invalidResponse
        }
    }

    private static func detectedMIMEType(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              type.conforms(to: .image) else {
            return nil
        }
        return type.preferredMIMEType ?? "image/jpeg"
    }
}

/// Uses the provider's default image parameters and accepts base64 or direct URL results.
struct OpenAICompatibleImageGenerator: ImageGenerating, Sendable {
    // Synchronous generators can take longer than general JSON endpoints to produce the first byte.
    private static let generationTimeout: TimeInterval = 90
    private let requestPerformer: any OpenAIRequestPerforming
    private let downloader: any GeneratedImageDownloading

    init(
        requestPerformer: (any OpenAIRequestPerforming)? = nil,
        downloader: any GeneratedImageDownloading = URLSessionGeneratedImageDownloader()
    ) {
        self.requestPerformer = requestPerformer ?? OpenAICompatibleAPIClient(
            transport: URLSessionHTTPTransport(timeout: Self.generationTimeout)
        )
        self.downloader = downloader
    }

    func generateImage(
        configuration: ModelServiceConfiguration,
        prompt: String
    ) async throws -> GeneratedImagePayload {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("请输入图片描述。"))
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(
                ImageGenerationRequestDTO(model: configuration.modelName, prompt: trimmedPrompt)
            )
        } catch {
            throw ModelServiceError.invalidResponse
        }
        let responseData = try await requestPerformer.perform(
            OpenAIAPIRequest(
                path: "images/generations",
                method: .post,
                body: body,
                contentType: "application/json"
            ),
            baseURL: configuration.baseURL,
            apiKey: configuration.apiKey
        )
        let response: ImageGenerationResponseDTO
        do {
            response = try JSONDecoder().decode(ImageGenerationResponseDTO.self, from: responseData)
        } catch {
            throw ModelServiceError.decodingFailed
        }
        guard let result = response.data.first else {
            throw ModelServiceError.invalidResponse
        }
        if let encoded = result.base64JSON,
           let data = Data(base64Encoded: encoded),
           let mimeType = Self.detectedMIMEType(data) {
            return GeneratedImagePayload(data: data, mimeType: mimeType)
        }
        if let urlText = result.url,
           let url = URL(string: urlText) {
            return try await downloader.download(from: url)
        }
        throw ModelServiceError.invalidResponse
    }

    private static func detectedMIMEType(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              type.conforms(to: .image) else {
            return nil
        }
        return type.preferredMIMEType ?? "image/jpeg"
    }
}

private struct ImageGenerationRequestDTO: Encodable {
    let model: String
    let prompt: String
}

private struct ImageGenerationResponseDTO: Decodable {
    let data: [ImageGenerationResultDTO]
}

private struct ImageGenerationResultDTO: Decodable {
    let base64JSON: String?
    let url: String?

    private enum CodingKeys: String, CodingKey {
        case base64JSON = "b64_json"
        case url
    }
}
