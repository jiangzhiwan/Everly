import Foundation

enum SubscriptionFeature: String, CaseIterable, LocalizedError {
    case voiceCall = "实时语音通话"
    case proactiveMessage = "角色主动发消息"
    case automaticMoment = "角色自动发布动态"
    case groupChat = "多角色群聊"
    case chatWallpaper = "聊天壁纸"
    case avatarFrame = "用户头像框"
    case profileDecoration = "角色主页装饰"
    case goldIdentity = "用户昵称与 UID 金丝线色"

    var minimumTier: SubscriptionTier {
        switch self {
        case .voiceCall, .proactiveMessage, .chatWallpaper: .base
        case .automaticMoment, .groupChat, .avatarFrame, .profileDecoration: .pro
        case .goldIdentity: .ultra
        }
    }

    func isAvailable(to tier: SubscriptionTier) -> Bool { tier >= minimumTier }

    var title: String { AppLocalization.string(rawValue) }

    var errorDescription: String? {
        AppLocalization.format("%@需要%@或以上订阅。", title, minimumTier.displayName)
    }
}
