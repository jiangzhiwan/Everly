import Foundation
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class RelationshipControlTests: XCTestCase {
    /// Exercises the user-facing relationship operations against the verified
    /// storage rules: propose/withdraw, reduce, pause/resume, end, and the
    /// guard that an ended relationship cannot be revived by the character.
    func testUserRelationshipOperationsFollowConfirmedRules() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let viewModel = fixture.viewModel
        let characterID = fixture.characterID
        viewModel.load()

        // User proposes; the pending proposal is visible and user-confirmed flow works.
        XCTAssertTrue(viewModel.proposeUpgrade(characterID: characterID, to: .confidant))
        XCTAssertEqual(viewModel.pendingProposals[characterID]?.initiatedBy, .user)
        XCTAssertEqual(viewModel.pendingProposals[characterID]?.target, .confidant)

        // The proposer cannot confirm their own proposal.
        XCTAssertFalse(viewModel.respondToProposal(characterID: characterID, accept: true))
        XCTAssertNotNil(viewModel.operationError)
        viewModel.clearOperationError()

        // Withdrawing clears the pending proposal without touching the state.
        XCTAssertTrue(viewModel.withdrawProposal(characterID: characterID))
        XCTAssertNil(viewModel.pendingProposals[characterID])
        XCTAssertNil(viewModel.relationshipStates[characterID]?.kind)

        // A second proposal accepted by the character establishes the kind.
        XCTAssertTrue(viewModel.proposeUpgrade(characterID: characterID, to: .confidant))
        let proposal = try XCTUnwrap(viewModel.pendingProposals[characterID])
        _ = try fixture.dependencies.confirmedRelationshipRepository.apply(
            .respond(proposalID: proposal.id, accept: true, by: .character),
            characterID: characterID,
            at: .now
        )
        viewModel.load()
        XCTAssertEqual(viewModel.relationshipStates[characterID]?.kind, .confidant)

        // Growth history records the confirmed transition.
        XCTAssertEqual(viewModel.relationshipEvents[characterID]?.first?.kind, .confirmed)

        // User reduction to a legal target works; illegal ones report an error.
        XCTAssertTrue(viewModel.reduceRelationship(characterID: characterID, to: .friend))
        XCTAssertEqual(viewModel.relationshipStates[characterID]?.kind, .friend)
        XCTAssertFalse(viewModel.reduceRelationship(characterID: characterID, to: .partner))
        XCTAssertNotNil(viewModel.operationError)
        viewModel.clearOperationError()

        // Pause / resume / end with the documented post-end boundaries.
        XCTAssertTrue(viewModel.pauseRelationship(characterID: characterID))
        XCTAssertEqual(viewModel.relationshipStates[characterID]?.availability, .paused)
        XCTAssertTrue(viewModel.resumeRelationship(characterID: characterID))
        XCTAssertEqual(viewModel.relationshipStates[characterID]?.availability, .active)
        XCTAssertTrue(viewModel.endRelationship(characterID: characterID))
        XCTAssertEqual(viewModel.relationshipStates[characterID]?.availability, .ended)
        XCTAssertNil(viewModel.relationshipStates[characterID]?.kind)
        XCTAssertFalse(viewModel.proposeUpgrade(characterID: characterID, to: .friend))
        XCTAssertEqual(viewModel.operationError, AppLocalization.string("关系当前不可调整。"))
    }

    func testUpgradeTargetsExcludeCurrentKindAndReductionTargetsRespectRules() throws {
        let fixture = try Fixture(identity: CharacterIdentity(age: 28))
        defer { fixture.cleanup() }
        let viewModel = fixture.viewModel
        viewModel.load()
        XCTAssertEqual(
            Set(viewModel.allowedUpgradeTargets(characterID: fixture.characterID)),
            Set(RelationshipKind.allCases)
        )
        XCTAssertTrue(viewModel.allowedReductionTargets(characterID: fixture.characterID).isEmpty)
    }

    func testUnknownAgeBlocksRomanticTransitionsButKeepsLegacyControls() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let characterID = fixture.characterID
        let repository = fixture.dependencies.confirmedRelationshipRepository
        let context = fixture.dependencies.modelContainer.mainContext
        fixture.viewModel.load()
        XCTAssertEqual(
            Set(fixture.viewModel.allowedUpgradeTargets(characterID: characterID)),
            [.friend, .confidant, .family]
        )
        for party in [RelationshipParty.user, .character] {
            XCTAssertThrowsError(try repository.apply(
                .propose(id: UUID(), kind: .lover, by: party), characterID: characterID, at: .now
            )) { XCTAssertEqual($0 as? CharacterDefinitionError, .adultAgeRequired) }
        }
        let proposal = RelationshipProposal(
            id: UUID(), characterID: characterID, initiatedBy: .character,
            target: .partner, status: .pending, createdAt: .now, updatedAt: .now
        )
        context.insert(RelationshipProposalRecord(proposal))
        let state = try repository.state(characterID: characterID)
        var legacy = state
        legacy.kind = .lover
        context.insert(ConfirmedRelationshipRecord(legacy))
        try context.save()
        XCTAssertThrowsError(try repository.apply(
            .respond(proposalID: proposal.id, accept: true, by: .user), characterID: characterID, at: .now
        )) { XCTAssertEqual($0 as? CharacterDefinitionError, .adultAgeRequired) }
        XCTAssertEqual(try repository.pendingProposal(characterID: characterID)?.status, .pending)
        try repository.apply(.respond(proposalID: proposal.id, accept: false, by: .user), characterID: characterID, at: .now)
        try repository.apply(.userControl(.pause), characterID: characterID, at: .now)
        XCTAssertThrowsError(try repository.apply(.userControl(.resume), characterID: characterID, at: .now))
        let reduced = try repository.apply(.userControl(.reduce(to: .friend)), characterID: characterID, at: .now)
        XCTAssertEqual(reduced.kind, .friend)
        let ended = try repository.apply(.userControl(.end), characterID: characterID, at: .now)
        XCTAssertEqual(ended.availability, .ended)
    }

    @MainActor
    private struct Fixture {
        let dependencies: AppDependencies
        let viewModel: RelationshipsFeatureViewModel
        let characterID: String
        let rootURL: URL

        init(identity: CharacterIdentity? = nil) throws {
            rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("EverlyRelationshipControlTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            dependencies = try AppDependencies.inMemory(applicationSupportURL: rootURL)
            var character = makeRelationshipControlCharacter()
            character.identity = identity
            // Commands must not be older than the derived state; keep the seed in the past.
            character.createdAt = Date(timeIntervalSinceNow: -3_600)
            character.updatedAt = character.createdAt
            try dependencies.characterRepository.save(character)
            characterID = character.id
            viewModel = RelationshipsFeatureViewModel(
                characterRepository: dependencies.characterRepository,
                memoryRepository: dependencies.memoryRepository,
                confirmedRelationships: dependencies.confirmedRelationshipRepository
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }
}

private func makeRelationshipControlCharacter() -> EverlyCharacter {
    EverlyCharacter(
        id: "character-relationship-control",
        name: "关系角色",
        avatarPath: nil,
        status: "在线",
        persona: "温和",
        scenario: "日常陪伴",
        firstMessage: "你好",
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
