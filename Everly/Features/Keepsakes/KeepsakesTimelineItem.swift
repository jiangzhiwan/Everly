import Foundation

enum KeepsakesTimelineItem: Identifiable {
    case chat(ChatKeepsakeItem, isSharedExperience: Bool)
    case moment(MomentSummary)
    case experience(characterName: String, SharedRelationshipExperience)
    case anniversary(characterID: String, characterName: String, confirmedAt: Date)

    enum Category: CaseIterable, Hashable {
        case messages, photos, moments, events

        var title: String {
            switch self {
            case .messages: AppLocalization.string("消息")
            case .photos: AppLocalization.string("照片")
            case .moments: AppLocalization.string("动态")
            case .events: AppLocalization.string("珍藏事件")
            }
        }
    }

    static func timeline(
        chat: [ChatKeepsakeItem], moments: [MomentSummary], relationshipItems: [Self]
    ) -> [Self] {
        let experiences = Set(relationshipItems.compactMap { item -> ConversationHistoryFocus? in
            if case .experience(_, let experience) = item { return experience.source }
            return nil
        })
        var items = chat.map { Self.chat($0, isSharedExperience: experiences.contains($0.source)) }
        items += moments.map(Self.moment)
        items += relationshipItems
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
    }

    var id: String {
        switch self {
        case .chat(let value, _): "chat:\(value.id)"
        case .moment(let value): "moment:\(value.id)"
        case .experience(_, let value): "chat:\(value.id)"
        case .anniversary(let characterID, _, _): "anniversary:\(characterID)"
        }
    }

    var date: Date {
        switch self {
        case .chat(let value, _): value.message.event?.day ?? value.message.createdAt ?? .distantPast
        case .moment(let value): value.createdAt
        case .experience(_, let value): value.occurredAt
        case .anniversary(_, _, let confirmedAt): confirmedAt
        }
    }

    var images: [String] {
        switch self {
        case .chat(let value, _): value.message.imageAttachmentIDs
        case .moment(let value): value.imageAttachmentIDs
        case .experience, .anniversary: []
        }
    }

    var isChat: Bool {
        if case .chat = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .chat(let value, _): value.conversationTitle
        case .moment(let value): value.author.name
        case .experience(let name, _), .anniversary(_, let name, _): name
        }
    }

    var text: String {
        switch self {
        case .chat(let value, _): value.message.text
        case .moment(let value): value.text
        case .experience(_, let value): value.excerpt
        case .anniversary: ""
        }
    }

    var event: ChatEvent? {
        if case .chat(let item, _) = self { return item.message.event }
        return nil
    }

    var relationshipLabel: String? {
        switch self {
        case .chat(_, true), .experience: AppLocalization.string("共同经历")
        case .anniversary: AppLocalization.string("关系纪念日")
        default: nil
        }
    }

    func matches(_ category: Category?) -> Bool {
        switch category {
        case nil: true
        case .messages: isChat
        case .photos: !images.isEmpty
        case .moments:
            if case .moment = self { true } else { false }
        case .events: event != nil || relationshipLabel != nil
        }
    }
}
