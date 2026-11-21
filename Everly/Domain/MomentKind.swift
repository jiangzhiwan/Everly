enum MomentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily, mood, selfie, photo, scene, social, milestone

    var id: Self { self }
}

extension EverlyMoment {
    var timelineKind: MomentKind {
        if let kind { return kind }
        if !imageAttachmentIDs.isEmpty { return .photo }
        if mood?.isEmpty == false { return .mood }
        return .daily
    }
}
