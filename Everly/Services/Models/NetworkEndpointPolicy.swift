import Darwin
import Foundation

/// Applies one URL policy to model endpoints and remote file downloads.
enum NetworkEndpointPolicy {
    static func isAllowedRemoteURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && isLocalNetworkHost(host)
    }

    static func isLocalNetworkHost(_ value: String) -> Bool {
        let host = normalizedHost(value)
        if host == "localhost"
            || host.hasSuffix(".local")
            || (!host.contains(".") && !host.contains(":")) {
            return true
        }
        if let address = ipv4Bytes(host) {
            return isPrivateIPv4(address)
        }
        guard let address = ipv6Bytes(host) else { return false }
        if address == [UInt8](repeating: 0, count: 15) + [1] {
            return true
        }
        if address[0] & 0xFE == 0xFC {
            return true
        }
        if address[0] == 0xFE, address[1] & 0xC0 == 0x80 {
            return true
        }
        let mappedPrefix = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF]
        if Array(address.prefix(12)) == mappedPrefix {
            return isPrivateIPv4(Array(address.suffix(4)))
        }
        return false
    }

    static func isSameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let firstOrigin = origin(for: first),
              let secondOrigin = origin(for: second) else {
            return false
        }
        return firstOrigin == secondOrigin
    }

    private static func normalizedHost(_ value: String) -> String {
        var host = value.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    private static func ipv4Bytes(_ host: String) -> [UInt8]? {
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for component in components {
            guard !component.isEmpty,
                  component.allSatisfy(\.isNumber),
                  (component == "0" || !component.hasPrefix("0")),
                  let value = UInt8(component) else {
                return nil
            }
            bytes.append(value)
        }
        return bytes
    }

    private static func ipv6Bytes(_ host: String) -> [UInt8]? {
        var address = in6_addr()
        let result = host.withCString { pointer in
            inet_pton(AF_INET6, pointer, &address)
        }
        guard result == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private static func isPrivateIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        return bytes[0] == 10
            || bytes[0] == 127
            || (bytes[0] == 169 && bytes[1] == 254)
            || (bytes[0] == 172 && 16...31 ~= bytes[1])
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    private static func origin(for url: URL) -> Origin? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : 80
        return Origin(scheme: scheme, host: host, port: components.port ?? defaultPort)
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }
}

enum NetworkRedirectScope: Sendable {
    case anyValidatedOrigin
    case sameOrigin
}

/// Rejects an unsafe redirect before URLSession sends the redirected request.
final class SecureURLSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let scope: NetworkRedirectScope

    init(scope: NetworkRedirectScope) {
        self.scope = scope
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url,
              let redirectedURL = request.url,
              NetworkEndpointPolicy.isAllowedRemoteURL(redirectedURL) else {
            completionHandler(nil)
            return
        }
        if case .sameOrigin = scope,
           !NetworkEndpointPolicy.isSameOrigin(originalURL, redirectedURL) {
            completionHandler(nil)
            return
        }

        var redirectedRequest = request
        if case .sameOrigin = scope,
           let authorization = task.currentRequest?.value(forHTTPHeaderField: "Authorization")
                ?? task.originalRequest?.value(forHTTPHeaderField: "Authorization") {
            redirectedRequest.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirectedRequest)
    }
}
