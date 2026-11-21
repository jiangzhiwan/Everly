import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
protocol CharacterLifecycleManaging: AnyObject {
    func create(_ draft: CharacterEditorDraft, source: CharacterCreationSource) async throws -> EverlyCharacter
    func saveActivity(characterID: String, preferences: CharacterActivityPreferences) throws
    func archive(characterID: String, archived: Bool) throws
    func permanentlyDelete(characterID: String, cascadeRelatedData: Bool) async throws
}

/// Coordinates repository updates and media files so views never touch either boundary.
@MainActor
final class CharacterLifecycleService: CharacterLifecycleManaging {
    private enum Limits {
        static let maximumAvatarBytes = 12 * 1024 * 1024
    }

    private let characterRepository: any CharacterRepository
    private let deletionRepository: any CharacterDeletionRepository
    private let mediaStore: any MediaStoring
    private let proactiveIntervalScheduler: any ProactiveIntervalScheduling
    private let logger = SafeLogger(category: "CharacterLifecycle")

    init(
        characterRepository: any CharacterRepository,
        deletionRepository: any CharacterDeletionRepository,
        mediaStore: any MediaStoring,
        proactiveIntervalScheduler: any ProactiveIntervalScheduling = SystemProactiveIntervalScheduler()
    ) {
        self.characterRepository = characterRepository
        self.deletionRepository = deletionRepository
        self.mediaStore = mediaStore
        self.proactiveIntervalScheduler = proactiveIntervalScheduler
    }

    func create(_ draft: CharacterEditorDraft, source: CharacterCreationSource) async throws -> EverlyCharacter {
        let name = try normalizedName(draft.name)
        let identity = try draft.confirmedIdentity()
        let lorebook = try optionalJSONObjectData(draft.lorebookJSONText, error: .invalidLorebook)
        let extensions = try optionalJSONObjectData(draft.extensionsJSONText, error: .invalidExtensions)
        let preferences = draft.activityPreferences
        try validate(preferences)
        try Task.checkCancellation()
        let avatarPath = try await storeAvatar(draft.removesAvatar ? nil : draft.avatarData)
        let now = Date.now
        var character = EverlyCharacter(
            id: UUID().uuidString,
            name: name,
            avatarPath: avatarPath,
            status: draft.status.trimmingCharacters(in: .whitespacesAndNewlines),
            persona: draft.persona.trimmingCharacters(in: .whitespacesAndNewlines),
            scenario: draft.scenario.trimmingCharacters(in: .whitespacesAndNewlines),
            firstMessage: draft.firstMessage.trimmingCharacters(in: .whitespacesAndNewlines),
            exampleDialogue: draft.exampleDialogue.trimmingCharacters(in: .whitespacesAndNewlines),
            systemPrompt: draft.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            lorebookJSON: lorebook,
            alternateGreetings: normalizedLines(draft.alternateGreetingsText),
            extensionsJSON: extensions,
            avatarStyle: AvatarStyle(rawValue: draft.avatarStyle)?.rawValue ?? AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: normalizedOptional(draft.chatModelOverride),
            ttsVoice: normalizedOptional(draft.ttsVoice),
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: preferences.proactiveMinimum,
            proactiveMaximumHours: preferences.proactiveMaximum,
            nextProactiveMessageAt: nil,
            momentsEnabled: false,
            momentMinimumHours: preferences.momentMinimum,
            momentMaximumHours: preferences.momentMaximum,
            nextMomentAt: nil,
            createdAt: now,
            updatedAt: now,
            identity: identity
        )
        apply(preferences, to: &character, at: now)
        do {
            try Task.checkCancellation()
            try characterRepository.create(character, source: source)
            return character
        } catch {
            if let avatarPath {
                do { try await mediaStore.delete(relativePath: avatarPath) }
                catch { logger.error("Unable to remove an uncommitted character avatar.") }
            }
            throw error
        }
    }

    func saveActivity(characterID: String, preferences: CharacterActivityPreferences) throws {
        guard var character = try characterRepository.character(id: characterID) else {
            throw EverlyError.itemNotFound
        }
        try validate(preferences)
        apply(preferences, to: &character, at: .now)
        try characterRepository.updateActivity(character)
    }

    func archive(characterID: String, archived: Bool) throws {
        try characterRepository.setArchived(archived, characterID: characterID)
    }

    func permanentlyDelete(characterID: String, cascadeRelatedData: Bool) async throws {
        let result = try deletionRepository.deleteCharacter(
            id: characterID,
            cascadeRelatedData: cascadeRelatedData
        )
        var failedToDeleteMedia = false
        for path in result.mediaRelativePaths {
            do {
                try await mediaStore.delete(relativePath: path)
            } catch {
                failedToDeleteMedia = true
            }
        }
        if failedToDeleteMedia {
            throw EverlyError.mediaDeleteFailed
        }
    }

    private func storeAvatar(_ data: Data?) async throws -> String? {
        guard let newData = data else { return nil }
        guard !newData.isEmpty, newData.count <= Limits.maximumAvatarBytes,
              let source = CGImageSourceCreateWithData(newData as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let typeIdentifier = CGImageSourceGetType(source),
              let type = UTType(typeIdentifier as String),
              type.conforms(to: .image) else {
            throw CharacterCardError.invalidAvatar
        }
        let fileExtension = type.preferredFilenameExtension ?? "img"
        return try await mediaStore.save(newData, kind: .image, fileExtension: fileExtension).relativePath
    }

    private func normalizedName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CharacterCardError.missingName }
        return name
    }

    private func normalizedOptional(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalizedLines(_ value: String) -> [String] {
        value.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func validate(_ preferences: CharacterActivityPreferences) throws {
        guard preferences.hasValidProactiveInterval else {
            throw EverlyError.invalidInput(
                AppLocalization.string("主动联系间隔需为 1 至 168 小时，且最小值不能大于最大值。")
            )
        }
        guard preferences.hasValidMomentInterval else {
            throw EverlyError.invalidInput(
                AppLocalization.string("动态发布间隔需为 1 至 168 小时，且最小值不能大于最大值。")
            )
        }
    }

    /// Preserve an already scheduled occurrence when its policy did not change.
    private func apply(
        _ preferences: CharacterActivityPreferences, to character: inout EverlyCharacter, at now: Date
    ) {
        let current = character.activityPreferences
        let proactiveChanged = !current.proactiveEnabled || current.proactiveMinimum != preferences.proactiveMinimum
            || current.proactiveMaximum != preferences.proactiveMaximum
        let momentsChanged = !current.momentsEnabled || current.momentMinimum != preferences.momentMinimum
            || current.momentMaximum != preferences.momentMaximum
        character.nextProactiveMessageAt = nextDate(
            enabled: preferences.proactiveEnabled, changed: proactiveChanged, existing: character.nextProactiveMessageAt,
            now: now, hours: preferences.proactiveMinimum...preferences.proactiveMaximum
        )
        character.nextMomentAt = nextDate(
            enabled: preferences.momentsEnabled, changed: momentsChanged, existing: character.nextMomentAt,
            now: now, hours: preferences.momentMinimum...preferences.momentMaximum
        )
        character.proactiveMessagesEnabled = preferences.proactiveEnabled
        character.proactiveMinimumHours = preferences.proactiveMinimum
        character.proactiveMaximumHours = preferences.proactiveMaximum
        character.momentsEnabled = preferences.momentsEnabled
        character.momentMinimumHours = preferences.momentMinimum
        character.momentMaximumHours = preferences.momentMaximum
        character.updatedAt = max(character.updatedAt, now)
    }

    private func nextDate(
        enabled: Bool, changed: Bool, existing: Date?, now: Date, hours: ClosedRange<Int>
    ) -> Date? {
        guard enabled else { return nil }
        if !changed, let existing { return existing }
        return proactiveIntervalScheduler.nextDate(after: now, hours: hours)
    }

    private func optionalJSONObjectData(
        _ value: String,
        error: CharacterCardError
    ) throws -> Data? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] else {
            throw error
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
