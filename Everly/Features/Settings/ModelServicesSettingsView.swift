import SwiftUI

struct ModelServicesSettingsView: View {
    @Bindable var viewModel: ModelServicesSettingsViewModel
    let onBack: () -> Void
    @Environment(\.everlyBackGestureProgress) private var backProgress
    @Environment(\.everlyBackGestureWidth) private var backWidth
    @Environment(\.everlyBackGestureTarget) private var backGestureTarget

    var body: some View {
        ZStack {
            settingsRoot
                .id("model-services-root")
                .offset(x: rootOffset)
                .allowsHitTesting(viewModel.selectedCapability == nil)
                .accessibilityHidden(viewModel.selectedCapability != nil)
                .zIndex(0)

            if let capability = viewModel.selectedCapability {
                ModelServiceEditorPage(
                    capability: capability,
                    viewModel: viewModel,
                    onBack: {
                        withAnimation(EverlyKitMotion.page) {
                            viewModel.selectedCapability = nil
                        }
                    }
                )
                .id(capability)
                .offset(x: destinationOffset)
                .transition(EverlyNavigationTransition.secondaryPage)
                .zIndex(1)
            }
        }
        .task { viewModel.load() }
    }

    private var rootOffset: CGFloat {
        if editorBackProgress > 0 {
            return -EverlyNavigationTransition.parallaxDistance * (1 - editorBackProgress)
        }
        return viewModel.selectedCapability == nil
            ? 0
            : -EverlyNavigationTransition.parallaxDistance
    }

    private var destinationOffset: CGFloat {
        editorBackProgress > 0 ? editorBackProgress * backWidth : 0
    }

    private var editorBackProgress: CGFloat {
        backGestureTarget == .modelServiceEditor ? backProgress : 0
    }

    private var settingsRoot: some View {
        SettingsPage(title: "模型服务", onBack: onBack) {
            VStack(alignment: .leading, spacing: 6) {
                Label("对话能力", systemImage: "cpu")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text("各项能力独立配置，未启用的能力不会影响其他页面。")
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if case .failed(let message) = viewModel.loadState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.destructive)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsSection(title: "服务列表") {
                ForEach(Array(ModelCapability.allCases.enumerated()), id: \.element) { index, capability in
                    serviceRow(capability)
                    if index < ModelCapability.allCases.count - 1 { SettingsDivider() }
                }
            }
        }
    }

    private func serviceRow(_ capability: ModelCapability) -> some View {
        EverlyPressable(action: {
            withAnimation(EverlyKitMotion.page) {
                viewModel.selectedCapability = capability
            }
        }) {
            HStack(spacing: 12) {
                Image(systemName: capability.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(capability.tint)
                    .frame(width: 34, height: 34)
                    .background(
                        capability.tint.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(capability.title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Text(verbatim: viewModel.detail(for: capability))
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(verbatim: viewModel.status(for: capability))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(
                        viewModel.isEffectivelyEnabled(capability)
                            ? EverlyTheme.mint
                            : EverlyTheme.textSecondary
                    )
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(EverlyKitPressStyle())
        .accessibilityIdentifier("models.\(capability.rawValue)")
    }
}

private struct ModelServiceEditorPage: View {
    let capability: ModelCapability
    @Bindable var viewModel: ModelServicesSettingsViewModel
    let onBack: () -> Void
    @State private var draft: ModelServiceDraft
    @State private var presentedError: String?
    @State private var isDeleteConfirmationPresented = false
    @State private var manualDiscoveryTask: Task<Void, Never>?

    init(capability: ModelCapability, viewModel: ModelServicesSettingsViewModel, onBack: @escaping () -> Void) {
        self.capability = capability
        self.viewModel = viewModel
        self.onBack = onBack
        _draft = State(initialValue: viewModel.draft(for: capability))
    }

    var body: some View {
        VStack(spacing: 0) {
            editorTopBar

            ScrollView {
                VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                    if capability == .vision {
                        Section {
                            HStack {
                                Text("跟随对话模型")
                                Spacer()
                                EverlyToggle(isOn: $draft.followsChatConfiguration)
                            }
                        } footer: {
                            Text("开启后，图片理解使用对话模型的连接和模型名称。")
                        }
                    }

                    Section("连接") {
                        EverlyTextField(placeholder: "Base URL", text: $draft.baseURL)
                            .accessibilityIdentifier("models.baseURL")
                        EverlyTextField(placeholder: "API Key", text: $draft.apiKey, isSecure: true)
                            .accessibilityIdentifier("models.apiKey")
                        EverlyTextField(placeholder: "模型名称", text: $draft.modelName)
                            .accessibilityIdentifier("models.modelName")

                        if !viewModel.availableModels.isEmpty {
                            EverlyDropdown("可用模型", selection: $draft.modelName, options: viewModel.availableModels.map(\.id), optionTitle: { $0 })
                        }
                    }
                    .disabled(capability == .vision && draft.followsChatConfiguration)

                    connectionStatus

                    Section {
                        HStack {
                            Text("启用此能力")
                            Spacer()
                            EverlyToggle(isOn: $draft.isEnabled)
                        }
                            .accessibilityIdentifier("models.enabled")
                    }

                    Section {
                        EverlyButton(role: .normal, action: {
                            manualDiscoveryTask?.cancel()
                            manualDiscoveryTask = Task {
                                await viewModel.discoverModels(using: draft)
                            }
                        }) { Text("检测连接") }
                        .disabled(capability == .vision && draft.followsChatConfiguration)
                        .accessibilityIdentifier("models.discover")
                    } footer: {
                        Text("自动发现失败时，仍可手动填写模型名称并保存。")
                    }

                    if viewModel.configuration(for: capability) != nil {
                        Section {
                            EverlyButton(role: .destructive, action: {
                                isDeleteConfirmationPresented = true
                            }) { Text("删除此能力配置") }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.clear)
            .dismissKeyboardOnTap()
        }
        .everlyPageBackground(respectsBottomInset: true)
        .onAppear { viewModel.resetConnectionState() }
        .onDisappear {
            manualDiscoveryTask?.cancel()
            viewModel.cancelDiscovery()
        }
        .task(id: draft.discoveryInputID) {
            guard !(capability == .vision && draft.followsChatConfiguration),
                  !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(700))
                try Task.checkCancellation()
                await viewModel.discoverModels(using: draft)
            } catch {
                return
            }
        }
        .everlyDialog("无法保存模型配置", isPresented: presentedErrorBinding) {
            EverlyDialogAction("好") { presentedError = nil }
        } message: {
            Text(presentedError ?? AppLocalization.string("请稍后重试。"))
        }
        .everlyDialog("删除此能力配置？", isPresented: $isDeleteConfirmationPresented) {
            EverlyDialogAction("取消", role: .cancel) { }
            EverlyDialogAction("删除", role: .destructive, action: deleteConfiguration)
        } message: {
            Text("Base URL、API Key 和模型名称将从此设备删除。")
        }
    }

    private var editorTopBar: some View {
        HStack(spacing: 6) {
            editorTopBarButton("取消", action: onBack)

            Spacer(minLength: 8)

            Text(LocalizedStringKey(capability.title))
                .font(.headline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            editorTopBarButton("保存", action: save)
        }
        .padding(.horizontal, 6)
        .frame(height: EverlyMetrics.topBarHeight)
    }

    private func editorTopBarButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        EverlyPressable(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        switch viewModel.connectionState {
        case .idle:
            EmptyView()
        case .loading:
            Section {
                HStack(spacing: 10) {
                    EverlyProgressView()
                    Text("正在发现可用模型…")
                }
            }
        case .loaded:
            Section {
                Label(
                    AppLocalization.format("discovered_model_count_format", viewModel.availableModels.count),
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(EverlyTheme.mint)
            }
        case .empty:
            Section {
                Label("服务未返回可用模型，可手动填写模型名称。", systemImage: "info.circle.fill")
                    .foregroundStyle(EverlyTheme.amber)
            }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(EverlyTheme.destructive)
            }
        }
    }

    private var presentedErrorBinding: Binding<Bool> {
        Binding(
            get: { presentedError != nil },
            set: { isPresented in
                if !isPresented { presentedError = nil }
            }
        )
    }

    private func save() {
        do {
            try viewModel.save(draft)
            onBack()
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    private func deleteConfiguration() {
        do {
            try viewModel.deleteConfiguration(for: capability)
            onBack()
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }
}

private extension ModelCapability {
    var title: String {
        switch self {
        case .chat: "对话模型"
        case .vision: "图片理解"
        case .imageGeneration: "图片生成"
        case .speechRecognition: "语音识别"
        case .speechSynthesis: "语音合成"
        }
    }

    var icon: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right.fill"
        case .vision: "eye.fill"
        case .imageGeneration: "photo.artframe"
        case .speechRecognition: "waveform.badge.mic"
        case .speechSynthesis: "speaker.wave.3.fill"
        }
    }

    var tint: Color {
        switch self {
        case .chat: EverlyTheme.blue
        case .vision: EverlyTheme.violet
        case .imageGeneration: EverlyTheme.rose
        case .speechRecognition: EverlyTheme.mint
        case .speechSynthesis: EverlyTheme.amber
        }
    }
}
