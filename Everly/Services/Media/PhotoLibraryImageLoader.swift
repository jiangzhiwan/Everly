import Foundation
import PhotosUI
import SwiftUI

protocol PhotoLibraryImageLoading: Sendable {
    func data(for item: PhotosPickerItem) async throws -> Data
}

struct PhotoLibraryImageLoader: PhotoLibraryImageLoading, Sendable {
    func data(for item: PhotosPickerItem) async throws -> Data {
        guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
            throw EverlyError.invalidInput(
                AppLocalization.string("无法读取这张图片，请选择 PNG、JPEG、HEIC 或 WebP 图片。")
            )
        }
        return data
    }
}
