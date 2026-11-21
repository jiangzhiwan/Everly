extension MomentKind {
    var localizedTitle: String {
        switch self {
        case .daily: AppLocalization.string("动态类型·日常")
        case .mood: AppLocalization.string("动态类型·心情")
        case .selfie: AppLocalization.string("动态类型·自拍")
        case .photo: AppLocalization.string("动态类型·生活照片")
        case .scene: AppLocalization.string("动态类型·场景")
        case .social: AppLocalization.string("动态类型·社交")
        case .milestone: AppLocalization.string("动态类型·重要事件")
        }
    }
}
