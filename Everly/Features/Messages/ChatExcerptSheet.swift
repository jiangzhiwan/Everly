import SwiftUI

struct ChatExcerptSheet: View {
    let draft: ChatExcerptDraft
    let publish: (ChatExcerptDraft.Destination, String) throws -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var excerpt: String
    @State private var destination: ChatExcerptDraft.Destination?
    @State private var error: String?

    init(draft: ChatExcerptDraft, publish: @escaping (ChatExcerptDraft.Destination, String) throws -> Void) {
        self.draft = draft
        self.publish = publish
        _excerpt = State(initialValue: String(draft.text.prefix(ChatExcerptDraft.maximumCharacters)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                    if draft.destinations.isEmpty {
                        Text("没有可转发的群聊。")
                            .foregroundStyle(EverlyTheme.textSecondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .everlySurface()
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            EverlyDropdown(selection: $destination, options: [nil] + draft.destinations.map(Optional.some)) {
                                $0?.title ?? AppLocalization.string("选择群聊")
                            }
                            .accessibilityIdentifier("chat.excerpt.destination")
                            if let destination {
                                Text(destination.members.map(\.name).formatted(.list(type: .and)))
                                    .font(.footnote)
                                    .foregroundStyle(EverlyTheme.textSecondary)
                                    .accessibilityIdentifier("chat.excerpt.recipients")
                            }
                            Text("摘录会成为群聊消息。删除原消息后，群聊中的摘录仍会保留。")
                                .font(.footnote)
                                .foregroundStyle(EverlyTheme.textSecondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .everlySurface()

                        VStack(alignment: .leading, spacing: 12) {
                            Text(String(format: AppLocalization.string("转发自 %@"), draft.author))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(EverlyTheme.textPrimary)
                            EverlyTextEditor(placeholder: "", text: $excerpt, minHeight: 90)
                                .accessibilityLabel("摘录正文")
                                .accessibilityIdentifier("chat.excerpt.text")
                            Text(String(format: AppLocalization.string("保留原消息中的一段连续文字，最多 %lld 字。"),
                                        Int64(ChatExcerptDraft.maximumCharacters)))
                                .font(.footnote)
                                .foregroundStyle(EverlyTheme.textSecondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .everlySurface()
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .everlyPageBackground()
            .navigationTitle("转发文字摘录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: dismiss.callAsFunction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送到群聊", action: send)
                        .disabled(scenePhase != .active || destination == nil || draft.excerpt(from: excerpt) == nil)
                        .accessibilityIdentifier("chat.excerpt.publish")
                }
            }
            .everlyDialog("无法转发摘录", isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                EverlyDialogAction("好", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func send() {
        guard scenePhase == .active, let destination, let text = draft.excerpt(from: excerpt) else { return }
        do {
            try publish(destination, text)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? EverlyError.persistenceFailed.localizedDescription
        }
    }
}
