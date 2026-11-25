import SwiftUI

private enum NewConversationMode: String, CaseIterable, Hashable, Identifiable {
    case direct = "单聊"
    case group = "群聊"

    var id: Self { self }

    var title: String { AppLocalization.string(rawValue) }
}

struct NewConversationSheet: View {
    let people: [PersonSummary]
    let allowsGroupChat: Bool
    let onOpenPlans: () -> Void
    let onStart: ([PersonSummary]) -> Void
    let onOpenCharacters: () -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var mode: NewConversationMode = .direct
    @State private var selectedIDs: Set<String> = []
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    EverlySegmentedControl(selection: $mode, items: NewConversationMode.allCases, title: { $0.title })
                    .onChange(of: mode) { _, newMode in
                        if newMode == .direct, let first = selectedIDs.first {
                            selectedIDs = [first]
                        }
                    }

                    if mode == .group, !allowsGroupChat {
                        Button(action: onOpenPlans) {
                            Label(SubscriptionFeature.groupChat.localizedDescription, systemImage: "lock")
                        }
                        .accessibilityIdentifier("newConversation.groupLocked")
                    } else {
                        EverlySearchField(text: $searchText, placeholder: "搜索联系人")
                    }
                }
                .padding(EverlyMetrics.pagePadding)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        if mode == .group, !allowsGroupChat {
                            EmptyView()
                        } else if people.isEmpty {
                            EverlyEmptyState(
                                title: "还没有角色",
                                subtitle: "创建或导入自己的角色，开始新的相处。",
                                icon: "person.crop.circle.badge.plus"
                            )
                            .padding(.top, 56)
                            EverlyButton(role: .prominent, action: onOpenCharacters) {
                                Label("前往我的角色", systemImage: "person.badge.plus")
                            }
                            .accessibilityIdentifier("newConversation.characterLibrary")
                        } else if filteredPeople.isEmpty {
                            EverlyEmptyState(
                                title: "没有找到角色",
                                subtitle: "试试其他关键词",
                                icon: "person.2.slash"
                            )
                            .padding(.top, 56)
                        } else {
                            ForEach(filteredPeople) { person in
                            EverlyPressable(action: {
                                toggle(person)
                            }) {
                                HStack(spacing: 12) {
                                    EverlyAvatar(shortName: person.shortName, style: person.avatarStyle, size: 46, isOnline: person.isOnline)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(person.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(EverlyTheme.textPrimary)
                                        Text(person.status)
                                            .font(.caption)
                                            .foregroundStyle(EverlyTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: selectedIDs.contains(person.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selectedIDs.contains(person.id) ? EverlyTheme.blue : EverlyTheme.border)
                                }
                                .padding(11)
                                .everlySurface()
                                .contentShape(Rectangle())
                            }
                            }
                        }
                    }
                    .padding(.horizontal, EverlyMetrics.pagePadding)
                    .padding(.bottom, EverlyMetrics.scrollBottomPadding)
                }
                .scrollIndicators(.hidden)
            }
            .safeAreaInset(edge: .bottom) {
                if !people.isEmpty, mode == .direct || allowsGroupChat {
                    EverlyDrawnButton(role: .prominent, action: start) {
                        Text(startButtonTitle)
                            .font(.body.weight(.semibold))
                    }
                    .disabled(!canStart)
                    .opacity(canStart ? 1 : 0.45)
                    .padding(.horizontal, EverlyMetrics.pagePadding)
                    .padding(.vertical, 10)
                    .background(EverlyTheme.canvasRaised.opacity(0.96))
                }
            }
            .navigationTitle("发起聊天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                }
            }
            .everlyPageBackground()
        }

    }

    private var filteredPeople: [PersonSummary] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return people }
        return people.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.status.localizedCaseInsensitiveContains(keyword)
        }
    }

    private var startButtonTitle: String {
        switch mode {
        case .direct: AppLocalization.string("开始聊天")
        case .group: AppLocalization.format("create_group_count_format", selectedIDs.count)
        }
    }

    private var canStart: Bool {
        switch mode {
        case .direct: selectedIDs.count == 1
        case .group: allowsGroupChat && selectedIDs.count >= 2
        }
    }

    private func toggle(_ person: PersonSummary) {
        switch mode {
        case .direct:
            selectedIDs = [person.id]
        case .group:
            if selectedIDs.contains(person.id) {
                selectedIDs.remove(person.id)
            } else {
                selectedIDs.insert(person.id)
            }
        }
    }

    private func start() {
        let selectedPeople = people.filter { selectedIDs.contains($0.id) }
        guard canStart else { return }
        onStart(selectedPeople)
        dismiss()
    }
}
