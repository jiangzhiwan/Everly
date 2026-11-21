import Foundation

/// Computes the next persisted date without coupling scheduling policy to a feature.
protocol ProactiveIntervalScheduling: Sendable {
    func nextDate(after date: Date, hours: ClosedRange<Int>) -> Date
}

struct SystemProactiveIntervalScheduler: ProactiveIntervalScheduling {
    func nextDate(after date: Date, hours: ClosedRange<Int>) -> Date {
        let lowerSeconds = TimeInterval(hours.lowerBound * 3_600)
        let upperSeconds = TimeInterval(hours.upperBound * 3_600)
        return date.addingTimeInterval(Double.random(in: lowerSeconds...upperSeconds))
    }
}
