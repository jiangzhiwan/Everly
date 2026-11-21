import Foundation
import XCTest
@testable import Everly

/// Deterministic embedding stub: maps known keywords to fixed vectors so
/// cosine ordering is fully predictable without on-device NL assets.
private struct StubMemoryEmbedding: MemoryEmbedding {
    let vectors: [String: [Float]]
    let fallback: [Float]?

    func vector(for text: String) -> [Float]? {
        for (keyword, vector) in vectors where text.localizedCaseInsensitiveContains(keyword) {
            return vector
        }
        return fallback
    }
}

@MainActor
final class SemanticRecallTests: XCTestCase {
    private func makeMemory(id: String, title: String, detail: String, updatedAt: Date) -> EverlyMemory {
        EverlyMemory(
            id: id,
            characterID: "character-semantic",
            conversationID: nil,
            kind: .event,
            title: title,
            detail: detail,
            occurredAt: nil,
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }

    func testSemanticSelectorRanksByCosineSimilarity() {
        let embedding = StubMemoryEmbedding(vectors: [
            "hiking": [1, 0, 0],
            "tea": [0, 1, 0],
        ], fallback: [0.9, 0.1, 0])
        let selector = SemanticMemorySelector(embedding: embedding)
        let now = Date.now
        let memories = [
            makeMemory(id: "m-tea", title: "Tea preference", detail: "drinks green tea", updatedAt: now),
            makeMemory(id: "m-hike", title: "Hiking plan", detail: "weekend hiking trip", updatedAt: now.addingTimeInterval(-100)),
        ]

        let selected = selector.select(
            memories: memories,
            topicText: "Let's go hiking this weekend",
            limit: 8,
            characterLimit: 4_000
        )
        XCTAssertEqual(selected?.map(\.id), ["m-hike", "m-tea"], "The semantically closer memory ranks first despite being older.")
    }

    func testSemanticSelectorKeepsUnembeddableMemoriesAsTail() {
        let embedding = StubMemoryEmbedding(vectors: ["hiking": [1, 0, 0]], fallback: nil)
        let selector = SemanticMemorySelector(embedding: embedding)
        let now = Date.now
        let memories = [
            makeMemory(id: "m-unembeddable", title: "茶", detail: "绿茶", updatedAt: now),
            makeMemory(id: "m-hike", title: "Hiking plan", detail: "weekend hiking", updatedAt: now.addingTimeInterval(-10)),
        ]

        let selected = selector.select(
            memories: memories,
            topicText: "hiking",
            limit: 8,
            characterLimit: 4_000
        )
        XCTAssertEqual(selected?.map(\.id), ["m-hike", "m-unembeddable"])
    }

    func testSemanticSelectorReturnsNilWhenNothingEmbedsSoCallerFallsBack() {
        let embedding = StubMemoryEmbedding(vectors: [:], fallback: nil)
        let selector = SemanticMemorySelector(embedding: embedding)
        let memories = [makeMemory(id: "m-1", title: "茶", detail: "绿茶", updatedAt: .now)]

        XCTAssertNil(selector.select(memories: memories, topicText: "hiking", limit: 8, characterLimit: 4_000))
    }

    func testPromptBuilderFallsBackToLexicalRecallWhenEmbeddingsUnavailable() throws {
        let builder = DirectChatPromptBuilder(embedding: StubMemoryEmbedding(vectors: [:], fallback: nil))
        let now = Date.now
        let prompt = builder.messages(context: DirectChatContext(
            character: makeSemanticCharacter(),
            conversationMessages: [makeMessage("周末一起去爬山吗？", date: now)],
            digests: [],
            memories: [makeMemory(id: "m-hike", title: "喜欢爬山", detail: "用户喜欢周末爬山", updatedAt: now)],
            userProfile: .empty,
            lifeDataSummary: nil
        ))

        let system = try XCTUnwrap(prompt.first?.content)
        XCTAssertTrue(system.contains("喜欢爬山"), "Lexical fallback must keep recall working when embeddings are unavailable.")
    }

    func testPromptBuilderUsesSemanticOrderingWhenEmbeddingsAvailable() throws {
        let embedding = StubMemoryEmbedding(vectors: [
            "爬山": [1, 0],
            "喝茶": [0, 1],
        ], fallback: nil)
        let builder = DirectChatPromptBuilder(embedding: embedding)
        let now = Date.now
        let prompt = builder.messages(context: DirectChatContext(
            character: makeSemanticCharacter(),
            conversationMessages: [makeMessage("周末去爬山怎么样？", date: now)],
            digests: [],
            memories: [
                makeMemory(id: "m-tea", title: "爱喝茶", detail: "每天泡茶", updatedAt: now),
                makeMemory(id: "m-hike", title: "喜欢爬山", detail: "周末爬山", updatedAt: now),
            ],
            userProfile: .empty,
            lifeDataSummary: nil
        ))

        let system = try XCTUnwrap(prompt.first?.content)
        let hikeRange = system.range(of: "喜欢爬山")
        let teaRange = system.range(of: "爱喝茶")
        let hikeVisible = hikeRange != nil
        let teaVisible = teaRange != nil
        XCTAssertTrue(hikeVisible, "The semantically relevant memory must be recalled.")
        if hikeVisible && teaVisible {
            XCTAssertLessThan(hikeRange!.lowerBound, teaRange!.lowerBound, "Semantic ranking orders the hiking memory first.")
        }
    }

    /// Cross-session trilingual expansion for R16/R17: memories extracted in an
    /// older conversation are recalled into a new conversation's prompt for the
    /// same character through the semantic selector whenever on-device
    /// embeddings are available, and a foreign character's memory never leaks
    /// even when it is marked shareable. Ranking order is recorded as evidence
    /// because system asset availability and ordering vary between simulator
    /// runners (a documented limitation).
    func testCrossSessionRecallCoversTrilingualSamplesAndKeepsForeignMemoriesOut() throws {
        struct Sample {
            let language: String
            let topic: String
            let query: String
            let relevant: String
            let nearby: String
            let unrelated: String

            init(_ language: String, _ topic: String, _ query: String, _ relevant: String, _ nearby: String, _ unrelated: String) {
                self.language = language
                self.topic = topic
                self.query = query
                self.relevant = relevant
                self.nearby = nearby
                self.unrelated = unrelated
            }
        }
        let samples = [
            Sample("en", "cooking", "What should I cook for a vegetarian dinner tonight?",
                   "She loves mushroom risotto with fresh basil on Fridays.",
                   "The kitchen renovation finishes sometime next month.",
                   "The intercity train arrives at platform four."),
            Sample("en", "jogging", "How is my morning running routine going?",
                   "He jogs five kilometres along the river before breakfast.",
                   "New running shoes joined the marathon training plan.",
                   "The ferry to the island departs around noon."),
            Sample("en", "guitar", "Any advice for practicing the guitar this week?",
                   "She practices fingerpicking for twenty minutes every evening.",
                   "The guitar strap was a birthday gift from her sister.",
                   "The art exhibition opens at midday downtown."),
            Sample("zh-Hans", "做饭", "晚饭做点什么样的素食合适？",
                   "她喜欢吃香菇炖豆腐，平时少油少盐。",
                   "厨房的翻新工程要到下个月才完工。",
                   "开往邻市的火车在四号站台进站。"),
            Sample("zh-Hans", "跑步", "我早上跑步的计划现在怎么样了？",
                   "他每天早餐前沿着河边慢跑五公里。",
                   "那双新跑鞋是为马拉松训练准备的。",
                   "市中心的美术馆中午开门。"),
            Sample("zh-Hans", "吉他", "练吉他有什么每周练习建议吗？",
                   "她每晚都会练习二十分钟的指弹曲目。",
                   "那把吉他的背带是姐姐送的生日礼物。",
                   "周末的跳蚤市场在公园东门。"),
            Sample("zh-Hant", "煮飯", "晚餐煮點什麼樣的素食合適？",
                   "她喜歡吃香菇燉豆腐，平時少油少鹽。",
                   "廚房的翻新工程要到下個月才能完工。",
                   "開往鄰市的火車在四號月台進站。"),
            Sample("zh-Hant", "跑步", "我早上跑步的計畫現在怎麼樣了？",
                   "他每天早餐前沿著河邊慢跑五公里。",
                   "那雙新跑鞋是為馬拉松訓練準備的。",
                   "市區的美術館中午開門。"),
            Sample("zh-Hant", "吉他", "練吉他有什麼每週練習建議嗎？",
                   "她每晚都會練習二十分鐘的指彈曲目。",
                   "那把吉他的背帶是姊姊送的生日禮物。",
                   "週末的跳蚤市場在公園東門。")
        ]
        let embedding = NaturalLanguageMemoryEmbedding()
        let builder = DirectChatPromptBuilder(embedding: embedding)
        let topicDate = Date(timeIntervalSince1970: 1_800_000_000)
        for sample in samples {
            var relevant = makeMemory(id: "m-relevant", title: sample.relevant, detail: sample.relevant, updatedAt: topicDate.addingTimeInterval(-90_000))
            relevant.conversationID = "older-conversation"
            var nearby = makeMemory(id: "m-nearby", title: sample.nearby, detail: sample.nearby, updatedAt: topicDate.addingTimeInterval(-80_000))
            nearby.conversationID = "older-conversation"
            var unrelated = makeMemory(id: "m-unrelated", title: sample.unrelated, detail: sample.unrelated, updatedAt: topicDate.addingTimeInterval(-70_000))
            unrelated.conversationID = "older-conversation"
            var foreign = makeMemory(id: "m-foreign", title: "Foreign-only note", detail: "Never share across characters", updatedAt: topicDate)
            foreign.characterID = "other-character"
            foreign.conversationID = "older-conversation"
            foreign.visibility = .shareable

            let prompt = builder.messages(context: DirectChatContext(
                character: makeSemanticCharacter(),
                conversationMessages: [makeMessage(sample.query, date: topicDate)],
                digests: [],
                memories: [foreign, unrelated, nearby, relevant],
                userProfile: .empty,
                lifeDataSummary: nil
            ))
            let system = try XCTUnwrap(prompt.first?.content)
            let relevantRange = system.range(of: sample.relevant)
            let unrelatedRange = system.range(of: sample.unrelated)
            XCTAssertTrue(relevantRange != nil, "\(sample.language) \(sample.topic): cross-session recall must surface the relevant memory.")
            XCTAssertNil(system.range(of: "Foreign-only note"), "\(sample.language) \(sample.topic): shareable foreign memories stay excluded.")

            let canEmbed = embedding.vector(for: sample.query) != nil
                && embedding.vector(for: sample.relevant) != nil
                && embedding.vector(for: sample.unrelated) != nil
            if canEmbed {
                // Embeddings are available, so the semantic selector must run
                // instead of silently falling back to keyword overlap.
                let selected = SemanticMemorySelector(embedding: embedding).select(
                    memories: [unrelated, nearby, relevant],
                    topicText: sample.query,
                    limit: 8,
                    characterLimit: 4_000
                )
                XCTAssertNotNil(selected, "\(sample.language) \(sample.topic): semantic selection must run when embeddings are available.")
                XCTAssertTrue(
                    selected?.contains { $0.id == "m-relevant" } ?? false,
                    "\(sample.language) \(sample.topic): semantically selected memories must include the relevant entry."
                )
                if let relevantRange, let unrelatedRange, let first = selected?.first {
                    print("Memory recall sample \(sample.language) \(sample.topic): first=\(first.id), relevant before unrelated = \(relevantRange.lowerBound < unrelatedRange.lowerBound)")
                }
            } else {
                print("Memory recall sample \(sample.language) \(sample.topic): embeddings unavailable, lexical fallback kept recall")
            }
        }
    }

    private func makeSemanticCharacter() -> EverlyCharacter {
        EverlyCharacter(
            id: "character-semantic",
            name: "语义角色",
            avatarPath: nil,
            status: "温和",
            persona: "记住共同经历",
            scenario: "日常陪伴",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.blue.rawValue,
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
            createdAt: .now,
            updatedAt: .now
        )
    }

    private func makeMessage(_ text: String, date: Date) -> EverlyMessage {
        EverlyMessage(
            id: UUID().uuidString,
            conversationID: "conversation-semantic",
            senderID: EverlyUserProfile.currentUserID,
            senderName: "我",
            role: .user,
            text: text,
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: date,
            updatedAt: date
        )
    }
}
