import Foundation
import Observation
import PhotosUI
import SwiftUI

@MainActor
@Observable
final class ProfileFeatureViewModel {
    private let repository: any ProfileRepository
    private let profileService: any UserProfileManaging
    private let mediaStore: any MediaStoring
    private let photoLoader: any PhotoLibraryImageLoading
    private let mediaDownloadPolicy: any MediaDownloadPolicyManaging

    private(set) var profile = EverlyUserProfile.empty
    private(set) var settings = EverlyAppSettings.defaults
    private(set) var avatarData: Data?
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var isSavingProfile = false
    private(set) var errorMessage: String?

    init(
        repository: any ProfileRepository,
        profileService: any UserProfileManaging,
        mediaStore: any MediaStoring,
        photoLoader: any PhotoLibraryImageLoading,
        mediaDownloadPolicy: any MediaDownloadPolicyManaging
    ) {
        self.repository = repository
        self.profileService = profileService
        self.mediaStore = mediaStore
        self.photoLoader = photoLoader
        self.mediaDownloadPolicy = mediaDownloadPolicy
    }

    var currentUser: PersonSummary {
        DomainPresentationMapper.currentUser(from: profile)
    }

    func load() {
        loadState = .loading
        do {
            profile = try repository.fetchProfile()
            settings = try repository.fetchSettings()
            mediaDownloadPolicy.update(allowsCellularDownloads: settings.downloadsOnCellular)
            if profile.avatarPath == nil {
                avatarData = nil
            }
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func loadAvatarData() async {
        guard let path = profile.avatarPath else {
            avatarData = nil
            return
        }
        do {
            avatarData = try await mediaStore.data(for: path)
        } catch {
            avatarData = nil
        }
    }

    func selectedPhotoData(for item: PhotosPickerItem) async throws -> Data {
        try await photoLoader.data(for: item)
    }

    @discardableResult
    func saveProfile(_ draft: UserProfileDraft) async -> Bool {
        guard !isSavingProfile else { return false }
        isSavingProfile = true
        errorMessage = nil
        defer { isSavingProfile = false }

        do {
            let saved = try await profileService.save(draft, existingProfile: profile)
            profile = saved
            if draft.removesAvatar {
                avatarData = nil
            } else if let selectedData = draft.avatarData {
                avatarData = selectedData
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = userMessage(for: error)
            return false
        }
    }

    func saveSettings(_ settings: EverlyAppSettings) throws {
        try repository.save(settings)
        self.settings = settings
        mediaDownloadPolicy.update(allowsCellularDownloads: settings.downloadsOnCellular)
    }

    func reloadSettings() {
        do {
            settings = try repository.fetchSettings()
            mediaDownloadPolicy.update(allowsCellularDownloads: settings.downloadsOnCellular)
        } catch {
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func setError(_ error: Error) {
        errorMessage = userMessage(for: error)
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }
}
