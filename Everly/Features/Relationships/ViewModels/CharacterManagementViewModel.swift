import Foundation
import Observation
import PhotosUI
import SwiftUI

@MainActor
@Observable
final class CharacterManagementViewModel {
    private let characterRepository: any CharacterRepository
    private let lifecycleService: any CharacterLifecycleManaging
    private let importer: any CharacterCardImporting
    private let assistant: (any CharacterDraftAssisting)?
    private let photoLoader: any PhotoLibraryImageLoading
    private var activeImportTask: Task<Void, Never>?
    private var activeImportID: UUID?
    private var activeCreationTask: Task<String?, Never>?
    private var activeSuggestionTask: Task<CharacterEditorDraft, Error>?
    var onInteractiveWorkStart: (@MainActor () -> Void)?
    var hasInteractiveWork: Bool { activeCreationTask != nil || activeSuggestionTask != nil }

    private(set) var activeCharacters: [EverlyCharacter] = []
    private(set) var archivedCharacters: [EverlyCharacter] = []
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var isBusy = false
    private(set) var importedDraft: CharacterEditorDraft?
    private(set) var errorMessage: String?

    init(
        characterRepository: any CharacterRepository,
        lifecycleService: any CharacterLifecycleManaging,
        importer: any CharacterCardImporting,
        assistant: (any CharacterDraftAssisting)? = nil,
        photoLoader: any PhotoLibraryImageLoading = PhotoLibraryImageLoader()
    ) {
        self.characterRepository = characterRepository
        self.lifecycleService = lifecycleService
        self.importer = importer
        self.assistant = assistant
        self.photoLoader = photoLoader
    }

    func load() {
        loadState = .loading
        do {
            let characters = try characterRepository.fetchCharacters(includeArchived: true)
            activeCharacters = characters.filter { !$0.isArchived }
            archivedCharacters = characters.filter(\.isArchived)
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func character(id: String) -> EverlyCharacter? {
        (activeCharacters + archivedCharacters).first { $0.id == id }
    }

    func activityDraft(characterID: String) throws -> CharacterEditorDraft {
        guard let character = try characterRepository.character(id: characterID) else {
            throw EverlyError.itemNotFound
        }
        return CharacterEditorDraft(character: character)
    }

    func selectedPhotoData(for item: PhotosPickerItem) async throws -> Data {
        try await photoLoader.data(for: item)
    }

    func create(_ draft: CharacterEditorDraft, source: CharacterCreationSource) async -> String? {
        guard !isBusy, activeCreationTask == nil else { return nil }
        onInteractiveWorkStart?()
        isBusy = true
        errorMessage = nil
        let task = Task { @MainActor [weak self] () -> String? in
            guard let self else { return nil }
            do {
                let character = try await self.lifecycleService.create(draft, source: source)
                self.load()
                return character.id
            } catch is CancellationError {
                return nil
            } catch {
                self.errorMessage = self.userMessage(for: error)
                return nil
            }
        }
        activeCreationTask = task
        let createdID = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        activeCreationTask = nil
        isBusy = false
        return createdID
    }

    func saveActivity(characterID: String, preferences: CharacterActivityPreferences) async -> Bool {
        await performMutation {
            try self.lifecycleService.saveActivity(characterID: characterID, preferences: preferences)
        }
    }

    func suggestDraft(description: String, revising draft: CharacterEditorDraft) async -> CharacterEditorDraft? {
        guard !isBusy else { return nil }
        errorMessage = nil
        guard let assistant else {
            errorMessage = CharacterDraftAssistError.notAvailable.localizedDescription
            return nil
        }
        onInteractiveWorkStart?()
        isBusy = true
        let task = Task { try await assistant.suggest(description: description, revising: draft) }
        activeSuggestionTask = task
        defer {
            activeSuggestionTask = nil
            isBusy = false
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard !task.isCancelled else { return nil }
            return result
        } catch is CancellationError {
            return nil
        } catch {
            if !task.isCancelled { errorMessage = userMessage(for: error) }
            return nil
        }
    }

    func cancelSuggestion() {
        activeSuggestionTask?.cancel()
    }

    func importLocalFile(at url: URL) async {
        await importCard {
            try await self.importer.importLocalFile(at: url)
        }
    }

    func importRemoteFile(from urlString: String) async {
        await importCard {
            try await self.importer.importRemoteFile(from: urlString)
        }
    }

    func takeImportedDraft() -> CharacterEditorDraft? {
        defer { importedDraft = nil }
        return importedDraft
    }

    func cancelPendingImport() {
        activeImportTask?.cancel()
        importedDraft = nil
    }

    func cancelPendingCreationAndImport() {
        cancelSuggestion()
        activeCreationTask?.cancel()
        cancelPendingImport()
    }

    func cancelPendingCreationAndImportAndWait() async {
        let importTask = activeImportTask
        let creationTask = activeCreationTask
        let suggestionTask = activeSuggestionTask
        cancelPendingCreationAndImport()
        await importTask?.value
        _ = await creationTask?.value
        if let suggestionTask { _ = await suggestionTask.result }
    }

    @discardableResult
    func setArchived(_ archived: Bool, characterID: String) -> Bool {
        do {
            try lifecycleService.archive(characterID: characterID, archived: archived)
            load()
            return true
        } catch {
            errorMessage = userMessage(for: error)
            return false
        }
    }

    @discardableResult
    func permanentlyDelete(characterID: String, cascadeRelatedData: Bool) async -> Bool {
        await performMutation {
            try await self.lifecycleService.permanentlyDelete(
                characterID: characterID,
                cascadeRelatedData: cascadeRelatedData
            )
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func importCard(
        operation: @escaping () async throws -> ParsedCharacterCard
    ) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        importedDraft = nil
        let importID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let card = try await operation()
                try Task.checkCancellation()
                var draft = CharacterEditorDraft(card: card)
                let existing = try self.characterRepository.fetchCharacters(includeArchived: true)
                let existingNames = Set(existing.map { self.normalizedForComparison($0.name) })
                if existingNames.contains(self.normalizedForComparison(draft.name)) {
                    draft.name = self.availableCopyName(for: draft.name, existingNames: existingNames)
                }
                self.importedDraft = draft
            } catch is CancellationError {
                return
            } catch {
                self.errorMessage = self.userMessage(for: error)
            }
        }
        activeImportTask = task
        activeImportID = importID
        await task.value
        if activeImportID == importID {
            activeImportTask = nil
            activeImportID = nil
            isBusy = false
        }
    }

    private func performMutation(
        operation: () async throws -> Void
    ) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            try await operation()
            load()
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = userMessage(for: error)
            return false
        }
    }

    private func availableCopyName(for name: String, existingNames: Set<String>) -> String {
        let baseName = AppLocalization.format("character_copy_name_format", name)
        if !existingNames.contains(normalizedForComparison(baseName)) {
            return baseName
        }
        var index = 2
        while existingNames.contains(normalizedForComparison("\(baseName) \(index)")) {
            index += 1
        }
        return "\(baseName) \(index)"
    }

    private func normalizedForComparison(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }
}
