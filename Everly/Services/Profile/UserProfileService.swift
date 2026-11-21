import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
protocol UserProfileManaging: AnyObject {
    func save(_ draft: UserProfileDraft, existingProfile: EverlyUserProfile) async throws -> EverlyUserProfile
}

/// Coordinates profile validation, persistence, and the avatar file lifecycle.
@MainActor
final class UserProfileService: UserProfileManaging {
    private enum Limits {
        static let maximumNicknameCharacters = 80
        static let maximumPreferredAddressCharacters = 80
        static let maximumInterestsCharacters = 1_000
        static let maximumAvatarBytes = 12 * 1_024 * 1_024
    }

    private let repository: any ProfileRepository
    private let mediaStore: any MediaStoring

    init(repository: any ProfileRepository, mediaStore: any MediaStoring) {
        self.repository = repository
        self.mediaStore = mediaStore
    }

    func save(
        _ draft: UserProfileDraft,
        existingProfile: EverlyUserProfile
    ) async throws -> EverlyUserProfile {
        let nickname = try requiredValue(
            draft.nickname,
            maximumCharacters: Limits.maximumNicknameCharacters,
            emptyMessage: "昵称不能为空。",
            longMessage: "昵称不能超过 80 个字符。"
        )
        let preferredAddress = try optionalValue(
            draft.preferredAddress,
            maximumCharacters: Limits.maximumPreferredAddressCharacters,
            longMessage: "称呼不能超过 80 个字符。"
        )
        let interests = try optionalValue(
            draft.interests,
            maximumCharacters: Limits.maximumInterestsCharacters,
            longMessage: "兴趣不能超过 1000 个字符。"
        )

        let newAvatar = try await storedAvatar(
            data: draft.avatarData,
            existingPath: existingProfile.avatarPath,
            removesExisting: draft.removesAvatar
        )
        let oldAvatarPath = existingProfile.avatarPath
        let profile = EverlyUserProfile(
            id: EverlyUserProfile.currentUserID,
            nickname: nickname,
            preferredAddress: preferredAddress,
            relationshipPace: draft.relationshipPace.rawValue,
            interests: interests,
            avatarPath: newAvatar?.relativePath ?? (draft.removesAvatar ? nil : oldAvatarPath),
            updatedAt: .now
        )

        do {
            try repository.save(profile)
        } catch {
            if let newAvatar {
                try? await mediaStore.delete(relativePath: newAvatar.relativePath)
            }
            throw error
        }

        if let oldAvatarPath, oldAvatarPath != profile.avatarPath {
            try? await mediaStore.delete(relativePath: oldAvatarPath)
        }
        return profile
    }

    private func storedAvatar(
        data: Data?,
        existingPath: String?,
        removesExisting: Bool
    ) async throws -> StoredMediaFile? {
        if removesExisting { return nil }
        guard let data else { return nil }
        guard !data.isEmpty, data.count <= Limits.maximumAvatarBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              type.conforms(to: .image) else {
            throw EverlyError.invalidInput(AppLocalization.string("请选择有效的图片作为头像。"))
        }
        return try await mediaStore.save(
            data,
            kind: .image,
            fileExtension: type.preferredFilenameExtension ?? "img"
        )
    }

    private func requiredValue(
        _ value: String,
        maximumCharacters: Int,
        emptyMessage: String,
        longMessage: String
    ) throws -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string(emptyMessage))
        }
        guard normalized.count <= maximumCharacters else {
            throw EverlyError.invalidInput(AppLocalization.string(longMessage))
        }
        return normalized
    }

    private func optionalValue(
        _ value: String,
        maximumCharacters: Int,
        longMessage: String
    ) throws -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count <= maximumCharacters else {
            throw EverlyError.invalidInput(AppLocalization.string(longMessage))
        }
        return normalized
    }
}
