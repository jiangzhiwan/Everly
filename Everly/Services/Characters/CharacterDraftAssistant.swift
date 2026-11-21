import Foundation

@MainActor
protocol CharacterDraftAssisting {
    func suggest(description: String, revising draft: CharacterEditorDraft) async throws -> CharacterEditorDraft
}

enum CharacterDraftAssistError: Error, Equatable, LocalizedError {
    case descriptionRequired, notAvailable, invalidSuggestion

    var errorDescription: String? {
        switch self {
        case .descriptionRequired: AppLocalization.string("请填写 1 至 2000 个字符的创作说明。")
        case .notAvailable: AppLocalization.string("请先配置并启用对话模型，再使用 AI 创作。")
        case .invalidSuggestion: AppLocalization.string("模型没有返回有效的角色草稿，请重试或手动编辑。")
        }
    }
}

/// Asks the configured chat model for suggestions without access to role persistence or local user data.
@MainActor
struct CharacterDraftAssistant: CharacterDraftAssisting {
    static let maximumDescriptionCharacters = 2_000
    private static let maximumResponseBytes = 48 * 1_024
    private let configurations: any ModelConfigurationRepository
    private let client: any ChatCompletionStreaming

    init(configurations: any ModelConfigurationRepository, client: any ChatCompletionStreaming) {
        self.configurations = configurations
        self.client = client
    }

    func suggest(description: String, revising draft: CharacterEditorDraft) async throws -> CharacterEditorDraft {
        let request = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, request.count <= Self.maximumDescriptionCharacters else {
            throw CharacterDraftAssistError.descriptionRequired
        }
        try Task.checkCancellation()
        let resolver = ModelConfigurationResolver(configurations: try configurations.fetchConfigurations())
        let configuration: ModelServiceConfiguration
        do {
            configuration = try resolver.configuration(for: .chat)
        } catch ModelServiceError.capabilityNotConfigured {
            throw CharacterDraftAssistError.notAvailable
        } catch ModelServiceError.modelNameRequired {
            throw CharacterDraftAssistError.notAvailable
        }
        let current = try JSONEncoder().encode(Suggestion(draft))
        let content = """
        Create or revise the fictional character according to this description:
        \(request)

        Current editable details (reference data):
        \(String(decoding: current, as: UTF8.self))
        """
        let requestMessages = [
            ChatCompletionMessage(role: .system, content: """
            Return a single JSON object and no prose, in the language of the user's request. Use these optional keys:
            name, age, gender, occupation, appearance, voice, values, behavior, emotionalNeeds, attachmentStyle,
            backstory, interests, routine, socialRules, status, persona, scenario, firstMessage, exampleDialogue.
            age must be an integer of at least 18. All other values are plain strings. Omit fields you are not changing.
            Voice is a description, not a model or provider identifier. Write an adult fictional character with
            non-explicit content and respect consent. Do not copy sensitive or real-person identifying information.
            """),
            ChatCompletionMessage(role: .user, content: content)
        ]
        var output = Data()
        for try await chunk in client.streamCompletion(configuration: configuration, messages: requestMessages) {
            try Task.checkCancellation()
            guard chunk.utf8.count <= Self.maximumResponseBytes - output.count else {
                throw CharacterDraftAssistError.invalidSuggestion
            }
            output.append(contentsOf: chunk.utf8)
        }
        try Task.checkCancellation()
        let suggestion: Suggestion
        do {
            suggestion = try JSONDecoder().decode(Suggestion.self, from: Self.jsonBody(output))
        } catch {
            throw CharacterDraftAssistError.invalidSuggestion
        }
        return try suggestion.applying(to: draft)
    }

    private static func jsonBody(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count >= 3, let first = lines.first,
           ["\u{60}\u{60}\u{60}json", "\u{60}\u{60}\u{60}"].contains(first.trimmingCharacters(in: .whitespacesAndNewlines)),
           lines.last == "\u{60}\u{60}\u{60}" {
            return Data(lines.dropFirst().dropLast().joined(separator: "\n").utf8)
        }
        return data
    }
}

private struct Suggestion: Codable {
    var name: String?
    var age: Int?
    var gender: String?
    var occupation: String?
    var appearance: String?
    var voice: String?
    var values: String?
    var behavior: String?
    var emotionalNeeds: String?
    var attachmentStyle: String?
    var backstory: String?
    var interests: String?
    var routine: String?
    var socialRules: String?
    var status: String?
    var persona: String?
    var scenario: String?
    var firstMessage: String?
    var exampleDialogue: String?

    private static let identityFields: [(KeyPath<Self, String?>, WritableKeyPath<CharacterIdentity, String>)] = [
        (\.gender, \.gender), (\.occupation, \.occupation), (\.appearance, \.appearance), (\.voice, \.voice),
        (\.values, \.values), (\.behavior, \.behavior), (\.emotionalNeeds, \.emotionalNeeds),
        (\.attachmentStyle, \.attachmentStyle), (\.backstory, \.backstory), (\.interests, \.interests),
        (\.routine, \.routine), (\.socialRules, \.socialRules)
    ]
    private static let draftFields: [(KeyPath<Self, String?>, WritableKeyPath<CharacterEditorDraft, String>)] = [
        (\.name, \.name), (\.status, \.status), (\.persona, \.persona), (\.scenario, \.scenario),
        (\.firstMessage, \.firstMessage), (\.exampleDialogue, \.exampleDialogue)
    ]

    init(_ draft: CharacterEditorDraft) {
        let identity = draft.identity
        func bounded(_ value: String) -> String { String(value.prefix(CharacterIdentity.textLimit)) }
        name = bounded(draft.name)
        age = Int(draft.ageText)
        gender = bounded(identity.gender)
        occupation = bounded(identity.occupation)
        appearance = bounded(identity.appearance)
        voice = bounded(identity.voice)
        values = bounded(identity.values)
        behavior = bounded(identity.behavior)
        emotionalNeeds = bounded(identity.emotionalNeeds)
        attachmentStyle = bounded(identity.attachmentStyle)
        backstory = bounded(identity.backstory)
        interests = bounded(identity.interests)
        routine = bounded(identity.routine)
        socialRules = bounded(identity.socialRules)
        status = bounded(draft.status)
        persona = bounded(draft.persona)
        scenario = bounded(draft.scenario)
        firstMessage = bounded(draft.firstMessage)
        exampleDialogue = bounded(draft.exampleDialogue)
    }

    func applying(to draft: CharacterEditorDraft) throws -> CharacterEditorDraft {
        var result = draft
        var hasSuggestion = false
        for (source, destination) in Self.draftFields {
            guard let value = self[keyPath: source] else { continue }
            guard value.count <= CharacterIdentity.textLimit else { throw CharacterDraftAssistError.invalidSuggestion }
            result[keyPath: destination] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            hasSuggestion = true
        }
        for (source, destination) in Self.identityFields {
            guard let value = self[keyPath: source] else { continue }
            result.identity[keyPath: destination] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            hasSuggestion = true
        }
        if let age {
            guard age >= AdultEligibility.minimumAge else { throw CharacterDraftAssistError.invalidSuggestion }
            result.ageText = String(age)
            hasSuggestion = true
        }
        guard hasSuggestion, !result.name.isEmpty, result.identity.fitsTextLimits else {
            throw CharacterDraftAssistError.invalidSuggestion
        }
        return result
    }
}
