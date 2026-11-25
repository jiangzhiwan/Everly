import EverlyKit
import SwiftUI

struct MomentsFeatureView: View {
    @Bindable var viewModel: AppShellViewModel
    let accountAppearance: AccountAppearance
    @State private var openedImage: OpenedMomentImage?
    @State private var authorID: String?
    @State private var kind: MomentKind?

    var body: some View {
        EverlyScreen(
            title: "动态",
            openSidebar: viewModel.presentSidebar,
            backgroundPalette: .mainPage,
            trailing: {
                EverlyIconButton(
                    icon: "square.and.pencil",
                    accessibilityLabel: "发布动态",
                    tint: EverlyTheme.blue,
                    action: { viewModel.present(.newMoment) }
                )
                .accessibilityIdentifier("moments.new")
            }
        ) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    let moments = viewModel.momentsFeature.timeline(authorID: authorID, kind: kind)
                    if viewModel.momentsFeature.loadState == .loading || viewModel.momentsFeature.loadState == .idle {
                        EverlyProgressView()
                            .padding(.top, 64)
                    } else if case .failed(let error) = viewModel.momentsFeature.loadState {
                        Text(error).foregroundStyle(EverlyTheme.textSecondary)
                        EverlyButton(role: .quiet, action: viewModel.reload) {
                            Label("重试", systemImage: "arrow.clockwise")
                        }
                    } else if moments.isEmpty {
                        if viewModel.moments.isEmpty {
                            EverlyEmptyState(title: "还没有动态", subtitle: "发布此刻，或等待角色分享近况", icon: "text.bubble")
                                .padding(.top, 64)
                        } else {
                            EverlyEmptyState(title: "没有符合条件的动态", subtitle: "可更改作者或类型筛选", icon: "line.3.horizontal.decrease")
                                .padding(.top, 32)
                        }
                    } else {
                        ForEach(moments) { moment in
                            MomentCard(
                                moment: moment,
                                currentUserAvatarData: viewModel.currentUserAvatarData,
                                accountAppearance: accountAppearance,
                                isLiked: viewModel.likedMomentIDs.contains(moment.id),
                                isBookmarked: viewModel.momentsFeature.bookmarkedMomentIDs.contains(moment.id),
                                isRetryingImage: viewModel.momentsFeature.retryingMomentID == moment.id,
                                canStartImageRetry: viewModel.momentsFeature.retryingMomentID == nil,
                                retryImage: { await viewModel.retryMomentImage(momentID: moment.id) },
                                toggleLike: { viewModel.toggleLike(momentID: moment.id) },
                                toggleBookmark: { viewModel.toggleMomentBookmark(momentID: moment.id) },
                                openImage: { openedImage = OpenedMomentImage(id: $0) },
                                loadImage: viewModel.momentImageData,
                                addComment: { text, commentID in
                                    await viewModel.addMomentComment(
                                        text,
                                        momentID: moment.id,
                                        replyingTo: commentID
                                    )
                                }
                            )
                        }
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnTap()
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !viewModel.moments.isEmpty {
                    filters
                        .padding(.horizontal, EverlyMetrics.pagePadding)
                        .padding(.vertical, 6)
                        .background(.regularMaterial)
                }
            }
        }
        .onChange(of: viewModel.momentsFeature.timelineAuthors.map(\.id)) { _, authors in
            if let authorID, !authors.contains(authorID) { self.authorID = nil }
        }
        .everlyDialog("无法生成动态图片", isPresented: imageRetryErrorPresented) {
            EverlyDialogAction("好", role: .cancel) {}
        } message: {
            Text(viewModel.momentsFeature.imageRetryError ?? "")
        }
        .fullScreenCover(item: $openedImage) { image in
            FullScreenChatImageView(
                attachmentID: image.id,
                onLoadImage: viewModel.momentImageData
            )
        }
    }

    private var imageRetryErrorPresented: Binding<Bool> {
        Binding {
            viewModel.momentsFeature.imageRetryError != nil
        } set: { isPresented in
            if !isPresented { viewModel.momentsFeature.clearImageRetryError() }
        }
    }

    private var filters: some View {
        let authors = viewModel.momentsFeature.timelineAuthors
        return ViewThatFits(in: .horizontal) {
            HStack {
                authorPicker(authors)
                kindPicker
            }
            VStack(alignment: .leading, spacing: 8) {
                authorPicker(authors)
                kindPicker
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func authorPicker(_ authors: [PersonSummary]) -> some View {
        EverlyDropdown(selection: $authorID, options: [nil] + authors.map { Optional($0.id) }) { id in
            authors.first { $0.id == id }?.name ?? AppLocalization.string("全部作者")
        }
        .accessibilityIdentifier("moments.filter.author")
    }

    private var kindPicker: some View {
        EverlyDropdown(selection: $kind, options: [nil] + MomentKind.allCases.map(Optional.some)) {
            $0?.localizedTitle ?? AppLocalization.string("全部类型")
        }
        .accessibilityIdentifier("moments.filter.kind")
    }
}

private struct OpenedMomentImage: Identifiable {
    let id: String
}

private struct MomentCard: View {
    let moment: MomentSummary
    let currentUserAvatarData: Data?
    let accountAppearance: AccountAppearance
    let isLiked: Bool
    let isBookmarked: Bool
    let isRetryingImage: Bool
    let canStartImageRetry: Bool
    let retryImage: () async -> Void
    let toggleLike: () -> Void
    let toggleBookmark: () -> Void
    let openImage: (String) -> Void
    let loadImage: (String, Bool) async throws -> Data
    let addComment: (String, String?) async -> Bool

    @State private var showsComments = false
    @State private var commentDraft = ""
    @State private var replyTarget: MomentCommentSummary?
    @State private var isSendingComment = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            authorHeader

            Text(moment.text)
                .font(.body)
                .foregroundStyle(EverlyTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            metadata

            if !moment.imageAttachmentIDs.isEmpty {
                ChatMessageImageGrid(
                    attachmentIDs: moment.imageAttachmentIDs,
                    onOpen: openImage,
                    onLoadImage: loadImage
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("moments.images.\(moment.id)")
            } else if isRetryingImage {
                EverlyProgressView("正在生成动态图片")
                    .accessibilityIdentifier("moments.imageProgress.\(moment.id)")
            } else if moment.canRetryImage {
                VStack(alignment: .leading, spacing: 4) {
                    Text("图片暂不可用，正文已发布。")
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                    EverlyButton(role: .quiet, action: { Task { await retryImage() } }) {
                        Label("重试图片", systemImage: "arrow.clockwise")
                    }
                    .disabled(!canStartImageRetry)
                    .accessibilityIdentifier("moments.retryImage.\(moment.id)")
                }
            }

            EverlyDivider()
            actionBar

            if showsComments {
                commentSection
            }
        }
        .padding(14)
        .everlySurface(tint: EverlyTheme.violet.opacity(0.17), radius: 13)
    }

    private var authorHeader: some View {
        HStack(spacing: 10) {
            if moment.isCurrentUserAuthor {
                UserAvatarView(
                    data: currentUserAvatarData,
                    shortName: moment.author.shortName,
                    size: 42,
                    avatarFrame: accountAppearance.avatarFrame
                )
            } else {
                EverlyAvatar(
                    shortName: moment.author.shortName,
                    style: moment.author.avatarStyle,
                    size: 42,
                    isOnline: moment.author.isOnline
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(moment.author.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(moment.isCurrentUserAuthor && accountAppearance.goldNickname
                                     ? EverlyKitTheme.goldThread : EverlyTheme.textPrimary)
                Text(moment.time)
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            Spacer()
            EverlyIconButton(icon: isBookmarked ? "bookmark.fill" : "bookmark", accessibilityLabel: isBookmarked ? "取消收藏" : "收藏", tint: isBookmarked ? EverlyTheme.blue : EverlyTheme.textSecondary, action: toggleBookmark)
            .accessibilityLabel(isBookmarked ? "取消收藏" : "收藏")
            .accessibilityIdentifier("moments.bookmark.\(moment.id)")
        }
    }

    @ViewBuilder
    private var metadata: some View {
        if moment.location != nil || moment.mood != nil || moment.isCurrentUserAuthor {
            HStack(spacing: 10) {
                if let location = moment.location {
                    Label(location, systemImage: "location.fill")
                }
                if let mood = moment.mood {
                    Label(AppLocalization.string(mood), systemImage: "face.smiling")
                }
                if moment.isCurrentUserAuthor {
                    Label(visibilityTitle, systemImage: visibilityIcon)
                        .accessibilityIdentifier("moments.audience.\(moment.id)")
                }
            }
            .font(.caption)
            .foregroundStyle(EverlyTheme.textSecondary)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 18) {
            EverlyPressable(action: toggleLike) {
                Label("\(displayedLikeCount)", systemImage: isLiked ? "heart.fill" : "heart")
                    .foregroundStyle(isLiked ? EverlyTheme.rose : EverlyTheme.textSecondary)
            }
            .accessibilityIdentifier("moments.like.\(moment.id)")

            EverlyPressable(action: {
                withAnimation(EverlyKitMotion.control) { showsComments.toggle() }
            }) {
                Label("\(moment.commentCount)", systemImage: "bubble.left")
            }
            .accessibilityLabel("评论")
            .accessibilityIdentifier("moments.comments.\(moment.id)")

            ShareLink(item: moment.text) {
                Image(systemName: "square.and.arrow.up")
                    .frame(width: EverlyMetrics.minimumTapSize, height: EverlyMetrics.minimumTapSize)
            }
            .accessibilityLabel("分享")
            .accessibilityIdentifier("moments.share.\(moment.id)")
            Spacer()
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(EverlyTheme.textSecondary)
        .buttonStyle(EverlyKitPressStyle())
    }

    private var commentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if moment.comments.isEmpty {
                Text("还没有评论")
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
            } else {
                ForEach(moment.comments) { comment in
                    if comment.isReply {
                        commentRow(comment)
                            .padding(.leading, 22)
                    } else {
                        EverlyPressable(action: { replyTarget = comment }) {
                            commentRow(comment)
                        }
                        .accessibilityLabel(AppLocalization.format("reply_to_format", comment.author.name))
                        .accessibilityIdentifier("moments.reply.\(comment.id)")
                    }
                }
            }

            if let replyTarget {
                HStack(spacing: 6) {
                    Text(AppLocalization.format("replying_to_format", replyTarget.author.name))
                        .lineLimit(1)
                    Spacer()
                    EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: "取消回复", tint: EverlyTheme.textSecondary) {
                        self.replyTarget = nil
                    }
                }
                .font(.caption)
                .foregroundStyle(EverlyTheme.textSecondary)
            }

            HStack(alignment: .bottom, spacing: 8) {
                EverlyTextField(placeholder: "写评论…", text: $commentDraft, axis: .vertical)
                    .accessibilityIdentifier("moments.commentField.\(moment.id)")

                EverlyIconButton(icon: isSendingComment ? "ellipsis.circle" : "arrow.up.circle.fill", accessibilityLabel: "发送", tint: EverlyTheme.blue, action: submitComment)
                .disabled(commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSendingComment)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("moments.commentSend.\(moment.id)")
            }
        }
        .padding(.top, 2)
    }

    private var displayedLikeCount: Int {
        let originalLiked = moment.likedByCurrentUser
        if isLiked == originalLiked { return moment.likeCount }
        return max(0, moment.likeCount + (isLiked ? 1 : -1))
    }

    private var visibilityTitle: String {
        switch moment.visibility {
        case .everyone: AppLocalization.string("所有关系")
        case .closeRelationships: AppLocalization.string("亲密关系")
        case .privateOnly: AppLocalization.string("仅自己")
        }
    }

    private var visibilityIcon: String {
        switch moment.visibility {
        case .everyone: "person.2"
        case .closeRelationships: "heart"
        case .privateOnly: "lock"
        }
    }

    private func submitComment() {
        let value = commentDraft
        let targetID = replyTarget?.id
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isSendingComment = true
        Task {
            defer { isSendingComment = false }
            if await addComment(value, targetID) {
                commentDraft = ""
                replyTarget = nil
            }
        }
    }

    private func commentRow(_ comment: MomentCommentSummary) -> some View {
        MomentCommentRow(
            comment: comment,
            currentUserAvatarData: currentUserAvatarData,
            accountAppearance: accountAppearance
        )
    }
}

private struct MomentCommentRow: View {
    let comment: MomentCommentSummary
    let currentUserAvatarData: Data?
    let accountAppearance: AccountAppearance

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if comment.isCurrentUserAuthor {
                UserAvatarView(
                    data: currentUserAvatarData,
                    shortName: comment.author.shortName,
                    size: 30,
                    avatarFrame: accountAppearance.avatarFrame
                )
            } else {
                EverlyAvatar(
                    shortName: comment.author.shortName,
                    style: comment.author.avatarStyle,
                    size: 30
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(comment.author.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(comment.isCurrentUserAuthor && accountAppearance.goldNickname
                                         ? EverlyKitTheme.goldThread : EverlyTheme.textPrimary)
                    if let target = comment.replyingToAuthorName {
                        Text(AppLocalization.format("comment_reply_target_format", target))
                            .font(.caption)
                            .foregroundStyle(EverlyTheme.textSecondary)
                    }
                }
                Text(comment.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(comment.time)
                    .font(.caption2)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .foregroundStyle(EverlyTheme.textPrimary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
