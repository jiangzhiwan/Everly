import Foundation

struct SocialGroupDraft: Identifiable, Equatable {
    let id: String
    let bondID: String
    let eventVersion: Date
    let memberIDs: [String]
    let memberNames: [String]
    let sharedText: String?

}
