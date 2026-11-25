import Foundation

enum PeachCoinRules {
    static let creditsPerCoin: Int64 = 10

    struct Pack: Identifiable, Equatable, Sendable {
        let amount: Int64
        let priceCNY: Int
        let displayOrder: Int

        var id: Int64 { amount }
        var productCode: String { "peach-coins-\(amount)" }
    }

    static let packs = [
        Pack(amount: 6, priceCNY: 6, displayOrder: 7),
        Pack(amount: 30, priceCNY: 30, displayOrder: 8),
        Pack(amount: 68, priceCNY: 68, displayOrder: 9),
        Pack(amount: 128, priceCNY: 128, displayOrder: 10)
    ]

    static func credits(for coins: Int64) -> Int64? {
        guard coins > 0 else { return nil }
        let (credits, overflow) = coins.multipliedReportingOverflow(by: creditsPerCoin)
        return overflow ? nil : credits
    }
}
