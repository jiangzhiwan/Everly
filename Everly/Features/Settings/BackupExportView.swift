import SwiftUI
import UIKit

struct BackupExportView: View {
    let viewModel: BackupExportViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        SettingsPage(title: "加密备份", onBack: { dismiss() }) {
            SettingsSection(title: "备份密码") {
                Text("备份包含聊天、记忆与媒体。API Key 不随备份导出。请妥善保存密码。")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                EverlyTextField(placeholder: AppLocalization.string("输入备份密码"), text: $password, isSecure: true)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("backup.password")
                SettingsDivider()
                EverlyTextField(placeholder: AppLocalization.string("再次输入备份密码"), text: $confirmation, isSecure: true)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("backup.confirmPassword")
            }
            .disabled(viewModel.isExporting)
            if viewModel.isExporting {
                progress
                EverlyButton(role: .quiet, action: viewModel.cancel) {
                    Text("取消")
                }
                .accessibilityIdentifier("backup.cancel")
            } else {
                EverlyButton(role: .prominent, action: begin) {
                    Label("导出加密备份", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("backup.export")
                .disabled(password.isEmpty || confirmation.isEmpty)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backup.exportSheet")
        .sheet(item: Binding(
            get: { viewModel.export },
            set: { if $0 == nil { viewModel.dismissExport() } }
        )) { export in
            BackupActivitySheet(file: export.url) { viewModel.dismissExport() }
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
        .onDisappear {
            viewModel.cancel()
            viewModel.dismissExport()
            viewModel.clearError()
        }
    }

    private func begin() {
        viewModel.start(password: password, confirmation: confirmation)
        if viewModel.isExporting {
            password = ""
            confirmation = ""
        }
    }

    @ViewBuilder
    private var progress: some View {
        switch viewModel.progress {
        case .checkingMedia(let done, let total) where total > 0:
            EverlyProgressBar(value: Double(done), total: Double(total), label: AppLocalization.string("正在检查媒体…"))
        case .encrypting(let done, let total) where total > 0:
            EverlyProgressBar(value: Double(done), total: Double(total), label: AppLocalization.string("正在加密备份…"))
        default:
            EverlyProgressView(AppLocalization.string("正在加密备份…"))
        }
    }
}

private struct BackupActivitySheet: UIViewControllerRepresentable {
    let file: URL
    let onFinish: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in onFinish() }
        }
        return activity
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
