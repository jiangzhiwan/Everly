import XCTest
@testable import Everly

final class ChatReplySentencesTests: XCTestCase {
    func testMixedPunctuationKeepsQuotesAndConsecutiveMarksTogether() {
        let text = "她說：「真的嗎？！」 沒問題…… See you soon! Then we can"
        XCTAssertEqual(ChatReplySentences.bubbles(in: text, isStreaming: true),
                       ["她說：「真的嗎？！」", "沒問題……", "See you soon!"])
        XCTAssertEqual(ChatReplySentences.bubbles(in: text, isStreaming: false),
                       ["她說：「真的嗎？！」", "沒問題……", "See you soon!", "Then we can"])
    }

    func testPeriodInDecimalWebAddressAndAbbreviationIsNotASentenceBoundary() {
        let text = "Dr. Lee has 3.5 hours. Try example.com. Ready?"
        XCTAssertEqual(ChatReplySentences.bubbles(in: text, isStreaming: true),
                       ["Dr. Lee has 3.5 hours.", "Try example.com.", "Ready?"])
        XCTAssertEqual(ChatReplySentences.bubbles(in: "The number is 3.", isStreaming: true), [])
        XCTAssertEqual(ChatReplySentences.bubbles(in: "The number is 3.5.", isStreaming: false),
                       ["The number is 3.5."])
    }

    func testStreamingReplyKeepsLeadingEllipsisAndMultipleSentencesInsideOneQuote() {
        let unfinished = "“……回来了。你等很久了吗？"
        XCTAssertEqual(ChatReplySentences.bubbles(in: unfinished, isStreaming: true), [])
        XCTAssertEqual(ChatReplySentences.bubbles(in: unfinished + "” 她把伞放在门边。", isStreaming: true),
                       ["“……回来了。你等很久了吗？”", "她把伞放在门边。"])
    }

    func testTrailingWhitespaceDoesNotProduceAnExtraBubble() {
        XCTAssertEqual(ChatReplySentences.bubbles(in: " 晚安。\n\n ", isStreaming: false), ["晚安。"])
        XCTAssertEqual(ChatReplySentences.bubbles(in: " \n ", isStreaming: false), [])
    }
}
