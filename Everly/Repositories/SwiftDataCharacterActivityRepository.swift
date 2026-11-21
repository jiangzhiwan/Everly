import Foundation
import SwiftData

/// Read access for user-visible character activity records: emotions, life
/// events, social bonds and events, and keepsakes. Internal memory stays
/// outside this protocol on purpose.
@MainActor
protocol CharacterActivityRepository: AnyObject {
    func emotion(characterID: String) throws -> CharacterEmotion?
    func save(_ emotion: CharacterEmotion) throws
    func lifeEvents(characterID: String, limit: Int) throws -> [CharacterLifeEvent]
    func recentSoloActivityTitles(from start: Date, through end: Date) throws -> [String: String]
    func save(_ event: CharacterLifeEvent) throws
    func deleteLifeEvent(id: String) throws
    func socialBonds(characterID: String) throws -> [CharacterSocialBond]
    func save(_ bond: CharacterSocialBond) throws
    func recordIntroduction(_ bond: CharacterSocialBond, event: CharacterSocialEvent) throws
    func completeAutonomousIntroduction(
        _ lease: LocalWorkLease, bond: CharacterSocialBond?, event: CharacterSocialEvent?, at date: Date
    ) throws
    func deleteSocialBond(id: String) throws
    func socialEvents(bondID: String, limit: Int) throws -> [CharacterSocialEvent]
    func save(_ event: CharacterSocialEvent) throws
    func recordSocialActivity(_ event: CharacterSocialEvent) throws
    func completeAutonomousSocialActivity(
        _ lease: LocalWorkLease, event: CharacterSocialEvent?, on expectedBond: CharacterSocialBond, at date: Date
    ) throws
    func keepsakes(characterID: String?) throws -> [KeepsakeReference]
    func save(_ keepsake: KeepsakeReference) throws
    func deleteKeepsake(id: String) throws
}

/// Aggregates bounded resource usage tallies per day. Records what actually
/// happened; callers must not invent prices or balances from these numbers.
@MainActor
protocol ResourceUsageRepository: AnyObject {
    func usage(dayKey: String) throws -> [ResourceUsageRecord]
    func record(_ delta: ResourceUsageRecord) throws
}

@MainActor
final class SwiftDataCharacterActivityRepository: CharacterActivityRepository {
    private static let maximumRecentActivityTitles = 200
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func emotion(characterID: String) throws -> CharacterEmotion? {
        try CharacterEmotionRecord.find(characterID: characterID, in: context)?.value()
    }

    func save(_ emotion: CharacterEmotion) throws {
        guard emotion.characterID.isEmpty == false,
              CharacterActivityValidation.validMood(emotion),
              try characterRecord(id: emotion.characterID) != nil else {
            throw EverlyError.invalidInput(AppLocalization.string("情绪状态无效。"))
        }
        do {
            if let existing = try CharacterEmotionRecord.find(characterID: emotion.characterID, in: context) {
                existing.update(emotion)
            } else {
                context.insert(CharacterEmotionRecord(emotion: emotion, createdAt: emotion.updatedAt))
            }
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func lifeEvents(characterID: String, limit: Int) throws -> [CharacterLifeEvent] {
        guard limit > 0 else { return [] }
        return try CharacterLifeEventRecord.forCharacter(characterID, limit: limit, in: context).map { try $0.value() }
    }

    func recentSoloActivityTitles(from start: Date, through end: Date) throws -> [String: String] {
        let daily = CharacterLifeEvent.Kind.daily.rawValue
        let prefix = LocalWorkOccurrence.idPrefix(for: .lifeEvent)
        var query = FetchDescriptor<CharacterLifeEventRecord>(
            predicate: #Predicate {
                $0.kindRawValue == daily && $0.id.starts(with: prefix) && $0.occurredAt >= start && $0.occurredAt <= end
            },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)]
        )
        query.fetchLimit = Self.maximumRecentActivityTitles
        var titles: [String: String] = [:]
        for record in try context.fetch(query) where titles[record.characterID] == nil {
            titles[record.characterID] = try record.value().title
        }
        return titles
    }

    func save(_ event: CharacterLifeEvent) throws {
        guard CharacterActivityValidation.validLifeEvent(event),
              try characterRecord(id: event.characterID) != nil else {
            throw EverlyError.invalidInput(AppLocalization.string("生活事件无效。"))
        }
        do {
            if let existing = try CharacterLifeEventRecord.find(id: event.id, in: context) {
                existing.update(event)
            } else {
                context.insert(CharacterLifeEventRecord(event: event))
            }
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func deleteLifeEvent(id: String) throws {
        guard let record = try CharacterLifeEventRecord.find(id: id, in: context) else { return }
        try delete(record)
    }

    func socialBonds(characterID: String) throws -> [CharacterSocialBond] {
        try CharacterSocialBondRecord.forCharacter(characterID, in: context).map { try $0.value() }
    }

    func save(_ bond: CharacterSocialBond) throws {
        guard bond.firstCharacterID != bond.secondCharacterID,
              bond.firstCharacterID.isEmpty == false,
              bond.secondCharacterID.isEmpty == false,
              bond.id == CharacterSocialBond.id(for: bond.firstCharacterID, b: bond.secondCharacterID),
              try characterRecord(id: bond.firstCharacterID) != nil,
              try characterRecord(id: bond.secondCharacterID) != nil else {
            throw EverlyError.invalidInput(AppLocalization.string("社交关系无效。"))
        }
        do {
            if let existing = try CharacterSocialBondRecord.find(id: bond.id, in: context) {
                existing.update(bond)
            } else {
                guard try context.fetchCount(FetchDescriptor<CharacterSocialBondRecord>()) <
                    CharacterActivityLimits.maximumBondCount else {
                    throw EverlyError.invalidInput(AppLocalization.string("社交关系已达到上限。"))
                }
                context.insert(CharacterSocialBondRecord(bond: bond))
            }
            try context.save()
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func recordIntroduction(_ bond: CharacterSocialBond, event: CharacterSocialEvent) throws {
        do {
            try stageIntroduction(bond, event: event)
            if context.hasChanges { try context.save() }
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func completeAutonomousIntroduction(
        _ lease: LocalWorkLease, bond: CharacterSocialBond?, event: CharacterSocialEvent?, at date: Date
    ) throws {
        guard lease.occurrence.kind == .socialIntroduction else { throw LocalWorkError.invalidOccurrence }
        try SwiftDataLocalWorkTracker(context: context).complete(lease, at: date) {
            switch (bond, event) {
            case (nil, nil): break
            case (let bond?, let event?) where bond.firstCharacterID == lease.occurrence.scopeID:
                try stageIntroduction(bond, event: event)
            default: throw LocalWorkError.invalidOccurrence
            }
        }
    }

    private func stageIntroduction(_ bond: CharacterSocialBond, event: CharacterSocialEvent) throws {
        let participants = [bond.firstCharacterID, bond.secondCharacterID]
        guard CharacterActivityValidation.validSocialEvent(event),
              event.bondID == bond.id, Set(participants) == Set(event.participantIDs),
              bond.id == CharacterSocialBond.id(for: bond.firstCharacterID, b: bond.secondCharacterID),
              event.kind == .interaction, event.id == CharacterSocialEvent.introductionID(for: bond.id),
              let first = try characterRecord(id: bond.firstCharacterID), !first.isArchived,
              let second = try characterRecord(id: bond.secondCharacterID), !second.isArchived else {
            throw EverlyError.invalidInput(AppLocalization.string("社交关系无效。"))
        }
        // A second confirmation keeps the existing relationship and timeline.
        guard try CharacterSocialBondRecord.find(id: bond.id, in: context) == nil else { return }
        guard try context.fetchCount(FetchDescriptor<CharacterSocialBondRecord>()) <
            CharacterActivityLimits.maximumBondCount else {
            throw EverlyError.invalidInput(AppLocalization.string("社交关系已达到上限。"))
        }
        context.insert(CharacterSocialBondRecord(bond: bond))
        context.insert(CharacterSocialEventRecord(event: event))
        try SwiftDataSocialEventEffects.apply(event, first: first, second: second, in: context)
    }

    func deleteSocialBond(id: String) throws {
        do {
            if let bond = try CharacterSocialBondRecord.find(id: id, in: context) {
                let events = try CharacterSocialEventRecord.forBond(id, in: context)
                try SwiftDataSocialEventEffects.removeMemories(for: events, in: context)
                try Self.clearSocialWork(bondID: id, in: context)
                events.forEach(context.deleteTracked)
                context.deleteTracked(bond)
            }
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func socialEvents(bondID: String, limit: Int) throws -> [CharacterSocialEvent] {
        guard limit > 0 else { return [] }
        return try CharacterSocialEventRecord.forBond(bondID, limit: limit, in: context)
            .map { try $0.value() }
    }

    func recordSocialActivity(_ event: CharacterSocialEvent) throws {
        do {
            try stageSocialActivity(event)
            if context.hasChanges { try context.save() }
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func completeAutonomousSocialActivity(
        _ lease: LocalWorkLease, event: CharacterSocialEvent?, on expectedBond: CharacterSocialBond, at date: Date
    ) throws {
        guard lease.occurrence.kind == .socialActivity, lease.occurrence.scopeID == expectedBond.id else {
            throw LocalWorkError.invalidOccurrence
        }
        try SwiftDataLocalWorkTracker(context: context).complete(lease, at: date) {
            guard let current = try CharacterSocialBondRecord.find(id: expectedBond.id, in: context),
                  try current.value() == expectedBond else { throw CancellationError() }
            if let event {
                guard event.id == lease.occurrence.id, event.bondID == expectedBond.id else {
                    throw LocalWorkError.invalidOccurrence
                }
                try stageSocialActivity(event)
            }
        }
    }

    private func stageSocialActivity(_ event: CharacterSocialEvent) throws {
        guard CharacterActivityValidation.validSocialEvent(event), !event.title.isEmpty,
              let bond = try CharacterSocialBondRecord.find(id: event.bondID, in: context),
              Set(event.participantIDs) == Set([bond.firstCharacterID, bond.secondCharacterID]),
              let first = try characterRecord(id: bond.firstCharacterID), !first.isArchived,
              let second = try characterRecord(id: bond.secondCharacterID), !second.isArchived else {
            throw EverlyError.invalidInput(AppLocalization.string("社交事件无效。"))
        }
        guard try CharacterSocialEventRecord.find(id: event.id, in: context) == nil else { return }
        context.insert(CharacterSocialEventRecord(event: event))
        bond.updatedAt = max(bond.updatedAt, event.updatedAt)
        try SwiftDataSocialEventEffects.apply(event, first: first, second: second, in: context)
    }

    func save(_ event: CharacterSocialEvent) throws {
        guard CharacterActivityValidation.validSocialEvent(event),
              let bond = try CharacterSocialBondRecord.find(id: event.bondID, in: context),
              Set(event.participantIDs) == Set([bond.firstCharacterID, bond.secondCharacterID]) else {
            throw EverlyError.invalidInput(AppLocalization.string("社交事件无效。"))
        }
        do {
            if let existing = try CharacterSocialEventRecord.find(id: event.id, in: context) {
                guard existing.bondID == event.bondID, Set(existing.participantIDs) == Set(event.participantIDs) else {
                    throw EverlyError.invalidInput(AppLocalization.string("社交事件无效。"))
                }
                existing.kindRawValue = event.kind.rawValue
                existing.title = event.title
                existing.summary = event.summary
                existing.occurredAt = event.occurredAt
                existing.updatedAt = event.updatedAt
            } else {
                context.insert(CharacterSocialEventRecord(event: event))
            }
            try context.save()
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func keepsakes(characterID: String?) throws -> [KeepsakeReference] {
        if let characterID {
            return try context.fetch(FetchDescriptor<KeepsakeReferenceRecord>(
                predicate: #Predicate { $0.characterID == characterID },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
            )).map { try $0.value() }
        }
        return try context.fetch(FetchDescriptor<KeepsakeReferenceRecord>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )).map { try $0.value() }
    }

    func save(_ keepsake: KeepsakeReference) throws {
        guard CharacterActivityValidation.validKeepsake(keepsake),
              !keepsake.id.hasPrefix(KeepsakeReferenceRecord.chatPrefix) else {
            throw EverlyError.invalidInput(AppLocalization.string("珍藏内容无效。"))
        }
        if let attachmentID = keepsake.mediaAttachmentID {
            guard try attachmentRecord(id: attachmentID) != nil else {
                throw EverlyError.invalidInput(AppLocalization.string("珍藏内容无效。"))
            }
        }
        do {
            if let existing = try KeepsakeReferenceRecord.find(id: keepsake.id, in: context) {
                existing.update(keepsake)
            } else {
                context.insert(KeepsakeReferenceRecord(keepsake: keepsake))
            }
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func deleteKeepsake(id: String) throws {
        guard let record = try KeepsakeReferenceRecord.find(id: id, in: context) else { return }
        try delete(record)
    }

    private func delete(_ record: some PersistentModel) throws {
        do {
            context.deleteTracked(record)
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    private func characterRecord(id: String) throws -> CharacterRecord? {
        var query = FetchDescriptor<CharacterRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    private func attachmentRecord(id: String) throws -> AttachmentRecord? {
        var query = FetchDescriptor<AttachmentRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    /// Removes emotions, life events, social bonds and events for a character.
    /// Keepsakes and usage tallies use their own scoping rules. Deletes insert
    /// into the caller's transaction; saving stays with the caller.
    @discardableResult
    static func clearActivity(characterID: String?, in context: ModelContext) throws -> Int {
        let all = characterID == nil
        let id = characterID ?? ""
        var removed = 0
        let emotions = try context.fetch(FetchDescriptor<CharacterEmotionRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        ))
        emotions.forEach(context.deleteTracked)
        removed += emotions.count
        let lifeEvents = try context.fetch(FetchDescriptor<CharacterLifeEventRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        ))
        lifeEvents.forEach(context.deleteTracked)
        removed += lifeEvents.count
        let bonds = try context.fetch(FetchDescriptor<CharacterSocialBondRecord>(
            predicate: #Predicate { all || $0.firstCharacterID == id || $0.secondCharacterID == id }
        ))
        let bondIDs = bonds.map(\.id)
        var socialEvents: [CharacterSocialEventRecord] = []
        for bondID in bondIDs {
            try clearSocialWork(bondID: bondID, in: context)
            socialEvents += try context.fetch(FetchDescriptor<CharacterSocialEventRecord>(
                predicate: #Predicate { $0.bondID == bondID }
            ))
        }
        try SwiftDataSocialEventEffects.removeMemories(for: socialEvents, in: context)
        socialEvents.forEach(context.deleteTracked)
        removed += socialEvents.count
        bonds.forEach(context.deleteTracked)
        removed += bonds.count
        return removed
    }

    private static func clearSocialWork(bondID: String, in context: ModelContext) throws {
        let kind = LocalWorkOccurrence.Kind.socialActivity.rawValue
        let work = try context.fetch(FetchDescriptor<LocalWorkRecord>(
            predicate: #Predicate { $0.scopeID == bondID && $0.kind == kind }
        ))
        work.forEach(context.deleteTracked)
    }
}

@MainActor
final class SwiftDataResourceUsageRepository: ResourceUsageRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func usage(dayKey: String) throws -> [ResourceUsageRecord] {
        try context.fetch(FetchDescriptor<ResourceUsageTallyRecord>(
            predicate: #Predicate { $0.dayKey == dayKey },
            sortBy: [SortDescriptor(\.kindRawValue)]
        )).map { try $0.value() }
    }

    private func saturatingAdd<Value: FixedWidthInteger>(_ left: Value, _ right: Value) -> Value {
        let (total, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : total
    }

    func record(_ delta: ResourceUsageRecord) throws {
        guard CharacterActivityValidation.validUsage(delta),
              delta.requestCount > 0 || delta.mediaCount > 0
                  || delta.inputTokenCount > 0 || delta.outputTokenCount > 0 else {
            throw EverlyError.invalidInput(AppLocalization.string("用量记录无效。"))
        }
        do {
            if let existing = try ResourceUsageTallyRecord.find(id: delta.id, in: context) {
                existing.requestCount = saturatingAdd(existing.requestCount, delta.requestCount)
                existing.inputTokenCount = saturatingAdd(existing.inputTokenCount, delta.inputTokenCount)
                existing.outputTokenCount = saturatingAdd(existing.outputTokenCount, delta.outputTokenCount)
                existing.mediaCount = saturatingAdd(existing.mediaCount, delta.mediaCount)
                existing.updatedAt = max(existing.updatedAt, delta.updatedAt)
            } else {
                context.insert(ResourceUsageTallyRecord(usage: delta))
            }
            try pruneIfNeeded()
            try context.save()
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    /// Usage tallies are bounded diagnostics, not business history: oldest days
    /// are dropped first, and records for deleted characters go with them.
    private func pruneIfNeeded() throws {
        let count = try context.fetchCount(FetchDescriptor<ResourceUsageTallyRecord>())
        guard count > CharacterActivityLimits.maximumUsageRecords else { return }
        let overflow = count - CharacterActivityLimits.maximumUsageRecords
        let oldest = try context.fetch(FetchDescriptor<ResourceUsageTallyRecord>(
            sortBy: [SortDescriptor(\.dayKey), SortDescriptor(\.createdAt)]
        )).prefix(overflow)
        oldest.forEach(context.deleteTracked)
    }

    /// Called during business-data deletion so usage tallies never outlive the
    /// characters they count.
    @discardableResult
    static func clear(characterID: String? = nil, in context: ModelContext) throws -> Int {
        let all = characterID == nil
        let id = characterID ?? ""
        let records = try context.fetch(FetchDescriptor<ResourceUsageTallyRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        ))
        records.forEach(context.deleteTracked)
        return records.count
    }
}

extension ResourceUsageTallyRecord {
    @MainActor
    static func find(id: String, in context: ModelContext) throws -> ResourceUsageTallyRecord? {
        var query = FetchDescriptor<ResourceUsageTallyRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}

extension CharacterLifeEventRecord {
    @MainActor
    static func find(id: String, in context: ModelContext) throws -> CharacterLifeEventRecord? {
        var query = FetchDescriptor<CharacterLifeEventRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}

extension CharacterSocialBondRecord {
    @MainActor
    static func find(id: String, in context: ModelContext) throws -> CharacterSocialBondRecord? {
        var query = FetchDescriptor<CharacterSocialBondRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}

extension CharacterSocialEventRecord {
    @MainActor
    static func find(id: String, in context: ModelContext) throws -> CharacterSocialEventRecord? {
        var query = FetchDescriptor<CharacterSocialEventRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}

extension KeepsakeReferenceRecord {
    @MainActor
    static func find(id: String, in context: ModelContext) throws -> KeepsakeReferenceRecord? {
        var query = FetchDescriptor<KeepsakeReferenceRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}
