import Foundation

/// Validates the effective graph before a restore touches persistence. Rules
/// use record IDs and source ownership, never display names or private text.
enum BackupSnapshotValidation {
    enum Failure: Error, Equatable {
        case invalidCharacter
        case invalidChat
        case invalidAttachment
        case invalidDocument
        case invalidRelationship
        case invalidActivity
        case invalidMoment
        case invalidSettings
    }

    static func validate(_ snapshot: BackupBusinessSnapshot) throws {
        try Task.checkCancellation()
        let roles = try BackupRecordMerge.index(snapshot.characters, id: \.definition.id)
        for (id, role) in roles {
            let definition = role.definition
            let identity = definition.identity
            guard id != EverlyUserProfile.currentUserID, id == role.lock.characterID,
                  role.lock.dataVersion == CharacterLock.currentDataVersion,
                  (identity == nil && role.lock.source == .existing) || (identity?.isAdult == true && identity?.fitsTextLimits == true),
                  definition.activityPreferences.hasValidMomentInterval,
                  definition.activityPreferences.hasValidProactiveInterval,
                  definition.avatarPath.map({ $0.hasPrefix("Images/") }) != false else {
                throw Failure.invalidCharacter
            }
        }
        let characterIDs = Set(roles.keys)
        let conversations = try BackupRecordMerge.index(snapshot.chats.conversations, id: \.id)
        let messages = try BackupRecordMerge.index(snapshot.chats.messages, id: \.id)
        let attachments = try BackupRecordMerge.index(snapshot.chats.attachments, id: \.id)
        let moments = try BackupRecordMerge.index(snapshot.timeline.moments, id: \.id)
        let contacts = characterIDs.union([EverlyUserProfile.currentUserID])
        try validateChats(snapshot.chats, roles: characterIDs, conversations: conversations,
                          messages: messages, attachments: attachments, moments: moments)
        try validateRelationships(snapshot.relationships, roles: characterIDs, conversations: conversations, messages: messages)
        try validateActivity(snapshot.activity, roles: characterIDs, moments: moments)
        try validateTimeline(snapshot.timeline, people: contacts, roles: characterIDs, messages: messages, attachments: attachments, moments: moments)
        try validateSettings(snapshot.settings)
    }

    private static func validateChats(
        _ chats: BackupBusinessSnapshot.Chats, roles: Set<String>,
        conversations: [String: EverlyConversation], messages: [String: EverlyMessage],
        attachments: [String: EverlyAttachment], moments: [String: EverlyMoment]
    ) throws {
        for row in chats.conversations {
            let participants = Set(row.participantIDs)
            guard participants.count == row.participantIDs.count,
                  Set(row.participantOrder) == participants, row.participantOrder.count == participants.count,
                  row.selectedResponderID.map(participants.contains) != false,
                  participants.isSubset(of: roles),
                  row.kind == .direct ? participants.count == 1 : !participants.isEmpty else { throw Failure.invalidChat }
        }
        for row in chats.messages {
            try Task.checkCancellation()
            guard let chat = conversations[row.conversationID],
                  Set(row.attachmentIDs).count == row.attachmentIDs.count,
                  row.attachmentIDs.allSatisfy({ attachments[$0]?.messageID == row.id }),
                  row.role != .user || row.senderID == EverlyUserProfile.currentUserID else { throw Failure.invalidChat }
            // An assistant's historical group message may remain when the roster changes.
            if row.role == .assistant, chat.kind == .direct,
               row.senderID != chat.participantIDs.first { throw Failure.invalidChat }
            if let replacedID = row.replacesMessageID, let previous = messages[replacedID],
               previous.conversationID != row.conversationID || replacedID == row.id { throw Failure.invalidChat }
        }
        for file in chats.attachments {
            let prefix: String
            switch file.kind {
            case .image: prefix = "Images/"
            case .audio: prefix = "Audio/"
            case .file: prefix = DocumentAttachmentLimits.originalsDirectory + "/"
            }
            guard file.relativePath.hasPrefix(prefix), BackupManifest.isValidMediaPath(file.relativePath),
                  file.thumbnailRelativePath.map({ $0.hasPrefix(prefix) && BackupManifest.isValidMediaPath($0) }) != false,
                  file.byteCount > 0 else { throw Failure.invalidAttachment }
            switch (file.messageID, file.momentID) {
            case (let messageID?, nil):
                guard messages[messageID]?.attachmentIDs.contains(file.id) == true else { throw Failure.invalidAttachment }
            case (nil, let momentID?):
                guard file.kind == .image, moments[momentID]?.imageAttachmentIDs.contains(file.id) == true else {
                    throw Failure.invalidAttachment
                }
            default:
                throw Failure.invalidAttachment
            }
        }
        let documents = try BackupRecordMerge.index(chats.documents, id: \.id)
        for row in chats.documents {
            guard attachments[row.id]?.kind == .file, row.hasValidFilename,
                  row.dataVersion == DocumentAttachmentMetadata.currentDataVersion else { throw Failure.invalidDocument }
        }
        for row in chats.extractions {
            guard documents[row.attachmentID]?.format == row.format, row.version == DocumentExtractionLimits.version,
                  row.chunks.count <= DocumentExtractionLimits.maximumChunks, row.sourceUnitCount > 0,
                  row.chunks.reduce(0, { $0 + $1.text.utf8.count }) <= DocumentExtractionLimits.maximumTextBytes else {
                throw Failure.invalidDocument
            }
        }
        _ = try BackupRecordMerge.index(chats.extractions, id: \.attachmentID)
        guard chats.digests.allSatisfy({ conversations[$0.conversationID] != nil }) else { throw Failure.invalidChat }
        for audience in chats.audiences {
            guard let message = messages[audience.messageID], message.conversationID == audience.conversationID,
                  message.createdAt == audience.createdAt,
                  conversations[audience.conversationID]?.kind == .group,
                  !audience.participantIDs.isEmpty,
                  Set(audience.participantIDs).count == audience.participantIDs.count else { throw Failure.invalidChat }
        }
        for event in chats.events {
            guard let message = messages[event.messageID], message.conversationID == event.conversationID,
                  message.role == .user, message.status == .sent,
                  ChatEvent.normalizedTitle(message.text) == message.text,
                  ChatEvent(kind: event.event.kind, storedDay: event.event.day) != nil else { throw Failure.invalidChat }
        }
        for link in chats.excerpts {
            guard let source = messages[link.sourceMessageID], source.conversationID == link.sourceConversationID,
                  source.updatedAt == link.sourceVersion, conversations[source.conversationID]?.kind == .direct,
                  let target = messages[link.messageID], target.role == .user, target.status == .sent,
                  conversations[target.conversationID]?.kind == .group else { throw Failure.invalidChat }
        }
    }

    private static func validateRelationships(
        _ data: BackupBusinessSnapshot.Relationships, roles: Set<String>,
        conversations: [String: EverlyConversation], messages: [String: EverlyMessage]
    ) throws {
        let proposals = try BackupRecordMerge.index(data.proposals, id: { $0.id.uuidString })
        var pending: Set<String> = []
        for proposal in data.proposals {
            guard roles.contains(proposal.characterID),
                  proposal.status != .pending || pending.insert(proposal.characterID).inserted else {
                throw Failure.invalidRelationship
            }
        }
        guard data.confirmed.allSatisfy({ roles.contains($0.characterID) }),
              Set(data.indicators.map(\.characterID)).count == data.indicators.count,
              data.indicators.allSatisfy({ roles.contains($0.characterID) && (0...100).contains($0.closeness) }),
              data.groups.allSatisfy({ Set($0.characterIDs).isSubset(of: roles) }) else { throw Failure.invalidRelationship }

        let confirmations = Set(data.events.compactMap { event -> String? in
            guard event.kind == .confirmed, let kind = event.relationshipKind else { return nil }
            return "\(event.characterID.utf8.count):\(event.characterID):\(kind.rawValue)"
        })
        for state in data.confirmed {
            guard let kind = state.kind, kind != .friend else { continue }
            // A reduction can retain a lower kind without a separate confirmation
            // for that exact kind, but it must be recorded in the consent ledger.
            let key = "\(state.characterID.utf8.count):\(state.characterID):\(kind.rawValue)"
            guard confirmations.contains(key) || data.events.contains(where: {
                $0.characterID == state.characterID && $0.kind == .reduced && $0.relationshipKind == kind
            }) else { throw Failure.invalidRelationship }
        }
        for event in data.events {
            guard roles.contains(event.characterID) else { throw Failure.invalidRelationship }
            if let id = event.proposalID {
                guard let proposal = proposals[id.uuidString], proposal.characterID == event.characterID else {
                    throw Failure.invalidRelationship
                }
                if event.kind == .confirmed,
                   (proposal.status != .accepted || proposal.initiatedBy == event.actor || proposal.target != event.relationshipKind) {
                    throw Failure.invalidRelationship
                }
            } else if event.kind == .confirmed {
                throw Failure.invalidRelationship
            }
        }
        for row in data.growth {
            guard let source = messages[row.messageID], source.conversationID == row.conversationID,
                  source.role == .user, source.status == .sent,
                  conversations[row.conversationID]?.kind == .direct,
                  conversations[row.conversationID]?.participantIDs == [row.characterID] else {
                throw Failure.invalidRelationship
            }
        }
        let memories = try BackupRecordMerge.index(data.memories, id: \.id)
        for memory in data.memories {
            guard roles.contains(memory.characterID), (0...3).contains(memory.importance) else { throw Failure.invalidRelationship }
            if let chatID = memory.conversationID, let chat = conversations[chatID] {
                guard chat.kind == .direct, chat.participantIDs == [memory.characterID] else { throw Failure.invalidRelationship }
            } else if memory.conversationID != nil && memory.source != .userEntry {
                throw Failure.invalidRelationship
            }
        }
        for row in data.memorySources {
            guard let memory = memories[row.memoryID], let chat = memory.conversationID, conversations[chat] != nil,
                  row.provenance.messageIDs.allSatisfy({ messages[$0]?.conversationID == chat }) else {
                throw Failure.invalidRelationship
            }
        }
    }

    private static func validateActivity(
        _ activity: BackupBusinessSnapshot.Activity, roles: Set<String>, moments: [String: EverlyMoment]
    ) throws {
        guard activity.emotions.allSatisfy({ roles.contains($0.emotion.characterID) && CharacterActivityValidation.validMood($0.emotion) }),
              activity.lifeEvents.allSatisfy({ event in
                  roles.contains(event.characterID) && CharacterActivityValidation.validLifeEvent(event)
                      && event.sourceMomentID.map { moments[$0]?.authorID == event.characterID } != false
              }),
              activity.resourceUsage.allSatisfy({ CharacterActivityValidation.validUsage($0) }) else {
            throw Failure.invalidActivity
        }
        let bonds = try BackupRecordMerge.index(activity.bonds, id: \.id)
        for row in activity.bonds {
            guard row.firstCharacterID != row.secondCharacterID,
                  roles.contains(row.firstCharacterID), roles.contains(row.secondCharacterID),
                  row.id == CharacterSocialBond.id(for: row.firstCharacterID, b: row.secondCharacterID) else {
                throw Failure.invalidActivity
            }
        }
        for row in activity.socialEvents {
            guard let bond = bonds[row.bondID], Set(row.participantIDs) == Set([bond.firstCharacterID, bond.secondCharacterID]),
                  CharacterActivityValidation.validSocialEvent(row) else { throw Failure.invalidActivity }
        }
        for row in activity.workReceipts {
            guard row.status != .waiting, row.status != .running, row.attemptCount >= 0,
                  row.id == LocalWorkOccurrence(kind: row.kind, scopeID: row.scopeID, dueAt: row.dueAt).id else {
                throw Failure.invalidActivity
            }
        }
    }

    private static func validateTimeline(
        _ timeline: BackupBusinessSnapshot.Timeline, people: Set<String>, roles: Set<String>,
        messages: [String: EverlyMessage], attachments: [String: EverlyAttachment], moments: [String: EverlyMoment]
    ) throws {
        for row in timeline.moments {
            guard people.contains(row.authorID), row.imageAttachmentIDs.count <= MomentLimits.maximumImages,
                  Set(row.imageAttachmentIDs).count == row.imageAttachmentIDs.count,
                  row.imageAttachmentIDs.allSatisfy({ attachments[$0]?.momentID == row.id }) else {
                throw Failure.invalidMoment
            }
        }
        let comments = try BackupRecordMerge.index(timeline.comments, id: \.id)
        for row in timeline.comments {
            guard people.contains(row.authorID), moments[row.momentID] != nil else { throw Failure.invalidMoment }
            if let parentID = row.replyingToCommentID {
                guard let parent = comments[parentID], parent.replyingToCommentID == nil, parent.momentID == row.momentID,
                      row.replyingToAuthorID == parent.authorID else { throw Failure.invalidMoment }
            }
        }
        guard timeline.reactions.allSatisfy({
            people.contains($0.actorID) && moments[$0.momentID] != nil
                && ($0.kind != .bookmark || $0.actorID == EverlyUserProfile.currentUserID)
        }) else { throw Failure.invalidMoment }
        for row in timeline.keepsakes {
            guard CharacterActivityValidation.validKeepsake(row), row.characterID.map(roles.contains) != false,
                  row.mediaAttachmentID.map({ attachments[$0] != nil }) != false else { throw Failure.invalidMoment }
            switch row.kind {
            case .moment: guard moments[row.sourceID] != nil else { throw Failure.invalidMoment }
            case .message: guard messages[row.sourceID]?.status == .sent else { throw Failure.invalidMoment }
            case .media: guard attachments[row.sourceID] != nil else { throw Failure.invalidMoment }
            case .manual: break
            }
            if row.id.hasPrefix("chat-keep:") {
                guard row.kind == .message, row.id == "chat-keep:\(row.sourceID)" else { throw Failure.invalidMoment }
            }
        }
    }

    private static func validateSettings(_ settings: BackupBusinessSnapshot.Settings) throws {
        guard settings.profile?.id == nil || settings.profile?.id == EverlyUserProfile.currentUserID,
              settings.profile?.avatarPath.map({ $0.hasPrefix("Images/") }) != false,
              settings.app?.id == nil || settings.app?.id == EverlyAppSettings.singletonID,
              AutomationPreferences.foregroundLimits.contains(settings.automation.maximumForegroundStarts),
              AutomationPreferences.dailyLimits.contains(settings.automation.maximumDailyStarts) else {
            throw Failure.invalidSettings
        }
        let hours = AutomationPreferences.DailyWindow.hours
        for window in [settings.automation.allowedHours, settings.automation.quietHours] {
            guard hours.contains(window.startHour), hours.contains(window.endHour) else { throw Failure.invalidSettings }
        }
        for service in settings.modelServices where !service.baseURL.isEmpty {
            _ = try ModelServiceEndpointValidator.validatedBaseURL(service.baseURL)
        }
    }
}
