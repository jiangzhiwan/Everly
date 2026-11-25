import SwiftUI

struct CharacterSocialSheet: View {
    @Environment(\.everlyClosePage) private var dismiss
    let characterID: String
    let viewModel: CharacterSocialViewModel
    @Bindable var settings: AutomationSettingsViewModel
    let userName: String
    let onOpenGroup: (String) -> Void
    @State private var selectedPeer: String?
    @State private var selectedKind: CharacterSocialBond.Kind = .friend
    @State private var pendingGroup: SocialGroupDraft?
    @State private var isConfirmingGroup = false

    var body: some View {
        SettingsPage(title: "角色社交", onBack: { dismiss() }) {
            SettingsSection(title: "自主社交设置") {
                SettingsToggleRow(
                    title: "允许此角色自主社交", detail: "受全局自主结识及社交活动开关控制",
                    icon: "person.badge.plus", tint: EverlyTheme.blue,
                    accessibilityIdentifier: "character.social.autonomous", isOn: autonomousPermission
                )
            }
            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .accessibilityIdentifier("character.social.error")
            }

            if !viewModel.candidates.isEmpty {
                SettingsSection(title: "安排认识") {
                    EverlyDropdown(selection: $selectedPeer, options: [nil] + viewModel.candidates.map { Optional($0.id) }) { peerID in
                        guard let peerID,
                              let candidate = viewModel.candidates.first(where: { $0.id == peerID })
                        else { return AppLocalization.string("请选择") }
                        return candidate.name
                    }
                    .accessibilityIdentifier("character.social.peer")
                    EverlyDropdown(selection: $selectedKind, options: CharacterSocialBond.Kind.allCases) { kind in
                        switch kind {
                        case .friend: AppLocalization.string("社交关系·朋友")
                        case .colleague: AppLocalization.string("社交关系·同事")
                        case .family: AppLocalization.string("社交关系·家人")
                        case .rival: AppLocalization.string("社交关系·竞争对手")
                        case .collaborator: AppLocalization.string("社交关系·合作伙伴")
                        }
                    }
                    .accessibilityIdentifier("character.social.kind")
                    EverlyButton(role: .prominent, action: {
                        if let selectedPeer, viewModel.introduce(
                            characterID: characterID, peerID: selectedPeer, kind: selectedKind
                        ) {
                            self.selectedPeer = nil
                        }
                    }) {
                        Text("确认安排")
                    }
                    .disabled(selectedPeer == nil)
                    .accessibilityIdentifier("character.social.confirm")
                }
            }
            if viewModel.entries.isEmpty && viewModel.errorMessage == nil {
                EverlyEmptyState(title: "暂无角色社交记录", subtitle: "可安排当前角色认识其他未归档角色", icon: "person.2")
            }
            ForEach(viewModel.entries) { entry in
                SettingsSection(title: "角色间关系") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.peerName).font(.headline)
                        Text(entry.bond.kind.title).font(.subheadline)
                        ForEach(entry.events) { event in
                            eventRow(event)
                        }
                        EverlyActionMenu(
                            labelIcon: "plus.bubble",
                            label: "记录社交活动",
                            accessibilityLabel: "记录社交活动",
                            actions: CharacterSocialEvent.Kind.activities.map { kind in
                                EverlyActionMenu.Action(
                                    id: kind.titleKey,
                                    title: AppLocalization.string(kind.titleKey)
                                ) {
                                    viewModel.recordActivity(kind, bond: entry.bond, characterID: characterID)
                                }
                            }
                        )
                        .accessibilityIdentifier("character.social.record")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
            }
        }
        .onAppear { viewModel.load(characterID: characterID) }
        .everlyDialog(
            "与这两位角色群聊？", isPresented: $isConfirmingGroup, presenting: pendingGroup
        ) { draft in
            EverlyDialogAction(draft.sharedText == nil ? "接受邀请" : "分享到群聊") {
                if let id = viewModel.acceptGroup(draft, userName: userName) { onOpenGroup(id) }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        } message: { draft in
            Text(([draft.memberNames.formatted(.list(type: .and))] + [draft.sharedText].compactMap { $0 })
                .joined(separator: "\n"))
        }
    }

    private func eventRow(_ event: CharacterSocialEvent) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(event.title)
                .font(.caption)
                .foregroundStyle(EverlyTheme.textSecondary)
            Spacer(minLength: 8)
            Button(event.kind == .groupInvitation ? "查看邀请" : "分享活动") {
                pendingGroup = viewModel.prepareGroup(for: event)
                isConfirmingGroup = pendingGroup != nil
            }
            .font(.caption)
            .accessibilityIdentifier("character.social.share")
        }
    }

    private var autonomousPermission: Binding<Bool> {
        Binding {
            settings.preferences.autonomousSocialCharacterIDs.contains(characterID)
        } set: { allowed in
            if allowed { settings.preferences.autonomousSocialCharacterIDs.insert(characterID) }
            else { settings.preferences.autonomousSocialCharacterIDs.remove(characterID) }
        }
    }
}

private extension CharacterSocialBond.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .friend: "社交关系·朋友"
        case .colleague: "社交关系·同事"
        case .family: "社交关系·家人"
        case .rival: "社交关系·竞争对手"
        case .collaborator: "社交关系·合作伙伴"
        }
    }
}
