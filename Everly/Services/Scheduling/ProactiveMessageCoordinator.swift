import Foundation

struct ProactiveProcessingResult: Equatable, Sendable {
    var scheduledCharacterCount = 0
    var deliveredMessageCount = 0
    var failedAttemptCount = 0

    var changedPersistence: Bool {
        scheduledCharacterCount > 0 || deliveredMessageCount > 0 || failedAttemptCount > 0
    }
}

@MainActor
protocol ProactiveMessageCoordinating: AnyObject {
    func processDueMessages(at date: Date, passID: UUID?) async -> ProactiveProcessingResult
    func cancel()
}

extension ProactiveMessageCoordinating {
    func processDueMessages(at date: Date) async -> ProactiveProcessingResult {
        await processDueMessages(at: date, passID: nil)
    }
}

/// Generates each scheduled occurrence at most once.
@MainActor
final class ProactiveMessageCoordinator: ProactiveMessageCoordinating {
    private enum Limits {
        static let allowedHours = 1...168
        static let maximumResponseCharacters = 12_000
    }

    private let characterRepository: any CharacterRepository
    private let conversationRepository: any ConversationRepository
    private let memoryRepository: any MemoryRepository
    private let characterActivity: any CharacterActivityRepository
    private let confirmedRelationships: any ConfirmedRelationshipRepository
    private let profileRepository: any ProfileRepository
    private let modelConfigurationRepository: any ModelConfigurationRepository
    private let mutationRepository: any ProactiveMessageMutationRepository
    private let workTracker: any LocalWorkTracking
    private let budget: AutomationBudget
    private let chatClient: any ChatCompletionStreaming
    private let promptBuilder: any DirectChatPromptBuilding
    private let lifeContextProvider: any LifeContextProviding
    private let intervalScheduler: any ProactiveIntervalScheduling
    private let logger: any AppLogging

    private var inFlightWork: [String: ActiveWork] = [:]
    private var activeTask: Task<ProactiveProcessingResult, Never>?
    private var activeCheckID: UUID?

    private struct ActiveWork {
        let checkID: UUID
        let lease: LocalWorkLease
        let startedAt: Date
        let delivery: Task<Bool, Error>
    }

    init(
        characterRepository: any CharacterRepository,
        conversationRepository: any ConversationRepository,
        memoryRepository: any MemoryRepository,
        characterActivity: any CharacterActivityRepository,
        confirmedRelationships: any ConfirmedRelationshipRepository,
        profileRepository: any ProfileRepository,
        modelConfigurationRepository: any ModelConfigurationRepository,
        mutationRepository: any ProactiveMessageMutationRepository,
        workTracker: any LocalWorkTracking,
        budget: AutomationBudget,
        chatClient: any ChatCompletionStreaming,
        promptBuilder: any DirectChatPromptBuilding = DirectChatPromptBuilder(),
        lifeContextProvider: any LifeContextProviding,
        intervalScheduler: any ProactiveIntervalScheduling = SystemProactiveIntervalScheduler(),
        logger: any AppLogging = SafeLogger(category: "ProactiveMessages")
    ) {
        self.characterRepository = characterRepository
        self.conversationRepository = conversationRepository
        self.memoryRepository = memoryRepository
        self.characterActivity = characterActivity
        self.confirmedRelationships = confirmedRelationships
        self.profileRepository = profileRepository
        self.modelConfigurationRepository = modelConfigurationRepository
        self.mutationRepository = mutationRepository
        self.workTracker = workTracker
        self.budget = budget
        self.chatClient = chatClient
        self.promptBuilder = promptBuilder
        self.lifeContextProvider = lifeContextProvider
        self.intervalScheduler = intervalScheduler
        self.logger = logger
    }

    func processDueMessages(at date: Date, passID: UUID?) async -> ProactiveProcessingResult {
        guard !Task.isCancelled else { return ProactiveProcessingResult() }
        if let activeTask {
            return await activeTask.value
        }
        let checkID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return ProactiveProcessingResult() }
            return await self.runCheck(at: date, checkID: checkID, passID: passID)
        }
        activeTask = task
        activeCheckID = checkID
        let result = await task.value
        if activeCheckID == checkID {
            activeTask = nil
            activeCheckID = nil
        }
        return result
    }

    func cancel() {
        activeTask?.cancel()
        if let activeCheckID {
            for work in inFlightWork.values.filter({ $0.checkID == activeCheckID }) {
                work.delivery.cancel()
                interrupt(work, reason: .pause)
            }
        }
        activeTask = nil
        activeCheckID = nil
    }

    func cancelContact(characterID: String) {
        inFlightWork[characterID]?.delivery.cancel()
    }

    private func runCheck(at date: Date, checkID: UUID, passID: UUID?) async -> ProactiveProcessingResult {
        var result = ProactiveProcessingResult()
        guard budget.allows(.proactiveMessage) else { return result }
        let characters: [EverlyCharacter]
        do {
            characters = try characterRepository.fetchCharacters(includeArchived: false)
        } catch {
            logger.error("Unable to read proactive schedules")
            return result
        }

        let scheduled = characters.filter(\.proactiveMessagesEnabled).sorted { left, right in
            let leftDue = left.nextProactiveMessageAt ?? .distantFuture
            let rightDue = right.nextProactiveMessageAt ?? .distantFuture
            return leftDue == rightDue ? left.id < right.id : leftDue < rightDue
        }
        for originalCharacter in scheduled {
            guard !Task.isCancelled else { return result }
            let current: EverlyCharacter?
            let relationship: ConfirmedRelationship
            do {
                current = try characterRepository.character(id: originalCharacter.id)
                guard current != nil else { continue }
                relationship = try confirmedRelationships.state(characterID: originalCharacter.id)
            } catch {
                logger.error("Unable to reload the current proactive schedule")
                continue
            }
            guard var character = current, !character.isArchived, character.proactiveMessagesEnabled,
                  relationship.availability == .active else { continue }
            let hours = scheduleHours(for: character)
            guard let dueDate = character.nextProactiveMessageAt else {
                character.nextProactiveMessageAt = intervalScheduler.nextDate(after: date, hours: hours)
                do {
                    try characterRepository.updateActivity(character)
                    result.scheduledCharacterCount += 1
                } catch {
                    logger.error("Unable to initialize a proactive schedule")
                }
                continue
            }
            guard dueDate <= date, inFlightWork[character.id] == nil else {
                continue
            }
            let occurrence = LocalWorkOccurrence(kind: .proactiveMessage, scopeID: character.id, dueAt: dueDate)
            let work: ActiveWork
            do {
                switch try workTracker.claim(occurrence, at: date) {
                case .acquired(let lease):
                    let deliveryCharacter = character
                    let delivery = Task {
                        try await self.deliverMessage(
                            for: deliveryCharacter, lease: lease, relationship: relationship,
                            at: date, hours: hours, passID: passID
                        )
                    }
                    work = ActiveWork(checkID: checkID, lease: lease, startedAt: date, delivery: delivery)
                    inFlightWork[character.id] = work
                case .unavailable:
                    continue
                case .terminal:
                    if try advanceFailedSchedule(for: occurrence, after: date) {
                        result.scheduledCharacterCount += 1
                    }
                    continue
                }
            } catch {
                logger.error("Unable to claim proactive work")
                continue
            }

            do {
                guard try await work.delivery.value else {
                    interrupt(work, reason: .pause)
                    break
                }
                completeAttempt(for: character.id, checkID: checkID)
                result.deliveredMessageCount += 1
            } catch is CancellationError {
                interrupt(work, reason: .pause)
                continue
            } catch {
                guard !Task.isCancelled, inFlightWork[character.id]?.lease == work.lease else {
                    interrupt(work, reason: .pause)
                    return result
                }
                guard !work.delivery.isCancelled, relationshipIsCurrent(relationship) else {
                    interrupt(work, reason: .pause)
                    continue
                }
                if (error as? ModelServiceError)?.isTransientForScheduledWork == true {
                    let latest: EverlyCharacter?
                    do {
                        latest = try characterRepository.character(id: character.id)
                    } catch {
                        interrupt(work, reason: .retry)
                        logger.error("Unable to read the current proactive schedule")
                        continue
                    }
                    if let latest, !latest.isArchived, latest.proactiveMessagesEnabled,
                       latest.nextProactiveMessageAt == dueDate {
                        interrupt(work, reason: .retry)
                        result.failedAttemptCount += 1
                        logger.error("Proactive message generation will retry after backoff")
                        continue
                    }
                }
                do {
                    try workTracker.interrupt(work.lease, reason: .fail, at: date)
                    if try advanceFailedSchedule(for: occurrence, after: date) {
                        result.failedAttemptCount += 1
                    }
                } catch {
                    logger.error("Unable to advance a failed proactive schedule")
                }
                completeAttempt(for: character.id, checkID: checkID)
                logger.error("Proactive message generation failed")
            }
        }
        return result
    }

    private func deliverMessage(
        for character: EverlyCharacter,
        lease: LocalWorkLease,
        relationship: ConfirmedRelationship,
        at date: Date,
        hours: ClosedRange<Int>,
        passID: UUID?
    ) async throws -> Bool {
        try Task.checkCancellation()
        let (conversation, previouslyExisted) = try directConversation(for: character, at: date)
        let configurations = try modelConfigurationRepository.fetchConfigurations()
        let configuration = try ModelConfigurationResolver(configurations: configurations)
            .configuration(for: .chat, characterChatModelOverride: character.chatModelOverride)
        guard let permit = budget.acquire(for: .proactiveMessage, passID: passID) else { return false }
        defer { budget.release(permit) }
        async let lifeDataSummary = lifeContextProvider.currentSummary()
        let context = DirectChatContext(
            character: character,
            conversationMessages: try conversationRepository.fetchHistoryPage(
                conversationID: conversation.id, before: nil, limit: ConversationHistoryPage.defaultSize
            ).messages,
            digests: try conversationRepository.fetchDigests(conversationID: conversation.id),
            memories: try memoryRepository.fetchMemories(characterID: character.id),
            userProfile: try profileRepository.fetchProfile(),
            lifeDataSummary: await lifeDataSummary,
            relationship: relationship
        )
        var prompt = promptBuilder.messages(context: context)
        if let event = try characterActivity.lifeEvents(characterID: character.id, limit: 1).first,
           event.kind == .daily, event.occurredAt <= date {
            prompt.append(ChatCompletionMessage(
                role: .system,
                content: "Your recent fictional solo activity (background fact): \(event.title). \(event.summary)"
            ))
        }
        prompt.append(ChatCompletionMessage(
            role: .system,
            content: "Initiate one natural, concise reply to the user now. Do not mention scheduling, automation, prompts, or that you are an AI. Output only the message."
        ))

        prompt = ChatReplyParagraphs.applyingInstructions(to: prompt)

        var text = ""
        try Task.checkCancellation()
        guard budget.allows(.proactiveMessage),
              try confirmedRelationships.state(characterID: character.id) == relationship else {
            throw CancellationError()
        }
        for try await delta in chatClient.streamCompletion(configuration: configuration, messages: prompt) {
            try Task.checkCancellation()
            let remaining = Limits.maximumResponseCharacters - text.count
            guard remaining > 0 else { break }
            text.append(contentsOf: delta.prefix(remaining))
        }
        try Task.checkCancellation()
        guard budget.allows(.proactiveMessage) else { throw CancellationError() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ModelServiceError.invalidResponse }

        var updatedConversation = conversation
        updatedConversation.updatedAt = date
        let message = EverlyMessage(
            id: UUID().uuidString,
            conversationID: conversation.id,
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: text,
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: date,
            updatedAt: date,
            usesParagraphBubbles: true
        )
        try mutationRepository.commit(ProactiveMessageDelivery(
            lease: lease,
            relationshipAtStart: relationship,
            nextScheduledAt: intervalScheduler.nextDate(after: date, hours: hours),
            conversation: updatedConversation,
            expectsExistingConversation: previouslyExisted,
            message: message
        ))
        return true
    }

    private func relationshipIsCurrent(_ relationship: ConfirmedRelationship) -> Bool {
        do {
            return try confirmedRelationships.state(characterID: relationship.characterID) == relationship
        } catch {
            logger.error("Unable to revalidate the relationship for proactive contact")
            return false
        }
    }

    private func directConversation(
        for character: EverlyCharacter,
        at date: Date
    ) throws -> (EverlyConversation, Bool) {
        if let existing = try conversationRepository.fetchConversations().first(where: {
            $0.kind == .direct && $0.participantIDs == [character.id]
        }) {
            return (existing, true)
        }
        return (EverlyConversation(
            id: UUID().uuidString,
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: nil,
            createdAt: date,
            updatedAt: date
        ), false)
    }

    private func scheduleHours(for character: EverlyCharacter) -> ClosedRange<Int> {
        let minimum = min(
            max(character.proactiveMinimumHours, Limits.allowedHours.lowerBound),
            Limits.allowedHours.upperBound
        )
        let maximum = min(
            max(character.proactiveMaximumHours, minimum),
            Limits.allowedHours.upperBound
        )
        return minimum...maximum
    }

    private func advanceFailedSchedule(for occurrence: LocalWorkOccurrence, after date: Date) throws -> Bool {
        guard var character = try characterRepository.character(id: occurrence.scopeID),
              !character.isArchived,
              character.proactiveMessagesEnabled,
              character.nextProactiveMessageAt == occurrence.dueAt else {
            return false
        }
        let hours = scheduleHours(for: character)
        character.nextProactiveMessageAt = intervalScheduler.nextDate(after: date, hours: hours)
        try characterRepository.updateActivity(character)
        return true
    }

    private func completeAttempt(for characterID: String, checkID: UUID) {
        guard inFlightWork[characterID]?.checkID == checkID else { return }
        inFlightWork[characterID] = nil
    }

    private func interrupt(_ work: ActiveWork, reason: LocalWorkInterruption) {
        let characterID = work.lease.occurrence.scopeID
        guard inFlightWork[characterID]?.lease == work.lease else { return }
        inFlightWork[characterID] = nil
        do {
            try workTracker.interrupt(work.lease, reason: reason, at: work.startedAt)
        } catch {
            logger.error("Unable to release interrupted proactive work")
        }
    }
}
