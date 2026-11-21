import SwiftUI

struct DisplaySettingsView: View {
    @Bindable var viewModel: DisplaySettingsViewModel
    let onBack: () -> Void

    var body: some View {
        SettingsPage(title: "外观与语言", onBack: onBack) {
            SettingsSection(title: "显示") {
                Picker("主题", selection: selection(\.appearance)) {
                    Text("跟随系统").tag(DisplayPreferences.Appearance.system)
                    Text("浅色").tag(DisplayPreferences.Appearance.light)
                    Text("深色").tag(DisplayPreferences.Appearance.dark)
                }
                .accessibilityIdentifier("display.appearance")
                .accessibilityValue(appearanceLabel)
                .padding(12)
                SettingsDivider()
                Picker("聊天字号", selection: selection(\.chatTextSize)) {
                    Text("标准").tag(DisplayPreferences.ChatTextSize.standard)
                    Text("较大").tag(DisplayPreferences.ChatTextSize.large)
                    Text("特大").tag(DisplayPreferences.ChatTextSize.extraLarge)
                }
                .accessibilityIdentifier("display.chatTextSize")
                .padding(12)
                SettingsDivider()
                Picker("聊天背景", selection: selection(\.chatBackground)) {
                    Text("久伴插画").tag(DisplayPreferences.ChatBackground.artwork)
                    Text("纯色").tag(DisplayPreferences.ChatBackground.plain)
                }
                .accessibilityIdentifier("display.chatBackground")
                .padding(12)
            }
            SettingsSection(title: "语言") {
                Picker("界面语言", selection: selection(\.language)) {
                    Text("跟随系统").tag(InterfaceLanguage.system)
                    Text(verbatim: "简体中文").tag(InterfaceLanguage.simplifiedChinese)
                    Text(verbatim: "繁體中文").tag(InterfaceLanguage.traditionalChinese)
                    Text(verbatim: "English").tag(InterfaceLanguage.english)
                }
                .accessibilityIdentifier("display.language")
                .padding(12)
            }
        }
    }

    private var appearanceLabel: LocalizedStringKey {
        switch viewModel.preferences.appearance {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    private func selection<Value>(_ keyPath: WritableKeyPath<DisplayPreferences, Value>) -> Binding<Value> {
        Binding {
            viewModel.preferences[keyPath: keyPath]
        } set: {
            viewModel.set(keyPath, to: $0)
        }
    }
}
