import EverlyKit
import SwiftUI
import UniformTypeIdentifiers

struct RelationshipsFeatureView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: AppShellViewModel
    let isCharacterLibrary: Bool
    let tier: SubscriptionTier
    @Environment(\.everlyBackGestureProgress) private var backProgress
    @Environment(\.everlyBackGestureWidth) private var backWidth
    @State private var searchText = ""
    @State private var filter: RelationshipFilter = .all
    @State private var selectedGroupID: String?
    @State private var groupEditor: RelationshipGroupEditorPresentation?
    @State private var deletingGroup: EverlyRelationshipGroup?
    @State private var characterEditor: CharacterEditorPresentation?
    @State private var appearanceCharacter: PersonSummary?
    @State private var socialCharacter: PersonSummary?
    @State private var isShowingFileImporter = false
    @State private var isShowingURLImporter = false
    @State private var isShowingArchivedCharacters = false
    @State private var deletingCharacter: EverlyCharacter?
    @State private var operationError: String?

    var body: some View {
        ZStack {
            relationshipsRoot
                .id("relationships-root")
                .offset(x: rootOffset)
                .allowsHitTesting(personPath.isEmpty)
                .accessibilityHidden(!personPath.isEmpty)
                .zIndex(0)

            if let route = personPath.last {
                destination(for: route)
                    .id(route)
                    .offset(x: destinationOffset)
                    .transition(EverlyNavigationTransition.secondaryPage)
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: personPath)
        .everlySecondaryPage(item: $groupEditor) { presentation in
            RelationshipGroupEditorSheet(
                people: viewModel.people,
                group: presentation.group
            ) { title, personIDs in
                saveGroup(
                    id: presentation.group?.id,
                    title: title,
                    personIDs: personIDs
                )
            }
        }
        .everlySecondaryPage(item: $characterEditor) { presentation in
            CharacterEditorSheet(
                viewModel: viewModel.characterManagementFeature,
                characterID: presentation.characterID,
                importedDraft: presentation.importedDraft,
                onSaved: { id in
                    viewModel.reload()
                    if presentation.importedDraft != nil, let id, let person = viewModel.person(id: id) {
                        viewModel.openConversation(with: person)
                    }
                }
            )
        }
        .everlySecondaryPage(item: $appearanceCharacter) { person in
            CharacterAppearanceSheet(
                characterID: person.id, store: viewModel.characterAppearance, account: viewModel.accountSession
            ) {
                appearanceCharacter = nil
                viewModel.openSubscriptionPlans()
            }
        }
        .everlySecondaryPage(item: $socialCharacter) { person in
            CharacterSocialSheet(
                characterID: person.id, viewModel: viewModel.characterSocialFeature,
                settings: viewModel.automationSettingsFeature, userName: viewModel.currentUser.name,
                onOpenGroup: { id in
                    socialCharacter = nil
                    viewModel.openSocialGroup(id: id)
                }
            )
        }
        .everlySecondaryPage(isPresented: $isShowingURLImporter, onDismiss: presentImportedDraft) {
            CharacterURLImportSheet(viewModel: viewModel.characterManagementFeature) { value in
                await viewModel.characterManagementFeature.importRemoteFile(from: value)
            }
        }
        .everlySecondaryPage(isPresented: $isShowingArchivedCharacters) {
            ArchivedCharactersSheet(
                viewModel: viewModel.characterManagementFeature,
                onChanged: viewModel.reload
            )
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.png, .json],
            allowsMultipleSelection: false,
            onCompletion: handleFileImport
        )
        .everlyDialog(
            "删除这个分组？",
            isPresented: deletingGroupBinding
        ) {
            EverlyDialogAction("确认删除分组", role: .destructive) {
                deletePendingGroup()
            }
            EverlyDialogAction("取消", role: .cancel) {
                deletingGroup = nil
            }
        } message: {
            Text("分组会从本机删除，其中的角色仍会保留。")
        }
        .everlyDialog(
            "永久删除角色？",
            isPresented: deletingCharacterBinding
        ) {
            EverlyDialogAction("仅删除角色", role: .destructive) {
                deleteSelectedCharacter(cascadeRelatedData: false)
            }
            EverlyDialogAction("同时删除聊天、记忆、动态和媒体", role: .destructive) {
                deleteSelectedCharacter(cascadeRelatedData: true)
            }
            EverlyDialogAction("取消", role: .cancel) {
                deletingCharacter = nil
            }
        } message: {
            Text("永久删除无法撤销。选择是否一并清理该角色的相关内容。")
        }
        .everlyDialog("无法完成操作", isPresented: operationErrorBinding) {
            EverlyDialogAction("好") {
                operationError = nil
                viewModel.characterManagementFeature.clearError()
            }
        } message: {
            Text(currentOperationError ?? AppLocalization.string("请稍后重试。"))
        }
        .onChange(of: viewModel.relationshipsFeature.groups.map(\.id)) { _, groupIDs in
            if let selectedGroupID, !groupIDs.contains(selectedGroupID) {
                self.selectedGroupID = nil
            }
        }
    }

    private var personPath: [RelationshipRoute] {
        isCharacterLibrary ? viewModel.characterPath : viewModel.relationshipPath
    }

    private var rootOffset: CGFloat {
        if backProgress > 0 {
            return -EverlyNavigationTransition.parallaxDistance * (1 - backProgress)
        }
        return personPath.isEmpty ? 0 : -EverlyNavigationTransition.parallaxDistance
    }

    private var destinationOffset: CGFloat {
        backProgress > 0 ? backProgress * backWidth : 0
    }

    private var relationshipsRoot: some View {
        EverlyScreen(
            title: isCharacterLibrary ? "角色" : "关系",
            openSidebar: viewModel.presentSidebar,
            backgroundPalette: .mainPage
        ) {
            if isCharacterLibrary { characterManagementMenu }
        } content: {
            ScrollView {
                LazyVStack(spacing: 12) {
                    switch viewModel.relationshipsFeature.loadState {
                    case .idle, .loading:
                        EverlyProgressView().padding(.top, 48)
                    case .failed(let error):
                        Text(error).foregroundStyle(EverlyTheme.textSecondary)
                        EverlyButton(role: .quiet, action: viewModel.reload) {
                            Label("重试", systemImage: "arrow.clockwise")
                        }
                    case .loaded:
                        EverlySearchField(text: $searchText, placeholder: "搜索角色")
                        if isCharacterLibrary {
                            characterGroups
                        } else {
                            EverlySegmentedControl(selection: $filter, items: RelationshipFilter.allCases, title: { $0.title })
                        }
                        peopleContent
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var characterManagementMenu: some View {
        EverlyActionMenu(labelIcon: "plus", accessibilityLabel: "角色管理", actions: [
            EverlyActionMenu.Action(title: "新建角色", systemImage: "person.badge.plus") { characterEditor = CharacterEditorPresentation(characterID: nil) },
            EverlyActionMenu.Action(title: "导入本地角色卡", systemImage: "doc.badge.plus") { isShowingFileImporter = true },
            EverlyActionMenu.Action(title: "从链接导入", systemImage: "link.badge.plus") { isShowingURLImporter = true },
            EverlyActionMenu.Action(title: "已归档角色", systemImage: "archivebox") { isShowingArchivedCharacters = true }
        ])
        .accessibilityLabel("管理角色")
        .accessibilityIdentifier("characters.manage")
    }

    private var filteredPeople: [PersonSummary] {
        viewModel.relationshipsFeature.filteredPeople(
            searchText: searchText,
            relationshipFilter: isCharacterLibrary ? .all : filter,
            groupID: isCharacterLibrary ? selectedGroupID : nil
        )
    }

    @ViewBuilder
    private var characterGroups: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            EverlySectionHeader(
                title: "自定义分组",
                detail: AppLocalization.format("group_count_format", viewModel.relationshipsFeature.groups.count)
            )
            EverlyIconButton(icon: "plus", accessibilityLabel: "新建分组", tint: EverlyTheme.blue) {
                groupEditor = RelationshipGroupEditorPresentation(group: nil)
            }
            .accessibilityIdentifier("relationships.newGroup")
        }
        .padding(.top, 4)

        if viewModel.relationshipsFeature.groups.isEmpty {
            Text("创建分组后，可按自己的方式整理联系人")
                .font(.caption)
                .foregroundStyle(EverlyTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    groupChip(title: AppLocalization.string("全部"), id: nil)
                    ForEach(viewModel.relationshipsFeature.groups) { group in
                        groupChip(group)
                    }
                }
            }
        }

    }

    @ViewBuilder
    private var peopleContent: some View {
        EverlySectionHeader(
            title: isCharacterLibrary ? "我的角色" : "所有关系",
            detail: AppLocalization.format("people_count_format", filteredPeople.count)
        )
        .padding(.top, 4)

        if viewModel.people.isEmpty {
            EverlyEmptyState(
                title: isCharacterLibrary ? "还没有角色" : "还没有关系",
                subtitle: "创建或导入自己的角色，开始新的相处。",
                icon: "person.2"
            )
            .padding(.top, 24)
            if isCharacterLibrary {
                HStack(spacing: 10) {
                    EverlyButton(role: .prominent, action: {
                        characterEditor = CharacterEditorPresentation(characterID: nil)
                    }) {
                        Label("新建角色", systemImage: "person.badge.plus")
                    }
                    .accessibilityIdentifier("characters.emptyCreate")
                    EverlyIconButton(icon: "square.and.arrow.down", accessibilityLabel: "导入角色卡", tint: EverlyTheme.blue) {
                        isShowingFileImporter = true
                    }
                }
            } else {
                EverlyButton(role: .prominent, action: viewModel.showCharacterLibrary) {
                    Label("前往我的角色", systemImage: "person.crop.rectangle")
                }
            }
        } else if filteredPeople.isEmpty {
            EverlyEmptyState(title: "没有找到联系人", subtitle: "试试其他关键词、关系类型或分组", icon: "person.2.slash")
                .padding(.top, 24)
        } else {
            ForEach(filteredPeople) { person in
                EverlyPressable(action: {
                    viewModel.openRelationship(id: person.id)
                }) {
                    RelationshipRow(
                        person: person,
                        relationshipLabel: isCharacterLibrary ? nil : viewModel.relationshipsFeature.confirmedLabel(characterID: person.id)
                    )
                }
                .accessibilityIdentifier(isCharacterLibrary ? "characters.role.\(person.id)" : "relationship.\(person.id)")
            }
        }
    }

    private func groupChip(title: String, id: String?) -> some View {
        EverlyPressable(action: {
            selectedGroupID = id
        }) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selectedGroupID == id ? EverlyKitTheme.thread : EverlyTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    selectedGroupID == id ? EverlyTheme.roseSoft : EverlyTheme.canvas,
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(EverlyKitTheme.goldThread.opacity(selectedGroupID == id ? 0.73 : 0.37), lineWidth: 0.7)
                }
        }
        .accessibilityIdentifier("relationships.group.\(id ?? "all")")
    }

    private func groupChip(_ group: EverlyRelationshipGroup) -> some View {
        HStack(spacing: 2) {
            groupChip(title: group.title, id: group.id)
            EverlyActionMenu(labelIcon: "ellipsis.circle", accessibilityLabel: AppLocalization.format("manage_group_format", group.title), actions: [
                EverlyActionMenu.Action(title: "编辑分组", systemImage: "pencil") { groupEditor = RelationshipGroupEditorPresentation(group: group) },
                EverlyActionMenu.Action(title: "删除分组", systemImage: "trash") { deletingGroup = group }
            ])
            .accessibilityLabel(AppLocalization.format("manage_group_format", group.title))
            .accessibilityIdentifier("relationships.groupMenu.\(group.id)")
        }
    }

    @ViewBuilder
    private func destination(for route: RelationshipRoute) -> some View {
        switch route {
        case .person(let personID):
            if let person = viewModel.person(id: personID) {
                RelationshipDetailView(
                    person: person,
                    relationshipLabel: isCharacterLibrary ? nil : viewModel.relationshipsFeature.confirmedLabel(characterID: person.id),
                    isCharacterLibrary: isCharacterLibrary,
                    appearance: viewModel.characterAppearance.appearance(for: person.id).visible(to: tier),
                    onAppearance: { appearanceCharacter = person },
                    accountSession: viewModel.accountSession,
                    overview: isCharacterLibrary
                        ? nil
                        : relationshipOverview(for: person.id),
                    onOpenExperience: viewModel.openSearchMessage,
                    onPropose: { target in
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.proposeUpgrade(characterID: person.id, to: target)
                        }
                    },
                    onRespond: { accept in
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.respondToProposal(characterID: person.id, accept: accept)
                        }
                    },
                    onWithdraw: {
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.withdrawProposal(characterID: person.id)
                        }
                    },
                    onReduce: { target in
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.reduceRelationship(characterID: person.id, to: target)
                        }
                    },
                    onPause: {
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.pauseRelationship(characterID: person.id)
                        }
                    },
                    onResume: {
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.resumeRelationship(characterID: person.id)
                        }
                    },
                    onEnd: {
                        performRelationshipOperation {
                            viewModel.relationshipsFeature.endRelationship(characterID: person.id)
                        }
                    },
                    onOpenSocial: { socialCharacter = person },
                    onBack: viewModel.popRelationshipRoute,
                    onMessage: { viewModel.openConversation(with: person) },
                    onEdit: {
                        characterEditor = CharacterEditorPresentation(characterID: person.id)
                    },
                    onArchive: {
                        if viewModel.characterManagementFeature.setArchived(true, characterID: person.id) {
                            viewModel.popRelationshipRoute()
                            viewModel.reload()
                        }
                    },
                    onDelete: {
                        deletingCharacter = viewModel.characterManagementFeature.character(id: person.id)
                    }
                )
                .onAppear {
                    viewModel.relationshipsFeature.load()
                    if !isCharacterLibrary {
                        viewModel.relationshipsFeature.loadGrowthDetails(characterID: person.id)
                    }
                }
            } else {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    EverlyButton(role: .quiet, action: viewModel.popRelationshipRoute) {
                        Label("返回", systemImage: "chevron.left")
                    }
                    Text("内容不存在或已被删除。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .everlyPageBackground()
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await viewModel.characterManagementFeature.importLocalFile(at: url)
                presentImportedDraft()
            }
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            operationError = error.localizedDescription
        }
    }

    private func presentImportedDraft() {
        guard let draft = viewModel.characterManagementFeature.takeImportedDraft() else { return }
        characterEditor = CharacterEditorPresentation(characterID: nil, importedDraft: draft)
    }

    private func deleteSelectedCharacter(cascadeRelatedData: Bool) {
        guard let character = deletingCharacter else { return }
        deletingCharacter = nil
        Task {
            if await viewModel.characterManagementFeature.permanentlyDelete(
                characterID: character.id,
                cascadeRelatedData: cascadeRelatedData
            ) {
                viewModel.popRelationshipRoute()
                viewModel.reload()
            }
        }
    }

    private func saveGroup(
        id: String?,
        title: String,
        personIDs: Set<String>
    ) -> Bool {
        do {
            let group = try viewModel.relationshipsFeature.saveGroup(
                id: id,
                title: title,
                characterIDs: personIDs
            )
            selectedGroupID = group.id
            return true
        } catch {
            operationError = userMessage(for: error)
            return false
        }
    }

    private func deletePendingGroup() {
        guard let group = deletingGroup else { return }
        deletingGroup = nil
        do {
            try viewModel.relationshipsFeature.deleteGroup(id: group.id)
            if selectedGroupID == group.id {
                selectedGroupID = nil
            }
        } catch {
            operationError = userMessage(for: error)
        }
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }

    private var deletingCharacterBinding: Binding<Bool> {
        Binding(
            get: { deletingCharacter != nil },
            set: { if !$0 { deletingCharacter = nil } }
        )
    }

    private var deletingGroupBinding: Binding<Bool> {
        Binding(
            get: { deletingGroup != nil },
            set: { if !$0 { deletingGroup = nil } }
        )
    }

    private var currentOperationError: String? {
        operationError ?? viewModel.characterManagementFeature.errorMessage
            ?? viewModel.relationshipsFeature.operationError
    }

    private var operationErrorBinding: Binding<Bool> {
        Binding(
            get: { currentOperationError != nil },
            set: { isPresented in
                if !isPresented {
                    operationError = nil
                    viewModel.characterManagementFeature.clearError()
                    viewModel.relationshipsFeature.clearOperationError()
                }
            }
        )
    }

    /// Builds the relationship overview shown on non-library detail pages;
    /// unavailable data degrade to plain labels instead of fake values.
    private func relationshipOverview(for characterID: String) -> RelationshipDetailOverview {
        let feature = viewModel.relationshipsFeature
        let state = feature.relationshipStates[characterID]
        let growth = feature.growthDetails.flatMap { $0.characterID == characterID ? $0 : nil }
        let availabilityLabel: String
        switch state?.availability {
        case .paused: availabilityLabel = AppLocalization.string("关系已暂停")
        case .ended: availabilityLabel = AppLocalization.string("关系已结束")
        case .active, .none: availabilityLabel = AppLocalization.string("进行中")
        }
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        let events = (feature.relationshipEvents[characterID] ?? []).map { event in
            RelationshipDetailOverview.EventRow(
                id: event.id,
                title: Self.eventTitle(for: event, kindLabel: feature.kindLabel),
                dateText: dateFormatter.string(from: event.occurredAt)
            )
        }
        return RelationshipDetailOverview(
            kindLabel: state?.kind.map { feature.kindLabel($0) },
            availabilityLabel: availabilityLabel,
            isPaused: state?.availability == .paused,
            stageLabel: growth.map { DomainPresentationMapper.growthStageTitle($0.stage) },
            anniversaryText: growth?.firstConfirmationDate.map { dateFormatter.string(from: $0) },
            experiences: growth?.experiences ?? [],
            pendingProposal: feature.pendingProposals[characterID],
            events: events,
            canAdjust: state?.availability == .active || state?.availability == .paused,
            upgradeTargets: feature.allowedUpgradeTargets(characterID: characterID),
            reductionTargets: feature.allowedReductionTargets(characterID: characterID)
        )
    }

    private static func eventTitle(
        for event: RelationshipEvent,
        kindLabel: @escaping (RelationshipKind) -> String
    ) -> String {
        let target = event.relationshipKind.map { kindLabel($0) } ?? ""
        let key: String
        switch (event.kind, event.actor) {
        case (.proposed, .user): key = "你发起了成为%@的提议"
        case (.proposed, .character): key = "对方提议成为%@"
        case (.confirmed, _): key = "双方确认了%@关系"
        case (.rejected, _): key = "拒绝了成为%@的提议"
        case (.withdrawn, _): key = "撤回了成为%@的提议"
        case (.reduced, _): key = target.isEmpty ? "关系已降级" : "关系降级为%@"
        case (.paused, _): key = "关系已暂停"
        case (.resumed, _): key = "关系已恢复"
        case (.ended, _): key = "关系已结束"
        }
        return target.isEmpty
            ? AppLocalization.string(key)
            : AppLocalization.format(key, target)
    }

    private func performRelationshipOperation(_ operation: () -> Bool) {
        _ = operation()
    }
}

private struct RelationshipGroupEditorPresentation: Identifiable {
    let group: EverlyRelationshipGroup?

    var id: String { group?.id ?? "new-relationship-group" }
}

private struct RelationshipGroupEditorSheet: View {
    let people: [PersonSummary]
    let group: EverlyRelationshipGroup?
    let onSave: (String, Set<String>) -> Bool

    @Environment(\.everlyClosePage) private var dismiss
    @State private var title: String
    @State private var selectedPersonIDs: Set<String>

    init(
        people: [PersonSummary],
        group: EverlyRelationshipGroup?,
        onSave: @escaping (String, Set<String>) -> Bool
    ) {
        self.people = people
        self.group = group
        self.onSave = onSave
        _title = State(initialValue: group?.title ?? "")
        _selectedPersonIDs = State(initialValue: Set(group?.characterIDs ?? []))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                Spacer()
                Text(group == nil ? "新建分组" : "编辑分组")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer()
                EverlyButton(role: .quiet, action: {
                    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedTitle.isEmpty else { return }
                    if onSave(trimmedTitle, selectedPersonIDs) {
                        dismiss()
                    }
                }) { Text("保存") }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("relationships.groupSave")
            }
            .padding(.horizontal, EverlyMetrics.pagePadding)
            .frame(height: EverlyMetrics.topBarHeight)

            ScrollView {
                VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("分组名称")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(EverlyTheme.textPrimary)
                        EverlyTextField(placeholder: "例如：常联系", text: $title)
                            .accessibilityIdentifier("relationships.groupName")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        EverlySectionHeader(
                            title: "选择联系人",
                            detail: AppLocalization.format("selected_people_count_format", selectedPersonIDs.count)
                        )
                        VStack(spacing: 0) {
                            ForEach(people) { person in
                                EverlyPressable(action: {
                                    if selectedPersonIDs.contains(person.id) {
                                        selectedPersonIDs.remove(person.id)
                                    } else {
                                        selectedPersonIDs.insert(person.id)
                                    }
                                }) {
                                    HStack(spacing: 10) {
                                        EverlyAvatar(shortName: person.shortName, style: person.avatarStyle, size: 38)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(person.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(EverlyTheme.textPrimary)
                                            Text(person.relationship)
                                                .font(.caption)
                                                .foregroundStyle(EverlyTheme.textSecondary)
                                        }
                                        Spacer()
                                        Image(systemName: selectedPersonIDs.contains(person.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(selectedPersonIDs.contains(person.id) ? EverlyTheme.blue : EverlyTheme.border)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 58)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("relationships.groupPerson.\(person.id)")
                            }
                        }
                        .everlySurface()
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            }
            .everlyPageBackground()
            .dismissKeyboardOnTap()

    }
}

private struct RelationshipRow: View {
    let person: PersonSummary
    let relationshipLabel: String?

    var body: some View {
        HStack(spacing: 12) {
            EverlyAvatar(shortName: person.shortName, style: person.avatarStyle, size: 50, isOnline: person.isOnline)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(person.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    if let relationshipLabel {
                        Text(relationshipLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(person.avatarStyle.tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(person.avatarStyle.background, in: Capsule())
                    }
                }
                Text(person.status)
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(EverlyTheme.textSecondary)
        }
        .padding(12)
        .frame(minHeight: 72)
        .everlySurface()
        .contentShape(Rectangle())
    }
}
