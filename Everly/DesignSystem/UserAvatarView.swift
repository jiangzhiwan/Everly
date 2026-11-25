import SwiftUI
import UIKit

struct UserAvatarView: View {
    let data: Data?
    let shortName: String
    var size: CGFloat = 72
    var avatarFrame: AccountAppearance.AvatarFrame = .standard

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay { Circle().stroke(EverlyTheme.border, lineWidth: 0.8) }
            } else {
                EverlyAvatar(
                    shortName: shortName,
                    style: .graphite,
                    size: size,
                    isOnline: true
                )
            }
        }
        .frame(width: size, height: size)
        .overlay { UserAvatarFrameOverlay(style: avatarFrame, size: size) }
        .accessibilityHidden(true)
    }
}
