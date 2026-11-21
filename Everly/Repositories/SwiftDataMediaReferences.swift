import Foundation
import SwiftData

/// File paths can be shared by different records. Delete only the last reference.
@MainActor
struct SwiftDataMediaReferences {
    let context: ModelContext

    func referencedPaths(
        excludingAttachments attachmentIDs: Set<String> = [],
        excludingCharacterAvatars characterIDs: Set<String> = [],
        excludingProfileAvatars profileIDs: Set<String> = []
    ) throws -> Set<String> {
        let attachments = try context.fetch(FetchDescriptor<AttachmentRecord>())
        let characters = try context.fetch(FetchDescriptor<CharacterRecord>())
        let profiles = try context.fetch(FetchDescriptor<UserProfileRecord>())
        return Self.paths(of: attachments.filter { !attachmentIDs.contains($0.id) })
            .union(characters.filter { !characterIDs.contains($0.id) }.compactMap(\.avatarPath))
            .union(profiles.filter { !profileIDs.contains($0.id) }.compactMap(\.avatarPath))
    }

    static func paths(of attachments: [AttachmentRecord]) -> Set<String> {
        Set(attachments.flatMap { [$0.relativePath, $0.thumbnailRelativePath].compactMap { $0 } })
    }

    static func unreferenced(_ candidates: Set<String>, keeping paths: Set<String>) -> Set<String> {
        let retained = Set(paths.map(MediaPathIdentity.comparisonKey))
        return Set(candidates.filter { !retained.contains(MediaPathIdentity.comparisonKey($0)) })
    }
}
