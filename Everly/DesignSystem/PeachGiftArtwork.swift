import SwiftUI

enum PeachGiftArtwork {
    private static let individualAssets: [Int: ImageResource] = [:]

    static func image(for giftID: Int) -> Image {
        Image(individualAssets[giftID] ?? .sharedPeachGiftBox)
    }
}
