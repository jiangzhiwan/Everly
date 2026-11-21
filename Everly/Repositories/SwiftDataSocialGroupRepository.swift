import Foundation
import SwiftData

@MainActor
protocol SocialGroupRepository {
    func prepare(bondID: String, eventID: String) throws -> SocialGroupDraft
    func accept(_ draft: SocialGroupDraft, userName: String, at date: Date) throws -> String
}

/// A user-confirmed handoff of a shared event to a group with both participants.
@MainActor
final class SwiftDataSocialGroupRepository: SocialGroupRepository {
    private let context: ModelContext
    private let relationships: any ConfirmedRelationshipRepository
    private let preferences: any AutomationPreferencesStoring

    init(
        context: ModelContext, relationships: any ConfirmedRelationshipRepository,
        preferences: any AutomationPreferencesStoring
    ) {
        self.context = context
        self.relationships = relationships
        self.preferences = preferences
    }

    func prepare(bondID: String, eventID: String) throws -> SocialGroupDraft {
        guard let bond = try CharacterSocialBondRecord.find(id: bondID, in: context),
              let record = try CharacterSocialEventRecord.find(id: eventID, in: context),
              record.bondID == bondID else { throw EverlyError.itemNotFound }
        let event = try record.value()
        let ids = [bond.firstCharacterID, bond.secondCharacterID]
        guard Set(event.participantIDs) == Set(ids), ids[0] != ids[1] else {
            throw EverlyError.itemNotFound
        }
        var names: [String] = []
        for id in ids {
            var query = FetchDescriptor<CharacterRecord>(predicate: #Predicate { $0.id == id && !$0.isArchived })
            query.fetchLimit = 1
            guard let role = try context.fetch(query).first else { throw EverlyError.itemNotFound }
            names.append(role.name)
        }
        if event.kind == .groupInvitation {
            let policy = preferences.read()
            guard !policy.isPaused, policy.autonomousSocialActivitiesEnabled,
                  Set(ids).isSubset(of: policy.autonomousSocialCharacterIDs),
                  try ids.allSatisfy({ try relationships.state(characterID: $0).availability == .active })
            else { throw EverlyError.itemNotFound }
        }
        let titleKey = event.id == CharacterSocialEvent.introductionID(for: bondID) ? "初次认识" : event.kind.titleKey
        let text = event.kind == .groupInvitation ? nil : String(
            format: AppLocalization.string("社交活动分享：%@"), AppLocalization.string(titleKey)
        )
        return SocialGroupDraft(
            id: eventID, bondID: bondID, eventVersion: event.updatedAt,
            memberIDs: ids, memberNames: names, sharedText: text
        )
    }

    func accept(_ draft: SocialGroupDraft, userName: String, at date: Date) throws -> String {
        guard try prepare(bondID: draft.bondID, eventID: draft.id) == draft else {
            throw EverlyError.invalidInput(AppLocalization.string("社交记录已变更，请重新打开。"))
        }
        let groupKind = EverlyConversationKind.group.rawValue
        let groups = try context.fetch(FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.kindRawValue == groupKind },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.id)]
        ))
        let expectedMembers = Set(draft.memberIDs)
        let existing = groups.first {
            Set($0.participantIDs) == expectedMembers && Set($0.participantOrder) == expectedMembers
                && $0.participantIDs.count == draft.memberIDs.count && $0.participantOrder.count == draft.memberIDs.count
        }
        let group = existing ?? ConversationRecord(conversation: EverlyConversation(
            id: UUID().uuidString, title: draft.memberNames.joined(separator: AppLocalization.string("group_name_separator")),
            kind: .group, participantIDs: draft.memberIDs, participantOrder: draft.memberIDs,
            groupReplyMode: .automatic, selectedResponderID: nil, generatesVoiceReplies: false, isPinned: false,
            lastReadAt: date, createdAt: date, updatedAt: date
        ))
        do {
            if existing == nil { context.insert(group) }
            if let text = draft.sharedText {
                let id = "social-share:\(draft.id.utf8.count):\(draft.id):\(group.id)"
                let duplicate = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == id })
                if try context.fetchCount(duplicate) == 0 {
                    let message = EverlyMessage(
                        id: id, conversationID: group.id, senderID: EverlyUserProfile.currentUserID,
                        senderName: userName, role: .user, text: text, status: .sent,
                        errorCode: nil, attachmentIDs: [], replacesMessageID: nil, createdAt: date, updatedAt: date
                    )
                    context.insert(MessageRecord(message: message))
                    GroupMessageAudienceRecord.insert(for: message, in: group, context: context)
                    group.updatedAt = max(group.updatedAt, date)
                }
            }
            if context.hasChanges { try context.save() }
            return group.id
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }
}
