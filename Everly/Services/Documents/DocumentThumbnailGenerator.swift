import Foundation
import PDFKit

#if canImport(UIKit)
import UIKit

/// Renders a bounded first-page preview for PDF attachments.
///
/// The thumbnail is derived data: it can always be rebuilt from the stored
/// original, so every failure path degrades to `nil` and the file card keeps
/// its icon-only presentation instead of blocking the document send.
actor DocumentThumbnailGenerator {
    /// Longest rendered edge in points; keeps bubble previews small in memory.
    static let maximumPixelEdge: CGFloat = 480
    private static let jpegCompressionQuality: CGFloat = 0.7

    /// Returns JPEG preview data for PDF documents, `nil` for other formats
    /// and whenever the page cannot be rendered. Cancellation also yields `nil`
    /// because a missing preview never carries business meaning.
    func thumbnailData(for original: Data, format: DocumentFormat) async throws -> Data? {
        guard format == .pdf else { return nil }
        try Task.checkCancellation()
        guard let document = PDFDocument(data: original),
              document.pageCount > 0,
              let firstPage = document.page(at: 0) else {
            return nil
        }

        let pageBounds = firstPage.bounds(for: .mediaBox)
        let longestEdge = max(pageBounds.width, pageBounds.height)
        guard longestEdge.isFinite, longestEdge > 0 else { return nil }
        let scale = min(1, Self.maximumPixelEdge / longestEdge)
        let targetSize = CGSize(
            width: max((pageBounds.width * scale).rounded(), 1),
            height: max((pageBounds.height * scale).rounded(), 1)
        )

        let image = firstPage.thumbnail(of: targetSize, for: .mediaBox)
        try Task.checkCancellation()
        guard image.size.width >= 1, image.size.height >= 1,
              let jpegData = image.jpegData(compressionQuality: Self.jpegCompressionQuality),
              !jpegData.isEmpty else {
            return nil
        }
        return jpegData
    }
}
#else
/// macOS component checks compile this file without UIKit; document previews
/// are an iOS feature, so the macOS build only provides the type surface.
actor DocumentThumbnailGenerator {
    static let maximumPixelEdge: CGFloat = 480

    func thumbnailData(for original: Data, format: DocumentFormat) async throws -> Data? {
        nil
    }
}
#endif
