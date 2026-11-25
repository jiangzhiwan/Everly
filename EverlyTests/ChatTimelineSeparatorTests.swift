import XCTest
@testable import Everly

final class ChatTimelineSeparatorTests: XCTestCase {
    func testSameDayThresholdAndMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let earlier = midnight.addingTimeInterval(600)
        let beforeThreshold = earlier.addingTimeInterval(299)
        let threshold = earlier.addingTimeInterval(300)
        XCTAssertNil(ChatTimelineSeparator.resolve(date: beforeThreshold, previous: earlier, calendar: calendar))
        XCTAssertEqual(ChatTimelineSeparator.resolve(date: threshold, previous: earlier, calendar: calendar), .time(threshold))
        XCTAssertEqual(ChatTimelineSeparator.resolve(date: midnight, previous: midnight.addingTimeInterval(-1), calendar: calendar), .day(midnight))
        XCTAssertEqual(ChatTimelineSeparator.resolve(date: earlier, previous: nil, calendar: calendar), .day(earlier))
    }
}
