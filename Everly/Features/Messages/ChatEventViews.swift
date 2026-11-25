import SwiftUI

extension ChatEvent.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .birthday: "生日"
        case .anniversary: "纪念日"
        case .invitation: "邀约"
        case .date: "约会"
        case .trip: "旅行"
        }
    }

    var icon: String {
        switch self {
        case .birthday: "birthday.cake"
        case .anniversary: "heart.calendar"
        case .invitation: "envelope"
        case .date: "calendar"
        case .trip: "suitcase"
        }
    }
}

struct ChatEventCard: View {
    let event: ChatEvent
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(event.kind.title, systemImage: event.kind.icon)
                .font(.subheadline.weight(.semibold))
            Text(title)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Text(event.day, format: dateStyle)
                .font(.caption)
        }
        .accessibilityElement(children: .combine)
    }

    private var dateStyle: Date.FormatStyle {
        var style = Date.FormatStyle(date: .abbreviated)
        style.timeZone = .gmt
        return style
    }
}

struct ChatEventComposerSheet: View {
    let imageCount: Int
    let onSend: (ChatEvent, String) async throws -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var kind: ChatEvent.Kind = .birthday
    @State private var title = ""
    @State private var day = Date.now
    @State private var submission: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EverlyDropdown(selection: $kind, options: ChatEvent.Kind.allCases) { self.kindTitle($0) }
                        .accessibilityIdentifier("chat.event.kind")

                    EverlyTextField(placeholder: AppLocalization.string("事件标题"), text: $title)
                        .accessibilityIdentifier("chat.event.title")

                    EverlyDateField(AppLocalization.string("事件日期"), selection: $day)
                        .accessibilityIdentifier("chat.event.date")

                    if imageCount > 0 {
                        Label(AppLocalization.format("chat_event_photo_count", imageCount), systemImage: "photo.on.rectangle")
                            .font(.subheadline)
                            .foregroundStyle(EverlyTheme.textSecondary)
                    }
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(EverlyTheme.destructive)
                    }
                    if submission != nil {
                        EverlyProgressView()
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .everlySurface()
                .padding(EverlyMetrics.pagePadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(submission != nil)
            .navigationTitle("添加聊天事件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送", action: submit)
                        .disabled(submission != nil || ChatEvent.normalizedTitle(title) == nil)
                        .accessibilityIdentifier("chat.event.send")
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { submission?.cancel() }
        }
        .onDisappear { submission?.cancel() }
    }

    private func kindTitle(_ kind: ChatEvent.Kind) -> String {
        switch kind {
        case .birthday: AppLocalization.string("生日")
        case .anniversary: AppLocalization.string("纪念日")
        case .invitation: AppLocalization.string("邀约")
        case .date: AppLocalization.string("约会")
        case .trip: AppLocalization.string("旅行")
        }
    }

    private func submit() {
        guard submission == nil, let title = ChatEvent.normalizedTitle(title) else { return }
        let event = ChatEvent(kind: kind, selectedDate: day)
        errorMessage = nil
        submission = Task {
            defer { submission = nil }
            do {
                try await onSend(event, title)
                dismiss()
            } catch is CancellationError {
                // Preserve the draft when backgrounding cancels the submission.
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? AppLocalization.string("请稍后重试。")
            }
        }
    }
}
