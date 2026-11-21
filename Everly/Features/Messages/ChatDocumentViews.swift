import SwiftUI

/// Files staged above the composer before sending, mirroring the image tray's interaction.
struct PendingChatDocumentTray: View {
    let documents: [PendingChatDocument]
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(documents) { document in
                    ZStack(alignment: .topTrailing) {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: icon(for: document.format))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(EverlyTheme.blue)
                            Text(document.displayName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(EverlyTheme.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .frame(width: 108, height: 68, alignment: .leading)
                        .background(EverlyTheme.canvasRaised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                        EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: AppLocalization.string("移除文件"), tint: .white) {
                            onRemove(document.id)
                        }
                        .offset(x: 5, y: -5)
                    }
                    .padding(.top, 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("chat.pendingDocuments")
    }

    private func icon(for format: DocumentFormat) -> String {
        switch format {
        case .pdf: "doc.richtext"
        case .csv: "tablecells"
        case .json: "curlybraces"
        case .sourceText, .plainText, .markdown: "doc.text"
        case .docx, .xlsx, .pptx: "doc"
        }
    }
}

/// A file card inside a message bubble. Parse state is honest: never "understood" when pending.
struct ChatMessageFileCard: View {
    let attachment: ChatMessageFileAttachment
    var progress: DocumentProcessingProgress?
    var onLoadThumbnail: (String) async -> Data? = { _ in nil }
    var onOpen: () -> Void = {}
    var onContinueOCR: (() -> Void)?
    var onRetryParse: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    FileCardThumbnail(attachment: attachment, onLoadThumbnail: onLoadThumbnail)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(attachment.filename)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(attachment.isCurrentUser ? Color.white : EverlyTheme.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(statusText)
                            .font(.caption2)
                            .foregroundStyle(attachment.isCurrentUser ? Color.white.opacity(0.82) : EverlyTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(attachment.isCurrentUser ? Color.white.opacity(0.6) : EverlyTheme.textSecondary)
                }
            }
            .buttonStyle(.plain)

            if let progress {
                processingRow(progress)
            } else {
                switch attachment.parseState {
                case .pendingOCR(let count) where count > 0:
                    if let onContinueOCR {
                        Button(action: onContinueOCR) {
                            Label(AppLocalization.format("继续识别（剩余 %lld 页）", count), systemImage: "text.viewfinder")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(attachment.isCurrentUser ? Color.white : EverlyTheme.blue)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chat.fileCard.continueOCR.\(attachment.id)")
                    }
                case .unavailable:
                    if let onRetryParse {
                        Button(action: onRetryParse) {
                            Label("重新解析", systemImage: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(attachment.isCurrentUser ? Color.white : EverlyTheme.blue)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chat.fileCard.retry.\(attachment.id)")
                    }
                default:
                    EmptyView()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: 220, alignment: .leading)
        .background(
            (attachment.isCurrentUser ? Color.white.opacity(0.14) : EverlyTheme.canvasRaised),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.fileCard.\(attachment.id)")
    }

    @ViewBuilder
    private func processingRow(_ progress: DocumentProcessingProgress) -> some View {
        switch progress {
        case .parsing:
            EverlyProgressView()
                .accessibilityHidden(true)
        case .ocr(let completedPages, let windowSize):
            ProgressView(value: Double(completedPages), total: Double(windowSize)) {
                Text(AppLocalization.format("本轮 OCR 已处理 %lld/%lld 页", completedPages, windowSize))
                    .font(.caption2)
                    .foregroundStyle(attachment.isCurrentUser ? Color.white.opacity(0.85) : EverlyTheme.textSecondary)
            }
            .tint(attachment.isCurrentUser ? Color.white : EverlyTheme.blue)
            .accessibilityIdentifier("chat.fileCard.ocrProgress.\(attachment.id)")
        }
    }

    private var statusText: String {
        if progress != nil { return AppLocalization.string("正在解析文件…") }
        switch attachment.parseState {
        case .parsed:
            return AppLocalization.string("已读取全文")
        case .pendingOCR(let count):
            return count > 0
                ? AppLocalization.format("部分页面待识别（%lld 页）", count)
                : AppLocalization.string("扫描页待识别")
        case .unavailable:
            return AppLocalization.string("内容未读取")
        }
    }
}

/// Leading visual of a file card: the derived PDF preview when one was stored,
/// otherwise the format icon. A failed preview load always degrades to the icon.
private struct FileCardThumbnail: View {
    let attachment: ChatMessageFileAttachment
    let onLoadThumbnail: (String) async -> Data?

    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: attachment.isPDF ? "doc.richtext" : "doc.text")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(attachment.isCurrentUser ? Color.white : EverlyTheme.blue)
            }
        }
        .frame(width: 34, height: 34)
        .background(
            (attachment.isCurrentUser ? Color.white.opacity(0.18) : EverlyTheme.blue.opacity(0.12)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: attachment.thumbnailPath) {
            guard attachment.thumbnailPath != nil, thumbnail == nil else { return }
            let data = await onLoadThumbnail(attachment.id)
            thumbnail = data.flatMap(UIImage.init(data:))
        }
    }
}
