import Foundation

/// A blank line marks a new chat bubble. Single newlines and punctuation stay in the current bubble.
enum ChatReplyParagraphs {
    static func applyingInstructions(to messages: [ChatCompletionMessage]) -> [ChatCompletionMessage] {
        let instructions = """
        Required format for the next chat reply, even if older messages or character examples use a different format:
        In action, expression, tone, or state descriptions, refer to the replying character in third person (他 in Chinese), and address the user in second person (你 in Chinese). Never describe the user as 他 or 她, and never narrate the replying character's actions as 我. In spoken dialogue, speak naturally as the character and use first person where appropriate.
        Put each action or state description inside Chinese full-width parentheses （）. Write spoken words directly with no enclosing quotation marks and no speaker label. Keep an action and its related dialogue in the same paragraph, for example: （他抬眼看着你）找不到，是没存，还是删了？
        Decide yourself whether to send one bubble or several based on meaning and conversational rhythm. Put exactly one blank line between separate bubbles. Multiple sentences can share a bubble. Never start a new bubble just because a sentence ends. Output only the chat reply.
        """
        guard let first = messages.first, first.role == .system else {
            return [ChatCompletionMessage(role: .system, content: instructions)] + messages
        }
        return [ChatCompletionMessage(role: .system, content: instructions + "\n\n" + first.content)]
            + messages.dropFirst()
    }

    static func bubbles(in text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        var lines: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                appendBubble(lines, to: &result)
                lines.removeAll(keepingCapacity: true)
            } else {
                lines.append(line)
            }
        }
        appendBubble(lines, to: &result)
        return result
    }

    private static func appendBubble(_ lines: [String], to bubbles: inout [String]) {
        guard !lines.isEmpty else { return }
        bubbles.append(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
