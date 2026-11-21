import Foundation

struct DisplayPreferences: Equatable, Codable, Sendable {
    enum Appearance: String, CaseIterable, Codable, Sendable {
        case system, light, dark
    }

    enum ChatTextSize: String, CaseIterable, Codable, Sendable {
        case standard, large, extraLarge
    }

    enum ChatBackground: String, CaseIterable, Codable, Sendable {
        case artwork, plain
    }

    var appearance: Appearance = .system
    var chatTextSize: ChatTextSize = .standard
    var chatBackground: ChatBackground = .artwork
    var language: InterfaceLanguage = .system
}
