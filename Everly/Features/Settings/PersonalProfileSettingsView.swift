import PhotosUI
import SwiftUI

struct PersonalProfileSettingsView: View {
    @Bindable var viewModel: ProfileFeatureViewModel
    let onSaved: () -> Void
    let onBack: () -> Void

    @State private var draft: UserProfileDraft
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var isConfirmingAvatarRemoval = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case nickname
        case preferredAddress
        case interests
    }

    init(
        viewModel: ProfileFeatureViewModel,
        onSaved: @escaping () -> Void,
        onBack: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.onSaved = onSaved
        self.onBack = onBack
        _draft = State(initialValue: UserProfileDraft(profile: viewModel.profile))
    }

    var body: some View {
        SettingsPage(title: "个人资料", onBack: onBack) {
            EverlyButton(role: .prominent, action: {
                focusedField = nil
                Task {
                    if await viewModel.saveProfile(draft) {
                        draft = UserProfileDraft(profile: viewModel.profile)
                        onSaved()
                        DispatchQueue.main.async {
                            onBack()
                        }
                    }
                }
            }) { Text("保存") }
            .disabled(!canSave)
            .accessibilityIdentifier("profile.save")
        } content: {
            avatarEditor

            SettingsSection(title: "基本信息") {
                profileField(
                    title: "昵称",
                    text: $draft.nickname,
                    field: .nickname,
                    accessibilityIdentifier: "profile.nickname"
                )
                SettingsDivider()
                profileField(
                    title: "希望被称为",
                    text: $draft.preferredAddress,
                    field: .preferredAddress,
                    accessibilityIdentifier: "profile.preferredAddress"
                )
            }

            SettingsSection(title: "交流偏好") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("相处节奏")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textSecondary)
                    EverlySegmentedControl(
                        selection: $draft.relationshipPace,
                        items: UserRelationshipPace.allCases,
                        title: { $0.localizedTitle },
                        accessibilityIdentifier: "profile.pace"
                    )
                }
                .padding(12)
                SettingsDivider()
                profileField(
                    title: "兴趣",
                    text: $draft.interests,
                    field: .interests,
                    axis: .vertical,
                    accessibilityIdentifier: "profile.interests"
                )
            }
        }
        .task {
            await viewModel.loadAvatarData()
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await loadSelectedPhoto(item) }
        }
        .alert("无法保存资料", isPresented: errorBinding) {
            Button("好") { viewModel.clearError() }
        } message: {
            Text(viewModel.errorMessage ?? AppLocalization.string("请稍后重试。"))
        }
        .alert("移除头像？", isPresented: $isConfirmingAvatarRemoval) {
            Button("取消", role: .cancel) { }
            Button("移除", role: .destructive) { markAvatarForRemoval() }
        } message: {
            Text("保存后，当前头像将从此设备永久删除。")
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focusedField = nil }
            }
        }
    }

    private var avatarEditor: some View {
        VStack(spacing: 10) {
            UserAvatarView(
                data: displayedAvatarData,
                shortName: shortName,
                size: 84
            )
            .overlay {
                if isLoadingPhoto {
                    Circle()
                        .fill(Color.black.opacity(0.3))
                        .overlay { EverlyProgressView(onDarkBackground: true) }
                }
            }

            HStack(spacing: 16) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("更换头像", systemImage: "photo.on.rectangle")
                }
                .disabled(isLoadingPhoto || viewModel.isSavingProfile)
                .accessibilityIdentifier("profile.avatarPicker")

                if displayedAvatarData != nil {
                    EverlyButton(role: .destructive, action: {
                        isConfirmingAvatarRemoval = true
                    }) {
                        Label("移除头像", systemImage: "trash")
                    }
                    .accessibilityIdentifier("profile.avatarRemove")
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func profileField(
        title: String,
        text: Binding<String>,
        field: Field,
        axis: Axis = .horizontal,
        accessibilityIdentifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(LocalizedStringKey(title))
                .font(.caption.weight(.semibold))
                .foregroundStyle(EverlyTheme.textSecondary)
            EverlyTextField(placeholder: title, text: text, axis: axis)
                .font(.body)
                .focused($focusedField, equals: field)
                .submitLabel(field == .interests ? .done : .next)
                .onSubmit { advanceFocus(after: field) }
                .accessibilityIdentifier(accessibilityIdentifier)
        }
        .padding(12)
    }

    private var displayedAvatarData: Data? {
        if draft.removesAvatar { return nil }
        return draft.avatarData ?? viewModel.avatarData
    }

    private var shortName: String {
        let name = draft.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((name.isEmpty ? AppLocalization.string("你") : name).prefix(1))
    }

    private var canSave: Bool {
        !draft.nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isLoadingPhoto
            && !viewModel.isSavingProfile
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem) async {
        isLoadingPhoto = true
        defer { isLoadingPhoto = false }
        do {
            draft.avatarData = try await viewModel.selectedPhotoData(for: item)
            draft.removesAvatar = false
        } catch {
            viewModel.setError(error)
            selectedPhoto = nil
        }
    }

    private func markAvatarForRemoval() {
        selectedPhoto = nil
        draft.avatarData = nil
        draft.removesAvatar = true
    }

    private func advanceFocus(after field: Field) {
        switch field {
        case .nickname: focusedField = .preferredAddress
        case .preferredAddress: focusedField = .interests
        case .interests: focusedField = nil
        }
    }
}
