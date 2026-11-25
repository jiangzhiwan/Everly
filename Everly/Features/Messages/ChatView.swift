import EverlyKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    let conversation: ConversationSummary
    let participants: [PersonSummary]
    let relationshipLabel: String?
    let growthStageLabel: String?
    let relationshipAnniversary: Date?
    let sharedExperiences: [SharedRelationshipExperience]
    let availableParticipants: [PersonSummary]
    let groupSettings: GroupConversationSettings?
    let isGroupReadOnly: Bool
    let canStartVoiceCall: Bool
    let wallpaper: CharacterAppearance.Wallpaper
    let onOpenPlans: () -> Void
    let messages: [ChatMessage]
    let focusedMessageID: String?
    let onShowLatest: () -> Void
    let onOpenExperience: (ConversationHistoryFocus) -> Void
    let hasOlderHistory: Bool
    let onLoadOlderHistory: () -> Bool
    let isGenerating: Bool
    let isHandlingDocument: Bool
    let generationError: String?
    let voiceError: String?
    let recordingState: VoiceRecordingState
    let supportedDocumentTypes: [UTType]
    let playingAudioAttachmentID: String?
    let showsTranscription: Bool
    let displayPreferences: DisplayPreferences
    let currentUserAvatarData: Data?
    let userAvatarFrame: AccountAppearance.AvatarFrame
    let onBack: () -> Void
    let onOpenRelationship: (() -> Void)?
    let onStartVoiceCall: (() -> Void)?
    let onSend: (String, [PendingChatImage], Bool) async -> Bool
    var onOpenGifts: (() -> Void)? = nil
    var isGiftPagePresented = false
    let onSendEvent: (ChatEvent, String, [PendingChatImage]) async throws -> Void
    let onSendDocuments: (String, [PendingChatDocument]) async -> Bool
    let onPrepareDocument: (URL) async throws -> PendingChatDocument
    let onPreparePhotos: ([PhotosPickerItem]) async throws -> [PendingChatImage]
    let onPrepareCapturedImage: (Data) throws -> PendingChatImage
    let onRequestCameraAccess: () async -> CameraAccessResult
    let onLoadImage: (String, Bool) async throws -> Data
    let onLoadFileThumbnail: (String) async -> Data?
    let onLoadFileURL: (String) async -> URL?
    let documentProgress: [String: DocumentProcessingProgress]
    let onContinueOCR: (String) -> Void
    let onRetryParse: (String) -> Void
    let onStartRecording: () async -> Bool
    let onCancelRecording: () -> Void
    let onSendRecording: () async -> Bool
    let onToggleAudioPlayback: (String) -> Void
    let onStop: () -> Void
    let onRetry: (String) -> Void
    let onRegenerate: (String) -> Void
    let onCopy: (String) -> Void
    let onSaveKeepsake: (String) -> Void
    let onPrepareExcerpt: ((String) -> ChatExcerptDraft?)?
    let onPublishExcerpt: (ChatExcerptDraft, ChatExcerptDraft.Destination, String) throws -> Void
    let onEditAndResend: (String, String) -> Void
    let onDeleteMessage: (String) -> Void
    let onClearConversation: () -> Void
    let onDeleteConversation: () -> Void
    let onTogglePin: () -> Void
    let onToggleVoiceReplies: (Bool) -> Void
    let onUpdateGroup: (GroupConversationSettings) -> Void
    let onUnsupported: () -> Void
    let onClearError: () -> Void
    let onClearVoiceError: () -> Void

    @State private var editingMessage: ChatMessage?
    @State private var deletingMessage: ChatMessage?
    @State private var regeneratingMessageID: String?
    @State private var isShowingDetails = false
    @State private var isConfirmingClear = false
    @State private var isConfirmingConversationDelete = false
    @State private var viewingAttachmentID: String?
    @State private var viewingFileAttachment: ChatMessageFileAttachment?
    @State private var historyAnchor: String?
    @State private var followsLatest = true
    @State private var userIsScrolling = false
    @State private var excerptDraft: ChatExcerptDraft?
    @State private var showsSharedExperiences = false
    @State private var showsEvents = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            ChatTopBar(
                title: conversation.title,
                subtitle: conversation.kind == .group
                    ? groupSubtitle
                    : directStatus,
                onBack: onBack,
                onVoiceCall: focusedMessageID == nil && recordingState == .idle ? onStartVoiceCall : nil,
                voiceCallIsLocked: !canStartVoiceCall,
                onDetails: focusedMessageID == nil ? { isShowingDetails = true } : nil
            )

            if focusedMessageID != nil {
                Button(action: onShowLatest) {
                    Label("返回最新消息", systemImage: "arrow.down.to.line")
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, 8)
                }
                .accessibilityIdentifier("chat.history.latest")
            }

            if focusedMessageID == nil, !sharedExperiences.isEmpty {
                sharedExperiencesSection
            }

            if focusedMessageID == nil {
                let events = Array(messages.lazy.reversed().filter { $0.event != nil }.prefix(8))
                if !events.isEmpty { eventSection(events) }
            }

            messageTimeline
            if focusedMessageID == nil, isGroupReadOnly {
                Button(action: onOpenPlans) {
                    Label(SubscriptionFeature.groupChat.localizedDescription, systemImage: "lock")
                        .font(.footnote.weight(.medium))
                        .padding(12)
                        .frame(maxWidth: .infinity)
                }
                .background(EverlyTheme.surface)
                .accessibilityIdentifier("chat.group.readOnly")
            } else if focusedMessageID == nil {
                ChatComposerView(
                    isGenerating: isGenerating,
                    isHandlingDocument: isHandlingDocument,
                    recordingState: recordingState,
                    supportedDocumentTypes: supportedDocumentTypes,
                    onSend: onSend,
                    onOpenGifts: onOpenGifts,
                    onSendEvent: onSendEvent,
                    onSendDocuments: onSendDocuments,
                    onPrepareDocument: onPrepareDocument,
                    onPreparePhotos: onPreparePhotos,
                    onPrepareCapturedImage: onPrepareCapturedImage,
                    onRequestCameraAccess: onRequestCameraAccess,
                    onStop: onStop,
                    onStartRecording: onStartRecording,
                    onCancelRecording: onCancelRecording,
                    onSendRecording: onSendRecording,
                    onUnsupported: onUnsupported
                )
            }
        }
        .everlyPageBackground(
            usesArtwork: displayPreferences.chatBackground == .artwork,
            chatWallpaper: wallpaper,
            respectsBottomInset: true
        )
        .toolbar(.hidden, for: .navigationBar)
        .everlySecondaryPage(item: $editingMessage) { message in
            EditMessageSheet(message: message) { text in
                onEditAndResend(message.id, text)
                editingMessage = nil
            }
        }
        .everlySecondaryPage(item: $excerptDraft) { draft in
            ChatExcerptSheet(draft: draft) { destination, text in
                try onPublishExcerpt(draft, destination, text)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { excerptDraft = nil }
        }
        .everlySecondaryPage(item: $viewingFileAttachment) { attachment in
            DocumentPreviewSheet(
                filename: attachment.filename,
                loadURL: { await onLoadFileURL(attachment.id) },
                onClose: { viewingFileAttachment = nil }
            )
        }
        .everlySecondaryPage(isPresented: $isShowingDetails) {
            ConversationDetailsSheet(
                conversation: conversation,
                participants: participants,
                availableParticipants: availableParticipants,
                groupSettings: groupSettings,
                relationshipAnniversary: relationshipAnniversary,
                onOpenRelationship: onOpenRelationship.map { action in
                    {
                        isShowingDetails = false
                        action()
                    }
                },
                onTogglePin: {
                    onTogglePin()
                    isShowingDetails = false
                },
                onToggleVoiceReplies: onToggleVoiceReplies,
                onUpdateGroup: onUpdateGroup,
                onClear: {
                    isShowingDetails = false
                    isConfirmingClear = true
                },
                onDelete: {
                    isShowingDetails = false
                    isConfirmingConversationDelete = true
                }
            )
        }
        .fullScreenCover(isPresented: imageViewerBinding) {
            if let attachmentID = viewingAttachmentID {
                FullScreenChatImageView(
                    attachmentID: attachmentID,
                    onLoadImage: onLoadImage
                )
            }
        }
        .everlyDialog(
            "删除这条消息？",
            isPresented: deletingMessageBinding
        ) {
            EverlyDialogAction("删除消息", role: .destructive) {
                if let message = deletingMessage {
                    onDeleteMessage(message.id)
                }
                deletingMessage = nil
            }
            EverlyDialogAction("取消", role: .cancel) { deletingMessage = nil }
        } message: {
            Text("这条消息会从本机删除，相关记忆会失效。")
        }
        .everlyDialog(
            "重新生成这条回复？",
            isPresented: Binding(
                get: { regeneratingMessageID != nil },
                set: { if !$0 { regeneratingMessageID = nil } }
            ),
            presenting: regeneratingMessageID
        ) { messageID in
            EverlyDialogAction("重新生成", role: .destructive) {
                onRegenerate(messageID)
            }
            EverlyDialogAction("取消", role: .cancel) { }
        } message: { _ in
            Text("这条回复及之后的消息会被移除，相关记忆会失效。")
        }
        .everlyDialog("清空会话？", isPresented: $isConfirmingClear) {
            EverlyDialogAction("清空全部消息", role: .destructive, action: onClearConversation)
            EverlyDialogAction("取消", role: .cancel) { }
        } message: {
            Text("此会话的全部消息会从本机删除，相关记忆会失效。")
        }
        .everlyDialog(
            "删除会话？",
            isPresented: $isConfirmingConversationDelete
        ) {
            EverlyDialogAction("删除会话", role: .destructive, action: onDeleteConversation)
            EverlyDialogAction("取消", role: .cancel) { }
        } message: {
            Text("会话和其中的消息会从本机删除，相关记忆会失效。")
        }
        .everlyDialog("回复失败", isPresented: generationErrorBinding) {
            EverlyDialogAction("好", action: onClearError)
        } message: {
            Text(generationError ?? AppLocalization.string("请稍后重试。"))
        }
        .everlyDialog("语音操作失败", isPresented: voiceErrorBinding) {
            EverlyDialogAction("好", action: onClearVoiceError)
        } message: {
            Text(voiceError ?? AppLocalization.string("请稍后重试。"))
        }
    }

    private var directStatus: String? {
        conversationMetadata(
            status: participants.first?.status, relationship: relationshipLabel, growthStage: growthStageLabel
        )
    }

    private var groupSubtitle: String {
        let memberCount = AppLocalization.format("member_count_format", participants.count)
        guard let groupSettings else { return memberCount }
        return AppLocalization.format(
            "group_subtitle_format",
            memberCount,
            groupSettings.replyMode.localizedTitle
        )
    }

    private var sharedExperiencesSection: some View {
        DisclosureGroup(isExpanded: $showsSharedExperiences) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(sharedExperiences) { experience in
                        Button {
                            showsSharedExperiences = false
                            onOpenExperience(experience.source)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(experience.occurredAt, format: .dateTime.year().month().day())
                                    .font(.caption)
                                Text(experience.excerpt)
                                    .font(.subheadline)
                                    .lineLimit(2)
                            }
                            .foregroundStyle(EverlyTheme.textPrimary)
                            .padding(10)
                            .frame(width: 200, alignment: .leading)
                            .everlySurface()
                        }
                        .buttonStyle(EverlyKitPressStyle())
                        .accessibilityIdentifier("chat.experience.\(experience.id)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .padding(.top, 6)
        } label: {
            Label("共同经历", systemImage: "bookmark")
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("chat.experiences")
        }
        .padding(.horizontal, EverlyMetrics.pagePadding)
        .padding(.vertical, 6)
    }

    private func eventSection(_ events: [ChatMessage]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showsEvents.toggle()
            } label: {
                HStack {
                    Label("聊天事件", systemImage: "calendar")
                    Spacer()
                    Image(systemName: showsEvents ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: EverlyMetrics.minimumTapSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(EverlyKitPressStyle())
            .accessibilityAddTraits(showsEvents ? .isSelected : [])
            .accessibilityIdentifier("chat.event.group")

            if showsEvents {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(events) { message in
                            if let event = message.event {
                                Button {
                                    showsEvents = false
                                    onOpenExperience(.init(conversationID: conversation.id, messageID: message.id))
                                } label: {
                                    ChatEventCard(event: event, title: message.text)
                                        .lineLimit(2)
                                        .foregroundStyle(EverlyTheme.textPrimary)
                                        .padding(10)
                                        .frame(width: 200, alignment: .leading)
                                        .everlySurface()
                                }
                                .buttonStyle(EverlyKitPressStyle())
                                .accessibilityIdentifier("chat.event.source.\(message.id)")
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, EverlyMetrics.pagePadding)
        .padding(.vertical, 6)
    }

    private var messageTimeline: some View {
        ScrollViewReader { proxy in
            initialTimelineAnchor(ScrollView {
                LazyVStack(spacing: 14) {
                    if hasOlderHistory, focusedMessageID == nil {
                        Button("加载更早的消息") {
                            historyAnchor = messages.first?.id
                            if !onLoadOlderHistory() { historyAnchor = nil }
                        }
                        .font(.caption.weight(.medium))
                        .accessibilityIdentifier("chat.history.older")
                    }

                    if messages.isEmpty {
                        EverlyEmptyState(title: "开始聊天", subtitle: "从一句自然的问候开始", icon: "bubble.left.and.bubble.right")
                            .padding(.top, 80)
                    } else {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            if let separator = timelineSeparator(at: index) {
                                Text(separator)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(EverlyTheme.textSecondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("chat.timeSeparator")
                            }
                            MessageBubble(
                                message: message,
                                avatarStyle: avatarStyle(for: message.senderID),
                                canRetry: !isGroupReadOnly && focusedMessageID == nil,
                                currentUserAvatarData: currentUserAvatarData,
                                userAvatarFrame: userAvatarFrame,
                                onRetry: { onRetry(message.id) },
                                onOpenImage: { viewingAttachmentID = $0 },
                                onLoadImage: onLoadImage,
                                onLoadFileThumbnail: onLoadFileThumbnail,
                                documentProgress: documentProgress,
                                onOpenFile: { viewingFileAttachment = $0 },
                                onContinueOCR: focusedMessageID == nil && !isGroupReadOnly ? onContinueOCR : nil,
                                onRetryParse: focusedMessageID == nil && !isGroupReadOnly ? onRetryParse : nil,
                                showsTranscription: showsTranscription,
                                textSize: displayPreferences.chatTextSize,
                                isPlayingAudio: message.audioAttachmentID == playingAudioAttachmentID,
                                onToggleAudioPlayback: onToggleAudioPlayback
                            )
                            .padding(.vertical, message.id == focusedMessageID ? 4 : 0)
                            .background {
                                if message.id == focusedMessageID {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(EverlyTheme.blue.opacity(0.14))
                                }
                            }
                            .contextMenu {
                                if !message.text.isEmpty {
                                    Button {
                                        onCopy(message.text)
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                }
                                if message.role != .system, message.status == .sent,
                                   !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || !message.imageAttachmentIDs.isEmpty {
                                    Button {
                                        onSaveKeepsake(message.id)
                                    } label: {
                                        Label("收藏到珍藏", systemImage: "bookmark")
                                    }
                                    .accessibilityIdentifier("chat.keepsake.save")
                                }
                                if focusedMessageID == nil {
                                    if let onPrepareExcerpt, canShareExcerpt(message) {
                                        Button {
                                            excerptDraft = onPrepareExcerpt(message.id)
                                        } label: {
                                            Label("转发文字摘录", systemImage: "arrowshape.turn.up.right")
                                        }
                                        .accessibilityIdentifier("chat.excerpt.open")
                                    }
                                    if !isGroupReadOnly, message.isCurrentUser, message.event == nil, message.peachGiftID == nil {
                                        Button {
                                            editingMessage = message
                                        } label: {
                                            Label("编辑并重发", systemImage: "pencil")
                                        }
                                    } else if !isGroupReadOnly, !message.isCurrentUser, message.status == .sent {
                                        Button {
                                            regeneratingMessageID = message.id
                                        } label: {
                                            Label("重新生成", systemImage: "arrow.clockwise")
                                        }
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        deletingMessage = message
                                    } label: {
                                        Label("删除消息", systemImage: "trash")
                                    }
                                }
                            }
                            .id(message.id)
                        }
                    }
                    Color.clear.frame(height: 12).id("chat.timeline.bottom")
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, EverlyMetrics.pagePadding)
                .padding(.top, 14)
            }, proxy: proxy)
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnTap()
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("chat.timeline")
            .onChange(of: focusedMessageID, initial: true) { _, target in
                if let target {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
            .onChange(of: messages.first?.id) { _, _ in
                if let anchor = historyAnchor {
                    proxy.scrollTo(anchor, anchor: .top)
                    historyAnchor = nil
                }
            }
            .onChange(of: messages.last) { previous, latest in
                guard previous?.id != latest?.id
                    || previous?.bubbleTexts != latest?.bubbleTexts
                    || previous?.status != latest?.status
                    || previous?.audioAttachmentID != latest?.audioAttachmentID
                    || previous?.imageAttachmentIDs != latest?.imageAttachmentIDs
                    || previous?.fileAttachments != latest?.fileAttachments
                else { return }
                followLatestIfAllowed(using: proxy)
            }
            .onChange(of: isTimelineCovered) { _, covered in
                if !covered { followLatestIfAllowed(using: proxy) }
            }
        }
        // The history window and the latest page have independent scroll positions.
        .id(focusedMessageID)
    }

    private struct TimelineGeometry: Equatable {
        let viewportHeight: CGFloat
        let contentHeight: CGFloat
        let nearBottom: Bool

        init(_ geometry: ScrollGeometry) {
            viewportHeight = geometry.containerSize.height
            contentHeight = geometry.contentSize.height
            nearBottom = contentHeight - geometry.visibleRect.maxY <= 8
        }
    }

    private func initialTimelineAnchor(_ timeline: some View, proxy: ScrollViewProxy) -> some View {
        let anchor: UnitPoint? = focusedMessageID == nil && !messages.isEmpty ? .bottom : nil
        return timeline
            .defaultScrollAnchor(anchor, for: .initialOffset)
            .onScrollPhaseChange { _, current, context in
                let wasScrolling = userIsScrolling
                userIsScrolling = current == .tracking || current == .interacting || current == .decelerating
                if wasScrolling, !userIsScrolling, current == .idle {
                    followsLatest = TimelineGeometry(context.geometry).nearBottom
                    followLatestIfAllowed(using: proxy)
                }
            }
            .onScrollGeometryChange(for: TimelineGeometry.self, of: { TimelineGeometry($0) }) { previous, current in
                guard focusedMessageID == nil, historyAnchor == nil else { return }
                if userIsScrolling || (previous.viewportHeight == current.viewportHeight && previous.contentHeight == current.contentHeight) {
                    followsLatest = current.nearBottom
                } else {
                    // A larger reply or a resized viewport does not change the user's pinning intent.
                    followLatestIfAllowed(using: proxy)
                }
            }
    }

    private func avatarStyle(for senderID: String) -> AvatarStyle {
        participants.first(where: { $0.id == senderID })?.avatarStyle ?? .graphite
    }

    private func canShareExcerpt(_ message: ChatMessage) -> Bool {
        conversation.kind == .direct && message.status == .sent && message.role != .system && message.event == nil && message.peachGiftID == nil
            && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && message.imageAttachmentIDs.isEmpty && message.audioAttachmentID == nil
            && message.fileAttachments.isEmpty
    }

    private func timelineSeparator(at index: Int) -> String? {
        ChatTimelineSeparator.resolve(
            date: messages[index].createdAt,
            previous: index > 0 ? messages[index - 1].createdAt : nil
        )?.displayText
    }

    private func followLatestIfAllowed(using proxy: ScrollViewProxy) {
        guard followsLatest, !userIsScrolling, historyAnchor == nil, focusedMessageID == nil,
              scenePhase == .active, !messages.isEmpty, !isTimelineCovered else { return }
        proxy.scrollTo("chat.timeline.bottom", anchor: .bottom)
    }

    private var isTimelineCovered: Bool {
        isShowingDetails || editingMessage != nil || isGiftPagePresented || excerptDraft != nil
            || viewingAttachmentID != nil || viewingFileAttachment != nil || deletingMessage != nil
            || regeneratingMessageID != nil || isConfirmingClear || isConfirmingConversationDelete
            || generationError != nil || voiceError != nil
    }

    private var deletingMessageBinding: Binding<Bool> {
        Binding(
            get: { deletingMessage != nil },
            set: { if !$0 { deletingMessage = nil } }
        )
    }

    private var generationErrorBinding: Binding<Bool> {
        Binding(
            get: { generationError != nil },
            set: { if !$0 { onClearError() } }
        )
    }

    private var voiceErrorBinding: Binding<Bool> {
        Binding(
            get: { voiceError != nil },
            set: { if !$0 { onClearVoiceError() } }
        )
    }

    private var imageViewerBinding: Binding<Bool> {
        Binding(
            get: { viewingAttachmentID != nil },
            set: { if !$0 { viewingAttachmentID = nil } }
        )
    }
}

struct ChatTopBar: View {
    let title: String
    let subtitle: String?
    let onBack: () -> Void
    let onDetails: (() -> Void)?
    let onVoiceCall: (() -> Void)?
    let voiceCallIsLocked: Bool

    init(
        title: String,
        subtitle: String?,
        onBack: @escaping () -> Void,
        onVoiceCall: (() -> Void)? = nil,
        voiceCallIsLocked: Bool = false,
        onDetails: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onBack = onBack
        self.onDetails = onDetails
        self.onVoiceCall = onVoiceCall
        self.voiceCallIsLocked = voiceCallIsLocked
    }

    var body: some View {
        HStack(spacing: 6) {
            EverlyIconButton(icon: "chevron.left", accessibilityLabel: "返回", action: onBack)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let onVoiceCall {
                EverlyIconButton(
                    icon: voiceCallIsLocked ? "lock" : "phone",
                    accessibilityLabel: "语音通话",
                    tint: EverlyTheme.blue,
                    action: onVoiceCall
                )
                .accessibilityIdentifier("chat.call.start")
            }
            if let onDetails {
                EverlyIconButton(
                    icon: "ellipsis",
                    accessibilityLabel: "会话详情",
                    tint: EverlyTheme.textSecondary,
                    action: onDetails
                )
                .accessibilityIdentifier("chat.details")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: EverlyMetrics.topBarHeight)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    let avatarStyle: AvatarStyle
    let canRetry: Bool
    let currentUserAvatarData: Data?
    let userAvatarFrame: AccountAppearance.AvatarFrame
    let onRetry: () -> Void
    let onOpenImage: (String) -> Void
    let onLoadImage: (String, Bool) async throws -> Data
    let onLoadFileThumbnail: (String) async -> Data?
    let documentProgress: [String: DocumentProcessingProgress]
    let onOpenFile: (ChatMessageFileAttachment) -> Void
    let onContinueOCR: ((String) -> Void)?
    let onRetryParse: ((String) -> Void)?
    let showsTranscription: Bool
    let textSize: DisplayPreferences.ChatTextSize
    let isPlayingAudio: Bool
    let onToggleAudioPlayback: (String) -> Void

    private var messageFont: Font {
        switch textSize {
        case .standard: .body
        case .large: .title3
        case .extraLarge: .title2
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.isCurrentUser { Spacer(minLength: 48) }

            if !message.isCurrentUser {
                EverlyAvatar(shortName: String(message.senderName.prefix(1)), style: avatarStyle, size: 32)
            }

            VStack(alignment: message.isCurrentUser ? .trailing : .leading, spacing: 4) {
                if !message.isCurrentUser {
                    Text(message.senderName)
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                }

                messageContent

                HStack(spacing: 4) {
                    Text(message.time)
                    if message.isCurrentUser {
                        Image(systemName: deliveryIcon)
                    }
                }
                .font(.caption2)
                .foregroundStyle(message.status == .failed ? EverlyTheme.destructive : EverlyTheme.textSecondary)
            }

            if message.isCurrentUser {
                UserAvatarView(
                    data: currentUserAvatarData,
                    shortName: String(message.senderName.prefix(1)),
                    size: 32,
                    avatarFrame: userAvatarFrame
                )
            }
            if !message.isCurrentUser { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }

    private var visibleTexts: [String] {
        if message.event != nil { return [] }
        if message.isCurrentUser, message.audioAttachmentID != nil, !showsTranscription { return [] }
        return message.bubbleTexts
    }

    private var hasSupportingContent: Bool {
        message.event != nil || message.peachGiftID != nil || !message.fileAttachments.isEmpty
            || !message.imageAttachmentIDs.isEmpty || message.audioAttachmentID != nil
    }

    private var messageContent: some View {
        let texts = visibleTexts
        let hasFirstBubble = !texts.isEmpty || hasSupportingContent
        return VStack(alignment: message.isCurrentUser ? .trailing : .leading, spacing: 6) {
            if hasFirstBubble {
                bubble(showsRibbon: true) {
                    supportingContent
                    if let first = texts.first {
                        sentence(first, index: 0)
                    }
                }
            }
            ForEach(Array(texts.dropFirst().enumerated()), id: \.offset) { offset, text in
                bubble(showsRibbon: false) {
                    sentence(text, index: offset + 1)
                }
            }
            if message.status == .sending, !message.isCurrentUser {
                EverlyProgressView()
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .modifier(ChatBubbleSurface(isCurrentUser: false, showsRibbon: false))
                    .accessibilityIdentifier("chat.reply.progress")
            }
            if message.status == .failed {
                bubble(showsRibbon: !hasFirstBubble) {
                    Text(message.errorMessage ?? AppLocalization.string(canRetry ? "回复生成失败，可重试。" : "回复生成失败。"))
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.destructive)
                    if canRetry, !message.isCurrentUser {
                        EverlyDrawnButton(role: .quiet, action: onRetry) {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 286, alignment: message.isCurrentUser ? .trailing : .leading)
    }

    private func bubble<Content: View>(
        showsRibbon: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .modifier(ChatBubbleSurface(isCurrentUser: message.isCurrentUser, showsRibbon: showsRibbon))
    }

    private func sentence(_ text: String, index: Int) -> some View {
        Text(text)
            .font(messageFont)
            .foregroundStyle(EverlyTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(index == 0 ? "chat.messageText.\(message.id)" : "chat.messageText.\(message.id).\(index)")
    }

    @ViewBuilder
    private var supportingContent: some View {
        if let giftID = message.peachGiftID {
            PeachGiftArtwork.image(for: giftID)
                .resizable()
                .scaledToFit()
                .frame(width: 132, height: 132)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
        if let event = message.event {
            ChatEventCard(event: event, title: message.text)
                .foregroundStyle(.white)
                .accessibilityIdentifier("chat.event.card.\(message.id)")
        }
        ForEach(message.fileAttachments) { attachment in
            ChatMessageFileCard(
                attachment: attachment,
                progress: documentProgress[attachment.id],
                onLoadThumbnail: onLoadFileThumbnail,
                onOpen: { onOpenFile(attachment) },
                onContinueOCR: onContinueOCR.map { action in { action(attachment.id) } },
                onRetryParse: onRetryParse.map { action in { action(attachment.id) } }
            )
        }
        if !message.imageAttachmentIDs.isEmpty {
            ChatMessageImageGrid(
                attachmentIDs: message.imageAttachmentIDs,
                onOpen: onOpenImage,
                onLoadImage: onLoadImage
            )
        }
        if let attachmentID = message.audioAttachmentID {
            EverlyDrawnButton(role: .quiet, action: {
                onToggleAudioPlayback(attachmentID)
            }) {
                HStack(spacing: 9) {
                    Image(systemName: isPlayingAudio ? "stop.fill" : "play.fill")
                        .font(.caption.weight(.bold))
                        .frame(width: 28, height: 28)
                        .background(
                            EverlyTheme.blue.opacity(0.16),
                            in: Circle()
                        )
                    Image(systemName: "waveform")
                        .font(.body.weight(.medium))
                    Text(isPlayingAudio ? "停止播放" : "播放语音")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 6)
                }
                .foregroundStyle(EverlyTheme.textPrimary)
            }
            .accessibilityIdentifier("chat.audio.\(attachmentID)")
        }
    }

    private var deliveryIcon: String {
        switch message.deliveryState {
        case .sending: "clock"
        case .sent: "checkmark"
        case .read: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }
}

private struct EditMessageSheet: View {
    let message: ChatMessage
    let onSave: (String) -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var text: String

    init(message: ChatMessage, onSave: @escaping (String) -> Void) {
        self.message = message
        self.onSave = onSave
        _text = State(initialValue: message.text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                EverlyTextEditor(text: $text, minHeight: 160)
                    .font(.body)
                Text("重发会删除这条消息之后的消息，相关记忆会失效。")
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
                Spacer()
            }
            .padding(EverlyMetrics.pagePadding)
            .everlyPageBackground()
            .dismissKeyboardOnTap()
            .navigationTitle("编辑并重发")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    EverlyButton(role: .quiet, action: { onSave(text) }) { Text("重发") }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }

    }
}
