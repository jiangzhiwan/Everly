import Foundation

struct RemoteCharacterCardResponse: Sendable {
    let data: Data
    let statusCode: Int
    let contentType: String?
    let finalURL: URL?
}

protocol CharacterCardRemoteFetching: Sendable {
    func fetch(_ request: URLRequest, maximumBytes: Int) async throws -> RemoteCharacterCardResponse
}

actor URLSessionCharacterCardRemoteFetcher: CharacterCardRemoteFetching {
    private let session: URLSession
    private let downloadPolicy: any MediaDownloadPolicyProviding
    private let redirectDelegate: SecureURLSessionDelegate

    init(
        timeout: TimeInterval = 30,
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

    func fetch(_ request: URLRequest, maximumBytes: Int) async throws -> RemoteCharacterCardResponse {
        var request = request
        guard let url = request.url,
              NetworkEndpointPolicy.isAllowedRemoteURL(url) else {
            throw CharacterCardError.invalidURL
        }
        downloadPolicy.configure(&request)
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CharacterCardError.downloadFailed
        }
        if let expectedLength = httpResponse.value(forHTTPHeaderField: "Content-Length"),
           let byteCount = Int(expectedLength), byteCount > maximumBytes {
            throw CharacterCardError.fileTooLarge
        }

        var data = Data()
        data.reserveCapacity(min(maximumBytes, 256 * 1024))
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < maximumBytes else { throw CharacterCardError.fileTooLarge }
            data.append(byte)
        }
        return RemoteCharacterCardResponse(
            data: data,
            statusCode: httpResponse.statusCode,
            contentType: httpResponse.value(forHTTPHeaderField: "Content-Type"),
            finalURL: httpResponse.url
        )
    }
}

/// Owns file/network access and passes validated bytes to the card codec.
actor CharacterCardImporter: CharacterCardImporting {
    private enum Limits {
        static let maximumFileBytes = 12 * 1024 * 1024
    }

    private let codec: any CharacterCardCoding
    private let remoteFetcher: any CharacterCardRemoteFetching

    init(
        codec: any CharacterCardCoding = CharacterCardCodec(),
        remoteFetcher: any CharacterCardRemoteFetching = URLSessionCharacterCardRemoteFetcher()
    ) {
        self.codec = codec
        self.remoteFetcher = remoteFetcher
    }

    func importLocalFile(at url: URL) async throws -> ParsedCharacterCard {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: Limits.maximumFileBytes + 1) ?? Data()
            guard data.count <= Limits.maximumFileBytes else { throw CharacterCardError.fileTooLarge }
            return try codec.decode(data)
        } catch let error as CharacterCardError {
            throw error
        } catch {
            throw CharacterCardError.invalidJSON
        }
    }

    func importRemoteFile(from value: String) async throws -> ParsedCharacterCard {
        let url = try validatedRemoteURL(value)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("image/png, application/json, application/octet-stream;q=0.8", forHTTPHeaderField: "Accept")

        let response: RemoteCharacterCardResponse
        do {
            response = try await remoteFetcher.fetch(request, maximumBytes: Limits.maximumFileBytes)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CharacterCardError {
            throw error
        } catch {
            throw CharacterCardError.downloadFailed
        }

        guard 200..<300 ~= response.statusCode else {
            throw CharacterCardError.invalidHTTPStatus(response.statusCode)
        }
        if let finalURL = response.finalURL {
            _ = try validatedRemoteURL(finalURL.absoluteString)
        }
        guard isSupportedContentType(response.contentType) else {
            throw CharacterCardError.unsupportedContentType
        }
        return try codec.decode(response.data)
    }

    private func validatedRemoteURL(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              let url = components.url,
              scheme == "https" || scheme == "http" else {
            throw CharacterCardError.invalidURL
        }
        if scheme == "http", !NetworkEndpointPolicy.isLocalNetworkHost(host) {
            throw CharacterCardError.insecurePublicHTTP
        }
        return url
    }

    private func isSupportedContentType(_ value: String?) -> Bool {
        guard let value else { return true }
        let contentType = value
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return [
            "image/png",
            "application/json",
            "text/json",
            "text/plain",
            "application/octet-stream",
            "binary/octet-stream"
        ].contains(contentType)
    }
}
