import Foundation

/// Ownership must be checked against both the attachment and its user message.
struct DocumentIndexScope: Equatable, Sendable {
    let attachmentID: String
    let messageID: String
    let conversationID: String
}

struct DocumentIndexSnapshot: Sendable {
    static let formatVersion = 1
    static let maximumPayloadBytes = 18 * 1_024 * 1_024

    let scope: DocumentIndexScope
    let extraction: DocumentExtraction
    let sourceUpdatedAt: Date
    let sourcePayload: Data
    let indexRevision: String?
    let indexPayload: Data?
}
