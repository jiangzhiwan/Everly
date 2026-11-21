import Foundation
import XCTest
@testable import Everly

private final class ProposalStubAnalyzer: ConversationInsightAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private let result: Result<ConversationInsightResult, Error>

    init(result: Result<ConversationInsightResult, Error>) {
        self.result = result
    }

    func analyze(
        configuration: ModelServiceConfiguration,
        request: ConversationInsightAnalysisRequest
    ) async throws -> ConversationInsightResult {
        try result.get()
    }
}

/// Verifies that model-suggested relationship upgrades only ever become
/// character-initiated proposals — the user's acceptance stays mandatory.
@MainActor
final class AIRelationshipProposalTests: XCTestCase {
    func testModelSuggestionCreatesCharacterProposalAwaitingUserAcceptance() async throws {
        let fixture = try Fixture(currentKind: .friend, availability: .active)
        defer { fixture.cleanup() }

        let changed = try await fixture.process(proposalTarget: .confidant)

        XCTAssertTrue(changed, "A proposal alone makes the insight non-empty so it is recorded.")
        let pending = try fixture.dependencies.confirmedRelationshipRepository.pendingProposal(characterID: fixture.characterID)
        XCTAssertEqual(pending?.initiatedBy, .character)
        XCTAssertEqual(pending?.target, .confidant)
        // The confirmed kind is untouched until the user accepts.
        let state = try fixture.dependencies.confirmedRelationshipRepository.state(characterID: fixture.characterID)
        XCTAssertEqual(state.kind, .friend)
        XCTAssertEqual(state.availability, .active)

        // Acceptance changes the relationship only through the user-side flow.
        _ = try fixture.dependencies.confirmedRelationshipRepository.apply(
            .respond(proposalID: try XCTUnwrap(pending).id, accept: true, by: .user),
            characterID: fixture.characterID,
            at: .now
        )
        let confirmed = try fixture.dependencies.confirmedRelationshipRepository.state(characterID: fixture.characterID)
        XCTAssertEqual(confirmed.kind, .confidant)
    }

    func testSuggestionMatchingCurrentKindCreatesNoProposal() async throws {
        let fixture = try Fixture(currentKind: .friend, availability: .active)
        defer { fixture.cleanup() }

        _ = try await fixture.process(proposalTarget: .friend)
        XCTAssertNil(
            try fixture.dependencies.confirmedRelationshipRepository.pendingProposal(characterID: fixture.characterID)
        )
    }

    func testSuggestionOnPausedRelationshipCreatesNoProposal() async throws {
        let fixture = try Fixture(currentKind: .friend, availability: .paused)
        defer { fixture.cleanup() }

        _ = try await fixture.process(proposalTarget: .lover)
        XCTAssertNil(
            try fixture.dependencies.confirmedRelationshipRepository.pendingProposal(characterID: fixture.characterID)
        )
    }

    @MainActor
    private struct Fixture {
        let dependencies: AppDependencies
        let characterID: String
        let rootURL: URL

        init(currentKind: RelationshipKind, availability: RelationshipAvailability) throws {
            rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("EverlyAIProposalTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            dependencies = try AppDependencies.inMemory(applicationSupportURL: rootURL)

            var character = makeProposalCharacter()
            character.createdAt = Date(timeIntervalSinceNow: -3_600)
            character.updatedAt = character.createdAt
            try dependencies.characterRepository.save(character)
            characterID = character.id

            // The coordinator resolves the chat configuration before analysis.
            try dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
                capability: .chat,
                baseURL: "https://example.com/v1",
                apiKey: "",
                modelName: "proposal-model",
                isEnabled: true,
                followsChatConfiguration: false,
                updatedAt: .now
            ))

            // Establish the confirmed baseline; commands must be newer than the
            // derived relationship state, which uses the character's timestamps.
            let proposalID = UUID()
            try dependencies.confirmedRelationshipRepository.apply(
                .propose(id: proposalID, kind: currentKind, by: .user), characterID: characterID, at: .now
            )
            try dependencies.confirmedRelationshipRepository.apply(
                .respond(proposalID: proposalID, accept: true, by: .character), characterID: characterID, at: .now
            )
            if availability == .paused {
                try dependencies.confirmedRelationshipRepository.apply(
                    .userControl(.pause), characterID: characterID, at: .now
                )
            }
        }

        func process(proposalTarget: RelationshipKind?) async throws -> Bool {
            let analyzer = ProposalStubAnalyzer(
                result: .success(ConversationInsightResult(proposedRelationshipKind: proposalTarget))
            )
            let coordinator = ConversationInsightCoordinator(
                conversationRepository: dependencies.conversationRepository,
                characterRepository: dependencies.characterRepository,
                memoryRepository: dependencies.memoryRepository,
                mutationRepository: dependencies.conversationInsightMutationRepository,
                modelConfigurationRepository: dependencies.modelConfigurationRepository,
                confirmedRelationships: dependencies.confirmedRelationshipRepository,
                analyzer: analyzer,
                policy: ConversationMaintenancePolicy(
                    summaryTriggerMessageCount: 2,
                    retainedRecentMessageCount: 1,
                    analysisMessageCount: 4
                )
            )
            return try await coordinator.process(
                conversationID: seedConversation().id, characterID: characterID
            )
        }

        private func seedConversation() -> EverlyConversation {
            let now = Date.now
            let conversation = EverlyConversation(
                id: "conversation-proposal-\(UUID().uuidString)",
                title: "关系角色",
                kind: .direct,
                participantIDs: [characterID],
                participantOrder: [characterID],
                groupReplyMode: .automatic,
                selectedResponderID: nil,
                generatesVoiceReplies: false,
                isPinned: false,
                lastReadAt: now,
                createdAt: now,
                updatedAt: now
            )
            try? dependencies.conversationRepository.save(conversation)
            for index in 0..<6 {
                let message = EverlyMessage(
                    id: "message-proposal-\(UUID().uuidString)",
                    conversationID: conversation.id,
                    senderID: index.isMultiple(of: 2) ? EverlyUserProfile.currentUserID : characterID,
                    senderName: index.isMultiple(of: 2) ? "我" : "关系角色",
                    role: index.isMultiple(of: 2) ? .user : .assistant,
                    text: index.isMultiple(of: 2) ? "我们也想更亲近一点。" : "我也是这么想的。",
                    status: .sent,
                    errorCode: nil,
                    attachmentIDs: [],
                    replacesMessageID: nil,
                    createdAt: now.addingTimeInterval(Double(index)),
                    updatedAt: now.addingTimeInterval(Double(index))
                )
                try? dependencies.conversationRepository.save(message)
            }
            return conversation
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }
}

private func makeProposalCharacter() -> EverlyCharacter {
    EverlyCharacter(
        id: "character-proposal",
        name: "关系角色",
        avatarPath: nil,
        status: "在线",
        persona: "温和",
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
