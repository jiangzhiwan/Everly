import Foundation
import SwiftData

/// Reads only records that can be reached from the user's chat or saved feed.
@MainActor
final class SwiftDataVisibleContentRepository: VisibleContentRepository {
    private static let pageSize = 48
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func candidates(query: VisibleSearchQuery, after cursor: VisibleSearchCursor) throws -> VisibleSearchBatch {
        let messages = try readMessages(query: query, cursor: cursor.messages)
        let bookmarks = try readBookmarks(query: query, cursor: cursor.bookmarks)
        return VisibleSearchBatch(
            content: messages.items + bookmarks.items,
            next: VisibleSearchCursor(messages: messages.next, bookmarks: bookmarks.next)
        )
    }

    func content(id: VisibleContentID) throws -> VisibleContent? {
        switch id {
        case .message(let conversationID, let messageID),
             .attachment(let conversationID, let messageID, _):
            var request = FetchDescriptor<MessageRecord>(predicate: #Predicate {
                $0.id == messageID && $0.conversationID == conversationID
            })
            request.fetchLimit = 1
            let messages = try context.fetch(request)
            return try messageItems(messages, kind: nil).first { $0.id == id }
        case .savedMoment(let momentID):
            let actor = EverlyUserProfile.currentUserID
            let bookmark = SocialReactionKind.bookmark.rawValue
            var request = FetchDescriptor<MomentReactionRecord>(predicate: #Predicate {
                $0.actorID == actor && $0.kindRawValue == bookmark && $0.momentID == momentID
            })
            request.fetchLimit = 1
            return try savedItems(context.fetch(request)).first
        }
    }

    func currentContents(_ candidates: [VisibleContent]) throws -> Set<VisibleContentID> {
        var messageIDs: Set<String> = []
        var momentIDs: Set<String> = []
        for candidate in candidates {
            switch candidate.id {
            case .message(_, let messageID), .attachment(_, let messageID, _):
                messageIDs.insert(messageID)
            case .savedMoment(let momentID):
                momentIDs.insert(momentID)
            }
        }
        var latest: [VisibleContentID: VisibleContent] = [:]
        if !messageIDs.isEmpty {
            let messages = try context.fetch(FetchDescriptor<MessageRecord>(predicate: #Predicate {
                messageIDs.contains($0.id)
            }))
            for item in try messageItems(messages, kind: nil) { latest[item.id] = item }
        }
        if !momentIDs.isEmpty {
            let actor = EverlyUserProfile.currentUserID
            let bookmark = SocialReactionKind.bookmark.rawValue
            let bookmarks = try context.fetch(FetchDescriptor<MomentReactionRecord>(predicate: #Predicate {
                $0.actorID == actor && $0.kindRawValue == bookmark && momentIDs.contains($0.momentID)
            }))
            for item in try savedItems(bookmarks) { latest[item.id] = item }
        }
        return Set(candidates.compactMap { latest[$0.id] == $0 ? $0.id : nil })
    }

    func vectorPayloads(for contents: [VisibleContent], field: VisibleSearchField) throws -> [VisibleContentID: Data] {
        let keys = contents.map { (item: $0.id, key: Self.vectorKey(for: $0.id, field: field)) }
        let rows = try vectorRecords(keys: keys.map(\.key))
        return keys.reduce(into: [:]) { result, entry in
            if let row = rows[entry.key], (1...VisibleContentVectorRecord.maximumPayloadBytes).contains(row.payloadByteCount),
               row.payload.count == row.payloadByteCount {
                result[entry.item] = row.payload
            }
        }
    }

    func saveVectors(_ updates: [VisibleContentVectorUpdate], field: VisibleSearchField) throws {
        guard !updates.isEmpty else { return }
        let current = try currentContents(updates.map(\.source))
        let valid = updates.filter {
            current.contains($0.source.id) && (1...VisibleContentVectorRecord.maximumPayloadBytes).contains($0.payload.count)
        }
        guard !valid.isEmpty else { return }
        let keys = valid.map { Self.vectorKey(for: $0.source.id, field: field) }
        let rows = try vectorRecords(keys: keys)
        do {
            for (key, update) in zip(keys, valid) {
                if let row = rows[key] {
                    row.replace(with: update.payload)
                } else {
                    let scope = Self.indexScope(for: update.source.id)
                    context.insert(VisibleContentVectorRecord(
                        id: key, ownerID: scope.owner, conversationID: scope.conversation,
                        attachmentID: scope.attachment, payload: update.payload
                    ))
                }
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func vectorRecords(keys: [String]) throws -> [String: VisibleContentVectorRecord] {
        let batchSize = 200
        var records: [String: VisibleContentVectorRecord] = [:]
        for offset in stride(from: 0, to: keys.count, by: batchSize) {
            let batch = Array(keys[offset..<min(offset + batchSize, keys.count)])
            let descriptor = FetchDescriptor<VisibleContentVectorRecord>(predicate: #Predicate { batch.contains($0.id) })
            for row in try context.fetch(descriptor) { records[row.id] = row }
        }
        return records
    }

    private static func indexScope(
        for id: VisibleContentID
    ) -> (owner: String, conversation: String?, attachment: String?) {
        switch id {
        case .message(let conversation, let message): (message, conversation, nil)
        case .attachment(let conversation, let message, let attachment): (message, conversation, attachment)
        case .savedMoment(let moment): (moment, nil, nil)
        }
    }

    private static func vectorKey(for id: VisibleContentID, field: VisibleSearchField) -> String {
        let scope = indexScope(for: id)
        let parts = [field.rawValue, scope.owner, scope.conversation, scope.attachment]
        // Length prefixes distinguish arbitrary stable IDs and preserve optional parts.
        return parts.map { part in part.map { "\($0.utf8.count):\($0)" } ?? "-" }.joined()
    }

    private func readMessages(
        query: VisibleSearchQuery, cursor: VisibleSearchCursor.Stream
    ) throws -> (items: [VisibleContent], next: VisibleSearchCursor.Stream) {
        guard cursor != .exhausted, query.kind != .keepsake,
              query.field != .place, query.field != .mood else {
            return ([], .exhausted)
        }
        let boundary: VisibleSearchCursor.Position?
        if case .after(let position) = cursor { boundary = position } else { boundary = nil }
        let start = query.day?.start ?? .distantPast
        let end = query.day?.end ?? .distantFuture
        let sent = MessageStatus.sent.rawValue
        let user = ChatRole.user.rawValue
        let assistant = ChatRole.assistant.rawValue
        let predicate: Predicate<MessageRecord>
        if let boundary {
            let date = boundary.date
            let id = boundary.id
            predicate = #Predicate {
                $0.statusRawValue == sent && ($0.roleRawValue == user || $0.roleRawValue == assistant)
                    && $0.createdAt >= start && $0.createdAt < end
                    && ($0.createdAt < date || ($0.createdAt == date && $0.id < id))
            }
        } else {
            predicate = #Predicate {
                $0.statusRawValue == sent && ($0.roleRawValue == user || $0.roleRawValue == assistant)
                    && $0.createdAt >= start && $0.createdAt < end
            }
        }
        var request = FetchDescriptor(predicate: predicate, sortBy: [
            SortDescriptor(\MessageRecord.createdAt, order: .reverse),
            SortDescriptor(\MessageRecord.id, order: .reverse)
        ])
        request.fetchLimit = Self.pageSize + 1
        let rows = try context.fetch(request)
        let page = Array(rows.prefix(Self.pageSize))
        return (try messageItems(page, kind: query.kind, field: query.field), nextPosition(page.last, hasMore: rows.count > page.count))
    }

    private func messageItems(
        _ rows: [MessageRecord], kind: VisibleContentKind?, field: VisibleSearchField = .all
    ) throws -> [VisibleContent] {
        let visible = rows.filter {
            $0.statusRawValue == MessageStatus.sent.rawValue
                && [ChatRole.user.rawValue, ChatRole.assistant.rawValue].contains($0.roleRawValue)
        }
        guard !visible.isEmpty else { return [] }
        let conversationIDs = Array(Set(visible.map(\.conversationID)))
        let conversations = try context.fetch(FetchDescriptor<ConversationRecord>(predicate: #Predicate {
            conversationIDs.contains($0.id)
        }))
        let titles = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0.title) })
        let ids = Array(Set(visible.flatMap(\.attachmentIDs)))
        var attachments: [String: AttachmentRecord] = [:]
        if kind != .text {
            // Legacy rows can contain more attachment references than current send limits.
            let batchSize = 200
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                let batch = Array(ids[start..<min(start + batchSize, ids.count)])
                for attachment in try context.fetch(FetchDescriptor<AttachmentRecord>(predicate: #Predicate {
                    batch.contains($0.id)
                })) {
                    attachments[attachment.id] = attachment
                }
            }
        }
        let documentRows = try DocumentAttachmentRecord.forAttachments(Array(attachments.values), in: context)
        let filenames = try Dictionary(uniqueKeysWithValues: documentRows.map { row in
            try (row.id, row.metadata().originalFilename)
        })
        // Chat event cards are ordinary sent messages with a structured event;
        // their titles participate in event search, plain messages never do.
        let eventRecords = try ChatEventRecord.find(messageIDs: Set(visible.map(\.id)), in: context)
        let events = Dictionary(uniqueKeysWithValues: eventRecords.compactMap { record in
            record.event.map { (record.id, $0) }
        })
        var results: [VisibleContent] = []
        for row in visible {
            guard let title = titles[row.conversationID] else { continue }
            let message = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if (kind == nil || kind == .text), !message.isEmpty,
               field != .event || events[row.id] != nil {
                results.append(VisibleContent(
                    id: .message(conversationID: row.conversationID, messageID: row.id),
                    kind: .text, title: title, author: row.senderName, text: message,
                    city: nil, mood: nil, eventKind: events[row.id]?.kind, date: row.createdAt
                ))
            }
            if field != .event {
                for id in Set(row.attachmentIDs).sorted() {
                    guard let attachment = attachments[id], attachment.messageID == row.id,
                          attachment.momentID == nil,
                          let mediaKind = VisibleContentKind(rawValue: attachment.kindRawValue),
                          kind == nil || kind == mediaKind else { continue }
                    results.append(VisibleContent(
                        id: .attachment(conversationID: row.conversationID, messageID: row.id, attachmentID: id),
                        kind: mediaKind, title: title, author: row.senderName,
                        text: filenames[id] ?? message, city: nil, mood: nil, eventKind: nil, date: row.createdAt
                    ))
                }
            }
        }
        return results
    }

    private func readBookmarks(
        query: VisibleSearchQuery, cursor: VisibleSearchCursor.Stream
    ) throws -> (items: [VisibleContent], next: VisibleSearchCursor.Stream) {
        guard cursor != .exhausted, query.kind == nil || query.kind == .keepsake else {
            return ([], .exhausted)
        }
        let actor = EverlyUserProfile.currentUserID
        let bookmark = SocialReactionKind.bookmark.rawValue
        let predicate: Predicate<MomentReactionRecord>
        if case .after(let boundary) = cursor {
            let date = boundary.date
            let id = boundary.id
            predicate = #Predicate {
                $0.actorID == actor && $0.kindRawValue == bookmark
                    && ($0.createdAt < date || ($0.createdAt == date && $0.id < id))
            }
        } else {
            predicate = #Predicate { $0.actorID == actor && $0.kindRawValue == bookmark }
        }
        var request = FetchDescriptor(predicate: predicate, sortBy: [
            SortDescriptor(\MomentReactionRecord.createdAt, order: .reverse),
            SortDescriptor(\MomentReactionRecord.id, order: .reverse)
        ])
        request.fetchLimit = Self.pageSize + 1
        let rows = try context.fetch(request)
        let page = Array(rows.prefix(Self.pageSize))
        let next = rows.count > page.count
            ? page.last.map { VisibleSearchCursor.Stream.after(.init(date: $0.createdAt, id: $0.id)) } : nil
        let items = try savedItems(page).filter { item in
            query.day.map { item.date >= $0.start && item.date < $0.end } ?? true
        }
        return (items, next ?? .exhausted)
    }

    private func savedItems(_ bookmarks: [MomentReactionRecord]) throws -> [VisibleContent] {
        guard !bookmarks.isEmpty else { return [] }
        let momentIDs = Array(Set(bookmarks.map(\.momentID)))
        let user = EverlyUserProfile.currentUserID
        let everyone = SocialVisibility.everyone.rawValue
        // The current saved feed uses user-authored posts and published character posts.
        let posts = try context.fetch(FetchDescriptor<MomentRecord>(predicate: #Predicate {
            momentIDs.contains($0.id) && ($0.authorID == user || $0.visibilityRawValue == everyone)
        }))
        let authorIDs = Array(Set(posts.map(\.authorID)))
        let authors = try context.fetch(FetchDescriptor<CharacterRecord>(predicate: #Predicate {
            authorIDs.contains($0.id)
        }))
        let names = Dictionary(uniqueKeysWithValues: authors.map { ($0.id, $0.name) })
        var profile = FetchDescriptor<UserProfileRecord>(predicate: #Predicate { $0.id == user })
        profile.fetchLimit = 1
        let nickname = try context.fetch(profile).first?.nickname ?? ""
        return posts.map { post in
            VisibleContent(
                id: .savedMoment(post.id), kind: .keepsake, title: "",
                author: post.authorID == user ? nickname : names[post.authorID] ?? "",
                text: post.text, city: post.city, mood: post.mood, eventKind: nil, date: post.createdAt
            )
        }
    }

    private func nextPosition(_ last: MessageRecord?, hasMore: Bool) -> VisibleSearchCursor.Stream {
        guard hasMore, let last else { return .exhausted }
        return .after(.init(date: last.createdAt, id: last.id))
    }
}
