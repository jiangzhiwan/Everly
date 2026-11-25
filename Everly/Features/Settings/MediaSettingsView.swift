import SwiftUI

struct MediaSettingsView: View {
    @Bindable var viewModel: ProfileFeatureViewModel
    let onBack: () -> Void

    @State private var errorMessage: String?

    var body: some View {
        SettingsPage(title: "语音与媒体", onBack: onBack) {
            SettingsSection(title: "语音") {
                SettingsToggleRow(title: "自动播放语音", detail: "收到语音消息时直接播放", icon: "speaker.wave.2.fill", tint: EverlyTheme.blue, accessibilityIdentifier: "media.autoplayVoice", isOn: settingBinding(\.autoplayVoice))
                SettingsDivider()
                SettingsToggleRow(title: "显示语音转写", detail: "在语音消息下方展示文字内容", icon: "captions.bubble.fill", tint: EverlyTheme.mint, accessibilityIdentifier: "media.showsTranscription", isOn: settingBinding(\.showsTranscription))
            }

            SettingsSection(title: "网络") {
                SettingsToggleRow(title: "使用蜂窝网络下载", detail: "关闭后仅在 Wi-Fi 下下载媒体", icon: "antenna.radiowaves.left.and.right", tint: EverlyTheme.amber, accessibilityIdentifier: "media.downloadsOnCellular", isOn: settingBinding(\.downloadsOnCellular))
            }
        }
        .everlyDialog("无法保存设置", isPresented: errorBinding) {
            EverlyDialogAction("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? AppLocalization.string("请稍后重试。"))
        }
    }

    private func settingBinding(_ keyPath: WritableKeyPath<EverlyAppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { viewModel.settings[keyPath: keyPath] },
            set: { value in
                var settings = viewModel.settings
                settings[keyPath: keyPath] = value
                settings.updatedAt = .now
                do {
                    try viewModel.saveSettings(settings)
                } catch {
                    errorMessage = EverlyError.persistenceFailed.localizedDescription
                }
            }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }
}
