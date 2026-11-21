import SwiftUI
import UIKit

struct PendingChatImageTray: View {
    let images: [PendingChatImage]
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    ZStack(alignment: .topTrailing) {
                        thumbnail(data: image.thumbnailData)
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: AppLocalization.string("移除图片"), tint: .white) {
                            onRemove(image.id)
                        }
                        .accessibilityIdentifier("chat.pendingImage.remove.\(image.id)")
                        .offset(x: 5, y: -5)
                    }
                    .padding(.top, 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("chat.pendingImages")
    }

    @ViewBuilder
    private func thumbnail(data: Data) -> some View {
        if let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(EverlyTheme.canvasRaised)
                .overlay {
                    Image(systemName: "photo.badge.exclamationmark")
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
        }
    }
}

struct ChatMessageImageGrid: View {
    let attachmentIDs: [String]
    let onOpen: (String) -> Void
    let onLoadImage: (String, Bool) async throws -> Data

    private let columns = [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(attachmentIDs, id: \.self) { attachmentID in
                ChatImageThumbnail(
                    attachmentID: attachmentID,
                    onOpen: { onOpen(attachmentID) },
                    onLoadImage: onLoadImage
                )
            }
        }
        .frame(width: gridWidth)
    }

    private var gridWidth: CGFloat {
        switch attachmentIDs.count {
        case 1: 212
        case 2: 212
        default: 246
        }
    }
}

private struct ChatImageThumbnail: View {
    let attachmentID: String
    let onOpen: () -> Void
    let onLoadImage: (String, Bool) async throws -> Data

    @State private var image: UIImage?
    @State private var didFail = false
    @State private var revision = 0

    var body: some View {
        EverlyPressable(action: onOpen) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(EverlyTheme.canvasRaised)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if didFail {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.badge.exclamationmark")
                        Text("重新加载")
                            .font(.caption2)
                    }
                    .foregroundStyle(EverlyTheme.textSecondary)
                } else {
                    EverlyProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .accessibilityLabel(AppLocalization.string("查看图片"))
        .accessibilityIdentifier("chat.image.\(attachmentID)")
        .task(id: revision) {
            await load()
        }
        .simultaneousGesture(TapGesture().onEnded {
            if didFail { revision += 1 }
        })
    }

    private func load() async {
        didFail = false
        do {
            let data = try await onLoadImage(attachmentID, true)
            guard !Task.isCancelled else { return }
            image = UIImage(data: data)
            didFail = image == nil
        } catch is CancellationError {
            return
        } catch {
            didFail = true
        }
    }
}

struct FullScreenChatImageView: View {
    let attachmentID: String
    let onLoadImage: (String, Bool) async throws -> Data

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var didFail = false
    @State private var revision = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content

            VStack {
                HStack {
                    Spacer()
                    EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: AppLocalization.string("关闭"), tint: .white) {
                        dismiss()
                    }
                    .accessibilityIdentifier("chat.imageViewer.close")
                }
                Spacer()
            }
            .padding(.horizontal, 8)
        }
        .task(id: revision) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .containerRelativeFrame([.horizontal, .vertical])
            }
            .scrollIndicators(.hidden)
        } else if didFail {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.largeTitle)
                Text("图片无法加载")
                    .font(.headline)
                EverlyButton(role: .normal, action: { revision += 1 }) { Text("重新加载") }
            }
            .foregroundStyle(.white)
        } else {
            EverlyProgressView()
                .tint(.white)
        }
    }

    private func load() async {
        didFail = false
        do {
            let data = try await onLoadImage(attachmentID, false)
            guard !Task.isCancelled else { return }
            image = UIImage(data: data)
            didFail = image == nil
        } catch is CancellationError {
            return
        } catch {
            didFail = true
        }
    }
}

struct ImageGenerationPromptSheet: View {
    let onGenerate: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                EverlyTextEditor(text: $prompt, minHeight: 160, accessibilityIdentifier: "chat.imagePrompt")
                    .font(.body)
                Spacer()
            }
            .dismissKeyboardOnTap()
            .padding(EverlyMetrics.pagePadding)
            .everlyPageBackground()
            .navigationTitle("生成图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    EverlyButton(role: .quiet, action: dismiss.callAsFunction) { Text("取消") }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    EverlyButton(role: .prominent, action: submit) {
                        if isSubmitting { EverlyProgressView() } else { Text("生成") }
                    }
                    .disabled(isSubmitting || trimmedPrompt.isEmpty)
                    .accessibilityIdentifier("chat.imageGenerate.submit")
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(isSubmitting)
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        guard !trimmedPrompt.isEmpty else { return }
        isSubmitting = true
        Task {
            let succeeded = await onGenerate(trimmedPrompt)
            isSubmitting = false
            if succeeded { dismiss() }
        }
    }
}
