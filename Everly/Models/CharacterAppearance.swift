import Foundation
import Observation

struct CharacterAppearance: Codable, Equatable {
    var wallpaper: Wallpaper = .standard
    var profileDecoration: ProfileDecoration = .standard

    enum Wallpaper: String, Codable, CaseIterable { case standard, rose, lilac, moon }
    enum ProfileDecoration: String, Codable, CaseIterable { case standard, lace, stationery }

    func visible(to tier: SubscriptionTier) -> Self {
        var visible = self
        if !SubscriptionFeature.chatWallpaper.isAvailable(to: tier) { visible.wallpaper = .standard }
        if !SubscriptionFeature.profileDecoration.isAvailable(to: tier) { visible.profileDecoration = .standard }
        return visible
    }
}

@MainActor
@Observable
final class CharacterAppearanceStore {
    private let defaults: UserDefaults
    private let key = "everly.characterAppearance.v1"
    private var appearances: [String: CharacterAppearance]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearances = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: CharacterAppearance].self, from: $0)
        } ?? [:]
    }

    func appearance(for characterID: String) -> CharacterAppearance {
        appearances[characterID] ?? CharacterAppearance()
    }

    func update<Value>(
        _ field: WritableKeyPath<CharacterAppearance, Value>, to value: Value,
        for characterID: String, tier: SubscriptionTier
    ) {
        let requiredFeature: SubscriptionFeature
        switch field {
        case \CharacterAppearance.wallpaper: requiredFeature = .chatWallpaper
        case \CharacterAppearance.profileDecoration: requiredFeature = .profileDecoration
        default: return
        }
        guard requiredFeature.isAvailable(to: tier) else { return }
        var appearance = appearance(for: characterID)
        appearance[keyPath: field] = value
        appearances[characterID] = appearance == CharacterAppearance() ? nil : appearance
        if let data = try? JSONEncoder().encode(appearances) {
            defaults.set(data, forKey: key)
        }
    }
}
