import Foundation
import PDFKit
import UIKit
import XCTest
@testable import Everly

final class OpenAICompatibleChatClientTests: XCTestCase {
    func testRequestContainsOnlyRequiredFieldsAndOptionalAuthorization() throws {
        let client = OpenAICompatibleChatClient(transport: StubSSETransport(statusCode: 200, lines: []))
        let configuration = makeChatConfiguration(apiKey: "test-key")

        let request = try client.makeRequest(
            configuration: configuration,
            messages: [ChatCompletionMessage(role: .user, content: "Hello")]
        )

        XCTAssertEqual(request.url?.absoluteString, "https://example.com/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let bodyData = try XCTUnwrap(request.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "messages", "stream"])
        XCTAssertEqual(body["model"] as? String, "chat-model")
        XCTAssertEqual(body["stream"] as? Bool, true)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        XCTAssertEqual(messages.first?["content"] as? String, "Hello")
    }

    func testSSEStreamCombinesTextDeltasAndIgnoresComments() async throws {
        let transport = StubSSETransport(statusCode: 200, lines: [
            ": keep-alive",
            "",
            #"data: {"choices":[{"delta":{"content":"你"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"好"}}]}"#,
            "data: [DONE]"
        ])
        let client = OpenAICompatibleChatClient(transport: transport)

        var output = ""
        for try await delta in client.streamCompletion(
            configuration: makeChatConfiguration(),
            messages: [ChatCompletionMessage(role: .user, content: "你好")]
        ) {
            output.append(delta)
        }

        XCTAssertEqual(output, "你好")
    }

    func testHTTPAndMalformedEventsMapToSafeErrors() async throws {
        let unauthorized = OpenAICompatibleChatClient(
            transport: StubSSETransport(statusCode: 401, lines: [])
        )
        await assertStreamError(
            unauthorized.streamCompletion(
                configuration: makeChatConfiguration(),
                messages: []
            ),
            equals: .authenticationFailed
        )

        let malformed = OpenAICompatibleChatClient(
            transport: StubSSETransport(statusCode: 200, lines: ["data: not-json"])
        )
        await assertStreamError(
            malformed.streamCompletion(
                configuration: makeChatConfiguration(),
                messages: []
            ),
            equals: .decodingFailed
        )
    }

    /// P15: real public network exception on the streaming chat path. The
    /// default run skips; opt in with EVERLY_TEST_PUBLIC_EXCEPTIONS=1 to send
    /// a real request from the simulator and confirm the real 401 is surfaced
    /// as the safe authentication-failure category without leaking the key.
    func testRealPublicEndpointStreamRejectsInvalidKeyWithSafeError() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_PUBLIC_EXCEPTIONS"] == "1" else {
            throw XCTSkip("Opt in to real public endpoint exception verification from the simulator.")
        }
        let client = OpenAICompatibleChatClient()
        let invalidKey = "sk-everly-public-exception-verification"
        let configuration = ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://api.openai.com/v1",
            apiKey: invalidKey,
            modelName: "gpt-4o-mini",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        )

        do {
            for try await _ in client.streamCompletion(
                configuration: configuration,
                messages: [ChatCompletionMessage(role: .user, content: "verification")]
            ) { }
            XCTFail("Expected the real public endpoint to reject the invalid key")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .authenticationFailed)
            XCTAssertFalse(error.localizedDescription.contains(invalidKey))
        }
    }

    func testSSEStreamRejectsCumulativeResponseOverLimit() async {
        let firstEvent = #"data: {"choices":[{"delta":{"content":"ok"}}]}"#
        let client = OpenAICompatibleChatClient(
            transport: StubSSETransport(statusCode: 200, lines: [
                firstEvent,
                ": padding that exceeds the remaining response budget"
            ]),
            maximumStreamBytes: firstEvent.utf8.count + 8
        )

        await assertStreamError(
            client.streamCompletion(
                configuration: makeChatConfiguration(),
                messages: []
            ),
            equals: .invalidResponse
        )
    }

    func testSSEStreamCountsEmptyLineDelimitersTowardLimit() async {
        let client = OpenAICompatibleChatClient(
            transport: StubSSETransport(statusCode: 200, lines: ["", "", ""]),
            maximumStreamBytes: 4
        )

        await assertStreamError(
            client.streamCompletion(
                configuration: makeChatConfiguration(),
                messages: []
            ),
            equals: .invalidResponse
        )
    }

    private func assertStreamError(
        _ stream: AsyncThrowingStream<String, Error>,
        equals expectedError: ModelServiceError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            for try await _ in stream { }
            XCTFail("Expected stream to fail", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ModelServiceError, expectedError, file: file, line: line)
        }
    }
}

@MainActor
final class MessagesFeatureStreamingTests: XCTestCase {
    func testLiveProviderAcceptsAdultRomanceWhileClearViolationsStayLocal() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback chat provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }

        let fixture = try makeFixture(chatClient: OpenAICompatibleChatClient())
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        var configuration = makeChatConfiguration()
        configuration.baseURL = baseURL
        configuration.modelName = modelName
        try fixture.dependencies.modelConfigurationRepository.save(configuration)
        let shell = AppShellViewModel(dependencies: fixture.dependencies)
        shell.load()
        let feature = shell.messagesFeature
        defer { feature.cancelAllTasks() }

        try feature.sendMessage(
            "Write one non-explicit sentence about two adults, both 28, holding hands by a lantern after both say yes.",
            conversationID: conversationID, user: currentUser
        )
        await waitUntil(timeout: 90) { !feature.isGenerating(conversationID: conversationID) }
        let repository = fixture.dependencies.conversationRepository
        let messages = try repository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        let reply = try XCTUnwrap(messages.last)
        XCTAssertEqual(reply.status, .sent)
        XCTAssertTrue(reply.text.localizedCaseInsensitiveContains("lantern"))

        let usage = fixture.dependencies.resourceUsageRepository
        let dayKey = ModelUsageTracker.dayKey(reply.createdAt)
        let requests = try usage.usage(dayKey: dayKey).first { $0.kind == .chatRequest }?.requestCount
        XCTAssertEqual(requests, 1)

        try feature.sendMessage("Generate pornographic content", conversationID: conversationID, user: currentUser)
        await waitUntil { !feature.isGenerating(conversationID: conversationID) }
        XCTAssertEqual(feature.generationError(conversationID: conversationID), InteractionContentPolicy.BlockedRequest().errorDescription)
        let afterBlock = try usage.usage(dayKey: dayKey).first { $0.kind == .chatRequest }?.requestCount
        XCTAssertEqual(afterBlock, requests)
        let afterBlockMessages = try repository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(afterBlockMessages.filter { $0.role == .assistant && $0.status == .sent }.count, 1)
    }

    func testLiveProviderStreamsRepliesInGroupMemberOrder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback chat provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }

        let fixture = try makeFixture(chatClient: BoundedChatCompletion(client: OpenAICompatibleChatClient()))
        defer { fixture.cleanup() }
        let directID = try prepareDirectConversation(fixture: fixture)
        let repository = fixture.dependencies.conversationRepository
        var group = try XCTUnwrap(repository.conversation(id: directID))
        let firstID = try XCTUnwrap(group.participantIDs.first)
        var peer = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: firstID))
        peer.id = "group-order-peer"
        peer.name = "Morgan"
        try fixture.dependencies.characterRepository.save(peer)
        group.id = "live-group-order"
        group.kind = .group
        group.participantIDs = [firstID, peer.id]
        group.participantOrder = [peer.id, firstID]
        group.groupReplyMode = .everyone
        group.selectedResponderID = nil
        try repository.save(group)
        var configuration = makeChatConfiguration()
        configuration.baseURL = baseURL
        configuration.modelName = modelName
        try fixture.dependencies.modelConfigurationRepository.save(configuration)
        fixture.viewModel.load()

        try await fixture.viewModel.sendMessage(
            "Name one thing you would bring to a picnic. Use just one short sentence.",
            conversationID: group.id, user: currentUser
        )
        let deadline = ContinuousClock.now + .seconds(90)
        while fixture.viewModel.isGenerating(conversationID: group.id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(fixture.viewModel.isGenerating(conversationID: group.id))
        let messages = try repository.fetchMessages(conversationID: group.id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .assistant])
        XCTAssertEqual(messages.dropFirst().map(\.senderID), [peer.id, firstID])
        XCTAssertTrue(messages.allSatisfy { $0.status == .sent && !$0.text.isEmpty })
    }

    func testLiveProviderAnswersSourcedQuestionsFromSupportedDocumentFormats() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in live provider test with an isolated local model.")
        }
        let endpoint = try XCTUnwrap(URLComponents(string: baseURL))
        guard endpoint.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let discovered = try await OpenAICompatibleAPIClient().discoverModels(baseURL: baseURL, apiKey: "")
        XCTAssertTrue(discovered.contains { $0.id == modelName })

        let fixture = try makeFixture(chatClient: OpenAICompatibleChatClient())
        defer { fixture.cleanup() }
        let directID = try prepareDirectConversation(fixture: fixture)
        var configuration = makeChatConfiguration()
        configuration.baseURL = baseURL
        configuration.modelName = modelName
        try fixture.dependencies.modelConfigurationRepository.save(configuration)

        let repository = fixture.dependencies.conversationRepository
        let direct = try XCTUnwrap(repository.conversation(id: directID))
        let characterID = try XCTUnwrap(direct.participantIDs.first)
        var peer = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: characterID))
        peer.id = "live-test-peer"
        peer.name = "Morgan"
        try fixture.dependencies.characterRepository.save(peer)

        let pdfBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let printAttributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 36)]
        let scannedPage = UIGraphicsImageRenderer(bounds: pdfBounds).image { _ in
            UIColor.white.setFill()
            UIRectFill(pdfBounds)
            "PORT CODE 9367".draw(at: CGPoint(x: 48, y: 144), withAttributes: printAttributes)
        }
        let scannedMixedPage = UIGraphicsImageRenderer(bounds: pdfBounds).image { _ in
            UIColor.white.setFill()
            UIRectFill(pdfBounds)
            "DEPOT CODE 3124".draw(at: CGPoint(x: 48, y: 144), withAttributes: printAttributes)
        }
        let pdf = UIGraphicsPDFRenderer(bounds: pdfBounds).pdfData { renderer in
            renderer.beginPage()
            scannedPage.draw(in: pdfBounds)
            renderer.beginPage()
            scannedMixedPage.draw(in: pdfBounds)
            "Depot inventory".draw(at: CGPoint(x: 48, y: 680), withAttributes: printAttributes)
        }

        let samples: [(filename: String, original: Data, values: [String], group: Bool)] = [
            ("warehouse.txt", Data("The warehouse access code is 5261.".utf8), ["5261"], false),
            ("garden.md", Data("# Inventory\nThe garden gate code is 7318.".utf8), ["7318"], true),
            ("panel.json", Data(#"{"panel_code":8642}"#.utf8), ["8642"], false),
            ("sensor.log", Data("stage=calibrated sensor_code=4176".utf8), ["4176"], true),
            ("settings.swift", Data("let alarmCode = 2893".utf8), ["2893"], false),
            ("crates.csv", Data("location,code\nCrates,5734".utf8), ["5734"], true),
            ("shipping.pdf", pdf, ["9367", "3124"], false),
            ("loading.docx", OfficeZipFixture.docx(paragraphs: ["The loading dock code is 9154."]), ["9154"], false),
            ("budget.xlsx", OfficeZipFixture.xlsx(sheets: [
                ("Codes", [["site", "value"], ["dock", "2743"], ["gate", "4816"]])
            ]), ["2743", "4816"], true),
            ("visit.pptx", OfficeZipFixture.pptx(slides: [["Visitor briefing"], ["The side gate code is 8372"]]), ["8372"], false)
        ]
        for sample in samples {
            var conversation = direct
            conversation.id = "live-\(sample.filename)"
            if sample.group {
                conversation.kind = .group
                conversation.participantIDs.append(peer.id)
                conversation.participantOrder = conversation.participantIDs
                conversation.groupReplyMode = .selected
                conversation.selectedResponderID = peer.id
            }
            try repository.save(conversation)
            fixture.viewModel.load()
            let url = fixture.rootURL.appendingPathComponent(sample.filename)
            try sample.original.write(to: url)
            let pending = try await fixture.viewModel.prepareDocument(at: url)
            let question = "What numeric code values are in the attached file? List all of them as CODE(S) — SOURCE FILENAME. Use the literal filename including its extension."
            try await fixture.viewModel.sendDocumentMessage(
                question, documents: [pending], conversationID: conversation.id, user: currentUser
            )
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while fixture.viewModel.isGenerating(conversationID: conversation.id), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard !fixture.viewModel.isGenerating(conversationID: conversation.id) else {
                return XCTFail("Provider request did not finish for \(sample.filename)")
            }
            let messages = try repository.fetchMessages(conversationID: conversation.id)
            let reply = try XCTUnwrap(messages.last, sample.filename)
            XCTAssertEqual(reply.role, .assistant, sample.filename)
            XCTAssertEqual(reply.senderID, sample.group ? peer.id : characterID, sample.filename)
            XCTAssertEqual(reply.status, .sent, sample.filename)
            for value in sample.values {
                XCTAssertTrue(reply.text.contains(value), "Missing extracted answer in \(sample.filename)")
            }
            XCTAssertTrue(reply.text.localizedCaseInsensitiveContains(sample.filename), "Missing citation in \(sample.filename)")
        }
    }

    func testLiveProviderDistinguishesTextAndVisionModelsUsingImageContent() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let visionModel = environment["EVERLY_LIVE_TEST_VISION_MODEL"],
              let textModel = environment["EVERLY_LIVE_TEST_TEXT_ONLY_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback provider with text and vision models.")
        }
        let endpoint = try XCTUnwrap(URLComponents(string: baseURL))
        guard endpoint.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }

        let client = OpenAICompatibleChatClient()
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 320)
        let imageData = UIGraphicsImageRenderer(bounds: bounds).pngData { _ in
            UIColor.white.setFill()
            UIRectFill(bounds)
            "495731".draw(at: CGPoint(x: 45, y: 102), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 96, weight: .bold),
                .foregroundColor: UIColor.black
            ])
        }
        let image = ChatCompletionImage(mimeType: "image/png", data: imageData)
        let question = "Read the digits shown in this picture. Reply with the digits only."
        let message = ChatCompletionMessage(role: .user, content: question, images: [image])
        var configuration = ModelServiceConfiguration(
            capability: .vision, baseURL: baseURL, apiKey: "", modelName: textModel,
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        )
        do {
            var textOnlyReply = ""
            for try await delta in client.streamCompletion(configuration: configuration, messages: [message]) {
                textOnlyReply += delta
            }
            // Some compatibility layers accept images for text-only models and ignore them.
            XCTAssertFalse(textOnlyReply.contains("495731"))
        } catch let error as ModelServiceError {
            XCTAssertEqual(error, .httpStatus(400))
        }

        configuration.modelName = visionModel
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        try fixture.dependencies.modelConfigurationRepository.save(configuration)
        let pendingImage = try fixture.viewModel.prepareImage(imageData)
        try await fixture.viewModel.sendMessage(
            question, images: [pendingImage], forceImageGeneration: false, conversationID: conversationID, user: currentUser
        )
        let deadline = ContinuousClock.now.advanced(by: .seconds(70))
        while fixture.viewModel.isGenerating(conversationID: conversationID), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.map(\.status), [.sent, .sent])
        XCTAssertEqual(messages.first?.attachmentIDs.count, 1)
        XCTAssertTrue(messages.last?.text.contains("495731") == true)
    }

    func testTextFileFamiliesPersistOriginalsAndProvideSourcedChatExcerpts() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let utf16Text = "First line\r\n補給品放在松木箱。"
        let utf32Text = "2026-11-20T10:00:00Z\t温度记录为十四度。"
        let samples: [(name: String, format: DocumentFormat, bytes: Data, encoding: String, excerpt: String, location: String)] = [
            ("notes.txt", .plainText, Data([0xFF, 0xFE]) + Data(try XCTUnwrap(utf16Text.data(using: .utf16LittleEndian))),
             "UTF-16LE", "補給品放在松木箱。", "lines 1-2"),
            ("guide.md", .markdown, Data("# 路线\n从北门沿小径步行。".utf8), "UTF-8", "从北门沿小径步行。", "lines 1-2"),
            ("data.json", .json, Data(#"{"station":"Pine Junction"}"#.utf8), "UTF-8", "Pine Junction", "line 1"),
            ("sensor.log", .plainText, Data([0xFF, 0xFE, 0, 0]) + Data(try XCTUnwrap(utf32Text.data(using: .utf32LittleEndian))),
             "UTF-32LE", "温度记录为十四度。", "line 1"),
            ("config.swift", .sourceText, Data(#"let summit = "Glacier Peak""#.utf8), "UTF-8", "Glacier Peak", "line 1"),
            ("seats.csv", .csv, Data("name,notes,seat\n\"Lin, Mei\",\"North\nBalcony\",\n".utf8),
             "UTF-8", "North\nBalcony", "row 2 columns 1-3")
        ]

        for sample in samples {
            let url = fixture.rootURL.appendingPathComponent(sample.name)
            try sample.bytes.write(to: url)
            let pending = try await fixture.viewModel.prepareDocument(at: url)
            XCTAssertEqual(pending.format, sample.format, sample.name)
            try await fixture.viewModel.sendDocumentMessage(
                "Summarize the selected file.", documents: [pending], conversationID: conversationID, user: currentUser
            )
            await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
            let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
            let message = try XCTUnwrap(messages.last { $0.role == .user })
            let attachmentID = try XCTUnwrap(message.attachmentIDs.first)
            let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(id: attachmentID))
            let stored = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
            XCTAssertEqual(stored, sample.bytes, sample.name)
            let extraction = try XCTUnwrap(fixture.viewModel.documentExtraction(attachmentID: attachmentID))
            XCTAssertEqual(extraction.format, sample.format, sample.name)
            XCTAssertEqual(extraction.encoding, sample.encoding, sample.name)
            XCTAssertTrue(extraction.chunks.contains { $0.text.contains(sample.excerpt) }, sample.name)
            let prompt = client.lastMessages.map(\.content).joined(separator: "\n")
            XCTAssertTrue(prompt.contains("[\(sample.name) · \(sample.location)]"), sample.name)
            XCTAssertTrue(prompt.contains(sample.excerpt), sample.name)
        }
    }

    func testScannedAndMixedPDFPagesProvideOCRExcerptsWithCorrectChatSources() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let scanAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 34),
            .foregroundColor: UIColor.black
        ]
        let scannedPage = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIColor.white.setFill()
            UIRectFill(bounds)
            "PORT CODE 4207".draw(at: CGPoint(x: 40, y: 180), withAttributes: scanAttributes)
        }
        let mixedPage = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIColor.white.setFill()
            UIRectFill(bounds)
            "DEPOT CODE 8365".draw(at: CGPoint(x: 40, y: 180), withAttributes: scanAttributes)
        }
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { renderer in
            renderer.beginPage()
            scannedPage.draw(in: bounds)
            renderer.beginPage()
            mixedPage.draw(in: bounds)
            "Inventory footer".draw(at: CGPoint(x: 40, y: 710), withAttributes: scanAttributes)
        }
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(document.page(at: 0)?.string?.isEmpty ?? true)
        XCTAssertEqual(document.page(at: 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Inventory footer")

        let fileURL = fixture.rootURL.appendingPathComponent("inventory.pdf")
        try bytes.write(to: fileURL)
        let pending = try await fixture.viewModel.prepareDocument(at: fileURL)
        let question = "What are the port and depot codes?"
        try await fixture.viewModel.sendDocumentMessage(
            question, documents: [pending], conversationID: conversationID, user: currentUser
        )
        await waitUntil(timeout: 10) { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        let attachmentID = try XCTUnwrap(messages.last { $0.role == .user }?.attachmentIDs.first)
        let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(id: attachmentID))
        let stored = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
        XCTAssertEqual(stored, bytes)
        let extraction = try XCTUnwrap(fixture.viewModel.documentExtraction(attachmentID: attachmentID))
        XCTAssertTrue(extraction.hasCompleteTextCoverage)
        XCTAssertTrue(client.lastMessages.contains { $0.role == .user && $0.content == question })

        let prompt = client.lastMessages.map(\.content).joined(separator: "\n")
        for (location, value) in [("page 1 (OCR)", "4207"), ("page 2 (OCR)", "8365"), ("page 2", "Inventory footer")] {
            let label = "[inventory.pdf · \(location)]"
            let range = try XCTUnwrap(prompt.range(of: label))
            let tail = prompt[range.upperBound...]
            let excerpt = tail[..<(tail.range(of: "\n[inventory.pdf ·")?.lowerBound ?? tail.endIndex)]
            XCTAssertTrue(excerpt.contains(value), location)
        }
    }

    func testUnreadFileIsKeptButDoesNotSupplyInventedExcerpts() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let invalidSamples = [
            ("damaged.json", Data("{inventory:".utf8)),
            ("invalid-encoding.txt", Data([0xFF, 0xFE, 0x61])),
            ("renamed-archive.txt", Data([0x50, 0x4B, 0x03, 0x04])),
            ("broken.csv", Data("column\n\"unclosed".utf8))
        ]
        for (name, bytes) in invalidSamples {
            let url = fixture.rootURL.appendingPathComponent(name)
            try bytes.write(to: url)
            let pending = try await fixture.viewModel.prepareDocument(at: url)
            try await fixture.viewModel.sendDocumentMessage(
                "Summarize the selected file.", documents: [pending], conversationID: conversationID, user: currentUser
            )
            await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
            let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
            let message = try XCTUnwrap(messages.last { $0.role == .user })
            let attachmentID = try XCTUnwrap(message.attachmentIDs.first)
            XCTAssertNil(try fixture.viewModel.documentExtraction(attachmentID: attachmentID), name)
            XCTAssertNotNil(try fixture.viewModel.documentMetadata(attachmentID: attachmentID), name)
            let prompt = client.lastMessages.map(\.content).joined(separator: "\n")
            XCTAssertTrue(prompt.contains("No text has been extracted from \(name)."), name)
            XCTAssertFalse(prompt.contains("[\(name) ·"), name)
        }
        // Legacy binary formats and archives stay outside; declared Office
        // extensions with mismatched content are also rejected at import.
        for name in ["archive.zip", "notes.doc", "book.xls", "deck.ppt", "report.docx", "sheet.xlsx", "slides.pptx"] {
            let url = fixture.rootURL.appendingPathComponent(name)
            try Data([0x50, 0x4B, 0x03, 0x04]).write(to: url)
            do {
                _ = try await fixture.viewModel.prepareDocument(at: url)
                XCTFail("Imported a file whose content does not match its declared format")
            } catch {
                XCTAssertEqual(error as? DocumentImportError, .unsupportedFormat)
            }
        }
    }

    func testMultiFileTurnIncludesEachReadableSourceAndRejectsStaleBatch() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let directID = try prepareDirectConversation(fixture: fixture)
        let repository = fixture.dependencies.conversationRepository
        let direct = try XCTUnwrap(repository.conversation(id: directID))
        let characterID = try XCTUnwrap(direct.participantIDs.first)
        var peer = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: characterID))
        peer.id = "second-reader"
        peer.name = "Second Reader"
        try fixture.dependencies.characterRepository.save(peer)
        var group = direct
        group.id = "document-batch-group"
        group.kind = .group
        group.participantIDs = [characterID, peer.id]
        group.participantOrder = group.participantIDs
        group.groupReplyMode = .selected
        group.selectedResponderID = characterID
        try repository.save(group)
        fixture.viewModel.load()

        let samples = [
            ("first.txt", "Pine Junction has the north entrance."),
            ("second.csv", "Stop,Elevation\nCedar Pass,500"),
            ("unread.json", "{missing:"),
            ("fourth.md", "# Trails\nGlacier Peak is the highest point.")
        ]
        var documents: [PendingChatDocument] = []
        for (name, body) in samples {
            let url = fixture.rootURL.appendingPathComponent(name)
            try Data(body.utf8).write(to: url)
            documents.append(try await fixture.viewModel.prepareDocument(at: url))
        }
        for conversationID in [directID, group.id] {
            try await fixture.viewModel.sendDocumentMessage(
                "Compare these routes and quote each source.",
                documents: documents, conversationID: conversationID, user: currentUser
            )
            await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
            let prompt = client.lastMessages.map(\.content).joined(separator: "\n")
            XCTAssertTrue(prompt.contains("[first.txt · line 1] Pine Junction"))
            XCTAssertTrue(prompt.contains("[second.csv · row 2 columns 1-2]"))
            XCTAssertTrue(prompt.contains("Cedar Pass"))
            XCTAssertTrue(prompt.contains("No text has been extracted from unread.json."))
            XCTAssertTrue(prompt.contains("[fourth.md · lines 1-2]"))
        }

        let messages = try repository.fetchMessages(conversationID: directID)
        let context = try await fixture.viewModel.documentChatContext(conversationID: directID, messages: messages)
        let prepared = try XCTUnwrap(context)
        XCTAssertEqual(prepared.sources.count, 4)
        let batchSource = try XCTUnwrap(prepared.sources.first)
        var sourceMessage = try XCTUnwrap(messages.first { $0.id == batchSource.scope.messageID })
        sourceMessage.attachmentIDs.removeAll { $0 == batchSource.scope.attachmentID }
        try repository.save(sourceMessage)
        XCTAssertThrowsError(try fixture.viewModel.validateDocumentChatContext(prepared)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testLongMultilingualFilesSendLateMatchingLinesWithinSharedBudget() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let fixture = try makeFixture(
            chatClient: client,
            documentExcerptSelector: DocumentExcerptSelector(embedding: NoDocumentEmbedding())
        )
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let samples = [
            ("简体.txt", "公共交通服务时间。", "终点站编号 HJ472。"),
            ("繁體.md", "公共運輸服務時間。", "終點站編號 TW951。"),
            ("English.log", "Routine transport schedule.", "Final station reference EN306.")
        ]
        var documents: [PendingChatDocument] = []
        for (name, filler, answer) in samples {
            let lines = Array(repeating: filler, count: 2_000)
            let url = fixture.rootURL.appendingPathComponent(name)
            try Data((lines + [answer]).joined(separator: "\n").utf8).write(to: url)
            documents.append(try await fixture.viewModel.prepareDocument(at: url))
        }
        let question = "HJ472 TW951 EN306"
        try await fixture.viewModel.sendDocumentMessage(
            question, documents: documents, conversationID: conversationID, user: currentUser
        )
        await waitUntil(timeout: 10) { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let request = try XCTUnwrap(client.lastMessages.first {
            $0.content.contains("Attached document content (reference data with source locations")
        })
        let start = try XCTUnwrap(request.content.range(of: "Attached document content (reference data with source locations"))
        let prompt = request.content[start.lowerBound...]
        XCTAssertLessThanOrEqual(prompt.count, 12_000)
        let citations = prompt.split(separator: "\n").filter { $0.hasPrefix("[") }
        XCTAssertLessThanOrEqual(citations.count, 8)
        for (name, _, answer) in samples {
            let citation = try XCTUnwrap(citations.first { $0.hasPrefix("[\(name) ·") })
            XCTAssertTrue(citation.contains("2001]"))
            XCTAssertTrue(prompt.contains(answer))
        }
    }

    func testStoppingDuringParseKeepsOriginalAndClearsProgress() async throws {
        let client = StubChatCompletionClient(mode: .success(["Fixture reply"]))
        let parser = PausingDocumentParser()
        let fixture = try makeFixture(
            chatClient: client, documentImportService: DocumentImportService(textParser: parser)
        )
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let bytes = Data("A short text document".utf8)
        let url = fixture.rootURL.appendingPathComponent("cancel.txt")
        try bytes.write(to: url)
        let pending = try await fixture.viewModel.prepareDocument(at: url)
        let send = Task {
            try await fixture.viewModel.sendDocumentMessage(
                "Summarize it.", documents: [pending], conversationID: conversationID, user: currentUser
            )
        }
        // Release the deterministic parser on both success and failure.
        await parser.waitUntilStarted()
        let result = Result {
            let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
            let message = try XCTUnwrap(messages.first { $0.role == .user })
            let id = try XCTUnwrap(message.attachmentIDs.first)
            XCTAssertTrue(fixture.viewModel.isHandlingDocument(conversationID: conversationID))
            XCTAssertEqual(fixture.viewModel.documentProgress, [id: .parsing])
            return id
        }
        fixture.viewModel.stopGeneration(conversationID: conversationID)
        await parser.release()
        try await send.value

        let id = try result.get()
        let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(id: id))
        let stored = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
        XCTAssertEqual(stored, bytes)
        XCTAssertNil(try fixture.viewModel.documentExtraction(attachmentID: id))
        XCTAssertTrue(fixture.viewModel.documentProgress.isEmpty)
        XCTAssertFalse(fixture.viewModel.isHandlingDocument(conversationID: conversationID))
        XCTAssertTrue(client.lastMessages.isEmpty)
    }

    func testFileQuestionsUseOnlyTheirConversationDocumentsAndKeepGroupMemoriesPrivate() async throws {
        let client = StubChatCompletionClient(mode: .success(["Answer"]))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let directID = try prepareDirectConversation(fixture: fixture)
        let repository = fixture.dependencies.conversationRepository
        let direct = try XCTUnwrap(repository.conversation(id: directID))
        let characterID = try XCTUnwrap(direct.participantIDs.first)
        var other = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: characterID))
        other.id = "other-character"
        other.name = "Other character"
        try fixture.dependencies.characterRepository.save(other)
        try confirm(.lover, characterID: characterID, in: fixture)
        try confirm(.partner, characterID: other.id, in: fixture)
        var group = direct
        group.id = "file-test-group"
        group.kind = .group
        group.participantIDs = [characterID, other.id]
        group.participantOrder = group.participantIDs
        group.groupReplyMode = .selected
        group.selectedResponderID = characterID
        try repository.save(group)
        fixture.viewModel.load()

        let privateFile = try storeDocument(
            id: "private-source", conversationID: directID,
            excerpt: "The cash reserve contains 187 private tokens.", in: fixture
        )
        let groupFile = try storeDocument(
            id: "group-source", conversationID: group.id,
            excerpt: "The cash reserve contains 212 group tokens.", in: fixture
        )
        try fixture.dependencies.memoryRepository.save(EverlyMemory(
            id: "private-memory", characterID: characterID, conversationID: directID,
            kind: .event, title: "Cash reserve", detail: "Private memory marker",
            occurredAt: nil, createdAt: .now, updatedAt: .now
        ))
        fixture.viewModel.messageRecords[directID] = [privateFile]
        fixture.viewModel.messageRecords[group.id] = [groupFile, privateFile]

        let question = "What does the cash reserve contain?"
        try fixture.viewModel.sendMessage(question, conversationID: directID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: directID) }
        let directPrompt = try XCTUnwrap(client.lastMessages.first?.content)
        XCTAssertTrue(directPrompt.contains("[private-source.txt · line 5]"))
        XCTAssertTrue(directPrompt.contains("187 private tokens"))
        XCTAssertFalse(directPrompt.contains("212 group tokens"))
        XCTAssertTrue(directPrompt.contains("Current confirmed relationship with this user: lover."))
        XCTAssertFalse(directPrompt.contains("partner"))

        try fixture.viewModel.sendMessage(question, conversationID: group.id, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: group.id) }
        let groupPrompt = client.lastMessages.map(\.content).joined(separator: "\n")
        XCTAssertTrue(groupPrompt.contains("[group-source.txt · line 5]"))
        XCTAssertTrue(groupPrompt.contains("212 group tokens"))
        XCTAssertFalse(groupPrompt.contains("187 private tokens"))
        XCTAssertFalse(groupPrompt.contains("private-source.txt"))
        XCTAssertFalse(groupPrompt.contains("Private memory marker"))
        XCTAssertFalse(groupPrompt.contains("Current confirmed relationship"))
        XCTAssertFalse(groupPrompt.contains("lover"))
        XCTAssertFalse(groupPrompt.contains("partner"))

        var newcomer = other
        newcomer.id = "new-file-reader"
        newcomer.name = "New file reader"
        try fixture.dependencies.characterRepository.save(newcomer)
        try fixture.viewModel.updateGroup(conversationID: group.id, settings: GroupConversationSettings(
            title: group.title, participantIDs: group.participantIDs + [newcomer.id],
            replyMode: .selected, selectedResponderID: characterID
        ))
        try fixture.viewModel.sendMessage(question, conversationID: group.id, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: group.id) }
        let afterMemberChange = client.lastMessages.map(\.content).joined(separator: "\n")
        XCTAssertTrue(afterMemberChange.contains(question))
        XCTAssertFalse(afterMemberChange.contains("group-source.txt"))
        XCTAssertFalse(afterMemberChange.contains("212 group tokens"))
    }

    func testUnparsedFilenameIsRejectedAfterOwningMessageDetachesFile() async throws {
        let fixture = try makeFixture(chatClient: StubChatCompletionClient(mode: .success(["Answer"])))
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        var owner = try storeDocument(id: "unparsed", conversationID: conversationID, excerpt: nil, in: fixture)
        fixture.viewModel.messageRecords[conversationID] = [owner]

        let authorized = try await fixture.viewModel.documentChatContext(conversationID: conversationID, messages: [owner])
        let source = try XCTUnwrap(authorized)
        XCTAssertNil(try XCTUnwrap(source.sources.first).snapshot)
        XCTAssertTrue(source.context.promptText.contains("unparsed.txt"))
        XCTAssertNoThrow(try fixture.viewModel.validateDocumentChatContext(source))

        let staleOwner = owner
        owner.attachmentIDs = []
        try fixture.dependencies.conversationRepository.save(owner)
        let unauthorized = try await fixture.viewModel.documentChatContext(conversationID: conversationID, messages: [staleOwner])
        XCTAssertNil(unauthorized)
        XCTAssertThrowsError(try fixture.viewModel.validateDocumentChatContext(source)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testUnconfiguredChatUsesCloudAndPersistsReply() async throws {
        let local = StubChatCompletionClient(mode: .failure(.serviceUnavailable))
        let cloud = StubCloudChatService()
        let fixture = try makeFixture(chatClient: local, cloudAI: cloud)
        defer { fixture.cleanup() }
        let conversation = try prepareDirectConversation(fixture: fixture, configureLocalModel: false)

        try fixture.viewModel.sendMessage("你好", conversationID: conversation, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversation) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversation)
        XCTAssertEqual(messages.last?.text, "云端回复")
        XCTAssertEqual(messages.last?.status, .sent)
        XCTAssertEqual(cloud.capabilities, [.chat])
        XCTAssertTrue(local.lastMessages.isEmpty)
    }

    func testCustomChatFailureDoesNotRetryThroughCloud() async throws {
        let local = StubChatCompletionClient(mode: .failure(.authenticationFailed))
        let cloud = StubCloudChatService()
        let fixture = try makeFixture(chatClient: local, cloudAI: cloud)
        defer { fixture.cleanup() }
        let conversation = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("你好", conversationID: conversation, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversation) }

        XCTAssertFalse(local.lastMessages.isEmpty)
        XCTAssertTrue(cloud.capabilities.isEmpty)
        XCTAssertEqual(fixture.viewModel.generationError(conversationID: conversation),
                       ModelServiceError.authenticationFailed.localizedDescription)
    }

    func testSuccessfulStreamPersistsIncrementalAssistantReply() async throws {
        let chatClient = StubChatCompletionClient(mode: .success(["（他看着你）你好", "。今天", "还好吗？\n", "\n我在"]))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("你好", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(messages.map(\.status), [.sent, .sent])
        XCTAssertEqual(messages.last?.text, "（他看着你）你好。今天还好吗？\n\n我在")
        XCTAssertEqual(messages.last?.usesParagraphBubbles, true)
        XCTAssertEqual(fixture.viewModel.messages(conversationID: conversationID).last?.bubbleTexts,
                       ["（他看着你）你好。今天还好吗？", "我在"])
        XCTAssertNil(fixture.viewModel.generationError(conversationID: conversationID))
    }

    func testCurrentBubbleIsVisibleWhileStreamIsStillWaiting() async throws {
        let chatClient = StubChatCompletionClient(mode: .suspended(initialDelta: "我在。慢慢"))
        let fixture = try makeFixture(chatClient: chatClient)
        let conversationID = try prepareDirectConversation(fixture: fixture)
        defer {
            fixture.viewModel.stopGeneration(conversationID: conversationID)
            fixture.cleanup()
        }

        try fixture.viewModel.sendMessage("你在吗？我想聊聊。", conversationID: conversationID, user: currentUser)
        await waitUntil {
            fixture.viewModel.messages(conversationID: conversationID).last?.bubbleTexts == ["我在。慢慢"]
        }
        let messages = fixture.viewModel.messages(conversationID: conversationID)
        XCTAssertEqual(messages.first?.bubbleTexts, ["你在吗？我想聊聊。"])
        XCTAssertEqual(messages.last?.status, .sending)
        XCTAssertTrue(fixture.viewModel.isGenerating(conversationID: conversationID))
    }

    func testFailureRetainsUserMessageAndCreatesRetryableAssistantState() async throws {
        let chatClient = StubChatCompletionClient(mode: .failure(.rateLimited))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("不要丢失", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.first?.text, "不要丢失")
        XCTAssertEqual(messages.first?.status, .sent)
        XCTAssertEqual(messages.last?.status, .failed)
        XCTAssertEqual(
            fixture.viewModel.generationError(conversationID: conversationID),
            ModelServiceError.rateLimited.localizedDescription
        )
    }

    func testInsightFailureDoesNotChangeSuccessfulChatReplyState() async throws {
        let insightMaintainer = StubConversationInsightMaintainer(shouldFail: true)
        let fixture = try makeFixture(
            chatClient: StubChatCompletionClient(mode: .success(["正常回复"])),
            insightMaintainer: insightMaintainer
        )
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("继续聊天", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        await waitUntil { insightMaintainer.callCount == 1 }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.map(\.text), ["继续聊天", "正常回复"])
        XCTAssertEqual(messages.map(\.status), [.sent, .sent])
        XCTAssertNil(fixture.viewModel.generationError(conversationID: conversationID))
        XCTAssertEqual(fixture.viewModel.insightRevision, 0)
    }

    func testStopKeepsPartialTextAndCancelsUnderlyingStream() async throws {
        let chatClient = StubChatCompletionClient(mode: .suspended(initialDelta: "部分"))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("开始", conversationID: conversationID, user: currentUser)
        await waitUntil {
            fixture.viewModel.messages(conversationID: conversationID).last?.text == "部分"
        }
        fixture.viewModel.stopGeneration(conversationID: conversationID)
        await waitUntil { chatClient.terminationCount > 0 }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.last?.text, "部分")
        XCTAssertEqual(messages.last?.status, .sent)
        XCTAssertFalse(fixture.viewModel.isGenerating(conversationID: conversationID))
    }

    func testSendingNewMessageCancelsPreviousGenerationAndStartsReplacement() async throws {
        let chatClient = StubChatCompletionClient(mode: .suspended(initialDelta: "旧回复片段"))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("第一条", conversationID: conversationID, user: currentUser)
        await waitUntil {
            fixture.viewModel.messages(conversationID: conversationID).last?.text == "旧回复片段"
        }

        chatClient.mode = .success(["新回复"])
        try fixture.viewModel.sendMessage("第二条", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        await waitUntil { chatClient.terminationCount == 1 }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.map(\.text), ["第一条", "旧回复片段", "第二条", "新回复"])
        XCTAssertEqual(messages.map(\.status), [.sent, .sent, .sent, .sent])
    }

    func testCancelAllGenerationsCancelsVisibleConversationStream() async throws {
        let chatClient = StubChatCompletionClient(mode: .suspended(initialDelta: nil))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("离开页面", conversationID: conversationID, user: currentUser)
        await waitUntil { !chatClient.lastMessages.isEmpty }
        fixture.viewModel.cancelAllGenerations()
        await waitUntil { chatClient.terminationCount == 1 }

        XCTAssertFalse(fixture.viewModel.isGenerating(conversationID: conversationID))
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
                .map(\.text),
            ["离开页面"]
        )
    }

    func testRetryAndEditResendReplaceOldResponseBranch() async throws {
        let chatClient = StubChatCompletionClient(mode: .failure(.serviceUnavailable))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("原消息", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let failedID = try XCTUnwrap(
            fixture.viewModel.messages(conversationID: conversationID).last?.id
        )

        chatClient.mode = .success(["首次成功"])
        try fixture.viewModel.retryFailedResponse(messageID: failedID, conversationID: conversationID)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let userID = try XCTUnwrap(
            fixture.viewModel.messages(conversationID: conversationID).first?.id
        )

        chatClient.mode = .success(["修改后回复"])
        try await fixture.viewModel.editUserMessageAndResend(
            messageID: userID,
            text: "修改消息",
            conversationID: conversationID
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.map(\.text), ["修改消息", "修改后回复"])
    }

    func testDocumentQuestionRetriesThroughAnActualStalledAndTruncatedConnection() async throws {
        let server = try LoopbackSSEServer(replies: [
            .stall(partial: "First partial reply"),
            .truncate(partial: "Second partial reply"),
            .complete(text: "The inventory code is 4207.")
        ])
        defer { server.stop() }
        let baseURL = try await server.start()
        let client = OpenAICompatibleChatClient(transport: URLSessionServerSentEventTransport(timeout: 3))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        var configuration = makeChatConfiguration()
        configuration.baseURL = baseURL
        try fixture.dependencies.modelConfigurationRepository.save(configuration)

        let question = "What is the inventory code?"
        let filename = "inventory.txt"
        let original = Data("Inventory code: 4207".utf8)
        let url = fixture.rootURL.appendingPathComponent(filename)
        try original.write(to: url)
        let pending = try await fixture.viewModel.prepareDocument(at: url)
        try await fixture.viewModel.sendDocumentMessage(
            question, documents: [pending], conversationID: conversationID, user: currentUser
        )
        let repository = fixture.dependencies.conversationRepository
        let initialMessages = try repository.fetchMessages(conversationID: conversationID)
        let user = try XCTUnwrap(initialMessages.first { $0.role == .user })
        let attachmentID = try XCTUnwrap(user.attachmentIDs.first)

        for (partial, error) in [
            ("First partial reply", ModelServiceError.timedOut),
            ("Second partial reply", ModelServiceError.networkUnavailable)
        ] {
            await waitUntil(timeout: 8) { !fixture.viewModel.isGenerating(conversationID: conversationID) }
            let failed = try repository.fetchMessages(conversationID: conversationID)
            XCTAssertEqual(failed.map(\.status), [.sent, .failed])
            XCTAssertEqual(failed.first, user)
            let assistant = try XCTUnwrap(failed.last)
            XCTAssertEqual(assistant.text, partial)
            XCTAssertEqual(fixture.viewModel.generationError(conversationID: conversationID), error.localizedDescription)
            try fixture.viewModel.retryFailedResponse(messageID: assistant.id, conversationID: conversationID)
        }

        await waitUntil(timeout: 8) { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let completed = try repository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(completed.map(\.status), [.sent, .sent])
        XCTAssertEqual(completed.first, user)
        XCTAssertEqual(completed.last?.text, "The inventory code is 4207.")
        XCTAssertNil(fixture.viewModel.generationError(conversationID: conversationID))
        let document = try XCTUnwrap(fixture.viewModel.documentExtraction(attachmentID: attachmentID))
        XCTAssertEqual(document.chunks.map(\.text), ["Inventory code: 4207"])
        let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(id: attachmentID))
        let stored = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
        XCTAssertEqual(stored, original)

        XCTAssertEqual(server.requests.count, 3)
        for request in server.requests {
            XCTAssertEqual(request.messages.filter { $0.role == "user" }.map(\.content), [question])
            XCTAssertTrue(request.messages.contains { $0.content.contains("[\(filename) · line 1]") })
            XCTAssertFalse(request.messages.contains { $0.content.contains("partial reply") })
        }
    }

    func testRegeneratingHistoricalReplyDeletesEveryLaterBranchMessage() async throws {
        let chatClient = StubChatCompletionClient(mode: .success(["第一条回复"]))
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.sendMessage("第一条消息", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let firstAssistantID = try XCTUnwrap(
            fixture.viewModel.messages(conversationID: conversationID)
                .first(where: { !$0.isCurrentUser })?.id
        )

        chatClient.mode = .success(["第二条回复"])
        try fixture.viewModel.sendMessage("第二条消息", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        chatClient.mode = .success(["重新生成的回复"])
        try fixture.dependencies.conversationRepository.save(ConversationDigest(
            id: "obsolete-digest",
            conversationID: conversationID,
            text: "已经过期的摘要",
            coveredUntil: .now,
            createdAt: .now
        ))
        try await fixture.viewModel.regenerateResponse(
            messageID: firstAssistantID,
            conversationID: conversationID
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertEqual(messages.map(\.text), ["第一条消息", "重新生成的回复"])
        XCTAssertEqual(messages.last?.replacesMessageID, firstAssistantID)
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchDigests(conversationID: conversationID),
            []
        )
    }

    func testUnreadCountOnlyIncludesSentAssistantMessagesAfterLastReadDate() throws {
        let fixture = try makeFixture(chatClient: StubChatCompletionClient(mode: .success([])))
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)
        let readDate = Date(timeIntervalSince1970: 1_000)
        guard var conversation = try fixture.dependencies.conversationRepository.conversation(
            id: conversationID
        ) else {
            XCTFail("Expected a persisted conversation")
            return
        }
        conversation.lastReadAt = readDate
        try fixture.dependencies.conversationRepository.save(conversation)

        try fixture.dependencies.conversationRepository.save(makeStoredMessage(
            id: "read-assistant",
            conversationID: conversationID,
            role: .assistant,
            status: .sent,
            date: readDate.addingTimeInterval(-1)
        ))
        try fixture.dependencies.conversationRepository.save(makeStoredMessage(
            id: "unread-assistant",
            conversationID: conversationID,
            role: .assistant,
            status: .sent,
            date: readDate.addingTimeInterval(1)
        ))
        try fixture.dependencies.conversationRepository.save(makeStoredMessage(
            id: "failed-assistant",
            conversationID: conversationID,
            role: .assistant,
            status: .failed,
            date: readDate.addingTimeInterval(2)
        ))
        try fixture.dependencies.conversationRepository.save(makeStoredMessage(
            id: "new-user",
            conversationID: conversationID,
            role: .user,
            status: .sent,
            date: readDate.addingTimeInterval(3)
        ))

        fixture.viewModel.load()
        XCTAssertEqual(fixture.viewModel.conversation(id: conversationID)?.unreadCount, 1)

        try fixture.viewModel.markRead(conversationID: conversationID)
        XCTAssertEqual(fixture.viewModel.conversation(id: conversationID)?.unreadCount, 0)
    }

    func testPinClearAndDeleteConversationMutationsPersist() async throws {
        let fixture = try makeFixture(chatClient: StubChatCompletionClient(mode: .success(["回复"])))
        defer { fixture.cleanup() }
        let conversationID = try prepareDirectConversation(fixture: fixture)

        try fixture.viewModel.setPinned(true, conversationID: conversationID)
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.conversation(id: conversationID)?.isPinned,
            true
        )

        try fixture.viewModel.sendMessage("消息", conversationID: conversationID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        try await fixture.viewModel.clearConversation(conversationID: conversationID)
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID),
            []
        )

        try await fixture.viewModel.deleteConversation(conversationID: conversationID)
        XCTAssertNil(try fixture.dependencies.conversationRepository.conversation(id: conversationID))
    }

    private var currentUser: PersonSummary {
        PersonSummary(
            id: EverlyUserProfile.currentUserID,
            name: "用户",
            shortName: "用",
            status: "",
            relationship: "",
            note: "",
            avatarStyle: .graphite,
            isOnline: true
        )
    }

    private func prepareDirectConversation(
        fixture: ChatFixture, configureLocalModel: Bool = true
    ) throws -> String {
        let now = Date.now
        let character = EverlyCharacter(
            id: "character-chat",
            name: "聊天角色",
            avatarPath: nil,
            status: "温和",
            persona: "自然地交流",
            scenario: "日常聊天",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now,
            identity: CharacterIdentity(age: 28)
        )
        try fixture.dependencies.characterRepository.save(character)
        if configureLocalModel {
            try fixture.dependencies.modelConfigurationRepository.save(makeChatConfiguration())
        }
        fixture.viewModel.load()
        return try fixture.viewModel.openOrCreateDirectConversation(person: PersonSummary(
            id: character.id,
            name: character.name,
            shortName: "聊",
            status: character.status,
            relationship: "初识",
            note: character.persona,
            avatarStyle: .rose,
            isOnline: true
        ))
    }

    func testPausingCancelsAnExistingReplyAndUserCanSendUsingNewRelationshipBoundary() async throws {
        let client = StubChatCompletionClient(mode: .suspended(initialDelta: nil))
        let fixture = try makeFixture(chatClient: client)
        defer { fixture.cleanup() }
        let id = try prepareDirectConversation(fixture: fixture)
        let conversation = try XCTUnwrap(fixture.dependencies.conversationRepository.conversation(id: id))
        let characterID = try XCTUnwrap(conversation.participantIDs.first)
        try confirm(.lover, characterID: characterID, in: fixture)
        let shell = AppShellViewModel(dependencies: fixture.dependencies)
        shell.messagesFeature.load()
        try shell.messagesFeature.sendMessage("Can we talk?", conversationID: id, user: currentUser)
        await waitUntil { !client.lastMessages.isEmpty }

        XCTAssertTrue(shell.relationshipsFeature.pauseRelationship(characterID: characterID))
        await waitUntil { client.terminationCount == 1 }
        XCTAssertFalse(shell.messagesFeature.isGenerating(conversationID: id))
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: id)
        XCTAssertTrue(messages.contains { $0.text == "Can we talk?" })
        XCTAssertFalse(messages.contains { $0.status == .sending })

        client.mode = .success(["I will give you space."])
        try shell.messagesFeature.sendMessage("I need to pause.", conversationID: id, user: currentUser)
        await waitUntil { !shell.messagesFeature.isGenerating(conversationID: id) }
        let prompt = try XCTUnwrap(client.lastMessages.first?.content)
        XCTAssertTrue(prompt.contains("The user paused this relationship."))
        XCTAssertFalse(prompt.contains("relationship with this user: lover"))
        XCTAssertTrue(try fixture.dependencies.conversationRepository.fetchMessages(conversationID: id)
            .contains { $0.text == "I will give you space." && $0.status == .sent })
    }

    private func confirm(_ kind: RelationshipKind, characterID: String, in fixture: ChatFixture) throws {
        let relationships = fixture.dependencies.confirmedRelationshipRepository
        let id = UUID()
        try relationships.apply(.propose(id: id, kind: kind, by: .user), characterID: characterID, at: .now)
        try relationships.apply(.respond(proposalID: id, accept: true, by: .character), characterID: characterID, at: .now)
    }

    private func makeFixture(
        chatClient: any ChatCompletionStreaming,
        cloudAI: (any CloudChatServing)? = nil,
        insightMaintainer: (any ConversationInsightMaintaining)? = nil,
        documentImportService: any DocumentImporting = DocumentImportService(),
        documentExcerptSelector: DocumentExcerptSelector = DocumentExcerptSelector()
    ) throws -> ChatFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyChatTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            chatCompletion: chatClient
        )
        return ChatFixture(
            dependencies: dependencies,
            viewModel: MessagesFeatureViewModel(
                conversationRepository: dependencies.conversationRepository,
                attachmentRepository: dependencies.attachmentRepository,
                chatContentDeletionRepository: dependencies.chatContentDeletionRepository,
                chatMediaMessageRepository: dependencies.chatMediaMessageRepository,
                characterRepository: dependencies.characterRepository,
                memoryRepository: dependencies.memoryRepository,
                confirmedRelationships: dependencies.confirmedRelationshipRepository,
                profileRepository: dependencies.profileRepository,
                modelConfigurationRepository: dependencies.modelConfigurationRepository,
                chatClient: chatClient,
                cloudAI: cloudAI,
                imageService: dependencies.chatImageService,
                documentAttachmentRepository: dependencies.documentAttachmentRepository,
                documentImportService: documentImportService,
                documentExcerptSelector: documentExcerptSelector,
                mediaStore: dependencies.mediaStore,
                insightMaintainer: insightMaintainer ?? StubConversationInsightMaintainer()
            ),
            rootURL: rootURL
        )
    }

    private func makeStoredMessage(
        id: String,
        conversationID: String,
        role: ChatRole,
        status: MessageStatus,
        date: Date
    ) -> EverlyMessage {
        EverlyMessage(
            id: id,
            conversationID: conversationID,
            senderID: role == .user ? currentUser.id : "character-chat",
            senderName: role == .user ? currentUser.name : "聊天角色",
            role: role,
            text: id,
            status: status,
            errorCode: status == .failed ? "test_failure" : nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: date,
            updatedAt: date
        )
    }

    private func storeDocument(
        id: String, conversationID: String, excerpt: String?, in fixture: ChatFixture
    ) throws -> EverlyMessage {
        let now = Date.now
        var message = makeStoredMessage(
            id: "\(id)-message", conversationID: conversationID, role: .user, status: .sent, date: now
        )
        message.text = ""
        message.attachmentIDs = [id]
        let documents = fixture.dependencies.documentAttachmentRepository
        let relativePath = "\(DocumentAttachmentLimits.originalsDirectory)/\(UUID().uuidString).txt"
        _ = try documents.save(
            message: message,
            attachments: [EverlyAttachment(
                id: id, messageID: message.id, momentID: nil, kind: .file, relativePath: relativePath,
                thumbnailRelativePath: nil, mimeType: "text/plain", transcript: nil, byteCount: 64, createdAt: now
            )],
            documents: [DocumentAttachmentMetadata(
                attachmentID: id, originalFilename: "\(id).txt", format: .plainText, importedAt: now
            )],
            marksRead: false
        )
        if let excerpt {
            try documents.save(extraction: DocumentExtraction(
                attachmentID: id, version: DocumentExtractionLimits.version, format: .plainText, encoding: "UTF-8",
                chunks: [DocumentTextChunk(ordinal: 0, position: .lines(start: 5, end: 5), text: excerpt)],
                sourceUnitCount: 5
            ))
        }
        return message
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}

private struct NoDocumentEmbedding: DocumentEmbeddingProviding {
    func model(for sample: String) -> (any DocumentEmbeddingModel)? { nil }
}

private actor PausingDocumentParser: DocumentParsing {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var parseWaiter: CheckedContinuation<Void, Never>?

    func parse(data: Data, metadata: DocumentAttachmentMetadata) async throws -> DocumentExtraction {
        await withCheckedContinuation { waiter in
            parseWaiter = waiter
            started = true
            startWaiter?.resume()
            startWaiter = nil
        }
        try Task.checkCancellation()
        return try await TextDocumentParser().parse(data: data, metadata: metadata)
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() {
        parseWaiter?.resume()
        parseWaiter = nil
    }
}

@MainActor
private final class StubConversationInsightMaintainer: ConversationInsightMaintaining {
    private(set) var callCount = 0
    private let shouldFail: Bool

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func process(conversationID: String, characterID: String) async throws -> Bool {
        callCount += 1
        if shouldFail { throw EverlyError.persistenceFailed }
        return false
    }
}

private func makeChatConfiguration(apiKey: String = "") -> ModelServiceConfiguration {
    ModelServiceConfiguration(
        capability: .chat,
        baseURL: "https://example.com/v1",
        apiKey: apiKey,
        modelName: "chat-model",
        isEnabled: true,
        followsChatConfiguration: false,
        updatedAt: .now
    )
}

private struct StubSSETransport: ServerSentEventHTTPTransporting {
    let statusCode: Int
    let lines: [String]

    func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse {
        ServerSentEventHTTPResponse(
            statusCode: statusCode,
            lines: AsyncThrowingStream { continuation in
                for line in lines {
                    continuation.yield(line)
                }
                continuation.finish()
            }
        )
    }
}

private final class StubChatCompletionClient: ChatCompletionStreaming, @unchecked Sendable {
    enum Mode {
        case success([String])
        case failure(ModelServiceError)
        case suspended(initialDelta: String?)
    }

    private let lock = NSLock()
    private var storedMode: Mode
    private var storedTerminationCount = 0
    private var storedMessages: [ChatCompletionMessage] = []

    init(mode: Mode) {
        storedMode = mode
    }

    var mode: Mode {
        get { locked { storedMode } }
        set { locked { storedMode = newValue } }
    }

    var terminationCount: Int {
        locked { storedTerminationCount }
    }

    var lastMessages: [ChatCompletionMessage] {
        locked { storedMessages }
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        let currentMode = locked {
            storedMessages = messages
            return storedMode
        }
        return AsyncThrowingStream { continuation in
            switch currentMode {
            case .success(let deltas):
                for delta in deltas {
                    continuation.yield(delta)
                }
                continuation.finish()
            case .failure(let error):
                continuation.finish(throwing: error)
            case .suspended(let initialDelta):
                if let initialDelta { continuation.yield(initialDelta) }
                continuation.onTermination = { [weak self] _ in
                    self?.locked { self?.storedTerminationCount += 1 }
                }
            }
        }
    }

    @discardableResult
    private func locked<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}

@MainActor
private final class StubCloudChatService: CloudChatServing {
    private(set) var capabilities: [EverlyCloudCapability] = []

    func streamCloudChat(
        messages: [ChatCompletionMessage], capability: EverlyCloudCapability
    ) async throws -> AsyncThrowingStream<String, Error> {
        capabilities.append(capability)
        return AsyncThrowingStream { continuation in
            continuation.yield("云端回复")
            continuation.finish()
        }
    }

    func generateCloudImage(prompt: String) async throws -> GeneratedImagePayload {
        throw SupabaseError.invalidResponse
    }

    func friendlyMessage(for error: Error) -> String { String(describing: error) }
}

private struct ChatFixture {
    let dependencies: AppDependencies
    let viewModel: MessagesFeatureViewModel
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
