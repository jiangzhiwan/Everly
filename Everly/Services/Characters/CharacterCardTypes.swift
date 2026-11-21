import Foundation

protocol CharacterCardImporting: Sendable {
    func importLocalFile(at url: URL) async throws -> ParsedCharacterCard
    func importRemoteFile(from value: String) async throws -> ParsedCharacterCard
}

/// Provider-neutral fields represented by a Character Card V2 document.
struct ParsedCharacterCard: Equatable, Sendable {
    var name: String
    var status: String
    var persona: String
    var scenario: String
    var firstMessage: String
    var exampleDialogue: String
    var systemPrompt: String
    var lorebookJSON: Data?
    var alternateGreetings: [String]
    var extensionsJSON: Data?
    var avatarData: Data?
}

/// Editable character fields kept independent of SwiftUI controls and persistence records.
struct CharacterEditorDraft: Equatable, Sendable {
    var name: String
    var ageText: String
    var identity: CharacterIdentity
    var status: String
    var persona: String
    var scenario: String
    var firstMessage: String
    var exampleDialogue: String
    var systemPrompt: String
    var lorebookJSONText: String
    var alternateGreetingsText: String
    var extensionsJSONText: String
    var avatarData: Data?
    var removesAvatar: Bool
    var avatarStyle: String
    var chatModelOverride: String
    var ttsVoice: String
    var proactiveMessagesEnabled: Bool
    var proactiveMinimumHours: Int
    var proactiveMaximumHours: Int
    var momentsEnabled: Bool
    var momentMinimumHours: Int
    var momentMaximumHours: Int

    init(character: EverlyCharacter? = nil, avatarData: Data? = nil) {
        name = character?.name ?? ""
        identity = character?.identity ?? CharacterIdentity()
        ageText = character?.identity?.age.map(String.init) ?? ""
        status = character?.status ?? ""
        persona = character?.persona ?? ""
        scenario = character?.scenario ?? ""
        firstMessage = character?.firstMessage ?? ""
        exampleDialogue = character?.exampleDialogue ?? ""
        systemPrompt = character?.systemPrompt ?? ""
        lorebookJSONText = Self.jsonText(character?.lorebookJSON)
        alternateGreetingsText = character?.alternateGreetings.joined(separator: "\n") ?? ""
        extensionsJSONText = Self.jsonText(character?.extensionsJSON)
        self.avatarData = avatarData
        removesAvatar = false
        avatarStyle = character?.avatarStyle ?? AvatarStyle.rose.rawValue
        chatModelOverride = character?.chatModelOverride ?? ""
        ttsVoice = character?.ttsVoice ?? ""
        proactiveMessagesEnabled = character?.proactiveMessagesEnabled ?? false
        proactiveMinimumHours = character?.proactiveMinimumHours ?? 8
        proactiveMaximumHours = character?.proactiveMaximumHours ?? 24
        momentsEnabled = character?.momentsEnabled ?? true
        momentMinimumHours = character?.momentMinimumHours ?? 8
        momentMaximumHours = character?.momentMaximumHours ?? 24
    }

    init(card: ParsedCharacterCard) {
        self.init()
        name = card.name
        status = card.status
        persona = card.persona
        scenario = card.scenario
        firstMessage = card.firstMessage
        exampleDialogue = card.exampleDialogue
        systemPrompt = card.systemPrompt
        lorebookJSONText = Self.jsonText(card.lorebookJSON)
        alternateGreetingsText = card.alternateGreetings.joined(separator: "\n")
        extensionsJSONText = Self.jsonText(card.extensionsJSON)
        avatarData = card.avatarData
    }

    private static func jsonText(_ data: Data?) -> String {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data),
              let formatted = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: formatted, encoding: .utf8) else {
            return ""
        }
        return text
    }
}

extension CharacterEditorDraft {
    func confirmedIdentity() throws -> CharacterIdentity {
        var definition = identity.trimmed
        let age = ageText.trimmingCharacters(in: .whitespacesAndNewlines)
        let maximumAgeDigits = String(Int.max).count
        guard !age.isEmpty, age.count <= maximumAgeDigits else {
            throw CharacterDefinitionError.adultAgeRequired
        }
        let digits = age.unicodeScalars.compactMap { scalar -> String? in
            guard scalar.properties.numericType == .decimal,
                  let digit = scalar.properties.numericValue,
                  (0...9).contains(digit) else { return nil }
            return String(Int(digit))
        }
        guard digits.count == age.unicodeScalars.count else { throw CharacterDefinitionError.adultAgeRequired }
        definition.age = Int(digits.joined())
        guard definition.isAdult else { throw CharacterDefinitionError.adultAgeRequired }
        guard definition.fitsTextLimits else { throw CharacterDefinitionError.detailsTooLong }
        return definition
    }

    var activityPreferences: CharacterActivityPreferences {
        CharacterActivityPreferences(
            proactiveEnabled: proactiveMessagesEnabled,
            proactiveMinimum: proactiveMinimumHours,
            proactiveMaximum: proactiveMaximumHours,
            momentsEnabled: momentsEnabled,
            momentMinimum: momentMinimumHours,
            momentMaximum: momentMaximumHours
        )
    }
}

enum CharacterCardError: Error, Equatable, LocalizedError, Sendable {
    case fileEmpty
    case fileTooLarge
    case invalidJSON
    case unsupportedSpecification
    case missingName
    case invalidPNG
    case missingPNGMetadata
    case invalidPNGMetadata
    case invalidURL
    case insecurePublicHTTP
    case downloadFailed
    case invalidHTTPStatus(Int)
    case unsupportedContentType
    case invalidLorebook
    case invalidExtensions
    case invalidAvatar

    var errorDescription: String? {
        switch self {
        case .fileEmpty:
            AppLocalization.string("角色卡文件为空。")
        case .fileTooLarge:
            AppLocalization.string("角色卡文件过大。")
        case .invalidJSON:
            AppLocalization.string("角色卡 JSON 无法解析。")
        case .unsupportedSpecification:
            AppLocalization.string("仅支持 Character Card V2。")
        case .missingName:
            AppLocalization.string("角色卡缺少角色名称。")
        case .invalidPNG:
            AppLocalization.string("PNG 角色卡文件无效。")
        case .missingPNGMetadata:
            AppLocalization.string("PNG 中没有 Character Card V2 元数据。")
        case .invalidPNGMetadata:
            AppLocalization.string("PNG 角色卡元数据无法解析。")
        case .invalidURL:
            AppLocalization.string("角色卡下载地址无效。")
        case .insecurePublicHTTP:
            AppLocalization.string("公网角色卡地址必须使用 HTTPS。")
        case .downloadFailed:
            AppLocalization.string("角色卡下载失败。")
        case .invalidHTTPStatus(let statusCode):
            AppLocalization.format("character_card_http_status_format", statusCode)
        case .unsupportedContentType:
            AppLocalization.string("该地址不是可直接下载的 PNG 或 JSON 文件。")
        case .invalidLorebook:
            AppLocalization.string("Lorebook 必须是有效的 JSON 对象。")
        case .invalidExtensions:
            AppLocalization.string("扩展字段必须是有效的 JSON 对象。")
        case .invalidAvatar:
            AppLocalization.string("请选择有效的图片作为头像。")
        }
    }
}
