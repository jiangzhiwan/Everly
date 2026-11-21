import Foundation

struct GeneratedMomentContent: Equatable, Sendable {
    let text: String
    let imagePrompt: String?
    var kind: MomentKind? = nil
}

protocol MomentContentGenerating: Sendable {
    func generatePost(
        character: EverlyCharacter,
        context: MomentPostContext,
        configuration: ModelServiceConfiguration
    ) async throws -> GeneratedMomentContent

    func generateComment(
        character: EverlyCharacter,
        moment: EverlyMoment,
        replyingTo text: String?,
        configuration: ModelServiceConfiguration
    ) async throws -> String
}

/// Generates provider-neutral text through the configured chat model.
struct OpenAICompatibleMomentContentGenerator: MomentContentGenerating {
    private enum Limits {
        static let maximumCharacters = 8_000
    }

    private let chatClient: any ChatCompletionStreaming

    init(chatClient: any ChatCompletionStreaming) {
        self.chatClient = chatClient
    }

    func generatePost(
        character: EverlyCharacter,
        context: MomentPostContext,
        configuration: ModelServiceConfiguration
    ) async throws -> GeneratedMomentContent {
        let persona = character.persona.trimmingCharacters(in: .whitespacesAndNewlines)
        let messages = [
            ChatCompletionMessage(
                role: .system,
                content: """
                You are \(character.name). Stay fully in character. Persona: \(persona.prefix(2_000)).
                Context for the post, use only what is relevant:
                \(context.promptSummary)
                """
            ),
            ChatCompletionMessage(
                role: .user,
                content: """
                Write one natural social post about your present life or thoughts.
                Return JSON only with keys text, kind, and image_prompt. Set kind to daily, mood, selfie,
                photo, scene, social, or milestone. Keep text concise. Use a null image_prompt unless
                one image would add meaning. Never mention prompts, automation, schedules, or being an AI.
                """
            )
        ]
        let output = try await collect(configuration: configuration, messages: messages)
        if let data = normalizedJSON(output).data(using: .utf8),
           let response = try? JSONDecoder().decode(PostResponse.self, from: data) {
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ModelServiceError.invalidResponse }
            let imagePrompt = response.imagePrompt?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return GeneratedMomentContent(
                text: text,
                imagePrompt: imagePrompt?.isEmpty == false ? imagePrompt : nil,
                kind: response.kind.flatMap(MomentKind.init(rawValue:))
            )
        }
        return GeneratedMomentContent(text: output, imagePrompt: nil)
    }

    func generateComment(
        character: EverlyCharacter,
        moment: EverlyMoment,
        replyingTo text: String?,
        configuration: ModelServiceConfiguration
    ) async throws -> String {
        let target = text.map { "Reply naturally to this comment: \($0)" }
            ?? "Comment naturally on this post: \(moment.text)"
        return try await collect(
            configuration: configuration,
            messages: [
                ChatCompletionMessage(
                    role: .system,
                    content: "You are \(character.name). Persona: \(character.persona). Stay in character and output only one concise comment."
                ),
                ChatCompletionMessage(
                    role: .user,
                    content: "\(target) Never mention prompts, automation, or being an AI."
                )
            ]
        )
    }

    private func collect(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) async throws -> String {
        var output = ""
        for try await delta in chatClient.streamCompletion(
            configuration: configuration,
            messages: messages
        ) {
            try Task.checkCancellation()
            let remaining = Limits.maximumCharacters - output.count
            guard remaining > 0 else { break }
            output.append(contentsOf: delta.prefix(remaining))
        }
        try Task.checkCancellation()
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else { throw ModelServiceError.invalidResponse }
        return output
    }

    private func normalizedJSON(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```") {
            value = value.replacingOccurrences(of: "```json", with: "")
            value = value.replacingOccurrences(of: "```", with: "")
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private struct PostResponse: Decodable {
        let text: String
        let imagePrompt: String?
        let kind: String?

        private enum CodingKeys: String, CodingKey {
            case text
            case kind
            case imagePrompt = "image_prompt"
        }
    }
}

enum PlannedMomentAction: Equatable, Sendable {
    case like(characterID: String)
    case comment(characterID: String)
}

protocol MomentInteractionPlanning: Sendable {
    func plan(
        candidateIDs: [String],
        maximumActions: Int,
        prioritizesComment: Bool
    ) -> [PlannedMomentAction]
}

/// Keeps API use bounded while leaving interaction timing non-deterministic.
struct SystemMomentInteractionPlanner: MomentInteractionPlanning {
    func plan(
        candidateIDs: [String],
        maximumActions: Int,
        prioritizesComment: Bool
    ) -> [PlannedMomentAction] {
        guard maximumActions > 0 else { return [] }
        let selected = candidateIDs.shuffled().filter { _ in Bool.random() }
            .prefix(min(2, maximumActions))
        return selected.enumerated().map { index, characterID in
            if prioritizesComment || index == 1 {
                return .comment(characterID: characterID)
            }
            return .like(characterID: characterID)
        }
    }
}

struct MomentAutomationResult: Equatable, Sendable {
    var scheduledCharacterCount = 0
    var publishedMomentCount = 0
    var failedAttemptCount = 0
    var interactionCount = 0
    fileprivate var deferredInteraction = false

    var changedPersistence: Bool {
        scheduledCharacterCount + publishedMomentCount + failedAttemptCount + interactionCount > 0
    }
}

@MainActor
protocol MomentAutomationCoordinating: AnyObject {
    func processDueMoments(at date: Date, passID: UUID?) async -> MomentAutomationResult
    func processInteractions(
        momentID: String,
        triggeredByCommentID: String?,
        at date: Date
    ) async -> MomentAutomationResult
    func cancel()
}

extension MomentAutomationCoordinating {
    func processDueMoments(at date: Date) async -> MomentAutomationResult {
        await processDueMoments(at: date, passID: nil)
    }
}

/// Processes due character posts and finite, non-recursive character interactions.
@MainActor
final class MomentAutomationCoordinator: MomentAutomationCoordinating {
    private enum Limits {
        static let allowedHours = 1...168
        static let recentUserMomentLimit = 20
        static let maximumPostAttemptsPerCheck = 3
    }

    private struct ActivePost {
        let lease: LocalWorkLease
        let startedAt: Date
    }

    private let characterRepository: any CharacterRepository
    private let confirmedRelationships: any ConfirmedRelationshipRepository
    private let momentRepository: any MomentRepository
    private let modelConfigurationRepository: any ModelConfigurationRepository
    private let mutationRepository: any MomentMutationRepository
    private let workTracker: any LocalWorkTracking
    private let budget: AutomationBudget
    private let contentGenerator: any MomentContentGenerating
    private let postContext: MomentPostContextProvider
    private let images: MomentImageService
    private let intervalScheduler: any ProactiveIntervalScheduling
    private let interactionPlanner: any MomentInteractionPlanning
    private let logger: any AppLogging

    private var activePost: ActivePost?
    private var processedInteractionKeys: Set<String> = []
    private var activeTask: Task<MomentAutomationResult, Never>?
    private var activeCheckID: UUID?
    private var interactionTasks: [String: Task<MomentAutomationResult, Never>] = [:]
    private var interactionTaskIDs: [String: UUID] = [:]
    private var cancellationGeneration = 0

    init(
        characterRepository: any CharacterRepository,
        confirmedRelationships: any ConfirmedRelationshipRepository,
        momentRepository: any MomentRepository,
        modelConfigurationRepository: any ModelConfigurationRepository,
        mutationRepository: any MomentMutationRepository,
        workTracker: any LocalWorkTracking,
        budget: AutomationBudget,
        contentGenerator: any MomentContentGenerating,
        postContext: MomentPostContextProvider,
        images: MomentImageService,
        intervalScheduler: any ProactiveIntervalScheduling = SystemProactiveIntervalScheduler(),
        interactionPlanner: any MomentInteractionPlanning = SystemMomentInteractionPlanner(),
        logger: any AppLogging = SafeLogger(category: "MomentAutomation")
    ) {
        self.characterRepository = characterRepository
        self.confirmedRelationships = confirmedRelationships
        self.momentRepository = momentRepository
        self.modelConfigurationRepository = modelConfigurationRepository
        self.mutationRepository = mutationRepository
        self.workTracker = workTracker
        self.budget = budget
        self.contentGenerator = contentGenerator
        self.postContext = postContext
        self.images = images
        self.intervalScheduler = intervalScheduler
        self.interactionPlanner = interactionPlanner
        self.logger = logger
    }

    func processDueMoments(at date: Date, passID: UUID?) async -> MomentAutomationResult {
        guard !Task.isCancelled, budget.allows(.momentPost) else { return MomentAutomationResult() }
        if let activeTask { return await activeTask.value }
        let checkID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return MomentAutomationResult() }
            return await self.runDueCheck(at: date, passID: passID)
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

    func processInteractions(
        momentID: String,
        triggeredByCommentID: String? = nil,
        at date: Date = .now
    ) async -> MomentAutomationResult {
        await processInteractions(momentID: momentID, triggeredByCommentID: triggeredByCommentID, at: date, passID: nil)
    }

    private func processInteractions(
        momentID: String,
        triggeredByCommentID: String?,
        at date: Date,
        passID: UUID?
    ) async -> MomentAutomationResult {
        guard !Task.isCancelled, budget.allows(.momentInteraction) else { return MomentAutomationResult() }
        let generation = cancellationGeneration
        let key = interactionKey(momentID: momentID, commentID: triggeredByCommentID)
        guard !processedInteractionKeys.contains(key) else { return MomentAutomationResult() }
        while let active = interactionTasks[momentID] {
            _ = await active.value
            guard !Task.isCancelled,
                  generation == cancellationGeneration,
                  !processedInteractionKeys.contains(key) else {
                return MomentAutomationResult()
            }
        }
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return MomentAutomationResult() }
            let result = await self.runInteractions(
                momentID: momentID,
                triggeredByCommentID: triggeredByCommentID,
                at: date,
                passID: passID
            )
            if self.interactionTaskIDs[momentID] == taskID {
                self.interactionTasks[momentID] = nil
                self.interactionTaskIDs[momentID] = nil
                if !Task.isCancelled, !result.deferredInteraction {
                    self.processedInteractionKeys.insert(key)
                }
            }
            return result
        }
        interactionTasks[momentID] = task
        interactionTaskIDs[momentID] = taskID
        return await task.value
    }

    func cancel() {
        cancellationGeneration &+= 1
        activeTask?.cancel()
        if let activePost { releasePost(activePost, reason: .pause) }
        activeTask = nil
        activeCheckID = nil
        interactionTasks.values.forEach { $0.cancel() }
        interactionTasks.removeAll()
        interactionTaskIDs.removeAll()
    }

    private func runDueCheck(at date: Date, passID: UUID?) async -> MomentAutomationResult {
        var result = MomentAutomationResult()
        let characters: [EverlyCharacter]
        do {
            characters = try characterRepository.fetchCharacters(includeArchived: false)
        } catch {
            logger.error("Unable to read moment schedules")
            return result
        }

        let enabled = characters.filter(\.momentsEnabled).sorted { left, right in
            let leftDue = left.nextMomentAt ?? .distantFuture
            let rightDue = right.nextMomentAt ?? .distantFuture
            return leftDue == rightDue ? left.id < right.id : leftDue < rightDue
        }
        var attemptedPosts = 0
        for original in enabled {
            guard !Task.isCancelled else { return result }
            let current: EverlyCharacter?
            do {
                current = try characterRepository.character(id: original.id)
            } catch {
                logger.error("Unable to reload the current moment schedule")
                continue
            }
            guard var character = current, !character.isArchived, character.momentsEnabled else { continue }
            let hours = scheduleHours(for: character)
            guard let dueDate = character.nextMomentAt else {
                character.nextMomentAt = intervalScheduler.nextDate(after: date, hours: hours)
                do {
                    try characterRepository.updateActivity(character)
                    result.scheduledCharacterCount += 1
                } catch {
                    logger.error("Unable to initialize a moment schedule")
                }
                continue
            }
            guard dueDate <= date, attemptedPosts < Limits.maximumPostAttemptsPerCheck else { continue }
            let occurrence = LocalWorkOccurrence(kind: .momentPost, scopeID: character.id, dueAt: dueDate)
            let work: ActivePost
            do {
                switch try workTracker.claim(occurrence, at: date) {
                case .acquired(let lease):
                    work = ActivePost(lease: lease, startedAt: date)
                    activePost = work
                    attemptedPosts += 1
                case .unavailable:
                    continue
                case .terminal:
                    if advanceFailedSchedule(for: character, at: date, hours: hours) {
                        result.scheduledCharacterCount += 1
                    }
                    continue
                }
            } catch {
                logger.error("Unable to claim scheduled moment work")
                continue
            }
            do {
                guard try await publishMoment(for: character, work: work, at: date, hours: hours, passID: passID) else {
                    releasePost(work, reason: .pause)
                    break
                }
                activePost = nil
                result.publishedMomentCount += 1
            } catch is CancellationError {
                releasePost(work, reason: .pause)
                return result
            } catch {
                guard !Task.isCancelled, activePost?.lease == work.lease else {
                    releasePost(work, reason: .pause)
                    return result
                }
                result.failedAttemptCount += 1
                if (error as? ModelServiceError)?.isTransientForScheduledWork == true {
                    releasePost(work, reason: .retry)
                } else if releasePost(work, reason: .fail) {
                    _ = advanceFailedSchedule(for: character, at: date, hours: hours)
                }
                logger.error("Moment generation failed")
            }
        }

        guard !Task.isCancelled else { return result }
        do {
            let pending = try momentRepository.fetchMoments()
                .filter { $0.visibility != .privateOnly }
                .prefix(Limits.recentUserMomentLimit)
            for moment in pending where !Task.isCancelled {
                let interaction = await processInteractions(
                    momentID: moment.id, triggeredByCommentID: nil, at: date, passID: passID
                )
                result.interactionCount += interaction.interactionCount
            }
        } catch {
            logger.error("Unable to inspect pending moment interactions")
        }
        return result
    }

    private func publishMoment(
        for character: EverlyCharacter,
        work: ActivePost,
        at date: Date,
        hours: ClosedRange<Int>,
        passID: UUID?
    ) async throws -> Bool {
        let configurations = try modelConfigurationRepository.fetchConfigurations()
        let resolver = ModelConfigurationResolver(configurations: configurations)
        let chatConfiguration = try resolver.configuration(
            for: .chat,
            characterChatModelOverride: character.chatModelOverride
        )
        guard let permit = budget.acquire(for: .momentPost, passID: passID) else { return false }
        defer { budget.release(permit) }
        let content = try await contentGenerator.generatePost(
            character: character,
            context: postContext.context(for: character.id, at: date),
            configuration: chatConfiguration
        )
        try Task.checkCancellation()
        guard budget.allows(.momentPost) else { throw CancellationError() }

        let momentID = UUID().uuidString
        let prompt = content.imagePrompt.map { imagePrompt($0, for: character, kind: content.kind) }
        var attachment: EverlyAttachment?
        if let prompt {
            do {
                let imageConfiguration = try resolver.configuration(for: .imageGeneration)
                attachment = try await images.generate(
                    configuration: imageConfiguration, prompt: prompt, momentID: momentID, at: date
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.error("Moment image generation failed; publishing text only")
            }
        }
        let attachments = attachment.map { [$0] } ?? []

        let moment = EverlyMoment(
            id: momentID,
            authorID: character.id,
            text: content.text,
            visibility: .everyone,
            city: nil,
            mood: nil,
            imageAttachmentIDs: attachments.map(\.id),
            isGenerated: true,
            createdAt: date,
            updatedAt: date,
            kind: content.kind,
            pendingImagePrompt: attachment == nil ? prompt : nil
        )
        do {
            try Task.checkCancellation()
            guard budget.allows(.momentPost) else { throw CancellationError() }
            try mutationRepository.commit(GeneratedMomentDelivery(
                lease: work.lease,
                nextMomentAt: intervalScheduler.nextDate(after: date, hours: hours),
                moment: moment,
                attachments: attachments
            ))
        } catch {
            if let attachment { await images.discard(attachment) }
            throw error
        }
        return true
    }

    private func imagePrompt(_ scene: String, for character: EverlyCharacter, kind: MomentKind?) -> String {
        let appearance = character.identity?.appearance.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let boundedScene = String(scene.prefix(2_000))
        guard !appearance.isEmpty else { return boundedScene }
        let instruction = kind == .selfie ? "Depict this character." : "If the author appears, preserve their identity."
        return "\(boundedScene)\n\(instruction) Fixed appearance: \(appearance.prefix(600))"
    }

    @discardableResult
    private func releasePost(_ post: ActivePost, reason: LocalWorkInterruption) -> Bool {
        guard activePost?.lease == post.lease else { return false }
        activePost = nil
        do {
            try workTracker.interrupt(post.lease, reason: reason, at: post.startedAt)
            return true
        } catch {
            logger.error("Unable to release scheduled moment work")
            return false
        }
    }

    private func runInteractions(
        momentID: String,
        triggeredByCommentID: String?,
        at date: Date,
        passID: UUID?
    ) async -> MomentAutomationResult {
        var result = MomentAutomationResult()
        do {
            guard let moment = try momentRepository.moment(id: momentID),
                  moment.visibility != .privateOnly else { return result }
            let comments = try momentRepository.fetchComments(momentID: momentID)
            let replyTarget = triggeredByCommentID.flatMap { id in comments.first { $0.id == id } }
            guard triggeredByCommentID == nil || replyTarget != nil else { return result }
            if let replyTarget {
                guard replyTarget.authorID == EverlyUserProfile.currentUserID,
                      replyTarget.replyingToCommentID == nil else { return result }
            }
            let concernsUser = moment.authorID == EverlyUserProfile.currentUserID
                || replyTarget?.authorID == EverlyUserProfile.currentUserID
            // Only the user's close-audience policy has an established relationship scope.
            if moment.visibility == .closeRelationships, moment.authorID != EverlyUserProfile.currentUserID {
                return result
            }
            let reactions = try momentRepository.fetchReactions(momentID: momentID)
            let aiCommentCount = comments.filter { $0.authorID != EverlyUserProfile.currentUserID }.count
            let aiReactionCount = reactions.filter {
                $0.actorID != EverlyUserProfile.currentUserID && $0.kind == .like
            }.count
            let remaining = MomentLimits.maximumCharacterActions - aiCommentCount - aiReactionCount
            guard remaining > 0 else { return result }

            let candidates = try interactionCandidates(for: moment, replyTarget: replyTarget)
            var relationshipSnapshots: [String: ConfirmedRelationship] = [:]
            let characters = try candidates.filter { character in
                guard concernsUser else { return true }
                let state = try confirmedRelationships.state(characterID: character.id)
                let canSeeCloseMoments = state.isClose
                    && (state.kind?.requiresAdultCharacter != true || character.identity?.isAdult == true)
                guard state.availability == .active,
                      moment.visibility != .closeRelationships || canSeeCloseMoments else { return false }
                relationshipSnapshots[character.id] = state
                return true
            }
            let plans = interactionPlanner.plan(
                candidateIDs: characters.map(\.id),
                maximumActions: remaining,
                prioritizesComment: triggeredByCommentID != nil
            )
            guard !plans.isEmpty else { return result }
            let configurations = try modelConfigurationRepository.fetchConfigurations()
            let resolver = ModelConfigurationResolver(configurations: configurations)
            var newComments: [EverlyMomentComment] = []
            var newReactions: [EverlyMomentReaction] = []

            for plan in plans.prefix(remaining) {
                try Task.checkCancellation()
                let characterID: String
                switch plan {
                case .like(let id): characterID = id
                case .comment(let id): characterID = id
                }
                guard let character = characters.first(where: { $0.id == characterID }) else { continue }
                guard try interactionSourceIsCurrent(moment, replyTarget: replyTarget) else { return result }
                guard try canContinueInteraction(characterID, snapshot: relationshipSnapshots[characterID])
                else { continue }
                switch plan {
                case .like:
                    guard !reactions.contains(where: {
                        $0.actorID == character.id && $0.kind == .like
                    }) else { continue }
                    guard let permit = budget.acquire(for: .momentInteraction, passID: passID) else {
                        result.deferredInteraction = true
                        break
                    }
                    defer { budget.release(permit) }
                    newReactions.append(EverlyMomentReaction(
                        id: UUID().uuidString,
                        momentID: momentID,
                        actorID: character.id,
                        kind: .like,
                        createdAt: date
                    ))
                case .comment:
                    guard !comments.contains(where: {
                        $0.authorID == character.id
                            && $0.replyingToCommentID == triggeredByCommentID
                    }) else { continue }
                    do {
                        let configuration = try resolver.configuration(
                            for: .chat,
                            characterChatModelOverride: character.chatModelOverride
                        )
                        guard let permit = budget.acquire(for: .momentInteraction, passID: passID) else {
                            result.deferredInteraction = true
                            break
                        }
                        defer { budget.release(permit) }
                        let text = try await contentGenerator.generateComment(
                            character: character,
                            moment: moment,
                            replyingTo: replyTarget?.text,
                            configuration: configuration
                        )
                        try Task.checkCancellation()
                        newComments.append(EverlyMomentComment(
                            id: UUID().uuidString,
                            momentID: momentID,
                            authorID: character.id,
                            text: text,
                            replyingToCommentID: replyTarget?.id,
                            replyingToAuthorID: replyTarget?.authorID,
                            createdAt: date
                        ))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        logger.error("Moment comment generation failed")
                    }
                }
                if result.deferredInteraction { break }
            }
            try Task.checkCancellation()
            guard budget.allows(.momentInteraction) else {
                result.deferredInteraction = true
                return result
            }
            guard try interactionSourceIsCurrent(moment, replyTarget: replyTarget) else { return result }
            newComments = try newComments.filter {
                try canContinueInteraction($0.authorID, snapshot: relationshipSnapshots[$0.authorID])
            }
            newReactions = try newReactions.filter {
                try canContinueInteraction($0.actorID, snapshot: relationshipSnapshots[$0.actorID])
            }
            guard !newComments.isEmpty || !newReactions.isEmpty else { return result }
            try mutationRepository.save(MomentInteractionMutation(
                momentID: momentID,
                comments: newComments,
                reactions: newReactions
            ))
            result.interactionCount = newComments.count + newReactions.count
        } catch is CancellationError {
            return result
        } catch {
            logger.error("Moment interaction processing failed")
        }
        return result
    }

    private func interactionCandidates(
        for moment: EverlyMoment,
        replyTarget: EverlyMomentComment?
    ) throws -> [EverlyCharacter] {
        let active = try characterRepository.fetchCharacters(includeArchived: false)
        if let trigger = replyTarget {
            if let targetID = trigger.replyingToAuthorID,
               let target = active.first(where: { $0.id == targetID }) {
                return [target]
            }
            if let author = active.first(where: { $0.id == moment.authorID }) {
                return [author]
            }
        }
        if moment.authorID != EverlyUserProfile.currentUserID {
            return active.filter { $0.id != moment.authorID }
        }
        return active
    }

    private func interactionSourceIsCurrent(_ moment: EverlyMoment, replyTarget: EverlyMomentComment?) throws -> Bool {
        guard try momentRepository.moment(id: moment.id) == moment else { return false }
        guard let replyTarget else { return true }
        return try momentRepository.fetchComments(momentID: moment.id).contains(replyTarget)
    }

    private func canContinueInteraction(_ characterID: String, snapshot: ConfirmedRelationship?) throws -> Bool {
        guard let character = try characterRepository.character(id: characterID), !character.isArchived else {
            return false
        }
        guard let snapshot else { return true }
        return try confirmedRelationships.state(characterID: characterID) == snapshot
    }

    private func scheduleHours(for character: EverlyCharacter) -> ClosedRange<Int> {
        let minimum = min(
            max(character.momentMinimumHours, Limits.allowedHours.lowerBound),
            Limits.allowedHours.upperBound
        )
        let maximum = min(
            max(character.momentMaximumHours, minimum),
            Limits.allowedHours.upperBound
        )
        return minimum...maximum
    }

    private func advanceFailedSchedule(
        for character: EverlyCharacter,
        at date: Date,
        hours: ClosedRange<Int>
    ) -> Bool {
        do {
            guard var latest = try characterRepository.character(id: character.id),
                  !latest.isArchived,
                  latest.momentsEnabled,
                  latest.nextMomentAt == character.nextMomentAt,
                  !Task.isCancelled else { return false }
            latest.nextMomentAt = intervalScheduler.nextDate(after: date, hours: hours)
            try characterRepository.updateActivity(latest)
            return true
        } catch {
            logger.error("Unable to advance a failed moment schedule")
            return false
        }
    }

    private func interactionKey(momentID: String, commentID: String?) -> String {
        "\(momentID):\(commentID ?? "root")"
    }
}
