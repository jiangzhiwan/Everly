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
    let onBack: () -> Void
    let onOpenRelationship: (() -> Void)?
    let onStartVoiceCall: (() -> Void)?
    let onSend: (String, [PendingChatImage], Bool) async -> Bool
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
    let onPrepareExcerpt: (String) -> ChatExcerptDraft?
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
            if focusedMessageID == nil {
                ChatComposerView(
                    isGenerating: isGenerating,
                    isHandlingDocument: isHandlingDocument,
                    recordingState: recordingState,
                    supportedDocumentTypes: supportedDocumentTypes,
                    onSend: onSend,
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
        .everlyPageBackground(usesArtwork: displayPreferences.chatBackground == .artwork)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $editingMessage) { message in
            EditMessageSheet(message: message) { text in
                onEditAndResend(message.id, text)
                editingMessage = nil
            }
        }
        .sheet(item: $excerptDraft) { draft in
            ChatExcerptSheet(draft: draft) { destination, text in
                try onPublishExcerpt(draft, destination, text)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { excerptDraft = nil }
        }
        .sheet(item: $viewingFileAttachment) { attachment in
            DocumentPreviewSheet(
                filename: attachment.filename,
                loadURL: { await onLoadFileURL(attachment.id) },
                onClose: { viewingFileAttachment = nil }
            )
        }
        .sheet(isPresented: $isShowingDetails) {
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
        .confirmationDialog(
            "删除这条消息？",
            isPresented: deletingMessageBinding,
            titleVisibility: .visible
        ) {
            Button("删除消息", role: .destructive) {
                if let message = deletingMessage {
                    onDeleteMessage(message.id)
                }
                deletingMessage = nil
            }
            Button("取消", role: .cancel) { deletingMessage = nil }
        } message: {
            Text("这条消息会从本机删除，相关记忆会失效。")
        }
        .alert(
            "重新生成这条回复？",
            isPresented: Binding(
                get: { regeneratingMessageID != nil },
                set: { if !$0 { regeneratingMessageID = nil } }
            ),
            presenting: regeneratingMessageID
        ) { messageID in
            Button("重新生成", role: .destructive) {
                onRegenerate(messageID)
            }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("这条回复及之后的消息会被移除，相关记忆会失效。")
        }
        .confirmationDialog("清空会话？", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("清空全部消息", role: .destructive, action: onClearConversation)
            Button("取消", role: .cancel) { }
        } message: {
            Text("此会话的全部消息会从本机删除，相关记忆会失效。")
        }
        .confirmationDialog(
            "删除会话？",
            isPresented: $isConfirmingConversationDelete,
            titleVisibility: .visible
        ) {
            Button("删除会话", role: .destructive, action: onDeleteConversation)
            Button("取消", role: .cancel) { }
        } message: {
            Text("会话和其中的消息会从本机删除，相关记忆会失效。")
        }
        .alert("回复失败", isPresented: generationErrorBinding) {
            Button("好", action: onClearError)
        } message: {
            Text(generationError ?? AppLocalization.string("请稍后重试。"))
        }
        .alert("语音操作失败", isPresented: voiceErrorBinding) {
            Button("好", action: onClearVoiceError)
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
                        .buttonStyle(.plain)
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
            .buttonStyle(.plain)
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
                                .buttonStyle(.plain)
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
                            if let day = timelineDay(at: index) {
                                Text(day.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(EverlyTheme.textSecondary)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            MessageBubble(
                                message: message,
                                avatarStyle: avatarStyle(for: message.senderID),
                                currentUserAvatarData: currentUserAvatarData,
                                onRetry: { onRetry(message.id) },
                                onOpenImage: { viewingAttachmentID = $0 },
                                onLoadImage: onLoadImage,
                                onLoadFileThumbnail: onLoadFileThumbnail,
                                documentProgress: documentProgress,
                                onOpenFile: { viewingFileAttachment = $0 },
                                onContinueOCR: focusedMessageID == nil ? onContinueOCR : nil,
                                onRetryParse: focusedMessageID == nil ? onRetryParse : nil,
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
                                    if canShareExcerpt(message) {
                                        Button {
                                            excerptDraft = onPrepareExcerpt(message.id)
                                        } label: {
                                            Label("转发文字摘录", systemImage: "arrowshape.turn.up.right")
                                        }
                                        .accessibilityIdentifier("chat.excerpt.open")
                                    }
                                    if message.isCurrentUser, message.event == nil {
                                        Button {
                                            editingMessage = message
                                        } label: {
                                            Label("编辑并重发", systemImage: "pencil")
                                        }
                                    } else if !message.isCurrentUser, message.status == .sent {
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
                }
                .padding(.horizontal, EverlyMetrics.pagePadding)
                .padding(.vertical, 14)
            })
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnTap()
            .scrollIndicators(.hidden)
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
            .onChange(of: messages.last) { _, _ in
                if historyAnchor == nil, focusedMessageID == nil { scrollToLatest(using: proxy) }
            }
        }
        // The history window and the latest page have independent scroll positions.
        .id(focusedMessageID)
    }

    @ViewBuilder
    private func initialTimelineAnchor(_ timeline: some View) -> some View {
        let anchor: UnitPoint? = focusedMessageID == nil && !messages.isEmpty ? .bottom : nil
        if #available(iOS 18, *) {
            timeline.defaultScrollAnchor(anchor, for: .initialOffset)
        } else {
            timeline.defaultScrollAnchor(anchor)
        }
    }

    private func avatarStyle(for senderID: String) -> AvatarStyle {
        participants.first(where: { $0.id == senderID })?.avatarStyle ?? .graphite
    }

    private func canShareExcerpt(_ message: ChatMessage) -> Bool {
        conversation.kind == .direct && message.status == .sent && message.role != .system && message.event == nil
            && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && message.imageAttachmentIDs.isEmpty && message.audioAttachmentID == nil
            && message.fileAttachments.isEmpty
    }

    private func timelineDay(at index: Int) -> Date? {
        guard let date = messages[index].createdAt else { return nil }
        if index > 0,
           let previous = messages[index - 1].createdAt,
           Calendar.autoupdatingCurrent.isDate(date, inSameDayAs: previous) {
            return nil
        }
        return date
    }

    private func scrollToLatest(using proxy: ScrollViewProxy) {
        guard let latestID = messages.last?.id else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(latestID, anchor: .bottom)
        }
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

    init(
        title: String,
        subtitle: String?,
        onBack: @escaping () -> Void,
        onVoiceCall: (() -> Void)? = nil,
        onDetails: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onBack = onBack
        self.onDetails = onDetails
        self.onVoiceCall = onVoiceCall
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
                    icon: "phone",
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
    let currentUserAvatarData: Data?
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
                    size: 32
                )
            }
            if !message.isCurrentUser { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var messageContent: some View {
        if message.status == .sending, message.text.isEmpty {
            EverlyProgressView()
                .padding(.horizontal, 16)
                .frame(height: 42)
                .background(EverlyTheme.surface, in: RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 8) {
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
                                    (message.isCurrentUser ? Color.white : EverlyTheme.blue).opacity(0.16),
                                    in: Circle()
                                )
                            Image(systemName: "waveform")
                                .font(.body.weight(.medium))
                            Text(isPlayingAudio ? "停止播放" : "播放语音")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 6)
                        }
                        .foregroundStyle(message.isCurrentUser ? Color.white : EverlyTheme.blue)
                    }
                    .accessibilityIdentifier("chat.audio.\(attachmentID)")
                }
                if message.event == nil, shouldShowText {
                    Text(message.text)
                        .font(messageFont)
                        .foregroundStyle(message.isCurrentUser ? Color.white : EverlyTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("chat.messageText.\(message.id)")
                }
                if message.status == .failed {
                    Text(message.errorMessage ?? AppLocalization.string("回复生成失败，可重试。"))
                        .font(.caption)
                        .foregroundStyle(message.isCurrentUser ? Color.white.opacity(0.86) : EverlyTheme.destructive)
                    if !message.isCurrentUser {
                        EverlyDrawnButton(role: .quiet, action: onRetry) {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                message.isCurrentUser ? EverlyTheme.blue : EverlyTheme.surface,
                in: RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous)
            )
            .overlay {
                if !message.isCurrentUser {
                    RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous)
                        .stroke(
                            message.status == .failed
                                ? EverlyTheme.destructive.opacity(0.45)
                                : EverlyTheme.border.opacity(0.72),
                            lineWidth: 0.7
                        )
                }
            }
            .frame(maxWidth: 286, alignment: message.isCurrentUser ? .trailing : .leading)
        }
    }

    private var shouldShowText: Bool {
        guard message.audioAttachmentID != nil, message.isCurrentUser else {
            return !message.text.isEmpty
        }
        return showsTranscription && !(message.transcript ?? message.text).isEmpty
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

    @Environment(\.dismiss) private var dismiss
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
        .presentationDetents([.medium])
    }
}
