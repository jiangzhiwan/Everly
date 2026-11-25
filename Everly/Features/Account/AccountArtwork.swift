import SwiftUI

enum AccountArtwork: String {
    case credits = "CreditsIcon"
    case peachCoin = "PeachCoinIcon"
    case letter = "TierLetterIcon"
    case flower = "TierFlowerIcon"
    case gold = "TierGoldIcon"

    init?(tier: SubscriptionTier) {
        switch tier {
        case .free: return nil
        case .base: self = .letter
        case .pro: self = .flower
        case .ultra: self = .gold
        }
    }

    func icon(size: CGFloat) -> some View {
        Image(rawValue).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
