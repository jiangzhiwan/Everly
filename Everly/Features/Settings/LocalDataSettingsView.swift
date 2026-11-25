import SwiftUI

struct LocalDataSettingsView: View {
    @Bindable var viewModel: LocalDataSettingsViewModel
    let backupExportViewModel: BackupExportViewModel
    let backupRestoreViewModel: BackupRestoreViewModel
    let beforeRestore: () async -> Void
    let onRestored: () async -> Void
    let onClear: (Set<LocalDataCategory>, Bool) async -> Bool
    let onDeleteModelConfigurations: () async -> Bool
    let onBack: () -> Void

    @State private var selectedCategories: Set<LocalDataCategory> = []
    @State private var confirmation: LocalDataConfirmation?
    @State private var showBackup = false
    @State private var showRestore = false

    var body: some View {
        SettingsPage(title: "本地数据", onBack: onBack) {
            summary
            usageSection
            SettingsSection(title: "加密备份") {
                SettingsActionRow(title: "导出加密备份", detail: "备份密码", icon: "lock.doc", tint: EverlyTheme.blue) {
                    showBackup = true
                }
                .disabled(viewModel.isClearing || backupExportViewModel.isExporting)
                .accessibilityIdentifier("localData.backup")
                SettingsDivider()
                SettingsActionRow(title: "从备份恢复", detail: "选择备份文件", icon: "arrow.down.document", tint: EverlyTheme.blue) {
                    showRestore = true
                }
                .disabled(viewModel.isClearing || backupRestoreViewModel.isBusy)
                .accessibilityIdentifier("localData.restore")
            }
            categorySection
            destructiveSection
            resourceSection
        }
        .task { await viewModel.load() }
        .everlySecondaryPage(isPresented: $showBackup) {
            BackupExportView(viewModel: backupExportViewModel)
        }
        .everlySecondaryPage(isPresented: $showRestore) {
            BackupRestoreView(viewModel: backupRestoreViewModel, beforeRestore: beforeRestore) {
                await onRestored()
                await viewModel.load()
            }
        }
        .overlay {
            if viewModel.isClearing {
                EverlyProgressView("正在清理…")
                    .padding(16)
                    .everlySurface(radius: 12)
            }
        }
        .everlyDialog(
            LocalizedStringKey(confirmation?.title ?? "删除"),
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { item in
            EverlyDialogAction("删除", role: .destructive) { execute(item) }
            EverlyDialogAction("取消", role: .cancel) {}
        } message: { item in
            Text(LocalizedStringKey(item.message))
        }
        .everlyDialog("无法完成操作", isPresented: errorBinding) {
            EverlyDialogAction("好") { viewModel.clearError() }
        } message: {
            Text(viewModel.errorMessage ?? AppLocalization.string("请稍后重试。"))
        }
    }

    private var summary: some View {
        VStack(spacing: 10) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(EverlyTheme.blue)
            Text("所有内容保存在此设备")
                .font(.headline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Text("聊天、关系、动态和媒体均不进行云同步。")
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .everlySurface()
    }

    private var usageSection: some View {
        SettingsSection(
            title: "存储用量",
            detail: ByteCountFormatter.string(
                fromByteCount: viewModel.usage.total,
                countStyle: .file
            )
        ) {
            ForEach(Array(LocalDataCategory.allCases.enumerated()), id: \.element) { index, category in
                storageRow(category)
                if index < LocalDataCategory.allCases.count { SettingsDivider() }
            }
            storageRow(title: "其他数据", bytes: viewModel.usage.other)
        }
    }

    private var resourceSection: some View {
        SettingsSection(title: "模型用量", detail: "按 UTC 日统计") {
            usageRow("聊天请求", value: viewModel.tally(.chatRequest), identifier: "localData.chatRequests")
            EverlyLabeledRow(title: "生成图片", value: viewModel.tally(.imageGeneration, media: true))
            EverlyLabeledRow(title: "转写音频", value: viewModel.tally(.speechRecognition, media: true))
            EverlyLabeledRow(title: "合成音频", value: viewModel.tally(.speechSynthesis, media: true))
            EverlyLabeledRow(title: "启动自动任务", value: viewModel.tally(.automaticTask))
            usageRow("已报告的输入 Token", value: viewModel.tokenTally(input: true), identifier: "localData.inputTokens")
            EverlyLabeledRow(title: "已报告的输出 Token", value: viewModel.tokenTally(input: false))
            Text("Token 数取自供应商响应。未报告时显示短横线。")
                .font(.footnote)
                .foregroundStyle(EverlyTheme.textSecondary)
        }
    }

    private func usageRow(_ title: String, value: String, identifier: String) -> some View {
        EverlyLabeledRow(title: title, value: value)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            .accessibilityValue(Text(value))
            .accessibilityIdentifier(identifier)
    }

    private var categorySection: some View {
        SettingsSection(title: "按类别清理", detail: "可同时选择多个类别") {
            ForEach(Array(LocalDataCategory.allCases.enumerated()), id: \.element) { index, category in
                EverlyPressable(action: {
                    if selectedCategories.contains(category) {
                        selectedCategories.remove(category)
                    } else {
                        selectedCategories.insert(category)
                    }
                }) {
                    HStack(spacing: 12) {
                        Image(systemName: category.icon)
                            .foregroundStyle(category.tint)
                            .frame(width: 28)
                        Text(LocalizedStringKey(category.title))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(EverlyTheme.textPrimary)
                        Spacer()
                        Image(systemName: selectedCategories.contains(category) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(
                                selectedCategories.contains(category)
                                    ? EverlyTheme.blue
                                    : EverlyTheme.textSecondary
                            )
                    }
                    .padding(12)
                    .contentShape(Rectangle())
                }
                .disabled(viewModel.isClearing)
                .accessibilityIdentifier("localData.category.\(category.rawValue)")
                if index < LocalDataCategory.allCases.count - 1 { SettingsDivider() }
            }
            SettingsDivider()
            SettingsActionRow(
                title: "清理所选类别",
                detail: selectedCategories.isEmpty ? "请先选择类别" : "执行前将再次确认",
                icon: "trash",
                tint: EverlyTheme.destructive
            ) {
                confirmation = .categories(selectedCategories)
            }
            .disabled(selectedCategories.isEmpty || viewModel.isClearing)
            .accessibilityIdentifier("localData.clearSelected")
        }
    }

    private var destructiveSection: some View {
        SettingsSection(title: "数据管理") {
            SettingsActionRow(
                title: "清空全部业务数据",
                detail: "保留模型配置和 API Key",
                icon: "trash.fill",
                tint: EverlyTheme.destructive
            ) {
                confirmation = .allBusinessData
            }
            .disabled(viewModel.isClearing)
            .accessibilityIdentifier("localData.clearAll")
            SettingsDivider()
            SettingsActionRow(
                title: "删除全部模型配置",
                detail: "删除 Base URL、API Key 和模型名称",
                icon: "key.slash.fill",
                tint: EverlyTheme.destructive
            ) {
                confirmation = .modelConfigurations
            }
            .disabled(viewModel.isClearing)
            .accessibilityIdentifier("localData.deleteModels")
        }
    }

    private func storageRow(_ category: LocalDataCategory) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(category.tint)
                .frame(width: 8, height: 8)
            Text(LocalizedStringKey(category.title))
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            Text(ByteCountFormatter.string(
                fromByteCount: viewModel.usage.bytes(for: category),
                countStyle: .file
            ))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(EverlyTheme.textSecondary)
        }
        .padding(12)
        .accessibilityIdentifier("localData.usage.\(category.rawValue)")
    }

    private func execute(_ item: LocalDataConfirmation) {
        switch item {
        case .categories(let categories):
            Task {
                if await onClear(categories, false) { selectedCategories = [] }
            }
        case .allBusinessData:
            Task {
                if await onClear(Set(LocalDataCategory.allCases), true) {
                    selectedCategories = []
                }
            }
        case .modelConfigurations:
            Task { _ = await onDeleteModelConfigurations() }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private func storageRow(title: String, bytes: Int64) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(EverlyTheme.textSecondary)
                .frame(width: 8, height: 8)
            Text(LocalizedStringKey(title))
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(EverlyTheme.textSecondary)
        }
        .padding(12)
        .accessibilityIdentifier("localData.usage.other")
    }
}

private enum LocalDataConfirmation: Identifiable {
    case categories(Set<LocalDataCategory>)
    case allBusinessData
    case modelConfigurations

    var id: String {
        switch self {
        case .categories(let categories):
            "categories-\(categories.map(\.rawValue).sorted().joined(separator: "-"))"
        case .allBusinessData: "all-business-data"
        case .modelConfigurations: "model-configurations"
        }
    }

    var title: String {
        switch self {
        case .categories: "清理所选类别？"
        case .allBusinessData: "清空全部业务数据？"
        case .modelConfigurations: "删除全部模型配置？"
        }
    }

    var message: String {
        switch self {
        case .categories(let categories):
            categories.contains(.chats)
                ? "所选内容及关联媒体将永久删除，聊天派生的记忆也会失效。"
                : "所选内容及关联媒体将从此设备永久删除。"
        case .allBusinessData: "角色、聊天、记忆、动态、个人资料和媒体将被永久删除，模型配置会保留。"
        case .modelConfigurations: "所有 Base URL、API Key 和模型名称将从此设备永久删除。"
        }
    }
}

private extension LocalDataCategory {
    var title: String {
        switch self {
        case .chats: "聊天"
        case .memories: "记忆与关系"
        case .moments: "动态"
        case .images: "图片"
        case .audio: "音频"
        case .files: "文件"
        }
    }

    var icon: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right.fill"
        case .memories: "sparkles"
        case .moments: "text.bubble.fill"
        case .images: "photo.fill"
        case .audio: "waveform"
        case .files: "doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .chats: EverlyTheme.blue
        case .memories: EverlyTheme.amber
        case .moments: EverlyTheme.rose
        case .images: EverlyTheme.violet
        case .audio: EverlyTheme.mint
        case .files: EverlyTheme.blue
        }
    }
}
