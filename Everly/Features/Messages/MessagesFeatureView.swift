import SwiftUI
import UniformTypeIdentifiers

private enum ConversationFilter: String, CaseIterable, Hashable, Identifiable {
    case all = "全部"
    case direct = "私聊"
    case group = "群聊"

    var id: Self { self }

    var title: String { AppLocalization.string(rawValue) }
}

private enum ConversationOrder: String, CaseIterable, Identifiable {
    case recent = "最近活动"
    case unreadFirst = "未读优先"

    var id: Self { self }
    var title: String { AppLocalization.string(rawValue) }
}

struct MessagesFeatureView: View {
    @Bindable var viewModel: AppShellViewModel
    let tier: SubscriptionTier
    let userAvatarFrame: AccountAppearance.AvatarFrame
    @Environment(\.everlyBackGestureProgress) private var backProgress
    @Environment(\.everlyBackGestureWidth) private var backWidth
    @State private var searchText = ""
    @State private var filter: ConversationFilter = .all
    @State private var order: ConversationOrder = .recent
    @State private var deletingConversation: ConversationSummary?

    @State private var giftRecipient: String?

    var body: some View {
        ZStack {
            messagesRoot
                .id("messages-root")
                .offset(x: rootOffset)
                .allowsHitTesting(viewModel.messagePath.isEmpty)
                .accessibilityHidden(!viewModel.messagePath.isEmpty)
                .zIndex(0)

            if let route = viewModel.messagePath.last,
               case .conversation(let conversationID) = route {
                if let conversation = viewModel.conversation(id: conversationID) {
                    let focus = viewModel.historyFocus.flatMap { $0.conversationID == conversationID ? $0 : nil }
                    let direct = directParticipant(for: conversation)
                    let growth = viewModel.relationshipsFeature.chatGrowth.flatMap {
                        $0.characterID == direct?.id ? $0 : nil
                    }
                    ChatView(
                        conversation: conversation,
                        participants: conversation.participantIDs.compactMap(viewModel.person),
                        relationshipLabel: relationshipLabel(for: conversation),
                        growthStageLabel: growth.map { DomainPresentationMapper.growthStageTitle($0.stage) },
                        relationshipAnniversary: growth?.anniversary,
                        sharedExperiences: growth?.experiences.filter { $0.source.conversationID == conversationID } ?? [],
                        availableParticipants: viewModel.people,
                        groupSettings: SubscriptionFeature.groupChat.isAvailable(to: tier)
                            ? viewModel.groupSettings(for: conversationID) : nil,
                        isGroupReadOnly: conversation.kind == .group && !SubscriptionFeature.groupChat.isAvailable(to: tier),
                        canStartVoiceCall: SubscriptionFeature.voiceCall.isAvailable(to: tier),
                        wallpaper: direct.map {
                            viewModel.characterAppearance.appearance(for: $0.id).visible(to: tier).wallpaper
                        } ?? .standard,
                        onOpenPlans: viewModel.openSubscriptionPlans,
                        messages: focus == nil ? viewModel.messages(for: conversationID) : viewModel.focusedMessages,
                        focusedMessageID: focus?.messageID,
                        onShowLatest: { viewModel.openConversation(id: conversationID) },
                        onOpenExperience: viewModel.openSearchMessage,
                        hasOlderHistory: viewModel.messagesFeature.hasOlderHistory(conversationID: conversationID),
                        onLoadOlderHistory: { viewModel.loadOlderHistory(conversationID: conversationID) },
                        isGenerating: viewModel.messagesFeature.isGenerating(conversationID: conversationID),
                        isHandlingDocument: viewModel.messagesFeature.isHandlingDocument(conversationID: conversationID),
                        generationError: viewModel.messagesFeature.generationError(conversationID: conversationID),
                        voiceError: viewModel.messagesFeature.voiceError(conversationID: conversationID),
                        recordingState: viewModel.messagesFeature.voiceRecordingState,
                        supportedDocumentTypes: viewModel.supportedDocumentTypes,
                        playingAudioAttachmentID: viewModel.messagesFeature.playingAudioAttachmentID,
                        showsTranscription: viewModel.profileFeature.settings.showsTranscription,
                        displayPreferences: viewModel.displaySettingsFeature.preferences,
                        currentUserAvatarData: viewModel.currentUserAvatarData,
                        userAvatarFrame: userAvatarFrame,
                        onBack: viewModel.popMessageRoute,
                        onOpenRelationship: direct.map { _ in
                            { viewModel.openChatRelationship(conversationID: conversationID) }
                        },
                        onStartVoiceCall: direct.map { _ in
                            SubscriptionFeature.voiceCall.isAvailable(to: tier)
                                ? { viewModel.startVoiceCall(conversationID: conversationID) }
                                : viewModel.openSubscriptionPlans
                        },
                        onSend: { text, images, forceImageGeneration in
                            await viewModel.sendMessage(
                                text,
                                images: images,
                                forceImageGeneration: forceImageGeneration,
                                to: conversationID
                            )
                        },
                        onOpenGifts: direct.map { person in { giftRecipient = person.id } },
                        isGiftPagePresented: giftRecipient != nil,
                        onSendEvent: { event, title, images in
                            try await viewModel.messagesFeature.sendChatEvent(
                                event, title: title, images: images, conversationID: conversationID,
                                user: viewModel.currentUser
                            )
                        },
                        onSendDocuments: { text, documents in
                            await viewModel.sendDocumentMessage(
                                text,
                                documents: documents,
                                to: conversationID
                            )
                        },
                        onPrepareDocument: viewModel.prepareDocument,
                        onPreparePhotos: viewModel.prepareSelectedPhotos,
                        onPrepareCapturedImage: viewModel.prepareCapturedImage,
                        onRequestCameraAccess: viewModel.requestCameraAccess,
                        onLoadImage: viewModel.chatImageData,
                        onLoadFileThumbnail: viewModel.documentThumbnailData,
                        onLoadFileURL: viewModel.documentFileURL,
                        documentProgress: viewModel.documentProgress,
                        onContinueOCR: { attachmentID in
                            viewModel.continueDocumentOCR(
                                attachmentID: attachmentID,
                                conversationID: conversationID
                            )
                        },
                        onRetryParse: { attachmentID in
                            viewModel.retryDocumentParse(
                                attachmentID: attachmentID,
                                conversationID: conversationID
                            )
                        },
                        onStartRecording: { await viewModel.startVoiceRecording(conversationID: conversationID) },
                        onCancelRecording: viewModel.cancelVoiceRecording,
                        onSendRecording: { await viewModel.sendVoiceRecording(to: conversationID) },
                        onToggleAudioPlayback: viewModel.toggleAudioPlayback,
                        onStop: { viewModel.stopGenerating(conversationID: conversationID) },
                        onRetry: { viewModel.retryMessage($0, conversationID: conversationID) },
                        onRegenerate: { viewModel.regenerateMessage($0, conversationID: conversationID) },
                        onCopy: viewModel.copyMessageText,
                        onSaveKeepsake: { messageID in
                            viewModel.saveChatKeepsake(.init(conversationID: conversationID, messageID: messageID))
                        },
                        onPrepareExcerpt: SubscriptionFeature.groupChat.isAvailable(to: tier) ? { messageID in
                            viewModel.prepareChatExcerpt(.init(conversationID: conversationID, messageID: messageID))
                        } : nil,
                        onPublishExcerpt: viewModel.publishChatExcerpt,
                        onEditAndResend: { messageID, text in
                            viewModel.editAndResendMessage(messageID, text: text, conversationID: conversationID)
                        },
                        onDeleteMessage: { viewModel.deleteMessage($0, conversationID: conversationID) },
                        onClearConversation: { viewModel.clearConversation(conversationID) },
                        onDeleteConversation: { viewModel.deleteConversation(conversationID) },
                        onTogglePin: { viewModel.toggleConversationPin(conversationID) },
                        onToggleVoiceReplies: {
                            viewModel.setConversationVoiceReplies($0, conversationID: conversationID)
                        },
                        onUpdateGroup: { viewModel.updateGroup($0, conversationID: conversationID) },
                        onUnsupported: viewModel.showUnsupportedFeature,
                        onClearError: { viewModel.clearGenerationError(conversationID: conversationID) },
                        onClearVoiceError: {
                            viewModel.messagesFeature.clearVoiceError(conversationID: conversationID)
                        }
                    )
                    .everlySecondaryPage(isPresented: Binding(
                        get: { giftRecipient != nil }, set: { if !$0 { giftRecipient = nil } }
                    )) {
                        if let recipient = giftRecipient {
                            PeachGiftView(store: viewModel.accountSession, recipientID: recipient) { gift in
                                try await viewModel.accountSession.sendPeachGift(recipient, item: gift.id) { operation in
                                    try viewModel.messagesFeature.sendMessage(
                                        AppLocalization.format("送出礼物：%@ · %@", AppLocalization.string(gift.name), AppLocalization.string(gift.note)),
                                        conversationID: conversationID, user: viewModel.currentUser, stableMessageID: operation.uuidString, peachGiftID: gift.id
                                    )
                                }
                            }
                        }
                    }
                    .id(route)
                    .offset(x: destinationOffset)
                    .transition(EverlyNavigationTransition.secondaryPage)
                    .zIndex(1)
                } else {
                    MissingConversationView(onBack: viewModel.popMessageRoute)
                        .id(route)
                        .offset(x: destinationOffset)
                        .transition(EverlyNavigationTransition.secondaryPage)
                        .zIndex(1)
                }
            }
        }
        .everlyDialog(
            "删除会话？",
            isPresented: deletingConversationBinding
        ) {
            EverlyDialogAction("删除会话", role: .destructive) {
                if let conversation = deletingConversation {
                    viewModel.deleteConversation(conversation.id)
                }
                deletingConversation = nil
            }
            EverlyDialogAction("取消", role: .cancel) { deletingConversation = nil }
        } message: {
            Text("会话和其中的消息会从本机删除，相关记忆会失效。")
        }
    }

    private var rootOffset: CGFloat {
        if backProgress > 0 {
            return -EverlyNavigationTransition.parallaxDistance * (1 - backProgress)
        }
        return viewModel.messagePath.isEmpty ? 0 : -EverlyNavigationTransition.parallaxDistance
    }

    private var destinationOffset: CGFloat {
        backProgress > 0 ? backProgress * backWidth : 0
    }

    private var messagesRoot: some View {
        EverlyScreen(
            title: "聊天",
            openSidebar: viewModel.presentSidebar,
            backgroundPalette: .mainPage,
            trailing: {
                HStack(spacing: 8) {
                    EverlyIconButton(
                        icon: "magnifyingglass",
                        accessibilityLabel: AppLocalization.string("搜索聊天内容"),
                        tint: EverlyTheme.blue,
                        action: { viewModel.present(.visibleContentSearch) }
                    )
                    .accessibilityIdentifier("messages.contentSearch")
                    EverlyIconButton(
                        icon: "square.and.pencil",
                        accessibilityLabel: "新建会话",
                        tint: EverlyTheme.blue,
                        action: { viewModel.present(.newConversation) }
                    )
                    .accessibilityIdentifier("messages.new")
                }
            }
        ) {
            messagesContent
        }
    }

    private var messagesContent: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                EverlySearchField(text: $searchText, placeholder: "搜索会话")

                EverlySegmentedControl(
                    selection: $filter,
                    items: ConversationFilter.allCases,
                    title: { $0.title },
                    accessibilityIdentifier: "messages.filter"
                )

                if !viewModel.conversations.isEmpty {
                    HStack {
                        Spacer()
                        EverlyActionMenu(
                            labelIcon: "arrow.up.arrow.down",
                            label: order.title,
                            accessibilityLabel: "会话排序",
                            actions: ConversationOrder.allCases.map { option in
                                EverlyActionMenu.Action(
                                    id: option.title,
                                    title: option.title
                                ) {
                                    withAnimation(EverlyKitMotion.selection) { order = option }
                                }
                            }
                        )
                        .accessibilityIdentifier("messages.order")
                    }
                }

                if viewModel.conversations.isEmpty {
                    EverlyEmptyState(title: "还没有会话", subtitle: "创建或导入角色后，从这里开始聊天", icon: "bubble.left.and.bubble.right")
                        .padding(.top, 36)
                    if viewModel.people.isEmpty {
                        EverlyButton(role: .prominent, action: viewModel.showCharacterLibrary) {
                            Label("前往我的角色", systemImage: "person.badge.plus")
                        }
                        .accessibilityIdentifier("messages.characterLibrary")
                    }
                } else if filteredConversations.isEmpty {
                    EverlyEmptyState(title: "没有找到会话", subtitle: "试试其他关键词或会话类型", icon: "message.badge")
                        .padding(.top, 36)
                } else {
                    ForEach(filteredConversations) { conversation in
                        EverlyPressable(action: {
                            viewModel.openConversation(id: conversation.id)
                        }) {
                            ConversationRow(
                                conversation: conversation,
                                characterStatus: directParticipant(for: conversation).map {
                                    viewModel.lifeActivityTitles[$0.id] ?? $0.status
                                },
                                relationshipLabel: relationshipLabel(for: conversation)
                            )
                        }
                        .contextMenu {
                            Button {
                                viewModel.toggleConversationPin(conversation.id)
                            } label: {
                                Label(
                                    AppLocalization.string(conversation.isPinned ? "取消置顶" : "置顶"),
                                    systemImage: "pin"
                                )
                            }
                            Button(action: viewModel.showUnsupportedFeature) {
                                Label("消息免打扰", systemImage: "bell.slash")
                            }
                            Divider()
                            Button(role: .destructive) {
                                deletingConversation = conversation
                            } label: {
                                Label("删除会话", systemImage: "trash")
                            }
                        }
                        .accessibilityIdentifier("conversation.\(conversation.id)")
                    }
                }
            }
            .padding(EverlyMetrics.pagePadding)
            .padding(.bottom, EverlyMetrics.scrollBottomPadding)
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnTap()
        .scrollIndicators(.hidden)
    }

    private var filteredConversations: [ConversationSummary] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = viewModel.conversations.filter { conversation in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .direct: matchesFilter = conversation.kind == .direct
            case .group: matchesFilter = conversation.kind == .group
            }
            let matchesSearch = keyword.isEmpty
                || conversation.title.localizedCaseInsensitiveContains(keyword)
                || conversation.preview.localizedCaseInsensitiveContains(keyword)
            return matchesFilter && matchesSearch
        }
        guard order == .unreadFirst else { return matching }
        // Keep pinned conversations first and retain the existing recency order within each section.
        return matching.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.unreadCount > 0 && rhs.unreadCount == 0
        }
    }

    private func directParticipant(for conversation: ConversationSummary) -> PersonSummary? {
        guard conversation.kind == .direct, let id = conversation.participantIDs.first else { return nil }
        return viewModel.person(id: id)
    }

    private func relationshipLabel(for conversation: ConversationSummary) -> String? {
        guard conversation.kind == .direct, let id = conversation.participantIDs.first else { return nil }
        return viewModel.relationshipsFeature.chatRelationshipLabel(characterID: id)
    }

    private var deletingConversationBinding: Binding<Bool> {
        Binding(
            get: { deletingConversation != nil },
            set: { if !$0 { deletingConversation = nil } }
        )
    }

}

/// Re-renders its content once a minute so relative timestamps like
/// 「1分钟后」 stay current without waiting for a data change.
private struct MinuteRefreshing<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(context.date)
        }
    }
}

private struct ConversationRow: View {
    let conversation: ConversationSummary
    let characterStatus: String?
    let relationshipLabel: String?

    /// `ConversationSummary.time` is captured when the summary is built; the
    /// minute ticker re-renders this row, so re-derive the label from the
    /// summary's activity date to keep 「刚刚／N分钟前」 moving.
    static func refreshedTime(_ conversation: ConversationSummary, now: Date) -> String {
        DomainPresentationMapper.relativeTime(conversation.activityDate, relativeTo: now)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .topTrailing) {
                EverlyAvatar(
                    shortName: conversation.kind == .group
                        ? AppLocalization.string("群")
                        : String(conversation.title.prefix(1)),
                    style: conversation.avatarStyle,
                    size: 52
                )
                if conversation.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(EverlyTheme.blue, in: Circle())
                        .offset(x: 2, y: -2)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                        .lineLimit(1)
                    if conversation.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(EverlyTheme.textSecondary)
                            .accessibilityLabel("消息免打扰")
                    }
                    Spacer(minLength: 8)
                    MinuteRefreshing { now in
                        Text(Self.refreshedTime(conversation, now: now))
                            .font(.caption)
                            .foregroundStyle(EverlyTheme.textSecondary)
                    }
                }

                HStack {
                    Text(conversation.preview)
                        .font(.subheadline)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if conversation.unreadCount > 0 {
                        EverlyUnreadBadge(count: conversation.unreadCount)
                    }
                }
                if let detail = conversationMetadata(status: characterStatus, relationship: relationshipLabel) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
        .frame(minHeight: 76)
        .everlySurface()
        .contentShape(Rectangle())
    }
}

func conversationMetadata(status: String?, relationship: String?, growthStage: String? = nil) -> String? {
    let parts = [relationship, growthStage, status].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private struct MissingConversationView: View {
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ChatTopBar(title: "会话", subtitle: nil, onBack: onBack)
            EverlyEmptyState(title: "会话不存在", subtitle: "它可能已被移除", icon: "message.badge.filled.fill")
                .frame(maxHeight: .infinity)
        }
        .everlyPageBackground()
        .toolbar(.hidden, for: .navigationBar)
    }
}
