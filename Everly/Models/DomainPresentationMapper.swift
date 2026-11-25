import Foundation

@MainActor
enum DomainPresentationMapper {
    static func growthStageTitle(_ stage: RelationshipGrowthStage) -> String {
        switch stage {
        case .gettingToKnow: AppLocalization.string("相互了解")
        case .buildingConnection: AppLocalization.string("逐渐熟悉")
        case .establishedConnection: AppLocalization.string("已建立默契")
        }
    }

    static func person(
        from character: EverlyCharacter,
        relationship: EverlyRelationship?
    ) -> PersonSummary {
        PersonSummary(
            id: character.id,
            name: character.name,
            shortName: String(character.name.prefix(1)),
            status: character.status,
            relationship: relationshipTitle(relationship?.stage ?? .acquainted),
            note: character.persona,
            avatarStyle: AvatarStyle(rawValue: character.avatarStyle) ?? .rose,
            isOnline: !character.isArchived
        )
    }

    static func currentUser(from profile: EverlyUserProfile) -> PersonSummary {
        let displayName = profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = displayName.isEmpty ? AppLocalization.string("你") : displayName
        return PersonSummary(
            id: profile.id,
            name: name,
            shortName: String(name.prefix(1)),
            status: profile.interests.isEmpty
                ? AppLocalization.string("完善资料，让角色更了解你")
                : profile.interests,
            relationship: AppLocalization.string("久伴用户"),
            note: profile.relationshipPace,
            avatarStyle: .graphite,
            isOnline: true
        )
    }

    static func conversation(
        from conversation: EverlyConversation,
        overview: ConversationMessageOverview,
        participants: [EverlyCharacter]
    ) -> ConversationSummary {
        let directParticipant = participants.first
        return ConversationSummary(
            id: conversation.id,
            title: conversation.title,
            preview: conversationPreview(overview.latest),
            time: relativeTime(conversation.updatedAt),
            activityDate: conversation.updatedAt,
            unreadCount: overview.unreadCount,
            kind: conversation.kind == .group ? .group : .direct,
            participantIDs: conversation.participantOrder,
            avatarStyle: conversation.kind == .group
                ? .violet
                : AvatarStyle(rawValue: directParticipant?.avatarStyle ?? "") ?? .rose,
            isPinned: conversation.isPinned,
            isMuted: false,
            generatesVoiceReplies: conversation.generatesVoiceReplies
        )
    }

    static func message(
        from message: EverlyMessage, attachments: [EverlyAttachment] = [], event: ChatEvent? = nil
    ) -> ChatMessage {
        let imageIDs = attachments.filter { $0.kind == .image }.map(\.id)
        let audio = attachments.first { $0.kind == .audio }
        return ChatMessage(
            id: message.id,
            senderID: message.senderID,
            senderName: message.senderName,
            text: message.text,
            time: message.createdAt.formatted(date: .omitted, time: .shortened),
            createdAt: message.createdAt,
            role: message.role,
            status: message.status,
            usesParagraphBubbles: message.usesParagraphBubbles == true,
            errorMessage: message.status == .failed
                ? AppLocalization.string("回复生成失败，可重试。")
                : nil,
            imageAttachmentIDs: imageIDs,
            audioAttachmentID: audio?.id,
            transcript: audio?.transcript,
            fileAttachments: fileAttachments(from: attachments, isCurrentUser: message.role == .user),
            event: event,
            peachGiftID: message.peachGiftID,
            isCurrentUser: message.role == .user,
            deliveryState: deliveryState(for: message.status)
        )
    }

    /// File cards show the display name and honest parse coverage without exposing extracted text.
    static func fileAttachments(
        from attachments: [EverlyAttachment], isCurrentUser messageIsCurrentUser: Bool
    ) -> [ChatMessageFileAttachment] {
        attachments.filter { $0.kind == .file }.map { attachment in
            let format = documentFormats[attachment.id]
            let state: ChatMessageFileAttachment.FileParseState
            if let extraction = documentExtractions[attachment.id] {
                state = extraction.pendingOCRPages.isEmpty
                    ? .parsed
                    : .pendingOCR(extraction.pendingOCRPages.count)
            } else if format == .pdf {
                // A PDF without a completed extraction may still be awaiting its OCR window.
                state = .pendingOCR(0)
            } else {
                state = .unavailable
            }
            return ChatMessageFileAttachment(
                id: attachment.id,
                filename: documentFilenames[attachment.id] ?? AppLocalization.string("文件"),
                isPDF: format == .pdf,
                isCurrentUser: messageIsCurrentUser,
                parseState: state,
                thumbnailPath: attachment.thumbnailRelativePath
            )
        }
    }

    /// Presentation context supplied by the owning ViewModel before mapping messages.
    static var documentFormats: [String: DocumentFormat] = [:]
    static var documentFilenames: [String: String] = [:]
    static var documentExtractions: [String: DocumentExtraction] = [:]

    static func moment(
        from moment: EverlyMoment,
        author: PersonSummary,
        likeCount: Int,
        likedByCurrentUser: Bool,
        bookmarkedByCurrentUser: Bool,
        comments: [MomentCommentSummary],
        currentUserID: String
    ) -> MomentSummary {
        MomentSummary(
            id: moment.id,
            author: author,
            text: moment.text,
            time: relativeTime(moment.createdAt),
            location: moment.city,
            mood: moment.mood,
            visibility: moment.visibility,
            imageAttachmentIDs: moment.imageAttachmentIDs,
            likeCount: likeCount,
            commentCount: comments.count,
            likedByCurrentUser: likedByCurrentUser,
            bookmarkedByCurrentUser: bookmarkedByCurrentUser,
            comments: comments,
            isCurrentUserAuthor: moment.authorID == currentUserID,
            kind: moment.timelineKind,
            canRetryImage: moment.isGenerated && moment.imageAttachmentIDs.isEmpty && moment.pendingImagePrompt != nil,
            createdAt: moment.createdAt
        )
    }

    static func momentComment(
        from comment: EverlyMomentComment,
        author: PersonSummary,
        replyingToAuthorName: String?,
        currentUserID: String
    ) -> MomentCommentSummary {
        MomentCommentSummary(
            id: comment.id,
            author: author,
            text: comment.text,
            time: relativeTime(comment.createdAt),
            replyingToAuthorName: replyingToAuthorName,
            isCurrentUserAuthor: comment.authorID == currentUserID,
            isReply: comment.replyingToCommentID != nil
        )
    }

    private static func relationshipTitle(_ stage: RelationshipStage) -> String {
        switch stage {
        case .acquainted: AppLocalization.string("初识")
        case .friend: AppLocalization.string("朋友")
        case .close: AppLocalization.string("亲密")
        case .bestFriend: AppLocalization.string("挚友")
        }
    }

    private static func deliveryState(for status: MessageStatus) -> DeliveryState {
        switch status {
        case .sending: .sending
        case .sent: .sent
        case .failed: .failed
        }
    }

    static func relativeTime(_ date: Date, relativeTo reference: Date = .now) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: reference)
    }

    private static func conversationPreview(_ message: EverlyMessage?) -> String {
        guard let message else { return AppLocalization.string("开始一段新的对话") }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        switch message.status {
        case .sending: return AppLocalization.string("正在回复…")
        case .failed: return AppLocalization.string("回复生成失败")
        case .sent:
            return message.attachmentIDs.isEmpty
                ? AppLocalization.string("开始一段新的对话")
                : AppLocalization.string("媒体消息")
        }
    }
}
