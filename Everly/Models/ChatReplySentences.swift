import Foundation

/// Projects a streamed reply into bubbles while keeping the original message intact.
enum ChatReplySentences {
    private static let terminators: Set<Character> = [".", "!", "?", "。", "！", "？", "…", "．", "｡"]
    private static let closers: Set<Character> = ["”", "’", "」", "』", "»", "\"", "'", "）", ")", "】", "]", "》", "〉", "*", "_"]
    private static let quotePairs: [Character: Character] = ["“": "”", "‘": "’", "「": "」", "『": "』", "«": "»"]
    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "e.g", "i.e"]

    static func bubbles(in text: String, isStreaming: Bool) -> [String] {
        var result: [String] = []
        var start = text.startIndex
        var index = start
        var quoteClosers: [Character] = []

        func appendBubble(through end: String.Index) {
            let bubble = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !bubble.isEmpty { result.append(bubble) }
            start = end
        }

        while index < text.endIndex {
            let mark = text[index]
            let next = text.index(after: index)
            if let close = Self.quotePairs[mark] {
                quoteClosers.append(close)
            } else if quoteClosers.last == mark {
                quoteClosers.removeLast()
                if quoteClosers.isEmpty, index > start,
                   terminators.contains(text[text.index(before: index)]) {
                    appendBubble(through: next)
                }
                index = next
                continue
            }
            guard quoteClosers.isEmpty, terminators.contains(mark),
                  mark != "." || isSentencePeriod(in: text, at: index, next: next, isStreaming: isStreaming)
            else {
                index = next
                continue
            }

            // Closing quotes, emphasis and consecutive punctuation belong to the sentence.
            index = next
            while index < text.endIndex, terminators.contains(text[index]) || closers.contains(text[index]) {
                text.formIndex(after: &index)
            }
            appendBubble(through: index)
        }

        if !isStreaming { appendBubble(through: text.endIndex) }
        return result
    }

    private static func isSentencePeriod(
        in text: String, at index: String.Index, next: String.Index, isStreaming: Bool
    ) -> Bool {
        guard index > text.startIndex else { return false }
        let previous = text[text.index(before: index)]
        if previous.isASCII, previous.isNumber {
            if next == text.endIndex { return !isStreaming }
            if text[next].isASCII, text[next].isNumber { return false }
        }
        if previous.isASCII, previous.isLetter {
            // A period inside an ASCII token may be part of a link or an abbreviation.
            if next < text.endIndex, text[next].isASCII,
               text[next].isLowercase || text[next].isNumber { return false }
            let word = String(text[..<index].reversed().prefix(5).prefix(while: {
                ($0.isASCII && $0.isLetter) || $0 == "."
            }).reversed()).lowercased()
            if abbreviations.contains(word) || word.count == 1 { return false }
        }
        return true
    }
}
