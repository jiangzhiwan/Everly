import Foundation

enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case delete = "DELETE"
}

struct HTTPTransportResponse: Sendable {
    let data: Data
    let statusCode: Int
}

struct BoundedResponseAccumulator {
    private(set) var data = Data()
    let maximumBytes: Int

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
        data.reserveCapacity(min(maximumBytes, 256 * 1_024))
    }

    func validateExpectedLength(_ value: String?) throws {
        guard let value,
              let byteCount = Int(value) else {
            return
        }
        guard byteCount >= 0,
              byteCount <= maximumBytes else {
            throw ModelServiceError.invalidResponse
        }
    }

    mutating func append(_ byte: UInt8) throws {
        guard data.count < maximumBytes else {
            throw ModelServiceError.invalidResponse
        }
        data.append(byte)
    }
}

protocol HTTPTransporting: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPTransportResponse
}

/// URLSession is isolated inside an actor so request execution has one concurrency boundary.
actor URLSessionHTTPTransport: HTTPTransporting {
    private enum Limits {
        // A 20 MiB image is roughly 27 MiB after base64 encoding.
        static let maximumResponseBytes = 32 * 1_024 * 1_024
    }

    private let session: URLSession
    private let redirectDelegate: SecureURLSessionDelegate

    init(timeout: TimeInterval = 30) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let delegate = SecureURLSessionDelegate(scope: .sameOrigin)
        redirectDelegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> HTTPTransportResponse {
        guard let url = request.url,
              NetworkEndpointPolicy.isAllowedRemoteURL(url) else {
            throw ModelServiceError.invalidBaseURL
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ModelServiceError.invalidResponse
        }
        var accumulator = BoundedResponseAccumulator(maximumBytes: Limits.maximumResponseBytes)
        try accumulator.validateExpectedLength(
            httpResponse.value(forHTTPHeaderField: "Content-Length")
        )
        for try await byte in bytes {
            try Task.checkCancellation()
            try accumulator.append(byte)
        }
        return HTTPTransportResponse(data: accumulator.data, statusCode: httpResponse.statusCode)
    }
}

enum ModelServiceEndpointValidator {
    static func validatedBaseURL(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw ModelServiceError.invalidBaseURL
        }

        components.scheme = scheme
        guard scheme == "https" || scheme == "http" else {
            throw ModelServiceError.invalidBaseURL
        }
        if scheme == "http", !NetworkEndpointPolicy.isLocalNetworkHost(host) {
            throw ModelServiceError.insecurePublicHTTP
        }
        guard let url = components.url else {
            throw ModelServiceError.invalidBaseURL
        }
        return url
    }

    static func isLocalNetworkHost(_ host: String) -> Bool {
        NetworkEndpointPolicy.isLocalNetworkHost(host)
    }
}
