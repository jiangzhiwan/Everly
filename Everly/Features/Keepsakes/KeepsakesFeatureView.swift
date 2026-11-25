import SwiftUI

struct KeepsakesFeatureView: View {
    @Bindable var viewModel: AppShellViewModel
    @State private var category: KeepsakesTimelineItem.Category?
    @State private var mode = DisplayMode.timeline
    @State private var detailID: String?
    @State private var openPhoto: OpenPhoto?

    private enum DisplayMode: CaseIterable, Hashable {
        case timeline, album

        var title: String {
            AppLocalization.string(self == .timeline ? "回忆时间轴" : "纪念册")
        }
    }

    private struct OpenPhoto: Identifiable {
        let id: String
        let isChat: Bool
    }

    private var allItems: [KeepsakesTimelineItem] {
        viewModel.keepsakesFeature.timeline(
            moments: viewModel.momentsFeature.savedMoments
        )
    }

    var body: some View {
        EverlyScreen(title: "珍藏", openSidebar: viewModel.presentSidebar, backgroundPalette: .mainPage) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if case .failed(let error) = viewModel.keepsakesFeature.loadState {
                        Text(error).foregroundStyle(EverlyTheme.textSecondary)
                        Button("重试", action: viewModel.keepsakesFeature.load)
                    }
                    if case .failed(let error) = viewModel.momentsFeature.loadState {
                        Text(error).foregroundStyle(EverlyTheme.textSecondary)
                        Button("重试", action: viewModel.reload)
                    }
                    if allItems.isEmpty {
                        EverlyEmptyState(
                            title: "还没有珍藏", subtitle: "收藏聊天内容或动态后，可在这里重温。", icon: "bookmark"
                        )
                        EverlyButton(role: .prominent, action: { viewModel.select(.moments) }) {
                            Label("浏览动态", systemImage: "text.bubble")
                        }
                        .accessibilityIdentifier("keepsakes.browseMoments")
                    } else {
                        controls
                        let items = allItems.filter { $0.matches(category) && (mode == .timeline || !$0.images.isEmpty) }
                        if items.isEmpty {
                            EverlyEmptyState(
                                title: "没有符合条件的珍藏", subtitle: "切换视图或更改类型筛选", icon: "photo.on.rectangle"
                            )
                        } else {
                            ForEach(items) { item in
                                card(item)
                            }
                        }
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
        }
        .task { viewModel.keepsakesFeature.load() }
        .everlySecondaryPage(isPresented: detailPresented) {
            if let detail = allItems.first(where: { $0.id == detailID }) {
                SettingsPage(title: "珍藏详情", onBack: { detailID = nil }) {
                    card(detail, isDetail: true)
                }
                .fullScreenCover(item: $openPhoto, content: gallery)
            }
        }
        .fullScreenCover(item: timelinePhoto, content: gallery)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            EverlySegmentedControl(
                selection: $mode,
                items: DisplayMode.allCases,
                title: { $0.title },
                accessibilityIdentifier: "keepsakes.mode"
            )
            EverlyDropdown(selection: $category, options: [nil] + KeepsakesTimelineItem.Category.allCases.map(Optional.some)) {
                $0?.title ?? AppLocalization.string("全部类型")
            }
            .accessibilityIdentifier("keepsakes.filter")
        }
    }

    private var detailPresented: Binding<Bool> {
        Binding {
            detailID != nil && allItems.contains { $0.id == detailID }
        } set: { isPresented in
            if !isPresented { detailID = nil }
        }
    }

    private var timelinePhoto: Binding<OpenPhoto?> {
        Binding {
            detailID == nil ? openPhoto : nil
        } set: { photo in
            if detailID == nil { openPhoto = photo }
        }
    }

    private func gallery(_ photo: OpenPhoto) -> some View {
        FullScreenChatImageView(
            attachmentID: photo.id, onLoadImage: photo.isChat ? viewModel.chatImageData : viewModel.momentImageData
        )
    }

    private func card(_ item: KeepsakesTimelineItem, isDetail: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(.headline)
                .padding(.trailing, 27)
            if item.event == nil, item.date != .distantPast {
                Text(item.date, format: .dateTime.year().month().day())
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            if let relationshipLabel = item.relationshipLabel {
                Text(relationshipLabel).font(.subheadline.weight(.semibold))
            }
            if let event = item.event {
                ChatEventCard(event: event, title: item.text)
            } else if !item.text.isEmpty {
                Text(item.text).lineLimit(isDetail ? nil : 4)
            }
            if !item.images.isEmpty {
                ChatMessageImageGrid(
                    attachmentIDs: item.images,
                    onOpen: { openPhoto = OpenPhoto(id: $0, isChat: item.isChat) },
                    onLoadImage: item.isChat ? viewModel.chatImageData : viewModel.momentImageData
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { actions(for: item, isDetail: isDetail) }
                VStack(alignment: .leading) { actions(for: item, isDetail: isDetail) }
            }
            .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .everlySurface(tint: EverlyTheme.violet.opacity(0.18), radius: 15)
        .overlay(alignment: .topTrailing) {
            EverlyFloralCorner()
                .frame(width: 28, height: 28)
                .padding(8)
        }
    }

    @ViewBuilder
    private func actions(for item: KeepsakesTimelineItem, isDetail: Bool) -> some View {
        if !isDetail {
            Button("查看详情") { detailID = item.id }
                .accessibilityIdentifier("keepsakes.detail.\(item.id)")
        }
        switch item {
        case .chat(let chat, _):
            Button("定位原消息") {
                detailID = nil
                viewModel.openSearchMessage(chat.source)
            }
            .accessibilityIdentifier("keepsakes.chat.open.\(chat.id)")
            Button("取消收藏") {
                detailID = nil
                viewModel.removeChatKeepsake(chat.source)
            }
            .accessibilityIdentifier("keepsakes.chat.remove.\(chat.id)")
        case .experience(_, let experience):
            Button("定位原消息") {
                detailID = nil
                viewModel.openSearchMessage(experience.source)
            }
            .accessibilityIdentifier("keepsakes.experience.open.\(experience.id)")
        case .anniversary:
            EmptyView()
        case .moment(let moment):
            Button("取消收藏") {
                detailID = nil
                viewModel.toggleMomentBookmark(momentID: moment.id)
            }
            .accessibilityIdentifier("moments.bookmark.\(moment.id)")
        }
    }
}
