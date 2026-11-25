import SwiftData
import XCTest
@testable import Everly

final class ChatReplyParagraphsTests: XCTestCase {
    func testOnlyModelParagraphsSplitBubbles() {
        let text = "（他抬眼看着你）找不到？没存吗？\r\n你再想想。\r\n  \r\n不着急。"
        XCTAssertEqual(ChatReplyParagraphs.bubbles(in: text), [
            "（他抬眼看着你）找不到？没存吗？\n你再想想。",
            "不着急。"
        ])
    }

    @MainActor
    func testLegacyMessagesAndNewStreamingMessagesUseTheirOwnFormat() async {
        var message = EverlyMessage(
            id: "reply", conversationID: "chat", senderID: "character", senderName: "角色",
            role: .assistant, text: "第一句。第二句。", status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: .now, updatedAt: .now
        )
        XCTAssertEqual(DomainPresentationMapper.message(from: message).bubbleTexts, ["第一句。", "第二句。"])

        message.usesParagraphBubbles = true
        message.status = .sending
        message.text = "（他看着你）第一句。第二句。\n\n还没说完"
        XCTAssertEqual(DomainPresentationMapper.message(from: message).bubbleTexts, [
            "（他看着你）第一句。第二句。", "还没说完"
        ])
        XCTAssertEqual(MessageRecord(message: message).domainModel, message)
    }

    @MainActor
    func testMigrationPreservesLegacyTextAndPersistsNewReplyFormat() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Everly.store")
        let oldSchema = Schema(versionedSchema: EverlySchemaV19.self)
        let oldConfiguration = ModelConfiguration("Everly", schema: oldSchema, url: url, cloudKitDatabase: .none)
        var message = EverlyMessage(
            id: "legacy", conversationID: "chat", senderID: "character", senderName: "角色",
            role: .assistant, text: "第一句。第二句。", status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: .now, updatedAt: .now
        )
        do {
            let old = try ModelContainer(for: oldSchema, configurations: [oldConfiguration])
            old.mainContext.insert(LegacyMessageSchema.MessageRecord(message: message))
            try old.mainContext.save()
        }

        let schema = Schema(versionedSchema: EverlySchemaV21.self)
        let configuration = ModelConfiguration("Everly", schema: schema, url: url, cloudKitDatabase: .none)
        func open() throws -> ModelContainer {
            try ModelContainer(for: schema, migrationPlan: EverlyMigrationPlan.self, configurations: [configuration])
        }
        do {
            let upgraded = try open()
            let stored = try XCTUnwrap(upgraded.mainContext.fetch(FetchDescriptor<MessageRecord>()).first)
            XCTAssertEqual(stored.domainModel, message)
            message.id = "new"
            message.usesParagraphBubbles = true
            upgraded.mainContext.insert(MessageRecord(message: message))
            var gift = message
            gift.id = "gift"
            gift.role = .user
            gift.peachGiftID = 1
            upgraded.mainContext.insert(MessageRecord(message: gift))
            try upgraded.mainContext.save()
        }
        let reopened = try open()
        let messages = try reopened.mainContext.fetch(FetchDescriptor<MessageRecord>()).map(\.domainModel)
        XCTAssertNil(try XCTUnwrap(messages.first { $0.id == "legacy" }).usesParagraphBubbles)
        XCTAssertEqual(messages.first { $0.id == "new" }, message)
        let gift = try XCTUnwrap(messages.first { $0.id == "gift" })
        XCTAssertEqual(gift.peachGiftID, 1)
        XCTAssertEqual(DomainPresentationMapper.message(from: gift).peachGiftID, 1)
    }

    func testPromptKeepsExistingSystemContextAndHistory() throws {
        let history = ChatCompletionMessage(role: .user, content: "你好")
        let messages = ChatReplyParagraphs.applyingInstructions(to: [
            .init(role: .system, content: "Character context"),
            history
        ])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.last, history)
        let instructions = try XCTUnwrap(messages.first?.content)
        XCTAssertTrue(instructions.contains("（他抬眼看着你）"))
        XCTAssertTrue(instructions.contains("blank line"))
        XCTAssertTrue(instructions.contains("Character context"))
    }
}
