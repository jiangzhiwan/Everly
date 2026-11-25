import EverlyKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private enum ChatComposerMetrics {
    static let inputMinimumHeight: CGFloat = 44
    static let inputCornerRadius: CGFloat = 24
    static let inputHorizontalPadding: CGFloat = 4
    static let inputVerticalPadding: CGFloat = 4
    static let composerTopPadding: CGFloat = 6
    static let composerBottomPadding: CGFloat = 8
    static let inputGlowRadius: CGFloat = 12
    static let inputMaximumLines = 3
}

struct ChatComposerView: View {
    let isGenerating: Bool
    let isHandlingDocument: Bool
    let recordingState: VoiceRecordingState
    let supportedDocumentTypes: [UTType]
    let onSend: (String, [PendingChatImage], Bool) async -> Bool
    var onOpenGifts: (() -> Void)? = nil
    let onSendEvent: (ChatEvent, String, [PendingChatImage]) async throws -> Void
    let onSendDocuments: (String, [PendingChatDocument]) async -> Bool
    let onPrepareDocument: (URL) async throws -> PendingChatDocument
    let onPreparePhotos: ([PhotosPickerItem]) async throws -> [PendingChatImage]
    let onPrepareCapturedImage: (Data) throws -> PendingChatImage
    let onRequestCameraAccess: () async -> CameraAccessResult
    let onStop: () -> Void
    let onStartRecording: () async -> Bool
    let onCancelRecording: () -> Void
    let onSendRecording: () async -> Bool
    let onUnsupported: () -> Void

    @State private var draft = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var pendingImages: [PendingChatImage] = []
    @State private var pendingDocuments: [PendingChatDocument] = []
    @State private var isPreparingImages = false
    @State private var cameraAccessTask: Task<Void, Never>?
    @State private var documentPreparationTask: Task<Void, Never>?
    @State private var isShowingPhotoPicker = false
    @State private var isShowingFilePicker = false
    @State private var isSubmitting = false
    @State private var isShowingCamera = false
    @State private var isShowingImageGenerator = false
    @State private var isShowingEventComposer = false
    @State private var mediaError: String?
    @State private var isFocused = false
    @State private var showsTools = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPreparingDocument: Bool { documentPreparationTask != nil }

    var body: some View {
        VStack(spacing: 0) {
            if !pendingImages.isEmpty {
                PendingChatImageTray(images: pendingImages) { imageID in
                    pendingImages.removeAll { $0.id == imageID }
                }
            }
            if !pendingDocuments.isEmpty {
                PendingChatDocumentTray(documents: pendingDocuments) { documentID in
                    pendingDocuments.removeAll { $0.id == documentID }
                }
            }

            switch recordingState {
            case .idle:
                composerRow
            case .recording(let startedAt):
                recordingRow(startedAt: startedAt)
            case .processing:
                processingRow
            }
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker(
                onImage: { data in
                    isShowingCamera = false
                    appendCapturedImage(data)
                },
                onCancel: { isShowingCamera = false }
            )
            .ignoresSafeArea()
        }
        .everlySecondaryPage(isPresented: $isShowingImageGenerator) {
            ImageGenerationPromptSheet { prompt in
                await onSend(prompt, [], true)
            }
        }
        .everlySecondaryPage(isPresented: $isShowingEventComposer) {
            ChatEventComposerSheet(imageCount: pendingImages.count) { event, title in
                try await onSendEvent(event, title, pendingImages)
                pendingImages.removeAll()
            }
        }
        .onDisappear {
            documentPreparationTask?.cancel()
            cameraAccessTask?.cancel()
        }
        .everlyDialog("无法添加附件", isPresented: mediaErrorBinding) {
            EverlyDialogAction("好") { mediaError = nil }
        } message: {
            Text(mediaError ?? AppLocalization.string("请稍后重试。"))
        }
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            prepareSelectedPhotos(items)
        }
    }

    private var composerRow: some View {
        VStack(alignment: .leading, spacing: 9) {
            if showsTools {
                actionToolbar
                    .transition(reduceMotion ? .identity : ChatComposerToolsReveal.transition)
            }
            inputRow
        }
        .padding(.horizontal, 8)
        .padding(.top, ChatComposerMetrics.composerTopPadding)
        .padding(.bottom, ChatComposerMetrics.composerBottomPadding)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 0) {
            toolsToggle
                .fileImporter(
                    isPresented: $isShowingFilePicker,
                    allowedContentTypes: supportedDocumentTypes,
                    allowsMultipleSelection: true,
                    onCompletion: handleFileSelection
                )
            voiceButton
                .photosPicker(
                    isPresented: $isShowingPhotoPicker,
                    selection: $selectedPhotoItems,
                    maxSelectionCount: max(1, ChatImageLimits.maximumAttachmentsPerMessage - pendingImages.count),
                    matching: .images
                )
            messageField
            sendButton
        }
        .padding(.horizontal, ChatComposerMetrics.inputHorizontalPadding)
        .padding(.vertical, ChatComposerMetrics.inputVerticalPadding)
        .everlySurface(
            tint: EverlyTheme.roseSoft,
            radius: ChatComposerMetrics.inputCornerRadius,
            edge: inputBorderColor
        )
        .overlay(alignment: .top) {
            if isFocused {
                EverlySilkHeart(tint: EverlyKitTheme.goldThread)
                    .frame(width: 21, height: 10)
                    .offset(y: -5)
            }
        }
        .shadow(
            color: EverlyKitTheme.goldThread.opacity(inputGlowOpacity),
            radius: isFocused ? ChatComposerMetrics.inputGlowRadius : 4
        )
        .animation(EverlyKitMotion.control, value: isFocused)
        .animation(EverlyKitMotion.control, value: canSend)
    }

    private var toolsToggle: some View {
        EverlyIconButton(
            icon: showsTools ? "xmark" : "plus",
            accessibilityLabel: AppLocalization.string(showsTools ? "收起聊天工具" : "展开聊天工具"),
            tint: showsTools ? EverlyKitTheme.goldThread : EverlyTheme.textPrimary
        ) {
            setToolsVisible(!showsTools)
        }
        .accessibilityIdentifier("chat.tools.toggle")
    }

    private var actionToolbar: some View {
        ChatComposerTools {
            imageActionButton
            toolButton("doc.fill", label: "文件", identifier: "chat.file") {
                isFocused = false
                isShowingFilePicker = true
            }
            .disabled(isPreparingImages || isPreparingDocument || isSubmitting)
            toolButton("calendar.badge.plus", label: "添加聊天事件", identifier: "chat.event.add") {
                isFocused = false
                isShowingEventComposer = true
            }
            .disabled(canStop || isSubmitting || isPreparingImages || isPreparingDocument)
            if let onOpenGifts {
                toolButton("gift.fill", label: "送礼物", identifier: "chat.gift", action: onOpenGifts)
                    .disabled(canStop || isSubmitting)
            }
            toolButton("at", label: "提及", identifier: "chat.mention", action: onUnsupported)
            toolButton("mappin.and.ellipse", label: "位置", identifier: "chat.location", action: onUnsupported)
        }
    }

    private func toolButton(_ icon: String, label: LocalizedStringKey, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            selectTool(action)
        } label: {
            ChatComposerToolIcon(symbol: icon)
        }
        .buttonStyle(EverlyKitPressStyle())
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
        .frame(maxWidth: .infinity)
    }

    private func setToolsVisible(_ visible: Bool) {
        withAnimation(reduceMotion ? nil : EverlyKitMotion.control) {
            showsTools = visible
        }
    }

    private func selectTool(_ action: () -> Void) {
        showsTools = false
        action()
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty, !isPreparingDocument else { return }
            let availableSlots = DocumentAttachmentLimits.maximumPerMessage - pendingDocuments.count
            guard urls.count <= availableSlots else {
                mediaError = AppLocalization.string("每条消息最多发送 4 个文件。")
                return
            }
            documentPreparationTask = Task {
                defer { documentPreparationTask = nil }
                do {
                    var prepared: [PendingChatDocument] = []
                    for url in urls {
                        prepared.append(try await onPrepareDocument(url))
                        try Task.checkCancellation()
                    }
                    pendingDocuments.append(contentsOf: prepared)
                } catch is CancellationError {
                    // The user cancelled; no error surface is needed.
                } catch {
                    mediaError = userMessage(for: error)
                }
            }
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            mediaError = userMessage(for: error)
        }
    }

    private var voiceButton: some View {
        EverlyIconButton(
            icon: "mic.fill",
            accessibilityLabel: AppLocalization.string("语音"),
            tint: voiceTint
        ) {
            setToolsVisible(false)
            Task { _ = await onStartRecording() }
        }
        .disabled(canStop || isSubmitting || isPreparingImages)
        .accessibilityIdentifier("chat.voice")
    }

    private var canStop: Bool { isGenerating || isHandlingDocument }

    private var sendButton: some View {
        EverlyDrawnButton(role: .quiet, action: sendAction) {
            if isSubmitting && !canStop {
                EverlyProgressView()
            } else {
                Image(systemName: canStop ? "stop.fill" : "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(sendTint)
                    .frame(width: EverlyMetrics.minimumTapSize, height: EverlyMetrics.minimumTapSize)
            }
        }
        .disabled(!canStop && (isSubmitting || isPreparingDocument || !canSend))
        .accessibilityLabel(sendAccessibilityLabel)
        .accessibilityIdentifier(canStop ? "chat.stop" : "chat.send")
    }

    private func recordingRow(startedAt: Date) -> some View {
        HStack(spacing: 8) {
            EverlyIconButton(icon: "xmark.circle.fill", accessibilityLabel: "取消录音", tint: EverlyTheme.destructive, action: onCancelRecording)
            .accessibilityIdentifier("chat.voice.cancel")

            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundStyle(EverlyTheme.rose)
                    Text(recordingDuration(from: startedAt, to: context.date))
                        .font(.body.monospacedDigit().weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Spacer()
                    Text("正在录音")
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
                .padding(.horizontal, 12)
                .frame(height: EverlyMetrics.minimumTapSize)
                .background(EverlyTheme.surface, in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
            }

            EverlyIconButton(icon: "arrow.up.circle.fill", accessibilityLabel: "发送语音", tint: EverlyTheme.blue) {
                Task { _ = await onSendRecording() }
            }
            .accessibilityIdentifier("chat.voice.send")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private var processingRow: some View {
        HStack(spacing: 10) {
            EverlyProgressView("正在转写语音")
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .accessibilityIdentifier("chat.voice.processing")
    }

    private var imageActionButton: some View {
        Menu {
            Button { selectImageTool { isShowingPhotoPicker = true } } label: {
                Label("照片", systemImage: "photo")
            }
            Button { selectImageTool(requestCamera) } label: {
                Label("拍摄", systemImage: "camera")
            }
            Button { selectImageTool { isShowingImageGenerator = true } } label: {
                Label("生成图片", systemImage: "wand.and.stars")
            }
        } label: {
            ChatComposerToolIcon(symbol: isPreparingImages ? "ellipsis.circle" : "photo")
        }
        .disabled(
            isPreparingImages
                || isSubmitting
                || pendingImages.count >= ChatImageLimits.maximumAttachmentsPerMessage
        )
        .accessibilityLabel("图片")
        .accessibilityIdentifier("chat.image")
        .frame(maxWidth: .infinity)
    }

    private func selectImageTool(_ action: () -> Void) {
        isFocused = false
        selectTool(action)
    }

    private var messageField: some View {
        EverlyChatTextInput(
            placeholder: AppLocalization.string("输入消息"),
            text: $draft,
            isFocused: $isFocused,
            maximumLines: ChatComposerMetrics.inputMaximumLines,
            minimumHeight: ChatComposerMetrics.inputMinimumHeight,
            textColor: EverlyTheme.textPrimary,
            placeholderColor: EverlyTheme.textSecondary,
            accessibilityIdentifier: "chat.composer",
            onSubmit: submitMessage
        )
            .font(.body)
            .disabled(isSubmitting || canStop)
            .accessibilityLabel(AppLocalization.string("输入消息"))
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingImages.isEmpty
            || !pendingDocuments.isEmpty
    }

    private var voiceTint: Color {
        canStop || isSubmitting ? EverlyTheme.textSecondary.opacity(0.42) : EverlyTheme.textSecondary
    }

    private var sendTint: Color {
        if canStop { return EverlyTheme.destructive }
        return canSend ? EverlyKitTheme.thread : EverlyTheme.textSecondary.opacity(0.42)
    }

    private var sendAccessibilityLabel: String {
        if isHandlingDocument { return AppLocalization.string("停止处理文件") }
        return isGenerating ? AppLocalization.string("停止生成") : AppLocalization.string("发送")
    }

    private var inputBorderColor: Color {
        if isFocused { return EverlyKitTheme.goldThread }
        if canSend { return EverlyKitTheme.paperEdge }
        return EverlyKitTheme.paperEdge.opacity(0.53)
    }

    private var inputGlowOpacity: Double {
        if isFocused { return 0.36 }
        if canSend { return 0.16 }
        return 0.05
    }

    private func sendAction() {
        if canStop {
            onStop()
        } else {
            submitMessage()
        }
    }

    private func recordingDuration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func submitMessage() {
        guard !isSubmitting, !isPreparingDocument, !canStop, canSend else { return }
        isFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        setToolsVisible(false)
        let submittedDraft = draft
        let submittedImages = pendingImages
        let submittedDocuments = pendingDocuments
        isSubmitting = true
        Task {
            let succeeded: Bool
            if submittedDocuments.isEmpty {
                succeeded = await onSend(submittedDraft, submittedImages, false)
            } else {
                succeeded = await onSendDocuments(submittedDraft, submittedDocuments)
            }
            isSubmitting = false
            if succeeded {
                draft = ""
                pendingImages = []
                pendingDocuments = []
            }
        }
    }

    private func prepareSelectedPhotos(_ items: [PhotosPickerItem]) {
        isPreparingImages = true
        Task {
            defer {
                isPreparingImages = false
                selectedPhotoItems = []
            }
            do {
                let prepared = try await onPreparePhotos(items)
                guard pendingImages.count + prepared.count
                        <= ChatImageLimits.maximumAttachmentsPerMessage else {
                    throw maximumImageCountError
                }
                pendingImages.append(contentsOf: prepared)
            } catch {
                mediaError = userMessage(for: error)
            }
        }
    }

    private func requestCamera() {
        cameraAccessTask?.cancel()
        cameraAccessTask = Task {
            let result = await onRequestCameraAccess()
            guard !Task.isCancelled else { return }
            switch result {
            case .granted:
                isShowingCamera = true
            case .unavailable:
                mediaError = AppLocalization.string("此设备没有可用的相机。")
            case .denied:
                mediaError = AppLocalization.string("相机权限未开启，请在系统设置中允许访问。")
            }
        }
    }

    private func appendCapturedImage(_ data: Data) {
        do {
            guard pendingImages.count < ChatImageLimits.maximumAttachmentsPerMessage else {
                throw maximumImageCountError
            }
            pendingImages.append(try onPrepareCapturedImage(data))
        } catch {
            mediaError = userMessage(for: error)
        }
    }

    private var maximumImageCountError: EverlyError {
        .invalidInput(AppLocalization.string("每条消息最多发送 9 张图片。"))
    }

    private func userMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return AppLocalization.string("无法读取这张图片，请选择 PNG、JPEG、HEIC 或 WebP 图片。")
    }

    private var mediaErrorBinding: Binding<Bool> {
        Binding(
            get: { mediaError != nil },
            set: { if !$0 { mediaError = nil } }
        )
    }
}
