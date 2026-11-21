import Foundation

/// Supplements at most one fictional solo event per eligible foreground pass.
@MainActor
final class LifeEventCoordinator {
    private enum Limits {
        static let recentEvents = 3
        static let outputCharacters = 2_000
        static let titleCharacters = 80
        static let summaryCharacters = 500
    }

    private struct Draft: Decodable {
        let title: String
        let summary: String
    }

    private let characters: any CharacterRepository
    private let activity: any CharacterActivityRepository
    private let configurations: any ModelConfigurationRepository
    private let workTracker: any LocalWorkTracking
    private let mutation: any LifeEventMutationRepository
    private let budget: AutomationBudget
    private let client: any ChatCompletionStreaming
    private let logger: any AppLogging
    private var task: Task<Bool, Never>?
    private var activeID: UUID?

    init(
        characters: any CharacterRepository, activity: any CharacterActivityRepository,
        configurations: any ModelConfigurationRepository, workTracker: any LocalWorkTracking,
        mutation: any LifeEventMutationRepository, budget: AutomationBudget,
        client: any ChatCompletionStreaming, logger: any AppLogging = SafeLogger(category: "LifeEvents")
    ) {
        self.characters = characters
        self.activity = activity
        self.configurations = configurations
        self.workTracker = workTracker
        self.mutation = mutation
        self.budget = budget
        self.client = client
        self.logger = logger
    }

    func supplement(at date: Date, passID: UUID) async -> Bool {
        guard !Task.isCancelled, task == nil, budget.allows(.lifeEvent) else { return false }
        let id = UUID()
        activeID = id
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.generateEvent(at: date, passID: passID)
        }
        self.task = task
        let changed = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if activeID == id {
            self.task = nil
            activeID = nil
        }
        return changed
    }

    func cancel() {
        task?.cancel()
    }

    private func generateEvent(at date: Date, passID: UUID) async -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = calendar.startOfDay(for: date)
        do {
            let configurationResolver = ModelConfigurationResolver(configurations: try configurations.fetchConfigurations())
            let candidates = try characters.fetchCharacters(includeArchived: false)
                .filter(\.momentsEnabled)
                .map { character in
                    (character, try activity.lifeEvents(characterID: character.id, limit: Limits.recentEvents))
                }
                .sorted { left, right in
                    let leftDate = left.1.first?.occurredAt ?? .distantPast
                    let rightDate = right.1.first?.occurredAt ?? .distantPast
                    return leftDate == rightDate ? left.0.id < right.0.id : leftDate < rightDate
                }
            for (character, recentEvents) in candidates {
                try Task.checkCancellation()
                guard recentEvents.first.map({ $0.occurredAt < day }) ?? true else { continue }
                let configuration = try configurationResolver.configuration(
                    for: .chat, characterChatModelOverride: character.chatModelOverride
                )
                let occurrence = LocalWorkOccurrence(kind: .lifeEvent, scopeID: character.id, dueAt: day)
                guard case .acquired(let lease) = try workTracker.claim(occurrence, at: date) else { continue }
                return try await generateEvent(for: character, recentEvents: recentEvents, configuration: configuration,
                                               at: date, lease: lease, passID: passID)
            }
        } catch is CancellationError {
            return false
        } catch {
            logger.error("Unable to supplement character life")
        }
        return false
    }

    private func generateEvent(
        for character: EverlyCharacter, recentEvents: [CharacterLifeEvent], configuration: ModelServiceConfiguration,
        at date: Date, lease: LocalWorkLease, passID: UUID
    ) async throws -> Bool {
        guard let permit = budget.acquire(for: .lifeEvent, passID: passID) else {
            try workTracker.interrupt(lease, reason: .pause, at: date)
            return false
        }
        defer { budget.release(permit) }
        do {
            let draft = try await requestEvent(character: character, recentEvents: recentEvents, configuration: configuration)
            try Task.checkCancellation()
            guard budget.allows(.lifeEvent) else { throw CancellationError() }
            let event = CharacterLifeEvent(
                id: lease.occurrence.id, characterID: character.id, kind: .daily, title: draft.title,
                summary: draft.summary, sourceMomentID: nil, occurredAt: date, createdAt: date, updatedAt: date
            )
            try mutation.commit(event, lease: lease)
            return true
        } catch is CancellationError {
            try workTracker.interrupt(lease, reason: .pause, at: date)
            return false
        } catch {
            try workTracker.interrupt(lease, reason: .retry, at: date)
            throw error
        }
    }

    private func requestEvent(
        character: EverlyCharacter, recentEvents: [CharacterLifeEvent], configuration: ModelServiceConfiguration
    ) async throws -> Draft {
        let recent = recentEvents.map { "\($0.title): \($0.summary.prefix(Limits.summaryCharacters))" }
            .joined(separator: "\n")
        let messages = [
            ChatCompletionMessage(
                role: .system,
                content: """
                Write one small fictional solo activity for a character's timeline. Return only JSON with
                string keys title and summary in the character's language, both concise and on one line.
                Do not involve the user, another named character, romance, locations that identify a real
                person, private conversations, or major changes to the character. Avoid repeating recent events.
                """
            ),
            ChatCompletionMessage(
                role: .user,
                content: "Character: \(character.name)\nPersona: \(character.persona.prefix(2_000))\nRecent fictional events:\n\(recent)"
            )
        ]
        var output = ""
        for try await delta in client.streamCompletion(configuration: configuration, messages: messages) {
            try Task.checkCancellation()
            guard delta.count <= Limits.outputCharacters - output.count else { throw ModelServiceError.invalidResponse }
            output += delta
        }
        try Task.checkCancellation()
        let draft = try JSONDecoder().decode(Draft.self, from: Data(output.utf8))
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = draft.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= Limits.titleCharacters,
              !summary.isEmpty, summary.count <= Limits.summaryCharacters else {
            throw ModelServiceError.invalidResponse
        }
        return Draft(title: title, summary: summary)
    }
}
