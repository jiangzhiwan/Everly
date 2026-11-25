import PhotosUI
import SwiftUI

struct CharacterEditorPresentation: Identifiable {
    let id = UUID()
    let characterID: String?
    var importedDraft: CharacterEditorDraft? = nil
}

struct CharacterEditorSheet: View {
    @Bindable var viewModel: CharacterManagementViewModel
    let characterID: String?
    let importedDraft: CharacterEditorDraft?
    let onSaved: (String?) -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var draft = CharacterEditorDraft()
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isLoaded = false
    @State private var localError: String?
    @State private var isLoadingPhoto = false
    @State private var photoRequestID: UUID?
    @State private var creationDescription = ""
    @State private var suggestionTask: Task<Void, Never>?
    @State private var wasAssisted = false

    private var isCreating: Bool { characterID == nil }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    if isCreating {
                        Text("确认创建后，角色设定将锁定。")
                            .font(.footnote)
                            .foregroundStyle(EverlyTheme.textSecondary)
                        if importedDraft == nil { assistanceSection }
                        avatarSection
                            .disabled(viewModel.isBusy)
                        identitySection
                            .disabled(viewModel.isBusy)
                        personalitySection
                            .disabled(viewModel.isBusy)
                        conversationSection
                            .disabled(viewModel.isBusy)
                    }
                    proactiveSection
                        .disabled(viewModel.isBusy)
                    momentSection
                        .disabled(viewModel.isBusy)
                    if isCreating { advancedSection.disabled(viewModel.isBusy) }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .dismissKeyboardOnTap()
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .everlyPageBackground(respectsBottomInset: true)
        .everlyPageBackDisabled(viewModel.isBusy)
        .onDisappear { suggestionTask?.cancel() }
        .task {
            do {
                if let characterID {
                    draft = try viewModel.activityDraft(characterID: characterID)
                } else if let importedDraft {
                    draft = importedDraft
                }
                isLoaded = true
            } catch {
                localError = (error as? LocalizedError)?.errorDescription
                    ?? EverlyError.persistenceFailed.localizedDescription
            }
        }
        .task(id: selectedPhoto) {
            guard let item = selectedPhoto else { return }
            let requestID = UUID()
            photoRequestID = requestID
            isLoadingPhoto = true
            defer {
                if photoRequestID == requestID {
                    photoRequestID = nil
                    isLoadingPhoto = false
                }
            }
            do {
                let data = try await viewModel.selectedPhotoData(for: item)
                try Task.checkCancellation()
                guard photoRequestID == requestID else { return }
                draft.avatarData = data
                draft.removesAvatar = false
            } catch is CancellationError {
                return
            } catch {
                guard photoRequestID == requestID, !Task.isCancelled else { return }
                localError = (error as? LocalizedError)?.errorDescription
                    ?? CharacterCardError.invalidAvatar.localizedDescription
            }
        }
        .everlyDialog("无法完成操作", isPresented: localErrorBinding) {
            EverlyDialogAction("好") { localError = nil }
        } message: {
            Text(localError ?? AppLocalization.string("请稍后重试。"))
        }
    }

    private var topBar: some View {
        HStack {
            EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                .accessibilityIdentifier("characters.editor.cancel")
                .disabled(viewModel.isBusy)
            Spacer()
            Text(AppLocalization.string(isCreating ? (importedDraft == nil ? "新建角色" : "预览导入角色") : "角色活动设置"))
                .font(.headline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            EverlyButton(role: .quiet, action: {
                Task {
                    if let characterID {
                        guard await viewModel.saveActivity(characterID: characterID, preferences: draft.activityPreferences) else {
                            localError = viewModel.errorMessage
                            return
                        }
                        onSaved(nil)
                    } else {
                        let source: CharacterCreationSource = importedDraft != nil ? .characterCard : wasAssisted ? .assisted : .manual
                        guard let id = await viewModel.create(draft, source: source) else {
                            localError = viewModel.errorMessage
                            return
                        }
                        onSaved(id)
                    }
                    dismiss()
                }
            }) { Text(AppLocalization.string(isCreating ? "确认创建" : "保存")) }
            .disabled(!canSave || viewModel.isBusy || isLoadingPhoto)
            .accessibilityIdentifier("characters.save")
        }
        .padding(.horizontal, EverlyMetrics.pagePadding)
        .frame(height: EverlyMetrics.topBarHeight)
    }

    private var assistanceSection: some View {
        editorSection(title: "AI 辅助创作") {
            EditorMultilineField(
                title: "创作说明", placeholder: "描述想创建的角色，或说明要怎样调整当前草稿",
                text: $creationDescription, minimumHeight: 88, identifier: "characters.creativeBrief"
            )
            .disabled(viewModel.isBusy)
            if suggestionTask != nil {
                EverlyProgressView(AppLocalization.string("正在生成角色草稿…"))
                EverlyButton(role: .quiet, action: { suggestionTask?.cancel(); viewModel.cancelSuggestion() }) {
                    Label("停止生成", systemImage: "stop.circle")
                }
            } else {
                EverlyButton(role: .quiet, action: requestSuggestion) {
                    Label("生成或修改草稿", systemImage: "sparkles")
                }
                .disabled(!isLoaded || viewModel.isBusy || isLoadingPhoto
                    || creationDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("characters.suggest")
                Text("创作说明和当前草稿的文字设定将发送给你配置的对话服务。")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
        }
    }

    private func requestSuggestion() {
        guard suggestionTask == nil else { return }
        let input = creationDescription
        let base = draft
        suggestionTask = Task {
            defer { suggestionTask = nil }
            if let updated = await viewModel.suggestDraft(description: input, revising: base), !Task.isCancelled {
                draft = updated
                wasAssisted = true
            } else if !Task.isCancelled {
                localError = viewModel.errorMessage
            }
        }
    }

    private var avatarSection: some View {
        VStack(spacing: 12) {
            CharacterAvatarPreview(
                data: draft.removesAvatar ? nil : draft.avatarData,
                fallback: String(draft.name.prefix(1)),
                style: AvatarStyle(rawValue: draft.avatarStyle) ?? .rose
            )
            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("选择头像", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.blue)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(EverlyTheme.blueSoft, in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
                }
                .accessibilityIdentifier("characters.avatarPicker")

                if draft.avatarData != nil {
                    EverlyIconButton(icon: "trash", accessibilityLabel: "移除头像", tint: EverlyTheme.destructive) {
                        draft.avatarData = nil
                        draft.removesAvatar = true
                        selectedPhoto = nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var identitySection: some View {
        editorSection(title: "基本资料") {
            EditorTextField(title: "名称", placeholder: "角色名称", text: $draft.name, identifier: "characters.name")
            EditorTextField(title: "角色年龄", placeholder: "18 岁或以上", text: $draft.ageText, identifier: "characters.age")
            EditorTextField(title: "性别", placeholder: "可选", text: $draft.identity.gender)
            EditorTextField(title: "职业", placeholder: "可选", text: $draft.identity.occupation)
            EditorMultilineField(title: "外貌", placeholder: "可选", text: $draft.identity.appearance, minimumHeight: 80)
            EditorTextField(title: "声音描述", placeholder: "可选", text: $draft.identity.voice)
            EditorTextField(title: "性格与状态", placeholder: "例如：温和、慢热", text: $draft.status)
            EditorMultilineField(title: "角色描述", placeholder: "角色的人设、经历与表达方式", text: $draft.persona, minimumHeight: 112)
            EditorMultilineField(title: "场景", placeholder: "当前关系或故事场景", text: $draft.scenario, minimumHeight: 88)
        }
    }

    private var personalitySection: some View {
        editorSection(title: "人格与生活") {
            EditorTextField(title: "人格价值观", placeholder: "可选", text: $draft.identity.values)
            EditorTextField(title: "行为倾向", placeholder: "可选", text: $draft.identity.behavior)
            EditorTextField(title: "情绪需求", placeholder: "可选", text: $draft.identity.emotionalNeeds)
            EditorTextField(title: "依恋倾向", placeholder: "可选", text: $draft.identity.attachmentStyle)
            EditorMultilineField(title: "背景故事", placeholder: "可选", text: $draft.identity.backstory, minimumHeight: 88)
            EditorTextField(title: "兴趣", placeholder: "可选", text: $draft.identity.interests)
            EditorMultilineField(title: "生活日程", placeholder: "可选", text: $draft.identity.routine, minimumHeight: 80)
            EditorMultilineField(title: "社交规则", placeholder: "可选", text: $draft.identity.socialRules, minimumHeight: 80)
        }
    }

    private var conversationSection: some View {
        editorSection(title: "对话设定") {
            EditorMultilineField(title: "首句", placeholder: "第一次见面时说的话", text: $draft.firstMessage, minimumHeight: 88)
            EditorMultilineField(title: "备用开场白", placeholder: "每行一条", text: $draft.alternateGreetingsText, minimumHeight: 96)
            EditorMultilineField(title: "示例对话", placeholder: "用于表现角色的说话方式", text: $draft.exampleDialogue, minimumHeight: 120)
            EditorMultilineField(title: "系统提示词", placeholder: "仅在需要额外约束时填写", text: $draft.systemPrompt, minimumHeight: 96)
        }
    }

    private var advancedSection: some View {
        editorSection(title: "高级设置") {
            EditorTextField(title: "对话模型覆盖", placeholder: "留空时使用全局模型", text: $draft.chatModelOverride)
            EditorTextField(title: "TTS Voice", placeholder: "角色语音 voice 名称", text: $draft.ttsVoice)
            EditorMultilineField(title: "Lorebook JSON", placeholder: "有效的 JSON 对象", text: $draft.lorebookJSONText, minimumHeight: 120, monospaced: true)
            EditorMultilineField(title: "扩展字段 JSON", placeholder: "有效的 JSON 对象", text: $draft.extensionsJSONText, minimumHeight: 120, monospaced: true)
        }
    }

    private var proactiveSection: some View {
        editorSection(title: "主动联系") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("允许角色主动发消息")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Text("仅在 App 活跃时检查到期任务")
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
                Spacer()
                EverlyToggle(isOn: $draft.proactiveMessagesEnabled)
            }
            .accessibilityIdentifier("characters.proactiveEnabled")

            if draft.proactiveMessagesEnabled {
                EditorStepper(
                    title: "最短间隔",
                    value: $draft.proactiveMinimumHours,
                    range: 1...draft.proactiveMaximumHours,
                    identifier: "characters.proactiveMinimum"
                )
                EditorStepper(
                    title: "最长间隔",
                    value: $draft.proactiveMaximumHours,
                    range: draft.proactiveMinimumHours...168,
                    identifier: "characters.proactiveMaximum"
                )
            }
        }
    }

    private var momentSection: some View {
        editorSection(title: "动态发布") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("允许角色发布动态")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Text("默认随机间隔为 8 至 24 小时")
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
                Spacer()
                EverlyToggle(isOn: $draft.momentsEnabled)
            }
            .accessibilityIdentifier("characters.momentsEnabled")

            if draft.momentsEnabled {
                EditorStepper(
                    title: "最短间隔",
                    value: $draft.momentMinimumHours,
                    range: 1...draft.momentMaximumHours,
                    identifier: "characters.momentMinimum"
                )
                EditorStepper(
                    title: "最长间隔",
                    value: $draft.momentMaximumHours,
                    range: draft.momentMinimumHours...168,
                    identifier: "characters.momentMaximum"
                )
            }
        }
    }

    private func editorSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlySectionHeader(title: title)
            VStack(spacing: 14) {
                content()
            }
            .padding(14)
            .everlySurface()
        }
    }

    private var canSave: Bool {
        isLoaded && (!isCreating || !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var localErrorBinding: Binding<Bool> {
        Binding(
            get: { localError != nil },
            set: { if !$0 { localError = nil } }
        )
    }
}

struct CharacterURLImportSheet: View {
    let viewModel: CharacterManagementViewModel
    let onImport: (String) async -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var urlString = ""
    @State private var isURLFocused = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                    .disabled(isBusy)
                Text("从链接导入")
                    .font(.headline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, EverlyMetrics.pagePadding)
            .frame(height: EverlyMetrics.topBarHeight)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("PNG 或 JSON 直链")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    EverlyTextField(
                        placeholder: "https://example.com/character.json",
                        text: $urlString, submitLabel: .go, onSubmit: submit, focus: $isURLFocused
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("characters.importURL")
                    Text("仅支持可直接下载的 PNG 或 JSON 文件，不解析分享页面。")
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                    EverlyButton(role: .prominent, action: submit) { Text("导入") }
                        .disabled(!canImport || isBusy)
                        .accessibilityIdentifier("characters.importURLConfirm")
                }
                .padding(EverlyMetrics.pagePadding)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .everlyPageBackDisabled(isBusy)
    }

    private func submit() {
        guard canImport, !isBusy else { return }
        let value = urlString
        isURLFocused = false
        Task {
            await onImport(value)
            dismiss()
        }
    }

    private var isBusy: Bool { viewModel.isBusy }

    private var canImport: Bool {
        !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct ArchivedCharactersSheet: View {
    @Bindable var viewModel: CharacterManagementViewModel
    let onChanged: () -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @State private var deletingCharacter: EverlyCharacter?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Text("已归档角色")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer()
                EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("完成") }
            }
            .padding(.horizontal, EverlyMetrics.pagePadding)
            .frame(height: EverlyMetrics.topBarHeight)

            if viewModel.archivedCharacters.isEmpty {
                EverlyEmptyState(title: "没有已归档角色", subtitle: "归档角色会保留历史内容", icon: "archivebox")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(viewModel.archivedCharacters) { character in
                            HStack(spacing: 12) {
                                EverlyAvatar(
                                    shortName: String(character.name.prefix(1)),
                                    style: AvatarStyle(rawValue: character.avatarStyle) ?? .graphite,
                                    size: 48
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(character.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(EverlyTheme.textPrimary)
                                    Text(character.status.isEmpty ? AppLocalization.string("已归档") : character.status)
                                        .font(.caption)
                                        .foregroundStyle(EverlyTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                EverlyIconButton(icon: "arrow.uturn.backward", accessibilityLabel: "恢复角色", tint: EverlyTheme.blue) {
                                    if viewModel.setArchived(false, characterID: character.id) {
                                        onChanged()
                                    }
                                }
                                EverlyIconButton(icon: "trash", accessibilityLabel: "永久删除角色", tint: EverlyTheme.destructive) {
                                    deletingCharacter = character
                                }
                            }
                            .padding(12)
                            .everlySurface()
                        }
                    }
                    .padding(EverlyMetrics.pagePadding)
                }
            }
        }
        .everlyPageBackground()
        .dismissKeyboardOnTap()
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
            EverlyDialogAction("取消", role: .cancel) { deletingCharacter = nil }
        } message: {
            Text("永久删除无法撤销。选择是否一并清理该角色的相关内容。")
        }
    }

    private func deleteSelectedCharacter(cascadeRelatedData: Bool) {
        guard let character = deletingCharacter else { return }
        deletingCharacter = nil
        Task {
            if await viewModel.permanentlyDelete(
                characterID: character.id,
                cascadeRelatedData: cascadeRelatedData
            ) {
                onChanged()
            }
        }
    }

    private var deletingCharacterBinding: Binding<Bool> {
        Binding(
            get: { deletingCharacter != nil },
            set: { if !$0 { deletingCharacter = nil } }
        )
    }
}

private struct CharacterAvatarPreview: View {
    let data: Data?
    let fallback: String
    let style: AvatarStyle

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(fallback.isEmpty ? AppLocalization.string("角") : fallback)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(style.tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(style.background)
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(Circle())
        .overlay { Circle().stroke(style.tint.opacity(0.20), lineWidth: 1) }
    }
}

private struct EditorTextField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var identifier: String?

    var body: some View {
        EverlyTextField(title, placeholder: placeholder, text: $text)
            .accessibilityIdentifier(identifier ?? "")
    }
}

private struct EditorMultilineField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let minimumHeight: CGFloat
    var monospaced = false
    var identifier: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(LocalizedStringKey(title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            EverlyTextEditor(placeholder: placeholder, text: $text, minHeight: minimumHeight)
                .accessibilityIdentifier(identifier ?? placeholder)
                .font(monospaced ? .caption.monospaced() : .body)
        }
    }
}

private struct EditorStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let identifier: String

    var body: some View {
        let formattedValue = AppLocalization.format("hour_count_format", value)
        EverlyStepper(
            title,
            value: $value,
            in: range,
            accessibilityIdentifier: identifier,
            accessibilityLabel: "\(title), \(formattedValue)",
            accessibilityValue: formattedValue
        )
            .padding(.horizontal, 8)
            .background(EverlyTheme.surfaceStrong, in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
    }
}
