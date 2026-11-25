import SwiftUI
import UniformTypeIdentifiers

struct BackupRestoreView: View {
    let viewModel: BackupRestoreViewModel
    let beforeRestore: () async -> Void
    let onRestored: () async -> Void

    @Environment(\.everlyClosePage) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPicker = false
    @State private var file: URL?
    @State private var password = ""

    var body: some View {
        SettingsPage(title: "从备份恢复", onBack: { dismiss() }) {
            if let completed = viewModel.completed {
                SettingsSection(title: "恢复完成") { summary(completed) }
                EverlyButton(role: .quiet) { dismiss() } label: {
                    Text("好")
                }
            } else if viewModel.isBusy {
                EverlyProgressView(
                    viewModel.isRestoring
                        ? AppLocalization.string("正在合并备份…")
                        : AppLocalization.string("正在验证备份…")
                )
                .accessibilityIdentifier("backup.restoreProgress")
                EverlyButton(role: .quiet, action: viewModel.cancel) {
                    Text("取消")
                }
                .accessibilityIdentifier("backup.cancelRestore")
            } else if let confirmation = viewModel.confirmation {
                SettingsSection(title: "确认合并恢复") { summary(confirmation) }
                EverlyButton(role: .prominent, action: {
                    viewModel.restore(beforeCommit: beforeRestore, onRestored: onRestored)
                }) {
                    Label("合并恢复", systemImage: "arrow.triangle.merge")
                }
                .accessibilityIdentifier("backup.commitRestore")
                EverlyButton(role: .quiet, action: viewModel.cancel) {
                    Text("取消")
                }
                .accessibilityIdentifier("backup.cancelRestore")
            } else {
                form
            }
        }
        .everlyPageBackDisabled(viewModel.isBusy)
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [UTType(exportedAs: "com.everlyai.encrypted-backup")]
        ) { result in
            switch result {
            case .success(let url): file = url
            case .failure: viewModel.fileSelectionFailed()
            }
        }
        .everlyDialog("无法完成操作", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )) {
            EverlyDialogAction("好", action: viewModel.clearError)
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
            EverlyButton(role: .quiet) { showPicker = true } label: {
                Label(AppLocalization.string("选择备份文件"), systemImage: "folder")
            }
            .accessibilityIdentifier("backup.selectFile")
            if let file {
                Text(file.lastPathComponent)
                    .font(.footnote)
                    .lineLimit(2)
                    .truncationMode(.middle)
                SettingsDivider()
                EverlyTextField(placeholder: AppLocalization.string("输入备份密码"), text: $password, isSecure: true)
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
            EverlyLabeledRow(title: "新增记录", value: value.counts.inserted.formatted())
            EverlyLabeledRow(title: "更新记录", value: value.counts.updated.formatted())
            EverlyLabeledRow(title: "移除记录", value: value.counts.deleted.formatted())
            EverlyLabeledRow(title: "跳过的冲突或时间异常", value: value.counts.skipped.values.reduce(0, +).formatted())
            if value.keylessServices > 0 {
                Text("如供应商要求 API Key，请在模型服务中补充。")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
        }
        .accessibilityIdentifier("backup.restoreSummary")
    }
}
