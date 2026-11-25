import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CloudAvatarImage {
    /// Creates a bounded, orientation-correct JPEG without copying photo metadata.
    nonisolated static func jpeg(from data: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bytes = CFDataCreateMutable(nil, 0),
              let encoder = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw EverlyError.mediaWriteFailed
        }

        CGImageDestinationAddImage(
            encoder, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        )
        guard CGImageDestinationFinalize(encoder) else { throw EverlyError.mediaWriteFailed }
        return bytes as Data
    }
}
