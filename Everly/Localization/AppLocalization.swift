import Foundation

enum InterfaceLanguage: String, CaseIterable, Codable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"

    static let preferenceKey = "Everly.Display.Language"
    var locale: Locale? { self == .system ? nil : Locale(identifier: rawValue) }
}

/// Resolves product-authored copy while leaving user and character content untouched.
enum AppLocalization {
    static let supportedLanguageCodes = ["zh-Hans", "zh-Hant", "en"]

    static func string(_ key: String, bundle: Bundle = .main) -> String {
        if bundle == .main,
           let code = preferredLanguageCode(),
           let path = bundle.url(forResource: code, withExtension: "lproj"),
           let localizedBundle = Bundle(url: path) {
            return localizedBundle.localizedString(forKey: key, value: key, table: nil)
        }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func string(
        _ key: String,
        languageCode: String,
        bundle: Bundle = .main
    ) -> String {
        guard let resourceURL = bundle.url(forResource: languageCode, withExtension: "lproj"),
              let localizedBundle = Bundle(url: resourceURL) else {
            return key
        }
        return localizedBundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(
            format: string(key),
            locale: preferredLanguageCode().map(Locale.init(identifier:)) ?? .autoupdatingCurrent,
            arguments: arguments
        )
    }

    static func preferredLanguageCode(defaults: UserDefaults = .standard) -> String? {
        guard let code = defaults.string(forKey: InterfaceLanguage.preferenceKey),
              supportedLanguageCodes.contains(code) else { return nil }
        return code
    }
}
