import Foundation

/// Internal, qualitative observations. These do not grant any relationship permission.
enum RelationshipGrowthDimension: CaseIterable, Sendable {
    case affection, trust, intimacy, reliance, rapport, sharedExperience
}

enum RelationshipGrowthSignal: String, CaseIterable, Codable, Sendable {
    case affectionExpressed, affectionWithdrawn
    case promiseKept, promiseBroken
    case vulnerabilityShared, boundaryRestated
    case supportReliedOn, supportNoLongerNeeded
    case understandingReached, misunderstandingExpressed
    case sharedMilestone

    var dimension: RelationshipGrowthDimension {
        switch self {
        case .affectionExpressed, .affectionWithdrawn: .affection
        case .promiseKept, .promiseBroken: .trust
        case .vulnerabilityShared, .boundaryRestated: .intimacy
        case .supportReliedOn, .supportNoLongerNeeded: .reliance
        case .understandingReached, .misunderstandingExpressed: .rapport
        case .sharedMilestone: .sharedExperience
        }
    }
}

enum RelationshipGrowthStage: Equatable, Sendable {
    case gettingToKnow, buildingConnection, establishedConnection

    /// Latest evidence for each dimension determines the stage. Reliance is
    /// tracked independently because depending more on someone is not a goal.
    init(latest: [RelationshipGrowthDimension: RelationshipGrowthSignal]) {
        let hasConnection = latest[.affection] == .affectionExpressed
            || latest[.intimacy] == .vulnerabilityShared
            || latest[.rapport] == .understandingReached
        if latest[.trust] == .promiseKept,
           latest[.sharedExperience] == .sharedMilestone,
           latest[.rapport] == .understandingReached {
            self = .establishedConnection
        } else if hasConnection || latest[.trust] == .promiseKept || latest[.sharedExperience] == .sharedMilestone {
            self = .buildingConnection
        } else {
            self = .gettingToKnow
        }
    }
}

/// A visible source for an important shared experience in a direct chat.
struct SharedRelationshipExperience: Identifiable, Sendable {
    let source: ConversationHistoryFocus
    let excerpt: String
    let occurredAt: Date

    var id: String { source.messageID }
}
