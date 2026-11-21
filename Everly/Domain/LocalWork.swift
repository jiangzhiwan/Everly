import Foundation

/// Durable identity of one logical occurrence. Pausing or retrying does not change it.
struct LocalWorkOccurrence: Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case proactiveMessage
        case momentPost
        case lifeEvent
        case socialIntroduction
        case socialActivity
    }

    let kind: Kind
    let scopeID: String
    let dueAt: Date

    var id: String {
        "\(Self.idPrefix(for: kind))\(scopeID.utf8.count):\(scopeID):\(dueAt.timeIntervalSinceReferenceDate.bitPattern)"
    }

    static func idPrefix(for kind: Kind) -> String {
        kind.rawValue + ":"
    }
}

/// A new attempt gets a different token; the previous attempt can no longer write.
struct LocalWorkLease: Equatable, Sendable {
    let occurrence: LocalWorkOccurrence
    let token: UUID
}

enum LocalWorkClaim: Equatable, Sendable {
    case acquired(LocalWorkLease)
    case unavailable
    case terminal
}

enum LocalWorkStatus: String, Codable, Sendable {
    case waiting
    case running
    case completed
    case failed
    case cancelled
}

enum LocalWorkInterruption: Sendable {
    case pause
    case retry
    case fail
    case cancel
}

enum LocalWorkError: Error, Equatable {
    case invalidOccurrence
    case staleLease
}

@MainActor
protocol LocalWorkTracking: AnyObject {
    func claim(_ occurrence: LocalWorkOccurrence, at date: Date) throws -> LocalWorkClaim
    func interrupt(_ lease: LocalWorkLease, reason: LocalWorkInterruption, at date: Date) throws
}
