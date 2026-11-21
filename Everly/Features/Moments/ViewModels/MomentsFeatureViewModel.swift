import Foundation
import Observation

struct MomentComposerDraft: Equatable, Sendable {
    var text = ""
    var images: [PendingChatImage] = []
    var visibility: SocialVisibility = .everyone
    var city = ""
    var mood = ""
    var kind: MomentKind?
}

@MainActor
@Observable
final class MomentsFeatureViewModel {
    private enum Limits {
        static let maximumTextCharacters = 10_000
        static let maximumCommentCharacters = 2_000
    }

    private let momentRepository: any MomentRepository
    private let mutationRepository: any MomentMutationRepository
    private let attachmentRepository: any AttachmentRepository
    private let characterRepository: any CharacterRepository
    private let imageService: any ChatImageHandling
    private let automationCoordinator: any MomentAutomationCoordinating
    private let imageRetry: MomentImageRetryService?
    private var retryTask: Task<Void, Error>?
    private(set) var retryingMomentID: String?
    private(set) var imageRetryError: String?

    private(set) var moments: [MomentSummary] = []
    private(set) var likedMomentIDs: Set<String> = []
    private(set) var bookmarkedMomentIDs: Set<String> = []
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var isPublishing = false

    /// Keepsakes reuse the authoritative timeline and the current user's own bookmarks.
    var savedMoments: [MomentSummary] {
        moments.filter { bookmarkedMomentIDs.contains($0.id) }
    }

    var timelineAuthors: [PersonSummary] {
        var seen: Set<String> = []
        return moments.map(\.author).filter { seen.insert($0.id).inserted }
    }

    func timeline(authorID: String?, kind: MomentKind?) -> [MomentSummary] {
        moments.filter { moment in
            (authorID == nil || moment.author.id == authorID) && (kind == nil || moment.kind == kind)
        }
    }

    init(
        momentRepository: any MomentRepository,
        mutationRepository: any MomentMutationRepository,
        attachmentRepository: any AttachmentRepository,
        characterRepository: any CharacterRepository,
        imageService: any ChatImageHandling,
        automationCoordinator: any MomentAutomationCoordinating,
        imageRetry: MomentImageRetryService? = nil
    ) {
        self.momentRepository = momentRepository
        self.mutationRepository = mutationRepository
        self.attachmentRepository = attachmentRepository
        self.characterRepository = characterRepository
        self.imageService = imageService
        self.automationCoordinator = automationCoordinator
        self.imageRetry = imageRetry
    }

    func load(currentUser: PersonSummary) {
        loadState = .loading
        do {
            let characters = try characterRepository.fetchCharacters(includeArchived: true)
            var authors = Dictionary(uniqueKeysWithValues: characters.map { character in
                (character.id, DomainPresentationMapper.person(from: character, relationship: nil))
            })
            authors[currentUser.id] = currentUser
            let storedMoments = try momentRepository.fetchMoments()
            var likedIDs = Set<String>()
            var bookmarkedIDs = Set<String>()

            moments = try storedMoments.map { moment in
                let comments = try momentRepository.fetchComments(momentID: moment.id)
                let reactions = try momentRepository.fetchReactions(momentID: moment.id)
                let likes = reactions.filter { $0.kind == .like }
                if likes.contains(where: { $0.actorID == currentUser.id }) {
                    likedIDs.insert(moment.id)
                }
                if reactions.contains(where: {
                    $0.actorID == currentUser.id && $0.kind == .bookmark
                }) {
                    bookmarkedIDs.insert(moment.id)
                }
                let commentSummaries = comments.map { comment in
                    DomainPresentationMapper.momentComment(
                        from: comment,
                        author: authors[comment.authorID] ?? missingAuthor(id: comment.authorID),
                        replyingToAuthorName: comment.replyingToAuthorID.flatMap { authors[$0]?.name },
                        currentUserID: currentUser.id
                    )
                }
                return DomainPresentationMapper.moment(
                    from: moment,
                    author: authors[moment.authorID] ?? missingAuthor(id: moment.authorID),
                    likeCount: likes.count,
                    likedByCurrentUser: likedIDs.contains(moment.id),
                    bookmarkedByCurrentUser: bookmarkedIDs.contains(moment.id),
                    comments: commentSummaries,
                    currentUserID: currentUser.id
                )
            }
            likedMomentIDs = likedIDs
            bookmarkedMomentIDs = bookmarkedIDs
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func prepareImage(_ data: Data) throws -> PendingChatImage {
        try imageService.prepare(data)
    }

    func publish(
        draft: MomentComposerDraft,
        currentUser: PersonSummary
    ) async throws -> String {
        let text = try validatedText(draft.text)
        guard draft.images.count <= MomentLimits.maximumImages else {
            throw EverlyError.invalidInput(AppLocalization.string("每条动态最多添加 9 张照片。"))
        }
        isPublishing = true
        defer { isPublishing = false }
        let momentID = UUID().uuidString
        let now = Date.now
        var attachments: [EverlyAttachment] = []
        do {
            for image in draft.images {
                try Task.checkCancellation()
                let stored = try await imageService.store(image)
                attachments.append(EverlyAttachment(
                    id: UUID().uuidString,
                    messageID: nil,
                    momentID: momentID,
                    kind: .image,
                    relativePath: stored.original.relativePath,
                    thumbnailRelativePath: stored.thumbnail.relativePath,
                    mimeType: stored.mimeType,
                    transcript: nil,
                    byteCount: Int64(image.originalData.count),
                    createdAt: now
                ))
            }
            try Task.checkCancellation()
            let moment = EverlyMoment(
                id: momentID,
                authorID: currentUser.id,
                text: text,
                visibility: draft.visibility,
                city: normalizedOptional(draft.city),
                mood: normalizedOptional(draft.mood),
                imageAttachmentIDs: attachments.map(\.id),
                isGenerated: false,
                createdAt: now,
                updatedAt: now,
                kind: draft.kind
            )
            try mutationRepository.save(moment: moment, attachments: attachments)
            load(currentUser: currentUser)
            return momentID
        } catch {
            await deleteMedia(for: attachments)
            throw error
        }
    }

    func toggleLike(momentID: String, currentUser: PersonSummary) throws {
        try toggleReaction(kind: .like, momentID: momentID, currentUser: currentUser)
    }

    func toggleBookmark(momentID: String, currentUser: PersonSummary) throws {
        try toggleReaction(kind: .bookmark, momentID: momentID, currentUser: currentUser)
    }

    func addComment(
        _ text: String,
        momentID: String,
        replyingTo commentID: String?,
        currentUser: PersonSummary
    ) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Limits.maximumCommentCharacters else {
            throw EverlyError.invalidInput(AppLocalization.string("评论需为 1 至 2000 个字符。"))
        }
        guard try momentRepository.moment(id: momentID) != nil else {
            throw EverlyError.itemNotFound
        }
        let comments = try momentRepository.fetchComments(momentID: momentID)
        let target = commentID.flatMap { id in comments.first { $0.id == id } }
        if commentID != nil, target == nil { throw EverlyError.itemNotFound }
        let comment = EverlyMomentComment(
            id: UUID().uuidString,
            momentID: momentID,
            authorID: currentUser.id,
            text: trimmed,
            replyingToCommentID: target?.id,
            replyingToAuthorID: target?.authorID,
            createdAt: .now
        )
        try momentRepository.save(comment)
        load(currentUser: currentUser)
        return comment.id
    }

    func processInteractions(
        momentID: String,
        triggeredByCommentID: String?,
        currentUser: PersonSummary
    ) async {
        let result = await automationCoordinator.processInteractions(
            momentID: momentID,
            triggeredByCommentID: triggeredByCommentID,
            at: .now
        )
        if result.changedPersistence {
            load(currentUser: currentUser)
        }
    }

    func imageData(attachmentID: String, thumbnail: Bool) async throws -> Data {
        guard let attachment = try attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .image,
              attachment.momentID != nil else {
            throw EverlyError.itemNotFound
        }
        let path = thumbnail
            ? attachment.thumbnailRelativePath ?? attachment.relativePath
            : attachment.relativePath
        return try await imageService.data(relativePath: path)
    }

    func cancelTasks() {
        automationCoordinator.cancel()
        cancelImageRetry()
    }

    func cancelImageRetry() {
        retryTask?.cancel()
    }

    func clearImageRetryError() {
        imageRetryError = nil
    }

    func retryImage(momentID: String, currentUser: PersonSummary) async {
        guard retryTask == nil, !Task.isCancelled, let imageRetry else { return }
        let task = Task { try await imageRetry.retry(momentID: momentID) }
        retryTask = task
        retryingMomentID = momentID
        imageRetryError = nil
        defer {
            retryingMomentID = nil
            retryTask = nil
        }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            load(currentUser: currentUser)
        } catch is CancellationError {
            // The post stays published and can be retried when the user returns.
        } catch {
            if !task.isCancelled {
                imageRetryError = (error as? LocalizedError)?.errorDescription
                    ?? AppLocalization.string("图片生成失败，请重试。")
            }
        }
    }

    private func toggleReaction(
        kind: SocialReactionKind,
        momentID: String,
        currentUser: PersonSummary
    ) throws {
        guard try momentRepository.moment(id: momentID) != nil else {
            throw EverlyError.itemNotFound
        }
        let reactions = try momentRepository.fetchReactions(momentID: momentID)
        if let existing = reactions.first(where: {
            $0.actorID == currentUser.id && $0.kind == kind
        }) {
            try momentRepository.deleteReaction(id: existing.id)
        } else {
            try momentRepository.save(EverlyMomentReaction(
                id: UUID().uuidString,
                momentID: momentID,
                actorID: currentUser.id,
                kind: kind,
                createdAt: .now
            ))
        }
        load(currentUser: currentUser)
    }

    private func validatedText(_ value: String) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Limits.maximumTextCharacters else {
            throw EverlyError.invalidInput(AppLocalization.string("动态正文需为 1 至 10000 个字符。"))
        }
        return text
    }

    private func normalizedOptional(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func deleteMedia(for attachments: [EverlyAttachment]) async {
        for attachment in attachments {
            try? await imageService.delete(
                originalPath: attachment.relativePath,
                thumbnailPath: attachment.thumbnailRelativePath
            )
        }
    }

    private func missingAuthor(id: String) -> PersonSummary {
        PersonSummary(
            id: id,
            name: AppLocalization.string("已归档角色"),
            shortName: AppLocalization.string("旧"),
            status: "",
            relationship: "",
            note: "",
            avatarStyle: .graphite,
            isOnline: false
        )
    }
}
