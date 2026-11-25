import SwiftUI

struct ConversationDetailsSheet: View {
    private enum VoiceReplyMode: String, CaseIterable, Hashable, Identifiable {
        case textOnly
        case generatedVoice

        var id: Self { self }

        var title: String {
            switch self {
            case .textOnly: AppLocalization.string("仅文字")
            case .generatedVoice: AppLocalization.string("生成语音")
            }
        }
    }

    let conversation: ConversationSummary
    let participants: [PersonSummary]
    let availableParticipants: [PersonSummary]
    @State private var groupSettings: GroupConversationSettings?
    let relationshipAnniversary: Date?
    let onOpenRelationship: (() -> Void)?
    let onTogglePin: () -> Void
    let onToggleVoiceReplies: (Bool) -> Void
    let onUpdateGroup: (GroupConversationSettings) -> Void
    let onClear: () -> Void
    let onDelete: () -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var isEditingGroup = false
    @State private var showsUnsupportedNotice = false
    @State private var voiceReplyMode: VoiceReplyMode

    init(
        conversation: ConversationSummary,
        participants: [PersonSummary],
        availableParticipants: [PersonSummary],
        groupSettings: GroupConversationSettings?,
        relationshipAnniversary: Date?,
        onOpenRelationship: (() -> Void)?,
        onTogglePin: @escaping () -> Void,
        onToggleVoiceReplies: @escaping (Bool) -> Void,
        onUpdateGroup: @escaping (GroupConversationSettings) -> Void,
        onClear: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.conversation = conversation
        self.participants = participants
        self.availableParticipants = availableParticipants
        _groupSettings = State(initialValue: groupSettings)
        self.relationshipAnniversary = relationshipAnniversary
        self.onOpenRelationship = onOpenRelationship
        self.onTogglePin = onTogglePin
        self.onToggleVoiceReplies = onToggleVoiceReplies
        self.onUpdateGroup = onUpdateGroup
        self.onClear = onClear
        self.onDelete = onDelete
        _voiceReplyMode = State(
            initialValue: conversation.generatesVoiceReplies ? .generatedVoice : .textOnly
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                    VStack(alignment: .leading, spacing: 0) {
                        detailRow("会话名称", value: conversation.title)
                        EverlyDivider(inset: 12)
                        detailRow(
                            "类型",
                            value: conversation.kind == .group
                                ? AppLocalization.format("member_count_format", participants.count)
                                : AppLocalization.string("私聊")
                        )
                        if let groupSettings {
                            EverlyDivider(inset: 12)
                            detailRow("回复模式", value: groupSettings.replyMode.localizedTitle)
                            EverlyButton(role: .quiet, action: {
                                isEditingGroup = true
                            }) {
                                Label("编辑群聊", systemImage: "slider.horizontal.3")
                            }
                            .accessibilityIdentifier("group.edit")
                        } else if let onOpenRelationship {
                            if let anniversary = relationshipAnniversary {
                                EverlyDivider(inset: 12)
                                detailRow(
                                    "关系纪念日",
                                    value: anniversary.formatted(date: .abbreviated, time: .omitted)
                                )
                                .accessibilityIdentifier("conversation.anniversary")
                            }
                            EverlyButton(role: .quiet, action: onOpenRelationship) {
                                Label("关系详情", systemImage: "person.2")
                            }
                            .accessibilityIdentifier("conversation.relationshipDetails")
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .everlySurface()

                    if groupSettings != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("成员")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(EverlyTheme.textSecondary)
                            ForEach(participants) { participant in
                                Label(participant.name, systemImage: "person.fill")
                                    .foregroundStyle(EverlyTheme.textPrimary)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .everlySurface()
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        EverlySegmentedControl(
                            selection: voiceReplyModeBinding,
                            items: VoiceReplyMode.allCases,
                            title: { $0.title },
                            accessibilityIdentifier: "conversation.voiceReplies"
                        )
                        Text(voiceReplyMode == .generatedVoice ? "角色回复将同时生成语音" : "角色仅回复文字")
                            .font(.caption)
                            .foregroundStyle(EverlyTheme.textSecondary)
                        EverlyPressable(action: onTogglePin) {
                            Label(conversation.isPinned ? "取消置顶" : "置顶", systemImage: "pin")
                                .foregroundStyle(EverlyTheme.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: EverlyMetrics.minimumTapSize, alignment: .leading)
                        }
                        EverlyPressable(action: { showsUnsupportedNotice = true }) {
                            Label("消息免打扰", systemImage: "bell.slash")
                                .foregroundStyle(EverlyTheme.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: EverlyMetrics.minimumTapSize, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .everlySurface()

                    VStack(alignment: .leading, spacing: 6) {
                        EverlyButton(role: .destructive, action: onClear) {
                            Text("清空全部消息")
                        }
                        EverlyButton(role: .destructive, action: onDelete) {
                            Text("删除会话")
                        }
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
            .everlyPageBackground()
            .dismissKeyboardOnTap()
            .navigationTitle("会话详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("完成") }
                }
            }
        }

        .everlyDialog("无法完成操作", isPresented: $showsUnsupportedNotice) {
            EverlyDialogAction("好") { showsUnsupportedNotice = false }
        } message: {
            Text("暂不支持")
        }
        .everlySecondaryPage(isPresented: $isEditingGroup) {
            if let groupSettings {
                GroupConversationSettingsSheet(
                    settings: groupSettings,
                    availableParticipants: availableParticipants
                ) { updatedSettings in
                    self.groupSettings = updatedSettings
                    onUpdateGroup(updatedSettings)
                    isEditingGroup = false
                }
            }
        }
    }

    private var voiceReplyModeBinding: Binding<VoiceReplyMode> {
        Binding(
            get: { voiceReplyMode },
            set: { mode in
                voiceReplyMode = mode
                onToggleVoiceReplies(mode == .generatedVoice)
            }
        )
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .foregroundStyle(EverlyTheme.textSecondary)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(EverlyTheme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: EverlyMetrics.minimumTapSize, alignment: .center)
    }

}

private struct GroupConversationSettingsSheet: View {
    let availableParticipants: [PersonSummary]
    let onSave: (GroupConversationSettings) -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var draft: GroupConversationSettings
    @State private var editMode: EditMode = .inactive

    init(
        settings: GroupConversationSettings,
        availableParticipants: [PersonSummary],
        onSave: @escaping (GroupConversationSettings) -> Void
    ) {
        self.availableParticipants = availableParticipants
        self.onSave = onSave
        _draft = State(initialValue: settings)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("群聊") {
                    EverlyTextField(placeholder: "群聊名称", text: $draft.title, submitLabel: .done)
                        .accessibilityIdentifier("group.name")
                }

                Section("回复模式") {
                    EverlySegmentedControl(
                        selection: $draft.replyMode,
                        items: GroupReplyMode.allCases,
                        title: { $0.localizedTitle },
                        accessibilityIdentifier: "group.replyMode"
                    )

                    if draft.replyMode == .selected {
                        Text("回复角色")
                            .font(.caption)
                            .foregroundStyle(EverlyTheme.textSecondary)
                        ForEach(selectedParticipants) { participant in
                            EverlyButton(role: .quiet, action: {
                                draft.selectedResponderID = participant.id
                            }) {
                                HStack {
                                    Text(participant.name)
                                        .foregroundStyle(EverlyTheme.textPrimary)
                                    Spacer(minLength: 8)
                                    if draft.selectedResponderID == participant.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(EverlyTheme.blue)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(draft.selectedResponderID == participant.id ? .isSelected : [])
                            .accessibilityIdentifier("group.responder.\(participant.id)")
                        }
                    }
                }

                Section {
                    ForEach(selectedParticipants) { participant in
                        HStack(spacing: 10) {
                            EverlyAvatar(
                                shortName: participant.shortName,
                                style: participant.avatarStyle,
                                size: 34
                            )
                            Text(participant.name)
                            Spacer(minLength: 8)
                            EverlyIconButton(icon: "minus.circle.fill", accessibilityLabel: AppLocalization.format("remove_member_format", participant.name), tint: EverlyTheme.destructive) {
                                removeParticipant(participant.id)
                            }
                            .disabled(draft.participantIDs.count <= 2)
                            .accessibilityLabel(AppLocalization.format("remove_member_format", participant.name))
                            .accessibilityIdentifier("group.remove.\(participant.id)")
                        }
                    }
                    .onMove(perform: moveParticipants)

                    if !unselectedParticipants.isEmpty {
                        EverlyButton(role: .quiet, action: {}) {
                            HStack {
                                Label("添加成员", systemImage: "person.badge.plus")
                                Spacer(minLength: 8)
                            }
                        }
                        .accessibilityIdentifier("group.add")

                        ForEach(unselectedParticipants) { participant in
                            EverlyButton(role: .quiet, action: {
                                draft.participantIDs.append(participant.id)
                            }) {
                                Label(participant.name, systemImage: "plus.circle")
                            }
                            .accessibilityIdentifier("group.add.\(participant.id)")
                        }
                    }
                } header: {
                    Text("成员顺序")
                } footer: {
                    Text("群聊至少保留两名角色，回复顺序与这里一致。")
                }
            }
            .contentMargins(.top, EverlyMetrics.topBarHeight, for: .scrollContent)
            .environment(\.editMode, $editMode)
            .scrollContentBackground(.hidden)
            .everlyPageBackground()
            .dismissKeyboardOnTap()
            .navigationTitle("编辑群聊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    EverlyButton(role: .quiet, action: { onSave(draft) }) { Text("保存") }
                        .disabled(!canSave)
                        .accessibilityIdentifier("group.save")
                }
                ToolbarItem(placement: .bottomBar) {
                    EverlyPressable(action: {
                        withAnimation(EverlyKitMotion.control) {
                            editMode = editMode == .active ? .inactive : .active
                        }
                    }) {
                        Label(
                            editMode == .active ? "完成排序" : "调整顺序",
                            systemImage: "arrow.up.arrow.down"
                        )
                    }
                    .accessibilityIdentifier("group.reorder")
                }
            }
        }

    }

    private var selectedParticipants: [PersonSummary] {
        let peopleByID = Dictionary(uniqueKeysWithValues: availableParticipants.map { ($0.id, $0) })
        return draft.participantIDs.compactMap { peopleByID[$0] }
    }

    private var unselectedParticipants: [PersonSummary] {
        let selectedIDs = Set(draft.participantIDs)
        return availableParticipants.filter { !selectedIDs.contains($0.id) }
    }

    private var canSave: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.participantIDs.count >= 2
            && (draft.replyMode != .selected
                || draft.selectedResponderID.map(draft.participantIDs.contains) == true)
    }

    private func removeParticipant(_ id: String) {
        guard draft.participantIDs.count > 2 else { return }
        draft.participantIDs.removeAll { $0 == id }
        if draft.selectedResponderID == id {
            draft.selectedResponderID = nil
        }
    }

    private func moveParticipants(from offsets: IndexSet, to destination: Int) {
        draft.participantIDs.move(fromOffsets: offsets, toOffset: destination)
    }
}

extension GroupReplyMode {
    var localizedTitle: String {
        switch self {
        case .automatic: AppLocalization.string("自动选择")
        case .selected: AppLocalization.string("指定角色")
        case .everyone: AppLocalization.string("全员回复")
        }
    }
}
