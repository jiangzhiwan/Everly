import SwiftUI

struct VisibleContentSearchSheet: View {
    let viewModel: VisibleContentSearchViewModel
    let openConversation: (ConversationHistoryFocus) -> Void
    let openKeepsakes: () -> Void
    let loadFile: (String) async -> URL?
    let loadImage: (String, Bool) async throws -> Data

    @Environment(\.everlyClosePage) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var category: VisibleContentKind?
    @State private var field: VisibleSearchField = .all
    @State private var mode: VisibleSearchMode = .keyword
    @State private var filterDay = false
    @State private var day = Date.now
    @State private var request: Request?
    @State private var selection: VisibleContent?
    @State private var unavailable = false

    private struct Request: Hashable {
        let id = UUID()
        let query: VisibleSearchQuery
        let cursor: VisibleSearchCursor
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("关闭") }
                Text("搜索聊天内容")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .frame(minHeight: EverlyMetrics.topBarHeight)

            ScrollView {
                VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                    criteriaCard
                    resultCard
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .everlySecondaryPage(item: $selection) { item in
                VisibleSearchDetail(
                    item: item,
                    openSource: { openSource(item.id) },
                    loadFile: { await authorizedFile(item.id) },
                    loadImage: { _, thumbnail in try await authorizedImage(item.id, thumbnail: thumbnail) }
                )
            }
            .everlyDialog("搜索结果已失效", isPresented: $unavailable) {
                EverlyDialogAction("好", role: .cancel) { }
            }
        }
        .background {
            EverlyBackground().ignoresSafeArea()
        }
        .task(id: request) {
            guard let request, scenePhase == .active else { return }
            await viewModel.search(query: request.query, after: request.cursor)
        }
        .onDisappear { viewModel.reset() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                request = nil
                selection = nil
                viewModel.reset()
            }
        }
    }

    private var criteriaCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            EverlyTextField(
                placeholder: AppLocalization.string("输入搜索词"),
                text: $text,
                submitLabel: .search,
                onSubmit: startSearch
            )
            .accessibilityIdentifier("visibleSearch.query")
            EverlyDropdown(selection: $category, options: [nil] + VisibleContentKind.allCases.map(Optional.some)) {
                $0?.label ?? AppLocalization.string("全部")
            }
            .accessibilityIdentifier("visibleSearch.kind")
            EverlyDropdown(selection: $field, options: VisibleSearchField.allCases) { $0.label }
                .accessibilityIdentifier("visibleSearch.field")
            EverlyDropdown(selection: $mode, options: VisibleSearchMode.allCases) { mode in
                mode == .semantic
                    ? AppLocalization.string("语义搜索")
                    : AppLocalization.string("关键词")
            }
            .accessibilityIdentifier("visibleSearch.mode")
            EverlyToggle(AppLocalization.string("按日期筛选"), isOn: $filterDay)
            if filterDay {
                EverlyDateField(AppLocalization.string("日期"), selection: $day)
            }
            EverlyButton(action: startSearch) {
                Label(AppLocalization.string("搜索"), systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("visibleSearch.submit")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .everlySurface()
    }

    @ViewBuilder
    private var resultCard: some View {
        switch viewModel.state {
        case .idle:
            EmptyView()
        case .loading:
            HStack {
                Spacer()
                EverlyProgressView()
                Spacer()
            }
            .padding(.vertical, 24)
        case .failed:
            VStack(alignment: .leading, spacing: 12) {
                Text("搜索失败，请重试。")
                    .foregroundStyle(EverlyTheme.textSecondary)
                EverlyButton(role: .quiet) {
                    guard let request else { return }
                    self.request = Request(query: request.query, cursor: request.cursor)
                } label: {
                    Label(AppLocalization.string("重试"), systemImage: "arrow.clockwise")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .everlySurface()
        case .loaded(let page):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(page.items) { item in
                    EverlyPressable(action: { select(item.id) }) {
                        VisibleSearchResultRow(item: item)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                    }
                    .accessibilityIdentifier(item.id.accessibilityIdentifier)
                }
                if page.items.isEmpty {
                    Text(page.next.hasMore ? "这批记录中没有结果" : "没有更多搜索结果")
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
                if page.keywordFallback != .none {
                    let notice: LocalizedStringKey = page.keywordFallback == .partial
                        ? "部分结果按关键词匹配。"
                        : "当前内容无法进行语义搜索，已改用关键词。"
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                if page.next.hasMore {
                    EverlyButton(role: .quiet) {
                        guard let request else { return }
                        self.request = Request(query: request.query, cursor: page.next)
                    } label: {
                        Text("继续搜索较早记录")
                    }
                    .accessibilityIdentifier("visibleSearch.more")
                }
                if let request, request.cursor != .start {
                    EverlyButton(role: .quiet) {
                        self.request = Request(query: request.query, cursor: .start)
                    } label: {
                        Text("返回第一批结果")
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .everlySurface()
        }
    }

    private func startSearch() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        let interval = filterDay ? Calendar.autoupdatingCurrent.dateInterval(of: .day, for: day) : nil
        let query = VisibleSearchQuery(text: text, mode: mode, kind: category, field: field, day: interval)
        request = Request(query: query, cursor: .start)
    }

    private func select(_ id: VisibleContentID) {
        do {
            guard let current = try viewModel.content(id: id) else {
                unavailable = true
                return
            }
            selection = current
        } catch {
            unavailable = true
        }
    }

    private func openSource(_ id: VisibleContentID) {
        guard (try? viewModel.content(id: id)) != nil else {
            selection = nil
            unavailable = true
            return
        }
        selection = nil
        switch id {
        case .message(let conversationID, let messageID), .attachment(let conversationID, let messageID, _):
            openConversation(ConversationHistoryFocus(conversationID: conversationID, messageID: messageID))
        case .savedMoment:
            openKeepsakes()
        }
    }

    private func authorizedFile(_ id: VisibleContentID) async -> URL? {
        guard case .attachment(_, _, let attachmentID) = id,
              (try? viewModel.content(id: id))?.kind == .file else { return nil }
        let url = await loadFile(attachmentID)
        guard !Task.isCancelled, (try? viewModel.content(id: id))?.kind == .file else { return nil }
        return url
    }

    private func authorizedImage(_ id: VisibleContentID, thumbnail: Bool) async throws -> Data {
        guard case .attachment(_, _, let attachmentID) = id,
              try viewModel.content(id: id)?.kind == .image else { throw EverlyError.itemNotFound }
        let data = try await loadImage(attachmentID, thumbnail)
        try Task.checkCancellation()
        guard try viewModel.content(id: id)?.kind == .image else { throw EverlyError.itemNotFound }
        return data
    }
}

private struct VisibleSearchResultRow: View {
    let item: VisibleContent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.text.isEmpty ? item.kind.label : item.text)
                    .lineLimit(2)
                if !item.title.isEmpty { Text(item.title).font(.caption).foregroundStyle(.secondary) }
                Text(item.date, style: .date).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: item.kind.icon)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct VisibleSearchDetail: View {
    let item: VisibleContent
    let openSource: () -> Void
    let loadFile: () async -> URL?
    let loadImage: (String, Bool) async throws -> Data

    @Environment(\.everlyClosePage) private var dismiss
    @State private var showingFile = false
    @State private var showingImage = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !item.author.isEmpty { Text(item.author).font(.headline) }
                    Text(item.date, style: .date).foregroundStyle(.secondary)
                    if let eventKind = item.eventKind {
                        Label(eventKind.title, systemImage: eventKind.icon)
                    }
                    if !item.text.isEmpty { Text(item.text).textSelection(.enabled) }
                    if let city = item.city { Label(city, systemImage: "mappin") }
                    if let mood = item.mood { Label(mood, systemImage: "face.smiling") }
                    if item.kind == .file {
                        Button("查看文件") { showingFile = true }
                    } else if item.kind == .image {
                        Button("查看图片") { showingImage = true }
                    }
                    Button(item.kind == .keepsake ? "前往珍藏" : "定位原消息", action: openSource)
                        .accessibilityIdentifier("visibleSearch.openSource")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EverlyMetrics.pagePadding)
            }
            .everlyPageBackground()
            .navigationTitle(item.kind.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: dismiss.callAsFunction) }
            }
            .everlySecondaryPage(isPresented: $showingFile) {
                DocumentPreviewSheet(filename: item.text, loadURL: loadFile, onClose: { showingFile = false })
            }
            .fullScreenCover(isPresented: $showingImage) {
                if case .attachment(_, _, let id) = item.id {
                    FullScreenChatImageView(attachmentID: id, onLoadImage: loadImage)
                }
            }
        }
    }
}

private extension VisibleContentKind {
    var label: String {
        switch self {
        case .text: AppLocalization.string("文字消息")
        case .file: AppLocalization.string("文件")
        case .image: AppLocalization.string("图片")
        case .audio: AppLocalization.string("语音")
        case .keepsake: AppLocalization.string("珍藏")
        }
    }

    var icon: String {
        switch self {
        case .text: "text.bubble"
        case .file: "doc"
        case .image: "photo"
        case .audio: "waveform"
        case .keepsake: "bookmark"
        }
    }
}

private extension VisibleSearchField {
    var label: String {
        switch self {
        case .all: AppLocalization.string("全部")
        case .person: AppLocalization.string("人物")
        case .place: AppLocalization.string("地点")
        case .event: AppLocalization.string("事件")
        case .mood: AppLocalization.string("心情")
        }
    }
}

private extension VisibleContentID {
    var accessibilityIdentifier: String {
        switch self {
        case .message(_, let id): "visibleSearch.message.\(id)"
        case .attachment(_, _, let id): "visibleSearch.attachment.\(id)"
        case .savedMoment(let id): "visibleSearch.keepsake.\(id)"
        }
    }
}
