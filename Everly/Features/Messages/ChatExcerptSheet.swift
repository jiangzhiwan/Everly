import SwiftUI

struct ChatExcerptSheet: View {
    let draft: ChatExcerptDraft
    let publish: (ChatExcerptDraft.Destination, String) throws -> Void

    @Environment(\.dismiss) private var dismiss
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
            Form {
                if draft.destinations.isEmpty {
                    Text("没有可转发的群聊。")
                } else {
                    Section {
                        Picker("选择群聊", selection: $destination) {
                            Text("选择群聊").tag(nil as ChatExcerptDraft.Destination?)
                            ForEach(draft.destinations) { group in
                                Text(group.title).tag(Optional(group))
                            }
                        }
                        .accessibilityIdentifier("chat.excerpt.destination")
                        if let destination {
                            Text(destination.members.map(\.name).formatted(.list(type: .and)))
                                .accessibilityIdentifier("chat.excerpt.recipients")
                        }
                    } footer: {
                        Text("摘录会成为群聊消息。删除原消息后，群聊中的摘录仍会保留。")
                    }
                    Section {
                        Text(String(format: AppLocalization.string("转发自 %@"), draft.author))
                        TextEditor(text: $excerpt)
                            .frame(minHeight: 90)
                            .accessibilityLabel("摘录正文")
                            .accessibilityIdentifier("chat.excerpt.text")
                    } footer: {
                        Text(String(format: AppLocalization.string("保留原消息中的一段连续文字，最多 %lld 字。"),
                                    Int64(ChatExcerptDraft.maximumCharacters)))
                    }
                }
            }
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
            .alert("无法转发摘录", isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                Button("好", role: .cancel) { error = nil }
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
