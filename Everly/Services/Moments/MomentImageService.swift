import Foundation

struct MomentImageService: Sendable {
    let generator: any ImageGenerating
    let media: any ChatImageHandling
    private let logger = SafeLogger(category: "MomentImage")

    func generate(configuration: ModelServiceConfiguration, prompt: String, momentID: String, at date: Date) async throws -> EverlyAttachment {
        let generated = try await generator.generateImage(configuration: configuration, prompt: prompt)
        try Task.checkCancellation()
        let pending = try media.prepare(generated.data)
        let stored = try await media.store(pending)
        return EverlyAttachment(
            id: UUID().uuidString, messageID: nil, momentID: momentID, kind: .image,
            relativePath: stored.original.relativePath, thumbnailRelativePath: stored.thumbnail.relativePath,
            mimeType: stored.mimeType, transcript: nil, byteCount: Int64(pending.originalData.count), createdAt: date
        )
    }

    func discard(_ attachment: EverlyAttachment) async {
        do {
            try await media.delete(originalPath: attachment.relativePath, thumbnailPath: attachment.thumbnailRelativePath)
        } catch {
            logger.error("Unable to release uncommitted moment media")
        }
    }
}

@MainActor
struct MomentImageRetryService {
    let repository: any MomentRepository
    let mutations: any MomentMutationRepository
    let configurations: any ModelConfigurationRepository
    let images: MomentImageService

    func retry(momentID: String) async throws {
        guard let moment = try repository.moment(id: momentID), moment.isGenerated, moment.imageAttachmentIDs.isEmpty,
              let prompt = moment.pendingImagePrompt else { throw EverlyError.itemNotFound }
        let resolver = ModelConfigurationResolver(configurations: try configurations.fetchConfigurations())
        let configuration = try resolver.configuration(for: .imageGeneration)
        let attachment = try await images.generate(configuration: configuration, prompt: prompt, momentID: moment.id, at: .now)
        do {
            try Task.checkCancellation()
            try mutations.attachGeneratedImage(attachment, to: moment, at: .now)
        } catch {
            await images.discard(attachment)
            throw error
        }
    }
}
