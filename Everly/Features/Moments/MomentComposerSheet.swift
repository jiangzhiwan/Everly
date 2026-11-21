import PhotosUI
import SwiftUI
import UIKit

private extension SocialVisibility {
    var localizedTitle: String {
        switch self {
        case .everyone: AppLocalization.string("所有关系")
        case .closeRelationships: AppLocalization.string("亲密关系")
        case .privateOnly: AppLocalization.string("仅自己")
        }
    }
}

struct MomentComposerSheet: View {
    private enum FocusedField: Hashable {
        case text
        case city
    }

    let isPublishing: Bool
    let onPreparePhotos: ([PhotosPickerItem]) async throws -> [PendingChatImage]
    let onPublish: (MomentComposerDraft) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var draft = MomentComposerDraft()
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isPreparingImages = false
    @State private var localError: String?
    @FocusState private var focusedField: FocusedField?

    private let moodOptions = ["开心", "平静", "期待", "疲惫", "想念"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    textEditor
                    if !draft.images.isEmpty { imageTray }
                    photoPicker
                    optionalFields
                    visibilityPicker
                    kindPicker
                }
                .padding(EverlyMetrics.pagePadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("发布动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                        .disabled(isBusy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EverlyButton(role: .quiet, action: submit) { Text("发布") }
                        .disabled(!canPublish || isBusy)
                        .accessibilityIdentifier("moments.publish")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    EverlyButton(role: .quiet, action: { focusedField = nil }) { Text("完成") }
                        .accessibilityIdentifier("moments.keyboardDone")
                }
            }
            .everlyPageBackground()
            .dismissKeyboardOnTap()
            .overlay {
                if isBusy {
                    EverlyProgressView("正在发布")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("正在发布")
                }
            }
            .onAppear { focusedField = .text }
            .onChange(of: selectedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                prepare(items)
            }
            .alert("无法完成操作", isPresented: errorBinding) {
                Button("好") { localError = nil }
            } message: {
                Text(localError ?? AppLocalization.string("请稍后重试。"))
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isBusy)
    }

    private var textEditor: some View {
        EverlyTextEditor(
            placeholder: "分享此刻发生的事",
            text: $draft.text,
            minHeight: 160,
            accessibilityIdentifier: "moments.composer.text"
        )
            .focused($focusedField, equals: .text)
            .font(.body)
            .everlySurface()
    }

    private var photoPicker: some View {
        PhotosPicker(
            selection: $selectedPhotoItems,
            maxSelectionCount: max(0, MomentLimits.maximumImages - draft.images.count),
            matching: .images
        ) {
            Label("添加照片", systemImage: "photo.on.rectangle.angled")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.blue)
                .frame(maxWidth: .infinity)
                .frame(height: EverlyMetrics.minimumTapSize)
                .everlySurface()
        }
        .buttonStyle(EverlyKitPressStyle())
        .disabled(draft.images.count >= MomentLimits.maximumImages || isBusy)
        .accessibilityIdentifier("moments.photos")
    }

    private var imageTray: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(draft.images) { image in
                    ZStack(alignment: .topTrailing) {
                        preparedThumbnail(image.thumbnailData)
                            .frame(width: 78, height: 78)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: "移除图片", tint: .white) {
                            draft.images.removeAll { $0.id == image.id }
                        }
                        .offset(x: 4, y: -4)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("moments.pendingImages")
    }

    private var optionalFields: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "location")
                    .foregroundStyle(EverlyTheme.blue)
                    .frame(width: 24)
                EverlyTextField(placeholder: "城市（可选）", text: $draft.city, submitLabel: .done)
                    .focused($focusedField, equals: .city)
                    .onSubmit { focusedField = nil }
                    .textContentType(.addressCity)
                    .accessibilityIdentifier("moments.city")
            }
            .padding(12)

            Divider().padding(.leading, 46)

            HStack(spacing: 10) {
                Image(systemName: "face.smiling")
                    .foregroundStyle(EverlyTheme.rose)
                    .frame(width: 24)
                EverlyDropdown(selection: $draft.mood, options: [""] + moodOptions) { option in
                    option.isEmpty ? AppLocalization.string("心情（可选）") : AppLocalization.string(option)
                }
                .accessibilityIdentifier("moments.mood")
            }
            .padding(12)
        }
        .everlySurface()
    }

    private var visibilityPicker: some View {
        HStack {
            Label("可见范围", systemImage: "eye")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            EverlyDropdown(selection: $draft.visibility, options: SocialVisibility.allCases, optionTitle: { $0.localizedTitle })
            .accessibilityIdentifier("moments.visibility")
        }
        .padding(12)
        .everlySurface()
    }

    private var kindPicker: some View {
        HStack {
            Label("动态类型", systemImage: "tag")
                .font(.subheadline.weight(.medium))
            Spacer()
            EverlyDropdown(selection: $draft.kind, options: [nil] + MomentKind.allCases.map(Optional.some)) {
                $0?.localizedTitle ?? AppLocalization.string("自动分类")
            }
            .accessibilityIdentifier("moments.composer.kind")
        }
        .padding(12)
        .everlySurface()
    }

    @ViewBuilder
    private func preparedThumbnail(_ data: Data) -> some View {
        if let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(EverlyTheme.canvasRaised)
        }
    }

    private var canPublish: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isBusy: Bool { isPublishing || isPreparingImages }

    private func prepare(_ items: [PhotosPickerItem]) {
        isPreparingImages = true
        Task {
            defer {
                isPreparingImages = false
                selectedPhotoItems = []
            }
            do {
                let prepared = try await onPreparePhotos(items)
                guard draft.images.count + prepared.count <= MomentLimits.maximumImages else {
                    throw EverlyError.invalidInput(AppLocalization.string("每条动态最多添加 9 张照片。"))
                }
                draft.images.append(contentsOf: prepared)
            } catch is CancellationError {
                return
            } catch {
                localError = userMessage(for: error)
            }
        }
    }

    private func submit() {
        guard canPublish, !isBusy else { return }
        let submission = draft
        Task {
            if await onPublish(submission) { dismiss() }
        }
    }

    private func userMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return EverlyError.mediaWriteFailed.localizedDescription
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { localError != nil },
            set: { if !$0 { localError = nil } }
        )
    }
}
