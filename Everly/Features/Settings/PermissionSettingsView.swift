import SwiftUI

struct PermissionSettingsView: View {
    @Bindable var viewModel: LifeDataSettingsViewModel
    let onBack: () -> Void

    var body: some View {
        SettingsPage(title: "权限与生活数据", onBack: onBack) {
            VStack(alignment: .leading, spacing: 6) {
                Text("由你决定分享多少")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text("生活数据按能力单独授权，关闭后不影响聊天和已有内容。")
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SettingsSection(title: "生活数据") {
                ForEach(Array(LifeDataCapability.allCases.enumerated()), id: \.element.id) { index, capability in
                    capabilityRow(capability)
                    if index < LifeDataCapability.allCases.count - 1 {
                        SettingsDivider()
                    }
                }
            }
        }
        .task {
            if viewModel.loadState == .idle {
                viewModel.load()
            }
            await viewModel.refreshEnabledPreviews()
        }
        .everlyDialog("生活数据设置失败", isPresented: errorBinding) {
            EverlyDialogAction("好") { viewModel.clearError() }
        } message: {
            Text(viewModel.errorMessage ?? AppLocalization.string("请稍后重试。"))
        }
    }

    private func capabilityRow(_ capability: LifeDataCapability) -> some View {
        let presentation = presentation(for: capability)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: presentation.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(presentation.tint)
                    .frame(width: 34, height: 34)
                    .background(
                        presentation.tint.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(LocalizedStringKey(presentation.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(EverlyTheme.textPrimary)
                        Text(viewModel.statusTitle(for: capability))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(statusTint(for: capability))
                    }
                    Text(LocalizedStringKey(presentation.detail))
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if viewModel.activeCapabilities.contains(capability) {
                    EverlyProgressView()
                        .frame(width: 40, height: 32)
                } else {
                    EverlyToggle(isOn: enabledBinding(for: capability))
                    .disabled(!viewModel.canChange(capability))
                    .accessibilityIdentifier("permissions.\(capability.rawValue)")
                }
            }

            if let preview = viewModel.previews[capability] {
                previewRow(text: preview, capability: capability, isError: false)
            } else if let error = viewModel.previewErrors[capability] {
                previewRow(text: error, capability: capability, isError: true)
            }
        }
        .padding(12)
    }

    private func previewRow(
        text: String,
        capability: LifeDataCapability,
        isError: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(isError ? EverlyTheme.amber : EverlyTheme.mint)
            Text(text)
                .font(.caption)
                .foregroundStyle(isError ? EverlyTheme.textSecondary : EverlyTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            EverlyIconButton(icon: "arrow.clockwise", accessibilityLabel: "刷新生活数据", tint: EverlyTheme.blue) {
                Task { await viewModel.refreshPreview(for: capability) }
            }
            .disabled(viewModel.activeCapabilities.contains(capability))
            .accessibilityLabel("刷新生活数据")
            .accessibilityIdentifier("permissions.\(capability.rawValue).refresh")
        }
        .padding(.leading, 46)
    }

    private func enabledBinding(for capability: LifeDataCapability) -> Binding<Bool> {
        Binding(
            get: { viewModel.isEnabled(capability) },
            set: { value in
                Task { await viewModel.setEnabled(value, capability: capability) }
            }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private func statusTint(for capability: LifeDataCapability) -> Color {
        switch viewModel.authorizationStatus(for: capability) {
        case .denied, .restricted:
            EverlyTheme.rose
        case .unavailable:
            EverlyTheme.amber
        case .authorized where viewModel.isEnabled(capability):
            EverlyTheme.mint
        case .notDetermined, .authorized:
            EverlyTheme.textSecondary
        }
    }

    private func presentation(for capability: LifeDataCapability) -> (
        title: String,
        detail: String,
        icon: String,
        tint: Color
    ) {
        switch capability {
        case .location:
            ("位置", "仅使用城市级位置，不保存精确轨迹", "location.fill", EverlyTheme.blue)
        case .weather:
            ("天气", "使用当前位置获取 Open-Meteo 天气", "cloud.sun.fill", EverlyTheme.amber)
        case .calendar:
            ("日历", "读取未来七天的日程时间和标题", "calendar", EverlyTheme.violet)
        case .health:
            ("健康摘要", "读取当天步数、睡眠和锻炼摘要", "heart.text.square.fill", EverlyTheme.rose)
        }
    }
}
