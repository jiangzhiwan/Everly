import Foundation
import Network

/// A bounded HTTP fixture for exercising URLSession over a real TCP connection.
/// Only the test process can configure its replies, and it binds to loopback.
@MainActor
final class LoopbackSSEServer {
    enum Reply {
        case stall(partial: String)
        case truncate(partial: String)
        case complete(text: String)
    }

    struct Request: Decodable {
        struct Message: Decodable {
            let role: String
            let content: String
        }

        let messages: [Message]
    }

    private enum Failure: Error {
        case listenerNotReady
        case invalidRequest
    }

    private static let maximumRequestBytes = 64 * 1_024
    private let listener: NWListener
    private let replies: [Reply]
    private var connections: [NWConnection] = []
    private(set) var requests: [Request] = []

    init(replies: [Reply]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.replies = replies
    }

    func start() async throws -> String {
        let (states, continuation) = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                continuation.yield(())
                continuation.finish()
            case .failed(let error):
                continuation.finish(throwing: error)
            case .cancelled:
                continuation.finish()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.connections.count < self.replies.count else {
                    connection.cancel()
                    return
                }
                self.connections.append(connection)
                connection.start(queue: .main)
                await self.respond(to: connection)
            }
        }
        listener.start(queue: .main)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var iterator = states.makeAsyncIterator()
                guard try await iterator.next() != nil else { throw Failure.listenerNotReady }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                throw Failure.listenerNotReady
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
        guard let port = listener.port else { throw Failure.listenerNotReady }
        return "http://127.0.0.1:\(port.rawValue)/v1"
    }

    func stop() {
        listener.cancel()
        for connection in connections { connection.cancel() }
    }

    private func respond(to connection: NWConnection) async {
        do {
            let request = try await readRequest(on: connection)
            guard requests.count < replies.count else { throw Failure.invalidRequest }
            let reply = replies[requests.count]
            requests.append(request)
            let (body, missingBytes, closesConnection): (String, Int, Bool) = switch reply {
            case .stall(let partial): (try event(partial), 4_096, false)
            case .truncate(let partial): (try event(partial), 4_096, true)
            case .complete(let text): (try event(text) + "data: [DONE]\r\n\r\n", 0, true)
            }
            let response = [
                "HTTP/1.1 200 OK",
                "Content-Type: text/event-stream",
                "Content-Length: \(body.utf8.count + missingBytes)",
                "Connection: close", "", body
            ].joined(separator: "\r\n")
            connection.send(
                content: Data(response.utf8),
                contentContext: closesConnection ? .finalMessage : .defaultMessage,
                isComplete: closesConnection,
                completion: .idempotent
            )
        } catch {
            connection.cancel()
        }
    }

    private func readRequest(on connection: NWConnection) async throws -> Request {
        var received = Data()
        while received.count < Self.maximumRequestBytes {
            let capacity = Self.maximumRequestBytes - received.count
            let (chunk, isComplete): (Data, Bool) = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: capacity) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: (data ?? Data(), isComplete))
                    }
                }
            }
            received.append(chunk)
            if let request = try decodeRequest(received) { return request }
            if isComplete { break }
        }
        throw Failure.invalidRequest
    }

    private func decodeRequest(_ data: Data) throws -> Request? {
        let separator = Data("\r\n\r\n".utf8)
        guard let split = data.range(of: separator) else { return nil }
        let headers = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let lengthHeader = "content-length:"
        guard headers.first == "POST /v1/chat/completions HTTP/1.1",
              let header = headers.first(where: { $0.lowercased().hasPrefix(lengthHeader) }),
              let length = Int(header.dropFirst(lengthHeader.count).trimmingCharacters(in: .whitespaces)),
              length > 0, length <= Self.maximumRequestBytes - split.upperBound else {
            throw Failure.invalidRequest
        }
        guard data.count - split.upperBound >= length else { return nil }
        let body = data[split.upperBound..<(split.upperBound + length)]
        return try JSONDecoder().decode(Request.self, from: body)
    }

    private func event(_ text: String) throws -> String {
        let json = try JSONEncoder().encode(["choices": [["delta": ["content": text]]]])
        return "data: \(String(decoding: json, as: UTF8.self))\r\n\r\n"
    }
}
