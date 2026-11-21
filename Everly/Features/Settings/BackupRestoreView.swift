import SwiftUI
import UniformTypeIdentifiers

struct BackupRestoreView: View {
    let viewModel: BackupRestoreViewModel
    let beforeRestore: () async -> Void
    let onRestored: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPicker = false
    @State private var file: URL?
    @State private var password = ""

    var body: some View {
        SettingsPage(title: "从备份恢复", onBack: { dismiss() }) {
            if let completed = viewModel.completed {
                SettingsSection(title: "恢复完成") { summary(completed) }
                Button("好") { dismiss() }
            } else if viewModel.isBusy {
                let title: LocalizedStringKey = viewModel.isRestoring ? "正在合并备份…" : "正在验证备份…"
                ProgressView(title)
                    .accessibilityIdentifier("backup.restoreProgress")
                Button("取消", action: viewModel.cancel)
                    .accessibilityIdentifier("backup.cancelRestore")
            } else if let confirmation = viewModel.confirmation {
                SettingsSection(title: "确认合并恢复") { summary(confirmation) }
                EverlyButton(role: .prominent, action: {
                    viewModel.restore(beforeCommit: beforeRestore, onRestored: onRestored)
                }) {
                    Label("合并恢复", systemImage: "arrow.triangle.merge")
                }
                .accessibilityIdentifier("backup.commitRestore")
                Button("取消", action: viewModel.cancel)
                    .accessibilityIdentifier("backup.cancelRestore")
            } else {
                form
            }
        }
        .interactiveDismissDisabled(viewModel.isBusy)
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [UTType(exportedAs: "com.everlyai.encrypted-backup")]
        ) { result in
            switch result {
            case .success(let url): file = url
            case .failure: viewModel.fileSelectionFailed()
            }
        }
        .alert("无法完成操作", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )) {
            Button("好", action: viewModel.clearError)
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { viewModel.cancel() }
        }
        .onDisappear(perform: viewModel.reset)
    }

    private var form: some View {
        SettingsSection(title: "备份文件") {
            Button("选择备份文件") { showPicker = true }
                .accessibilityIdentifier("backup.selectFile")
            if let file {
                Text(file.lastPathComponent)
                    .font(.footnote)
                    .lineLimit(2)
                    .truncationMode(.middle)
                SettingsDivider()
                SecureField("输入备份密码", text: $password)
                    .accessibilityIdentifier("backup.restorePassword")
                EverlyButton(role: .prominent, action: {
                    viewModel.verify(file: file, password: password)
                    password = ""
                }) {
                    Label("验证备份", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("backup.verify")
                .disabled(password.isEmpty)
            }
        }
    }

    private func summary(_ value: BackupRestoreService.Summary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("新增记录", value: value.counts.inserted.formatted())
            LabeledContent("更新记录", value: value.counts.updated.formatted())
            LabeledContent("移除记录", value: value.counts.deleted.formatted())
            LabeledContent("跳过的冲突或时间异常", value: value.counts.skipped.values.reduce(0, +).formatted())
            if value.keylessServices > 0 {
                Text("如供应商要求 API Key，请在模型服务中补充。")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
        }
        .accessibilityIdentifier("backup.restoreSummary")
    }
}
