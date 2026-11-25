import Foundation

struct AccountAppearance: Codable, Equatable {
    enum AvatarFrame: String, Codable, CaseIterable {
        case standard, ribbon, blossom, pearl
    }

    var avatarFrame: AvatarFrame = .standard
    var goldNickname = false
    var goldUID = false

    func visible(to tier: SubscriptionTier) -> Self {
        var effective = self
        if !SubscriptionFeature.avatarFrame.isAvailable(to: tier) {
            effective.avatarFrame = .standard
        }
        if !SubscriptionFeature.goldIdentity.isAvailable(to: tier) {
            effective.goldNickname = false
            effective.goldUID = false
        }
        return effective
    }

    static func load(for accountID: UUID, defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: storageKey(accountID)) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save(for accountID: UUID, defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey(accountID))
        }
    }

    static func remove(for accountID: UUID, defaults: UserDefaults) {
        defaults.removeObject(forKey: storageKey(accountID))
    }

    private static func storageKey(_ accountID: UUID) -> String {
        "everly.accountAppearance.v1.\(accountID.uuidString)"
    }
}
