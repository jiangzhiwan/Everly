import Foundation

/// Applies model-proposed summaries and insights through bounded local repository operations.
@MainActor
final class ConversationInsightCoordinator: ConversationInsightMaintaining {
    private enum Limits {
        static let maximumMemoriesPerAnalysis = 8
        static let maximumGroupSummaryMessages = 40
        static let maximumGroupSummaryInputCharacters = 12_000
        static let maximumGroupSummaryCharacters = 2_000
    }

    private let conversationRepository: any ConversationRepository
    private let characterRepository: any CharacterRepository
    private let memoryRepository: any MemoryRepository
    private let mutationRepository: any ConversationInsightMutationRepository
    private let modelConfigurationRepository: any ModelConfigurationRepository
    private let confirmedRelationships: any ConfirmedRelationshipRepository
    private let analyzer: any ConversationInsightAnalyzing
    private let policy: ConversationMaintenancePolicy

    init(
        conversationRepository: any ConversationRepository,
        characterRepository: any CharacterRepository,
        memoryRepository: any MemoryRepository,
        mutationRepository: any ConversationInsightMutationRepository,
        modelConfigurationRepository: any ModelConfigurationRepository,
        confirmedRelationships: any ConfirmedRelationshipRepository,
        analyzer: any ConversationInsightAnalyzing,
        policy: ConversationMaintenancePolicy = .standard
    ) {
        self.conversationRepository = conversationRepository
        self.characterRepository = characterRepository
        self.memoryRepository = memoryRepository
        self.mutationRepository = mutationRepository
        self.modelConfigurationRepository = modelConfigurationRepository
        self.confirmedRelationships = confirmedRelationships
        self.analyzer = analyzer
        self.policy = policy
    }

    func process(conversationID: String, characterID: String) async throws -> Bool {
        guard let conversation = try conversationRepository.conversation(id: conversationID),
              conversation.participantIDs.contains(characterID) else {
            return false
        }
        guard let character = try characterRepository.character(id: characterID),
              !character.isArchived else {
            throw EverlyError.itemNotFound
        }
        if conversation.kind == .group {
            return try await summarizeGroup(conversation, character: character)
        }
        guard conversation.participantIDs == [characterID] else { return false }
        let messages = try conversationRepository.fetchMessages(conversationID: conversationID)
            .filter(isUsableMessage)
        guard !messages.isEmpty else { return false }

        let digests = try conversationRepository.fetchDigests(conversationID: conversationID)
        let latestDigest = digests.max { $0.coveredUntil < $1.coveredUntil }
        let unsummarized = messages.filter {
            guard let latestDigest else { return true }
            return $0.createdAt > latestDigest.coveredUntil
        }
        let messagesToSummarize = summaryCandidates(from: unsummarized)
        let recentMessages = Array(messages.suffix(policy.analysisMessageCount))
        let memories = try memoryRepository.fetchMemories(characterID: characterID)
        let confirmedState = try confirmedRelationships.state(characterID: characterID)
        let configurations = try modelConfigurationRepository.fetchConfigurations()
        let configuration = try ModelConfigurationResolver(configurations: configurations)
            .configuration(for: .chat, characterChatModelOverride: character.chatModelOverride)

        let result = try await analyzer.analyze(
            configuration: configuration,
            request: ConversationInsightAnalysisRequest(
                character: character,
                existingSummary: latestDigest?.text,
                recentMessages: recentMessages,
                messagesToSummarize: messagesToSummarize,
                existingMemories: memories,
                allowsRelationshipGrowth: confirmedState.availability == .active,
                confirmedRelationshipKind: confirmedState.availability == .active ? confirmedState.kind : nil
            )
        )
        try Task.checkCancellation()
        guard let liveConversation = try conversationRepository.conversation(id: conversationID),
              liveConversation.kind == .direct, liveConversation.participantIDs == [characterID],
              let liveCharacter = try characterRepository.character(id: characterID), !liveCharacter.isArchived,
              try conversationRepository.fetchDigests(conversationID: conversationID)
                .max(by: { $0.coveredUntil < $1.coveredUntil }) == latestDigest,
              try memoryRepository.fetchMemories(characterID: characterID) == memories,
              try confirmedRelationships.state(characterID: characterID) == confirmedState
        else { return false }
        // Revalidate the actual prompt inputs after the provider suspends. A
        // replacement may keep the original message ID but change its text.
        let liveMessages = try conversationRepository.fetchMessages(conversationID: conversationID)
            .filter(isUsableMessage)
        let liveUnsummarized = liveMessages.filter { message in
            latestDigest.map { message.createdAt > $0.coveredUntil } ?? true
        }
        guard Array(liveMessages.suffix(policy.analysisMessageCount)) == recentMessages,
              summaryCandidates(from: liveUnsummarized) == messagesToSummarize
        else { return false }
        let provenance = ConversationMemoryProvenance(
            messageIDs: recentMessages.map(\.id),
            coveredUntil: messagesToSummarize.last?.createdAt ?? latestDigest?.coveredUntil
        )
        return try apply(
            result,
            conversationID: conversationID,
            characterID: characterID,
            existingDigest: latestDigest,
            summarizedMessages: messagesToSummarize,
            existingMemories: memories,
            confirmedState: confirmedState,
            recentMessages: recentMessages,
            provenance: provenance
        )
    }

    private func summarizeGroup(_ conversation: EverlyConversation, character: EverlyCharacter) async throws -> Bool {
        let audience = Set(conversation.participantIDs)
        let id = ConversationDigest.groupSummaryID(conversationID: conversation.id, participantIDs: audience)
        let currentDigest = try conversationRepository.fetchDigests(conversationID: conversation.id)
            .first { $0.id == id }
        let messages = try conversationRepository.fetchSharedGroupMessages(
            conversationID: conversation.id, participantIDs: audience, candidateIDs: nil
        )
            .filter { message in
                isUsableMessage(message) && (currentDigest.map { message.createdAt > $0.coveredUntil } ?? true)
            }
        let candidates = summaryCandidates(from: messages)
        var remaining = Limits.maximumGroupSummaryInputCharacters
        var batch: [EverlyMessage] = []
        for message in candidates.prefix(Limits.maximumGroupSummaryMessages) {
            let length = message.senderName.count + message.text.count
            if length > remaining {
                // A long first message must not permanently stall the summary cursor.
                if batch.isEmpty { batch.append(message) }
                break
            }
            remaining -= length
            batch.append(message)
        }
        // The digest cursor is timestamp-based, so never advance through part of a tied set.
        if let next = messages.dropFirst(batch.count).first {
            while batch.last?.createdAt == next.createdAt { batch.removeLast() }
        }
        guard let coveredUntil = batch.last?.createdAt else { return false }
        var excerpts = batch
        if excerpts.count == 1, var excerpt = excerpts.first {
            let maxCharacters = Limits.maximumGroupSummaryInputCharacters
            excerpt.senderName = String(excerpt.senderName.prefix(maxCharacters / 2))
            let textBudget = maxCharacters - excerpt.senderName.count
            if excerpt.text.count > textBudget {
                let omitted = "\n[End of excerpt]"
                excerpt.text = String(excerpt.text.prefix(textBudget - omitted.count)) + omitted
            }
            excerpts = [excerpt]
        }

        let configuration = try ModelConfigurationResolver(configurations: modelConfigurationRepository.fetchConfigurations())
            .configuration(for: .chat, characterChatModelOverride: character.chatModelOverride)
        let result = try await analyzer.analyze(
            configuration: configuration,
            request: ConversationInsightAnalysisRequest(
                character: character,
                existingSummary: currentDigest?.text,
                recentMessages: [],
                messagesToSummarize: excerpts,
                existingMemories: [],
                isGroupSummary: true
            )
        )
        try Task.checkCancellation()
        guard let liveConversation = try conversationRepository.conversation(id: conversation.id),
              liveConversation.kind == .group, Set(liveConversation.participantIDs) == audience,
              let liveCharacter = try characterRepository.character(id: character.id), !liveCharacter.isArchived,
              try conversationRepository.fetchDigests(conversationID: conversation.id).first(where: { $0.id == id }) == currentDigest
        else { return false }
        // Verify the summarized prefix even when a caller edits outside the normal UI cancellation path.
        let liveMessages = try conversationRepository.fetchSharedGroupMessages(
            conversationID: conversation.id, participantIDs: audience, candidateIDs: nil
        )
            .filter(isUsableMessage)
            .filter { message in
                message.createdAt <= coveredUntil
                    && (currentDigest.map { message.createdAt > $0.coveredUntil } ?? true)
            }
        guard Set(liveMessages) == Set(batch) else { return false }
        let summary = result.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !summary.isEmpty else { return false }
        try conversationRepository.save(ConversationDigest(
            id: id,
            conversationID: conversation.id,
            text: String(summary.prefix(Limits.maximumGroupSummaryCharacters)),
            coveredUntil: coveredUntil,
            createdAt: currentDigest?.createdAt ?? .now
        ))
        return true
    }

    private func apply(
        _ result: ConversationInsightResult,
        conversationID: String,
        characterID: String,
        existingDigest: ConversationDigest?,
        summarizedMessages: [EverlyMessage],
        existingMemories: [EverlyMemory],
        confirmedState: ConfirmedRelationship,
        recentMessages: [EverlyMessage],
        provenance: ConversationMemoryProvenance
    ) throws -> Bool {
        var currentMemories = existingMemories
        let allowedForgetIDs = Set(currentMemories.map(\.id))
        let forgottenIDs = Set(result.forgetMemoryIDs).intersection(allowedForgetIDs)
        currentMemories.removeAll { forgottenIDs.contains($0.id) }

        var memoriesToSave: [EverlyMemory] = []

        for extracted in result.memories.prefix(Limits.maximumMemoriesPerAnalysis) {
            if let id = extracted.existingMemoryID, forgottenIDs.contains(id) { continue }
            guard let mutation = memoryMutation(
                extracted,
                conversationID: conversationID,
                characterID: characterID,
                existingMemories: currentMemories
            ) else { continue }
            memoriesToSave.append(mutation)
            if let index = currentMemories.firstIndex(where: { $0.id == mutation.id }) {
                currentMemories[index] = mutation
            } else {
                currentMemories.append(mutation)
            }
        }

        let summary = result.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var digestToSave: ConversationDigest?
        if !summary.isEmpty, let coveredUntil = summarizedMessages.last?.createdAt {
            digestToSave = ConversationDigest(
                id: existingDigest?.id ?? UUID().uuidString,
                conversationID: conversationID,
                text: summary,
                coveredUntil: coveredUntil,
                createdAt: existingDigest?.createdAt ?? .now
            )
        }

        let userMessageIDs = Set(recentMessages.filter { $0.role == .user }.map(\.id))
        let observations = result.growthObservations.prefix(ConversationGrowthMutation.maximumObservations)
            .filter { userMessageIDs.contains($0.messageID) }
        let growth = confirmedState.availability == .active && !observations.isEmpty
            ? ConversationGrowthMutation(conversationID: conversationID, state: confirmedState, observations: observations)
            : nil
        let mutation = ConversationInsightMutation(
            memoriesToSave: memoriesToSave,
            memoryIDsToDelete: forgottenIDs,
            digestToSave: digestToSave,
            characterProposal: Self.proposalTarget(
                result.proposedRelationshipKind,
                confirmedState: confirmedState
            ),
            growth: growth,
            memoryProvenance: provenance
        )
        guard !mutation.isEmpty else { return false }
        let committed = try mutationRepository.apply(mutation)
        let proposed = try applyCharacterProposal(mutation.characterProposal, characterID: characterID)
        try evictSurplusMemories(characterID: characterID, remaining: currentMemories)
        return committed || proposed
    }

    /// Records a character-initiated upgrade proposal after the insight itself
    /// committed. Expected rule failures (pending proposal, previously rejected
    /// target, inactive relationship, missing adult identity) are ignored: the completed
    /// summary and memories must not be lost over a blocked proposal.
    private func applyCharacterProposal(_ target: RelationshipKind?, characterID: String) throws -> Bool {
        guard let target else { return false }
        do {
            _ = try confirmedRelationships.apply(
                .propose(id: UUID(), kind: target, by: .character),
                characterID: characterID,
                at: .now
            )
            return true
        } catch is RelationshipTransitionError {
            return false
        } catch CharacterDefinitionError.adultAgeRequired {
            return false
        } catch {
            // Persistence failures after the insight commit are unexpected and
            // must not be silent — surface them through the same error channel.
            throw EverlyError.persistenceFailed
        }
    }

    /// Maps a model-suggested upgrade to a character-initiated proposal target.
    /// The suggestion itself never changes the relationship: the user must
    /// accept through the confirmed flow. Rules already reject duplicates,
    /// inactive relationships and previously rejected targets; a pending
    /// proposal simply keeps the existing one, so expected rule failures are
    /// ignored here rather than failing the completed insight.
    private static func proposalTarget(
        _ suggested: RelationshipKind?,
        confirmedState: ConfirmedRelationship
    ) -> RelationshipKind? {
        guard let suggested, confirmedState.availability == .active else { return nil }
        guard suggested != confirmedState.kind else { return nil }
        return suggested
    }

    /// Keeps one character's memory store bounded: oldest-updated entries go
    /// first when the ceiling is exceeded. Forgetting requested by the model
    /// or the user remains a separate, explicit path.
    private func evictSurplusMemories(characterID: String, remaining: [EverlyMemory]) throws {
        guard remaining.count > EverlyMemory.maximumPerCharacter else { return }
        let surplusCount = remaining.count - EverlyMemory.maximumPerCharacter
        let surplus = remaining
            .sorted { $0.updatedAt < $1.updatedAt }
            .prefix(surplusCount)
        for memory in surplus {
            try memoryRepository.deleteMemory(id: memory.id)
        }
    }

    private func summaryCandidates(from messages: [EverlyMessage]) -> [EverlyMessage] {
        guard messages.count > policy.summaryTriggerMessageCount else { return [] }
        let summaryCount = max(0, messages.count - policy.retainedRecentMessageCount)
        return Array(messages.prefix(summaryCount))
    }

    private func memoryMutation(
        _ extracted: ExtractedMemory,
        conversationID: String,
        characterID: String,
        existingMemories: [EverlyMemory]
    ) -> EverlyMemory? {
        let title = extracted.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = extracted.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !detail.isEmpty else { return nil }

        let explicitMatch = extracted.existingMemoryID.flatMap { id in
            existingMemories.first { $0.id == id }
        }
        let normalizedTitle = normalized(title)
        let deduplicatedMatch = existingMemories.first {
            normalized($0.title) == normalizedTitle
        }
        let existing = explicitMatch ?? deduplicatedMatch
        // Explicit user content stays independent of this automatically
        // generated branch. Forgetting is a separate operation.
        guard existing?.source != .userEntry else { return nil }
        let now = Date.now
        return EverlyMemory(
            id: existing?.id ?? UUID().uuidString,
            characterID: characterID,
            conversationID: conversationID,
            kind: extracted.kind,
            title: title,
            detail: detail,
            occurredAt: parsedDate(extracted.occurredAt) ?? existing?.occurredAt,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            source: .conversation,
            importance: extracted.importance.map(Self.clampImportance)
                ?? existing?.importance
                ?? 0,
            visibility: existing?.visibility ?? .internalOnly
        )
    }

    private static func clampImportance(_ raw: Int) -> Int {
        min(3, max(0, raw))
    }

    private func normalized(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private func parsedDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return ISO8601DateFormatter().date(from: value)
    }

    private func isUsableMessage(_ message: EverlyMessage) -> Bool {
        message.role != .system
            && message.status == .sent
            && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
