import Foundation

struct GeneratedMomentDelivery: Sendable {
    let lease: LocalWorkLease
    let nextMomentAt: Date
    let moment: EverlyMoment
    let attachments: [EverlyAttachment]
}

struct MomentInteractionMutation: Sendable {
    let momentID: String
    let comments: [EverlyMomentComment]
    let reactions: [EverlyMomentReaction]
}
