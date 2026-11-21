import SwiftUI

struct VisibleContentSearchSheet: View {
    let viewModel: VisibleContentSearchViewModel
    let openConversation: (ConversationHistoryFocus) -> Void
    let openKeepsakes: () -> Void
    let loadFile: (String) async -> URL?
    let loadImage: (String, Bool) async throws -> Data

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var queryFocused: Bool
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
        NavigationStack {
            Form {
                Section {
                    TextField("输入搜索词", text: $text)
                        .focused($queryFocused)
                        .submitLabel(.search)
                        .onSubmit(startSearch)
                        .accessibilityIdentifier("visibleSearch.query")
                    Picker("内容类型", selection: $category) {
                        Text("全部").tag(nil as VisibleContentKind?)
                        ForEach(VisibleContentKind.allCases, id: \.self) {
                            Text($0.label).tag(Optional($0))
                        }
                    }
                    Picker("搜索字段", selection: $field) {
                        ForEach(VisibleSearchField.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("搜索方式", selection: $mode) {
                        Text("关键词").tag(VisibleSearchMode.keyword)
                        Text("语义搜索").tag(VisibleSearchMode.semantic)
                    }
                    Toggle("按日期筛选", isOn: $filterDay)
                    if filterDay { DatePicker("日期", selection: $day, displayedComponents: .date) }
                    Button(action: startSearch) {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("visibleSearch.submit")
                }
                resultSection
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .everlyPageBackground()
            .navigationTitle("搜索聊天内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: dismiss.callAsFunction)
                }
            }
            .sheet(item: $selection) { item in
                VisibleSearchDetail(
                    item: item,
                    openSource: { openSource(item.id) },
                    loadFile: { await authorizedFile(item.id) },
                    loadImage: { _, thumbnail in try await authorizedImage(item.id, thumbnail: thumbnail) }
                )
            }
            .alert("搜索结果已失效", isPresented: $unavailable) {
                Button("好", role: .cancel) { }
            }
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

    @ViewBuilder
    private var resultSection: some View {
        Section {
            switch viewModel.state {
            case .idle:
                EmptyView()
            case .loading:
                ProgressView()
            case .failed:
                Text("搜索失败，请重试。")
                Button("重试") {
                    guard let request else { return }
                    self.request = Request(query: request.query, cursor: request.cursor)
                }
            case .loaded(let page):
                ForEach(page.items) { item in
                    Button { select(item.id) } label: {
                        VisibleSearchResultRow(item: item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(item.id.accessibilityIdentifier)
                }
                if page.items.isEmpty {
                    Text(page.next.hasMore ? "这批记录中没有结果" : "没有更多搜索结果")
                        .foregroundStyle(.secondary)
                }
                if page.keywordFallback != .none {
                    let notice: LocalizedStringKey = page.keywordFallback == .partial
                        ? "部分结果按关键词匹配。"
                        : "当前内容无法进行语义搜索，已改用关键词。"
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if page.next.hasMore {
                    Button("继续搜索较早记录") {
                        guard let request else { return }
                        self.request = Request(query: request.query, cursor: page.next)
                    }
                    .accessibilityIdentifier("visibleSearch.more")
                }
                if let request, request.cursor != .start {
                    Button("返回第一批结果") {
                        self.request = Request(query: request.query, cursor: .start)
                    }
                }
            }
        }
    }

    private func startSearch() {
        queryFocused = false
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

    @Environment(\.dismiss) private var dismiss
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
            .sheet(isPresented: $showingFile) {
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
