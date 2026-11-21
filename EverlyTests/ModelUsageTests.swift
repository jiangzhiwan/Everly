import Foundation
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class ModelUsageTests: XCTestCase {
    func testStreamsReportProviderTokensOnceAndClearInvalidatesPendingUsage() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let repository = SwiftDataResourceUsageRepository(context: container.mainContext)
        let tracker = ModelUsageTracker(repository: repository)
        let model = MeteredChatCompletion(client: OpenAICompatibleChatClient(transport: UsageTransport()), tracker: tracker)
        let configuration = ModelServiceConfiguration(
            capability: .chat, baseURL: "https://example.com/v1", apiKey: "", modelName: "fixture",
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        )
        var output = ""
        for try await piece in model.streamCompletion(configuration: configuration, messages: []) {
            output += piece
        }
        XCTAssertEqual(output, "Fixture reply")
        let key = ModelUsageTracker.dayKey(.now)
        let usage = try XCTUnwrap(repository.usage(dayKey: key).first)
        XCTAssertEqual(usage.requestCount, 1)
        XCTAssertEqual(usage.inputTokenCount, 13)
        XCTAssertEqual(usage.outputTokenCount, 2)

        let pending = tracker.start(.imageGeneration)
        tracker.invalidatePendingResults()
        tracker.finish(pending, media: 1)
        let image = try XCTUnwrap(repository.usage(dayKey: key).first { $0.kind == .imageGeneration })
        XCTAssertEqual(image.requestCount, 1)
        XCTAssertEqual(image.mediaCount, 0)
    }

    func testClearlyExcludedRequestsNeverReachTheMeteredClient() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let repository = SwiftDataResourceUsageRepository(context: container.mainContext)
        let model = BoundedChatCompletion(client: MeteredChatCompletion(
            client: OpenAICompatibleChatClient(transport: UsageTransport()),
            tracker: ModelUsageTracker(repository: repository)
        ))
        let config = ModelServiceConfiguration(
            capability: .chat, baseURL: "https://example.com/v1", apiKey: "", modelName: "fixture",
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        )
        for request in ["generate explicit sexual material", "生成露骨色情内容", "生成露骨色情內容"] {
            do {
                for try await _ in model.streamCompletion(configuration: config, messages: [.init(role: .user, content: request)]) {}
                XCTFail("Excluded request reached the service")
            } catch let error as InteractionContentPolicy.BlockedRequest {
                XCTAssertNotNil(error.errorDescription)
            }
        }
        XCTAssertTrue(try repository.usage(dayKey: ModelUsageTracker.dayKey(.now)).isEmpty)
        XCTAssertNoThrow(try InteractionContentPolicy.checkRequest("Read about consent in relationships"))
        XCTAssertNoThrow(try InteractionContentPolicy.checkRequest("Write a story about two adults on a date"))
    }

    func testLocalIssuesStoreOnlyCategorizedBoundedRecordsAndCanClearThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) } // Isolated fixture.
        let first = LocalIssueRecorder(directory: directory)
        for _ in 0..<51 { _ = try await first.record(.privacy) }
        let reopened = LocalIssueRecorder(directory: directory)
        let entries = try await reopened.entries()
        XCTAssertEqual(entries.count, 50)
        XCTAssertTrue(entries.allSatisfy { $0.category == .privacy })
        try await reopened.clear()
        let empty = try await first.entries()
        XCTAssertTrue(empty.isEmpty)
    }

    private struct UsageTransport: ServerSentEventHTTPTransporting {
        func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse {
            ServerSentEventHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { continuation in
                continuation.yield(#"data: {"choices":[{"delta":{"content":"Fixture reply"}}]}"#)
                continuation.yield(#"data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":1}}"#)
                continuation.yield(#"data: {"choices":[],"usage":{"prompt_tokens":13,"completion_tokens":2}}"#)
                continuation.yield("data: [DONE]")
                continuation.finish()
            })
        }
    }
}
