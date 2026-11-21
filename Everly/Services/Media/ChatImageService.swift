import Foundation
import ImageIO
import UniformTypeIdentifiers

struct StoredChatImage: Equatable, Sendable {
    let original: StoredMediaFile
    let thumbnail: StoredMediaFile
    let mimeType: String
}

protocol ChatImageHandling: Sendable {
    func prepare(_ data: Data) throws -> PendingChatImage
    func store(_ image: PendingChatImage) async throws -> StoredChatImage
    func data(relativePath: String) async throws -> Data
    func delete(originalPath: String, thumbnailPath: String?) async throws
    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction
    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws
    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws
    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction]
}

/// Validates image bytes, creates stable thumbnails, and owns image-file lifecycle.
struct ChatImageService: ChatImageHandling, Sendable {
    private enum Limits {
        static let maximumOriginalBytes = 20 * 1_024 * 1_024
        static let maximumPixelDimension = 16_384
        static let thumbnailPixelDimension = 720
        static let thumbnailQuality = 0.82
    }

    private let mediaStore: any MediaStoring

    init(mediaStore: any MediaStoring) {
        self.mediaStore = mediaStore
    }

    func prepare(_ data: Data) throws -> PendingChatImage {
        guard !data.isEmpty, data.count <= Limits.maximumOriginalBytes else {
            throw EverlyError.invalidInput(AppLocalization.string("图片过大，请选择 20 MB 以内的图片。"))
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let type = UTType(typeIdentifier),
              type.conforms(to: .image),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0,
              height > 0,
              width <= Limits.maximumPixelDimension,
              height <= Limits.maximumPixelDimension else {
            throw EverlyError.invalidInput(AppLocalization.string("无法读取这张图片，请选择 PNG、JPEG、HEIC 或 WebP 图片。"))
        }
        let fileExtension = type.preferredFilenameExtension ?? "jpg"
        let mimeType = type.preferredMIMEType ?? "image/jpeg"
        let thumbnailData = try makeThumbnail(source: source)
        return PendingChatImage(
            id: UUID().uuidString,
            originalData: data,
            thumbnailData: thumbnailData,
            mimeType: mimeType,
            fileExtension: fileExtension
        )
    }

    func store(_ image: PendingChatImage) async throws -> StoredChatImage {
        let original = try await mediaStore.save(
            image.originalData,
            kind: .image,
            fileExtension: image.fileExtension
        )
        do {
            let thumbnail = try await mediaStore.save(
                image.thumbnailData,
                kind: .image,
                fileExtension: "jpg"
            )
            return StoredChatImage(
                original: original,
                thumbnail: thumbnail,
                mimeType: image.mimeType
            )
        } catch {
            try? await mediaStore.delete(relativePath: original.relativePath)
            throw error
        }
    }

    func data(relativePath: String) async throws -> Data {
        try await mediaStore.data(for: relativePath)
    }

    func delete(originalPath: String, thumbnailPath: String?) async throws {
        let transaction = try await stageDeletion(
            relativePaths: [originalPath, thumbnailPath].compactMap { $0 }
        )
        try await commitDeletion(transaction)
    }

    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction {
        try await mediaStore.stageDeletion(relativePaths: relativePaths)
    }

    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws {
        try await mediaStore.commitDeletion(transaction)
    }

    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws {
        try await mediaStore.rollbackDeletion(transaction)
    }

    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction] {
        try await mediaStore.pendingDeletionTransactions()
    }

    private func makeThumbnail(source: CGImageSource) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Limits.thumbnailPixelDimension
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destinationData = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                  destinationData,
                  UTType.jpeg.identifier as CFString,
                  1,
                  nil
              ) else {
            throw EverlyError.mediaWriteFailed
        }
        CGImageDestinationAddImage(
            destination,
            thumbnail,
            [kCGImageDestinationLossyCompressionQuality: Limits.thumbnailQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw EverlyError.mediaWriteFailed
        }
        return destinationData as Data
    }
}
