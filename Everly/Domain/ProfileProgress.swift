import Foundation

struct ProfileProgress: Decodable {
    struct Achievement: Decodable {
        let code: String
        let claimed: Bool
    }

    let xp: Int
    let achievements: [Achievement]

    var level: Int {
        var level = 1
        var remaining = xp
        while remaining >= Self.threshold(level) {
            remaining -= Self.threshold(level)
            level += 1
        }
        return level
    }

    var nextLevelXP: Int { Self.threshold(level) }
    var levelXP: Int {
        let completed = level - 1
        return xp - completed * 100 - (completed * (completed - 1) / 2) * 25
    }
    private static func threshold(_ level: Int) -> Int { 100 + (level - 1) * 25 }
}

struct ProfileAnnouncement: Decodable, Identifiable {
    let id: UUID
    let title: String
    let body: String
    let publishedAt: Date
    var isRead: Bool
    let kind: String?
    let rewardCredits: Int64?
    let rewardPeachCoins: Int64?
    var isClaimed: Bool?

    var hasReward: Bool { (rewardCredits ?? 0) > 0 || (rewardPeachCoins ?? 0) > 0 }

    enum CodingKeys: String, CodingKey {
        case id, title, body, kind
        case rewardCredits = "reward_credits"
        case rewardPeachCoins = "reward_peach_coins"
        case isClaimed = "is_claimed"
        case publishedAt = "published_at"
        case isRead = "is_read"
    }
}

struct LaunchActivity: Decodable, Identifiable {
    let id: UUID
    let title: String
    let body: String
    let endsAt: Date

    enum CodingKeys: String, CodingKey {
        case id, title, body
        case endsAt = "ends_at"
    }
}
