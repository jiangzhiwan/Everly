import Foundation

/// 一级页面。路由枚举只表达有限界面状态，不承载业务规则。
enum RootSection: String, CaseIterable, Identifiable {
    case messages
    case moments
    case characters
    case relationships
    case keepsakes
    case profile
    case settings

    static let primary: [Self] = [.messages, .moments, .characters, .relationships, .keepsakes]

    var id: Self { self }

    var title: String {
        switch self {
        case .messages: AppLocalization.string("聊天")
        case .relationships: AppLocalization.string("关系")
        case .moments: AppLocalization.string("动态")
        case .characters: AppLocalization.string("角色")
        case .keepsakes: AppLocalization.string("珍藏")
        case .profile: AppLocalization.string("我的")
        case .settings: AppLocalization.string("设置")
        }
    }

    var icon: String {
        switch self {
        case .messages: "message.fill"
        case .relationships: "person.2.fill"
        case .moments: "text.bubble.fill"
        case .characters: "person.crop.rectangle"
        case .keepsakes: "bookmark.fill"
        case .profile: "person.crop.circle.fill"
        case .settings: "gearshape"
        }
    }
}

enum AppSheet: String, Identifiable {
    case newConversation
    case newMoment
    case visibleContentSearch

    var id: String { rawValue }
}

enum MessageRoute: Hashable {
    case conversation(String)
}

enum RelationshipRoute: Hashable {
    case person(String)
}

enum ProfileRoute: String, Hashable {
    case personalProfile
    case cloudAccount
    case subscriptionPlans
    case peachCoinStore
    case creditStatement
    case achievements
    case announcements
    case companionAlarms
    case settingsIndex
    case display
    case modelServices
    case notifications
    case media
    case permissions
    case localData
    case about
}

enum AvatarStyle: String, Hashable {
    case rose
    case blue
    case mint
    case amber
    case violet
    case graphite
}

struct PersonSummary: Identifiable, Hashable {
    let id: String
    let name: String
    let shortName: String
    let status: String
    let relationship: String
    let note: String
    let avatarStyle: AvatarStyle
    let isOnline: Bool
}

enum ConversationKind: Hashable {
    case direct
    case group
}

struct ConversationSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let preview: String
    let time: String
    /// Activity date the relative `time` label was derived from, so a minute
    /// ticker can re-derive the label without touching persistence.
    let activityDate: Date
    let unreadCount: Int
    let kind: ConversationKind
    let participantIDs: [String]
    let avatarStyle: AvatarStyle
    let isPinned: Bool
    let isMuted: Bool
    let generatesVoiceReplies: Bool
}

/// Editable group-chat state exposed without leaking persistence details into SwiftUI.
struct GroupConversationSettings: Equatable {
    var title: String
    var participantIDs: [String]
    var replyMode: GroupReplyMode
    var selectedResponderID: String?
}

enum DeliveryState: Hashable {
    case sending
    case sent
    case read
    case failed
}

/// One file attachment shown as a card inside a chat bubble.
struct ChatMessageFileAttachment: Identifiable, Hashable {
    let id: String
    let filename: String
    let isPDF: Bool
    let isCurrentUser: Bool
    let parseState: FileParseState
    /// Derived first-page preview path for PDF files; nil keeps the icon-only card.
    let thumbnailPath: String?

    enum FileParseState: Hashable {
        case parsed
        case pendingOCR(Int)
        case unavailable
    }
}

struct ChatMessage: Identifiable, Hashable {
    let id: String
    let senderID: String
    let senderName: String
    let text: String
    let bubbleTexts: [String]
    let time: String
    let createdAt: Date?
    let role: ChatRole
    let status: MessageStatus
    let errorMessage: String?
    let imageAttachmentIDs: [String]
    let audioAttachmentID: String?
    let transcript: String?
    let fileAttachments: [ChatMessageFileAttachment]
    let event: ChatEvent?
    let peachGiftID: Int?
    let isCurrentUser: Bool
    let deliveryState: DeliveryState

    init(
        id: String,
        senderID: String,
        senderName: String,
        text: String,
        time: String,
        createdAt: Date? = nil,
        role: ChatRole? = nil,
        status: MessageStatus = .sent,
        usesParagraphBubbles: Bool = false,
        errorMessage: String? = nil,
        imageAttachmentIDs: [String] = [],
        audioAttachmentID: String? = nil,
        transcript: String? = nil,
        fileAttachments: [ChatMessageFileAttachment] = [],
        event: ChatEvent? = nil,
        peachGiftID: Int? = nil,
        isCurrentUser: Bool,
        deliveryState: DeliveryState
    ) {
        self.id = id
        self.senderID = senderID
        self.senderName = senderName
        self.text = text
        let resolvedRole = role ?? (isCurrentUser ? .user : .assistant)
        if resolvedRole == .assistant, event == nil {
            self.bubbleTexts = usesParagraphBubbles
                ? ChatReplyParagraphs.bubbles(in: text)
                : ChatReplySentences.bubbles(in: text, isStreaming: status == .sending)
        } else {
            self.bubbleTexts = text.isEmpty ? [] : [text]
        }
        self.time = time
        self.createdAt = createdAt
        self.role = resolvedRole
        self.status = status
        self.errorMessage = errorMessage
        self.imageAttachmentIDs = imageAttachmentIDs
        self.audioAttachmentID = audioAttachmentID
        self.transcript = transcript
        self.fileAttachments = fileAttachments
        self.event = event
        self.peachGiftID = peachGiftID
        self.isCurrentUser = isCurrentUser
        self.deliveryState = deliveryState
    }
}

/// An in-memory image waiting to be attached to the next user message.
struct PendingChatImage: Identifiable, Equatable, Sendable {
    let id: String
    let originalData: Data
    let thumbnailData: Data
    let mimeType: String
    let fileExtension: String
}

struct MomentSummary: Identifiable, Hashable {
    let id: String
    let author: PersonSummary
    let text: String
    let time: String
    let location: String?
    let mood: String?
    let visibility: SocialVisibility
    let imageAttachmentIDs: [String]
    let likeCount: Int
    let commentCount: Int
    let likedByCurrentUser: Bool
    let bookmarkedByCurrentUser: Bool
    let comments: [MomentCommentSummary]
    let isCurrentUserAuthor: Bool
    var kind: MomentKind = .daily
    var canRetryImage = false
    var createdAt: Date = .distantPast
}

struct MomentCommentSummary: Identifiable, Hashable {
    let id: String
    let author: PersonSummary
    let text: String
    let time: String
    let replyingToAuthorName: String?
    let isCurrentUserAuthor: Bool
    var isReply = false
}

struct MemorySummary: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let date: String
    let icon: String
}
