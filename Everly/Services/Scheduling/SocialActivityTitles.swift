extension CharacterSocialEvent.Kind {
    var titleKey: String {
        switch self {
        case .interaction: "社交活动·交流"
        case .cooperation: "社交活动·合作"
        case .gathering: "社交活动·聚会"
        case .dispute: "社交活动·争执"
        case .reconciliation: "社交活动·和解"
        case .groupInvitation: "邀请一起群聊"
        }
    }
}
