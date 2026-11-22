import SwiftUI

struct DisplaySettingsView: View {
    @Bindable var viewModel: DisplaySettingsViewModel
    let onBack: () -> Void

    var body: some View {
        SettingsPage(title: "外观与语言", onBack: onBack) {
            SettingsSection(title: "显示") {
                settingsRow("主题") {
                    EverlyDropdown(selection: selection(\.appearance), options: DisplayPreferences.Appearance.allCases) { appearance in
                        switch appearance {
                        case .system: localized("跟随系统")
                        case .light: localized("浅色")
                        case .dark: localized("深色")
                        }
                    }
                    .accessibilityIdentifier("display.appearance")
                }
                SettingsDivider()
                settingsRow("聊天字号") {
                    EverlyDropdown(selection: selection(\.chatTextSize), options: DisplayPreferences.ChatTextSize.allCases) { size in
                        switch size {
                        case .standard: localized("标准")
                        case .large: localized("较大")
                        case .extraLarge: localized("特大")
                        }
                    }
                    .accessibilityIdentifier("display.chatTextSize")
                }
                SettingsDivider()
                settingsRow("聊天背景") {
                    EverlyDropdown(selection: selection(\.chatBackground), options: DisplayPreferences.ChatBackground.allCases) { background in
                        background == .artwork
                            ? localized("久伴插画")
                            : localized("纯色")
                    }
                    .accessibilityIdentifier("display.chatBackground")
                }
            }
            SettingsSection(title: "语言") {
                settingsRow("界面语言") {
                    EverlyDropdown(selection: selection(\.language), options: InterfaceLanguage.allCases) { language in
                        switch language {
                        case .system: localized("跟随系统")
                        case .simplifiedChinese: "简体中文"
                        case .traditionalChinese: "繁體中文"
                        case .english: "English"
                        }
                    }
                    .accessibilityIdentifier("display.language")
                }
            }
        }
    }

    private func settingsRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer(minLength: 8)
            control()
        }
        .padding(12)
    }

    private func localized(_ key: String) -> String {
        let language = viewModel.preferences.language
        return language == .system
            ? AppLocalization.string(key)
            : AppLocalization.string(key, languageCode: language.rawValue)
    }

    private func selection<Value>(_ keyPath: WritableKeyPath<DisplayPreferences, Value>) -> Binding<Value> {
        Binding {
            viewModel.preferences[keyPath: keyPath]
        } set: {
            viewModel.set(keyPath, to: $0)
        }
    }
}
