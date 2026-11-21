import Foundation

struct BackupBusinessMerge {
    struct Change: Equatable {
        let upsertIDs: Set<String>
        let deleteIDs: Set<String>
    }

    let merged: BackupBusinessSnapshot
    let changes: [BackupTombstone.Table: Change]
    let tombstones: [BackupTombstone]
    let report: BackupMergeReport
    let localMediaPaths: Set<String>
    let installsDisplayPreferences: Bool
    let installsAutomationPreferences: Bool

    var incomingMediaPaths: Set<String> {
        var paths: Set<String> = []
        let roles = changes[.characters]?.upsertIDs ?? []
        paths.formUnion(merged.characters.compactMap {
            roles.contains($0.definition.id) ? $0.definition.avatarPath : nil
        })
        let attachments = changes[.attachments]?.upsertIDs ?? []
        for attachment in merged.chats.attachments where attachments.contains(attachment.id) {
            paths.insert(attachment.relativePath)
            if let path = attachment.thumbnailRelativePath { paths.insert(path) }
        }
        if let profile = merged.settings.profile, let path = profile.avatarPath,
           changes[.profile]?.upsertIDs.contains(profile.id) == true {
            paths.insert(path)
        }
        return paths
    }

    var retiredMediaPaths: Set<String> {
        let keeping = Set(merged.mediaPaths.map(MediaPathIdentity.comparisonKey))
        return Set(localMediaPaths.filter { !keeping.contains(MediaPathIdentity.comparisonKey($0)) })
    }

    static func plan(
        local: BackupBusinessSnapshot, incoming: BackupManifest, restoredAt: Date,
        localKeyedCapabilities: Set<ModelCapability> = []
    ) throws -> Self {
        let remote = incoming.business
        let protectedModelIDs = Set(localKeyedCapabilities.map(\.rawValue))
        let incomingTombstones = remote.tombstones.filter {
            $0.table != .modelServices || !protectedModelIDs.contains($0.recordID)
        }
        var merger = try BackupRecordMerge(
            createdAt: incoming.createdAt, restoredAt: restoredAt,
            local: local.tombstones, incoming: incomingTombstones
        )
        var changes: [BackupTombstone.Table: Change] = [:]

        func select<Row: Encodable>(
            _ table: BackupTombstone.Table, _ local: [Row], _ remote: [Row],
            id: (Row) -> String, created: ((Row) -> Date)? = nil, updated: (Row) -> Date,
            conflict: (Row, Row) -> BackupMergeReport.Reason? = { _, _ in nil }
        ) throws -> [Row] {
            try Task.checkCancellation()
            let result = try merger.select(table, local: local, incoming: remote, id: id,
                                           created: created, updated: updated, conflict: conflict)
            if !result.upserts.isEmpty || !result.deletions.isEmpty {
                changes[table] = Change(upsertIDs: Set(result.upserts.map(id)), deleteIDs: result.deletions)
            }
            return result.final
        }

        // Reject the import before merging rows that could attach to a
        // different locked character sharing the same ID.
        let knownRoles = try BackupRecordMerge.index(local.characters, id: \.definition.id)
        for role in remote.characters {
            if let existing = knownRoles[role.definition.id], !sameCharacterCore(existing, role) {
                throw BackupRecordMerge.Failure.lockedCharacterConflict
            }
        }
        let characters = try select(
            .characters, local.characters, remote.characters,
            id: \.definition.id, created: \.definition.createdAt, updated: \.definition.updatedAt
        )
        let chatsConversations = try select(
            .conversations, local.chats.conversations, remote.chats.conversations,
            id: \.id, created: \.createdAt, updated: \.updatedAt,
            conflict: { local, incoming in
                guard local.kind == incoming.kind,
                      local.kind != .direct || local.participantIDs == incoming.participantIDs else {
                    return .conflictingIdentity
                }
                return nil
            }
        )
        let chatsMessages = try select(
            .messages, local.chats.messages, remote.chats.messages,
            id: \.id, created: \.createdAt, updated: \.updatedAt,
            conflict: { $0.conversationID == $1.conversationID && $0.senderID == $1.senderID ? nil : .conflictingIdentity }
        )
        let chatsAttachments = try select(
            .attachments, local.chats.attachments, remote.chats.attachments,
            id: \.id, updated: \.createdAt
        )
        let chatsDocuments = try select(
            .documents, local.chats.documents, remote.chats.documents,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let chatsDigests = try select(
            .digests, local.chats.digests, remote.chats.digests,
            id: \.id, updated: \.createdAt
        )
        let chatsAudiences = try select(
            .audiences, local.chats.audiences, remote.chats.audiences,
            id: \.messageID, updated: \.createdAt
        )
        let chatsEvents = try select(
            .chatEvents, local.chats.events, remote.chats.events,
            id: \.messageID, created: \.createdAt, updated: \.updatedAt
        )
        let chatsExcerpts = try select(
            .excerpts, local.chats.excerpts, remote.chats.excerpts,
            id: \.messageID, updated: \.createdAt
        )
        let incomingDocuments = try BackupRecordMerge.index(remote.chats.documents, id: \.id)
        let newerExtractions = try BackupRecordMerge.index(remote.chats.extractions, id: \.attachmentID)
        let currentExtractions = try BackupRecordMerge.index(local.chats.extractions, id: \.attachmentID)
        let madeDocuments = changes[.documents]?.upsertIDs ?? []
        let extractions = chatsDocuments.compactMap { document in
            if madeDocuments.contains(document.id) { return newerExtractions[document.id] }
            if let existing = currentExtractions[document.id] { return existing }
            return document == incomingDocuments[document.id] ? newerExtractions[document.id] : nil
        }
        let chats = BackupBusinessSnapshot.Chats(
            conversations: chatsConversations,
            messages: chatsMessages,
            attachments: chatsAttachments,
            documents: chatsDocuments,
            extractions: extractions,
            digests: chatsDigests,
            audiences: chatsAudiences,
            events: chatsEvents,
            excerpts: chatsExcerpts
        )
        let relationshipsIndicators = try select(
            .relationshipIndicators, local.relationships.indicators, remote.relationships.indicators,
            id: \.id, updated: \.updatedAt
        )
        let relationshipsGroups = try select(
            .groups, local.relationships.groups, remote.relationships.groups,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let relationshipsConfirmed = try select(
            .confirmedRelationships, local.relationships.confirmed, remote.relationships.confirmed,
            id: \.characterID, created: \.createdAt, updated: \.updatedAt
        )
        let relationshipsProposals = try select(
            .proposals, local.relationships.proposals, remote.relationships.proposals,
            id: \.id.uuidString, created: \.createdAt, updated: \.updatedAt
        )
        let relationshipsEvents = try select(
            .relationshipEvents, local.relationships.events, remote.relationships.events,
            id: \.id.uuidString, updated: \.occurredAt
        )
        let relationshipsGrowth = try select(
            .growth, local.relationships.growth, remote.relationships.growth,
            id: \.messageID, updated: \.occurredAt
        )
        let relationshipsMemories = try select(
            .memories, local.relationships.memories, remote.relationships.memories,
            id: \.id, created: \.createdAt, updated: \.updatedAt,
            conflict: { $0.characterID == $1.characterID ? nil : .conflictingIdentity }
        )
        let relationshipsMemorySources = try select(
            .memorySources, local.relationships.memorySources, remote.relationships.memorySources,
            id: \.memoryID, updated: \.updatedAt
        )
        let relationships = BackupBusinessSnapshot.Relationships(
            indicators: relationshipsIndicators,
            groups: relationshipsGroups,
            confirmed: relationshipsConfirmed,
            proposals: relationshipsProposals,
            events: relationshipsEvents,
            growth: relationshipsGrowth,
            memories: relationshipsMemories,
            memorySources: relationshipsMemorySources
        )
        let activityEmotions = try select(
            .emotions, local.activity.emotions, remote.activity.emotions,
            id: \.emotion.characterID, created: \.createdAt, updated: \.emotion.updatedAt
        )
        let activityLifeEvents = try select(
            .lifeEvents, local.activity.lifeEvents, remote.activity.lifeEvents,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let activityBonds = try select(
            .socialBonds, local.activity.bonds, remote.activity.bonds,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let activitySocialEvents = try select(
            .socialEvents, local.activity.socialEvents, remote.activity.socialEvents,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let activityResourceUsage = try select(
            .resourceUsage, local.activity.resourceUsage, remote.activity.resourceUsage,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let activityWorkReceipts = try select(
            .workReceipts, local.activity.workReceipts, remote.activity.workReceipts,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let activity = BackupBusinessSnapshot.Activity(
            emotions: activityEmotions,
            lifeEvents: activityLifeEvents,
            bonds: activityBonds,
            socialEvents: activitySocialEvents,
            resourceUsage: activityResourceUsage,
            workReceipts: activityWorkReceipts
        )
        let timelineMoments = try select(
            .moments, local.timeline.moments, remote.timeline.moments,
            id: \.id, created: \.createdAt, updated: \.updatedAt,
            conflict: { $0.authorID == $1.authorID ? nil : .conflictingIdentity }
        )
        let timelineComments = try select(
            .comments, local.timeline.comments, remote.timeline.comments,
            id: \.id, updated: \.createdAt
        )
        let timelineReactions = try select(
            .reactions, local.timeline.reactions, remote.timeline.reactions,
            id: \.id, updated: \.createdAt
        )
        let timelineKeepsakes = try select(
            .keepsakes, local.timeline.keepsakes, remote.timeline.keepsakes,
            id: \.id, created: \.createdAt, updated: \.updatedAt
        )
        let timeline = BackupBusinessSnapshot.Timeline(
            moments: timelineMoments,
            comments: timelineComments,
            reactions: timelineReactions,
            keepsakes: timelineKeepsakes
        )
        let profile = try select(
            .profile, local.settings.profile.map { [$0] } ?? [], remote.settings.profile.map { [$0] } ?? [],
            id: \.id, updated: \.updatedAt
        )
        let app = try select(
            .appSettings, local.settings.app.map { [$0] } ?? [], remote.settings.app.map { [$0] } ?? [],
            id: \.id, updated: \.updatedAt
        )
        let modelServices = try select(
            .modelServices, local.settings.modelServices, remote.settings.modelServices,
            id: \.capability.rawValue, updated: \.updatedAt,
            conflict: { local, incoming in
                localKeyedCapabilities.contains(local.capability) && local.baseURL != incoming.baseURL
                    ? .simultaneousEdits : nil
            }
        )
        var report = merger.report
        let displayDate = preferenceRevision(
            local: local.settings.display, incoming: remote.settings.display, defaults: DisplayPreferences(),
            localDate: local.settings.displayUpdatedAt, incomingDate: remote.settings.displayUpdatedAt,
            createdAt: incoming.createdAt, restoredAt: restoredAt, report: &report
        )
        let automationDate = preferenceRevision(
            local: local.settings.automation, incoming: remote.settings.automation, defaults: AutomationPreferences(),
            localDate: local.settings.automationUpdatedAt, incomingDate: remote.settings.automationUpdatedAt,
            createdAt: incoming.createdAt, restoredAt: restoredAt, report: &report
        )
        let settings = BackupBusinessSnapshot.Settings(
            profile: profile.first,
            app: app.first,
            display: displayDate == nil ? local.settings.display : remote.settings.display,
            automation: automationDate == nil ? local.settings.automation : remote.settings.automation,
            modelServices: modelServices,
            displayUpdatedAt: displayDate ?? local.settings.displayUpdatedAt,
            automationUpdatedAt: automationDate ?? local.settings.automationUpdatedAt
        )
        let localDeletes = try BackupRecordMerge.index(local.tombstones, id: \.key)
        var combinedDeletes = localDeletes
        for deletion in merger.tombstonesToSave {
            combinedDeletes[deletion.key] = deletion
        }
        let effective = BackupBusinessSnapshot(
            characters: characters, chats: chats, relationships: relationships, activity: activity,
            timeline: timeline, settings: settings, tombstones: combinedDeletes.values.sorted { $0.key < $1.key }
        )
        try BackupSnapshotValidation.validate(effective)
        // A destination/author collision could redirect content to a different
        // existing owner, including rows that do not share the conflicting ID.
        guard merger.report.skipped[.conflictingIdentity] == nil else {
            throw BackupRecordMerge.Failure.conflictingRecordIdentity
        }
        return Self(merged: effective, changes: changes, tombstones: merger.tombstonesToSave,
                    report: report, localMediaPaths: local.mediaPaths,
                    installsDisplayPreferences: displayDate != nil, installsAutomationPreferences: automationDate != nil)
    }

    /// A legacy preference without a revision can seed a default
    /// destination. A customized legacy destination retains its values.
    private static func preferenceRevision<Value: Equatable>(
        local: Value, incoming: Value, defaults: Value,
        localDate: Date?, incomingDate: Date?, createdAt: Date, restoredAt: Date,
        report: inout BackupMergeReport
    ) -> Date? {
        let revision = incomingDate ?? createdAt
        let skew = BackupRecordMerge.clockTolerance
        if revision > min(createdAt, restoredAt).addingTimeInterval(skew)
            || localDate.map({ $0 > restoredAt.addingTimeInterval(skew) }) == true {
            report.skipped[.invalidClock, default: 0] += 1
            return nil
        }
        if let localDate {
            guard let incomingDate else { return nil }
            if incomingDate == localDate, incoming != local {
                report.skipped[.simultaneousEdits, default: 0] += 1
            }
            guard incomingDate > localDate else { return nil }
        } else {
            guard local == defaults, incomingDate != nil || incoming != local else { return nil }
        }
        if incoming != local { report.updated += 1 }
        return revision
    }

    private static func sameCharacterCore(
        _ local: BackupBusinessSnapshot.Character, _ incoming: BackupBusinessSnapshot.Character
    ) -> Bool {
        var definition = incoming.definition
        definition.isArchived = local.definition.isArchived
        // Local image cleanup may clear the path without changing the role.
        if definition.avatarPath == nil || local.definition.avatarPath == nil {
            definition.avatarPath = local.definition.avatarPath
        }
        return definition.hasSameLockedDefinition(as: local.definition) && incoming.lock == local.lock
    }
}
