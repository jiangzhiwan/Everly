import Foundation
import XCTest
@testable import Everly

final class SubscriptionFeatureTests: XCTestCase {
    func testTiersInheritConfirmedFeatures() {
        XCTAssertEqual(features(for: .free), [])
        XCTAssertEqual(features(for: .base), [.voiceCall, .proactiveMessage, .chatWallpaper])
        XCTAssertEqual(features(for: .pro), features(for: .base).union([
            .automaticMoment, .groupChat, .avatarFrame, .profileDecoration
        ]))
        XCTAssertEqual(features(for: .ultra), Set(SubscriptionFeature.allCases))
    }

    func testAccessExpiresAtPeriodEndEvenWithCachedActiveState() {
        let expiration = Date(timeIntervalSince1970: 1_800_000_000)
        let state = EverlyAccountState(
            access: .init(effectiveTier: "pro", source: "store"),
            subscription: .init(status: "active", plan: "pro", billingInterval: .monthly,
                                periodEnd: expiration, cancelAtPeriodEnd: true, scheduledPlan: nil),
            credits: .init(available: 0, reserved: 0),
            peachCoinBalance: nil,
            limits: .init(maxCharacters: nil, maxConversationsPerCharacter: nil,
                          largeDocumentParsing: true, dailyAutonomousInteractions: nil),
            pricing: [:], usageToday: .init(autonomousInteraction: nil, largeDocumentParsing: nil)
        )

        XCTAssertEqual(state.tier(at: expiration.addingTimeInterval(-1)), .pro)
        XCTAssertEqual(state.tier(at: expiration), .free)
    }

    @MainActor
    func testCharacterAppearancePersistsAcrossDowngradeAndRejectsLockedEdits() throws {
        let suiteName = "EverlySubscriptionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CharacterAppearanceStore(defaults: defaults)
        store.update(\.wallpaper, to: .moon, for: "one", tier: .base)
        store.update(\.profileDecoration, to: .lace, for: "one", tier: .pro)
        store.update(\.profileDecoration, to: .stationery, for: "one", tier: .base)

        let reopened = CharacterAppearanceStore(defaults: defaults)
        let saved = reopened.appearance(for: "one")
        XCTAssertEqual(saved.visible(to: .free), CharacterAppearance())
        XCTAssertEqual(saved.visible(to: .base), CharacterAppearance(wallpaper: .moon))
        XCTAssertEqual(saved.visible(to: .pro),
                       CharacterAppearance(wallpaper: .moon, profileDecoration: .lace))
        XCTAssertEqual(reopened.appearance(for: "two"), CharacterAppearance())
    }

    func testAccountAppearanceRestoresAllowedOptionsWithoutSharingBetweenAccounts() throws {
        let suiteName = "EverlySubscriptionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = UUID()
        let second = UUID()
        let firstAppearance = AccountAppearance(avatarFrame: .pearl, goldNickname: true)
        let secondAppearance = AccountAppearance(avatarFrame: .ribbon, goldUID: true)
        firstAppearance.save(for: first, defaults: defaults)
        secondAppearance.save(for: second, defaults: defaults)

        let saved = AccountAppearance.load(for: first, defaults: defaults)
        XCTAssertEqual(saved.visible(to: .free), AccountAppearance())
        XCTAssertEqual(saved.visible(to: .base), AccountAppearance())
        XCTAssertEqual(saved.visible(to: .pro), AccountAppearance(avatarFrame: .pearl))
        XCTAssertEqual(saved.visible(to: .ultra), firstAppearance)
        XCTAssertEqual(AccountAppearance.load(for: second, defaults: defaults), secondAppearance)

        AccountAppearance.remove(for: first, defaults: defaults)
        XCTAssertEqual(AccountAppearance.load(for: first, defaults: defaults), AccountAppearance())
        XCTAssertEqual(AccountAppearance.load(for: second, defaults: defaults), secondAppearance)
    }

    private func features(for tier: SubscriptionTier) -> Set<SubscriptionFeature> {
        Set(SubscriptionFeature.allCases.filter { $0.isAvailable(to: tier) })
    }
}
