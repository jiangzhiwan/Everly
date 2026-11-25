import Foundation
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Coordinates application navigation and delegates feature work to feature view models.
@MainActor
@Observable
final class AppShellViewModel {
    private static let recentLifeActivityDuration: TimeInterval = 24 * 3_600

    var selectedSection: RootSection = .messages
    var isSidebarPresented = false
    var activeSheet: AppSheet?
    var messagePath: [MessageRoute] = []
    private(set) var historyFocus: ConversationHistoryFocus?
    private(set) var focusedMessages: [ChatMessage] = []
    var relationshipPath: [RelationshipRoute] = []
    var characterPath: [RelationshipRoute] = []
    var profilePath: [ProfileRoute] = []
    private(set) var loadState: FeatureLoadState = .idle
    var presentedError: String?
    let companionAlarms: CompanionAlarmModel
    let keepsakesFeature: KeepsakesFeatureViewModel
    private(set) var lifeActivityTitles: [String: String] = [:]

    let voiceCall: VoiceCallSession
    private(set) var voiceCallTitle: String?
    let messagesFeature: MessagesFeatureViewModel
    let visibleContentSearch: VisibleContentSearchViewModel
    let relationshipsFeature: RelationshipsFeatureViewModel
    let momentsFeature: MomentsFeatureViewModel
    let profileFeature: ProfileFeatureViewModel
    let displaySettingsFeature: DisplaySettingsViewModel
    let automationSettingsFeature: AutomationSettingsViewModel
    let modelServicesFeature: ModelServicesSettingsViewModel
    let lifeDataSettingsFeature: LifeDataSettingsViewModel
    let backupExportFeature: BackupExportViewModel
    let backupRestoreFeature: BackupRestoreViewModel
    let localDataSettingsFeature: LocalDataSettingsViewModel
    let localIssuesFeature: LocalIssuesViewModel
    let characterManagementFeature: CharacterManagementViewModel
    let characterSocialFeature: CharacterSocialViewModel
    /// Cloud account (login, credits, subscription, billing gateway).
    let accountSession: AccountSessionStore
    let characterAppearance = CharacterAppearanceStore()

    // Repositories keep a context, while the composition root owns its container.
    // Retaining the root keeps the SwiftData stack alive for the app lifetime.
    private let dependencies: AppDependencies
    private var didLoad = false
    private var didRecoverMedia = false
    private var mediaRecovery: Task<Void, Never>?
    private var microphoneRequestID: UUID?
    private var voiceSubmissionID: UUID?
    private var audioPlaybackTask: Task<Void, Never>?
    private var audioPlaybackTaskID: UUID?
    private var momentPublicationTask: Task<Bool, Never>?
    private var momentPublicationID: UUID?
    private var didStartForegroundPass = false
    private var foregroundPassID: UUID?

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        companionAlarms = CompanionAlarmModel(dependencies: dependencies)
        voiceCall = VoiceCallSession(
            authorization: dependencies.microphoneAccessAuthorizer, audio: dependencies.voiceCallAudio
        )
        visibleContentSearch = VisibleContentSearchViewModel(service: dependencies.visibleContentSearch)
        displaySettingsFeature = DisplaySettingsViewModel(store: dependencies.displayPreferencesStore)
        automationSettingsFeature = AutomationSettingsViewModel(store: dependencies.automationPreferencesStore)
        messagesFeature = MessagesFeatureViewModel(
            conversationRepository: dependencies.conversationRepository,
            attachmentRepository: dependencies.attachmentRepository,
            chatContentDeletionRepository: dependencies.chatContentDeletionRepository,
            chatMediaMessageRepository: dependencies.chatMediaMessageRepository,
            characterRepository: dependencies.characterRepository,
            memoryRepository: dependencies.memoryRepository,
            confirmedRelationships: dependencies.confirmedRelationshipRepository,
            profileRepository: dependencies.profileRepository,
            modelConfigurationRepository: dependencies.modelConfigurationRepository,
            chatClient: dependencies.chatCompletion,
            imageGenerator: dependencies.imageGenerator,
            cloudAI: dependencies.accountSession,
            imageService: dependencies.chatImageService,
            audioService: dependencies.chatAudioService,
            documentAttachmentRepository: dependencies.documentAttachmentRepository,
            documentImportService: dependencies.documentImportService,
            mediaStore: dependencies.mediaStore,
            speechTranscriber: dependencies.speechTranscriber,
            speechSynthesizer: dependencies.speechSynthesizer,
            audioPlayer: dependencies.audioPlayer,
            insightMaintainer: dependencies.conversationInsightMaintainer,
            lifeContextProvider: dependencies.lifeContextProvider,
            logger: SafeLogger(category: "ConversationInsights")
        )
        messagesFeature.onCompletedReply = { [weak account = dependencies.accountSession] id, companionID in
            account?.recordCompanionInteraction(id: id, kind: "chat", companionID: companionID)
        }
        if let relationships = dependencies.confirmedRelationshipRepository as? SwiftDataConfirmedRelationshipRepository {
            relationships.onConfirmedMilestone = { [weak account = dependencies.accountSession] event in
                guard let stage = event.relationshipKind else { return }
                account?.recordCompanionInteraction(
                    id: event.id.uuidString, kind: "relationship", companionID: event.characterID, stage: stage.rawValue
                )
            }
        }
        let messages = messagesFeature
        relationshipsFeature = RelationshipsFeatureViewModel(
            characterRepository: dependencies.characterRepository,
            memoryRepository: dependencies.memoryRepository,
            confirmedRelationships: dependencies.confirmedRelationshipRepository,
            onInteractionChange: { [weak messages] characterID in
                messages?.relationshipDidChange(characterID: characterID)
            }
        )
        momentsFeature = MomentsFeatureViewModel(
            momentRepository: dependencies.momentRepository,
            mutationRepository: dependencies.momentMutationRepository,
            attachmentRepository: dependencies.attachmentRepository,
            characterRepository: dependencies.characterRepository,
            imageService: dependencies.chatImageService,
            automationCoordinator: dependencies.momentAutomationCoordinator,
            imageRetry: dependencies.momentImageRetry
        )
        keepsakesFeature = KeepsakesFeatureViewModel(
            chat: dependencies.chatKeepsakeRepository,
            characters: dependencies.characterRepository,
            relationships: dependencies.confirmedRelationshipRepository,
            presentMessages: messages.presentationMessages
        )
        profileFeature = ProfileFeatureViewModel(
            repository: dependencies.profileRepository,
            profileService: dependencies.userProfileService,
            mediaStore: dependencies.mediaStore,
            photoLoader: dependencies.photoLibraryImageLoader,
            mediaDownloadPolicy: dependencies.mediaDownloadPolicy
        )
        modelServicesFeature = ModelServicesSettingsViewModel(
            repository: dependencies.modelConfigurationRepository,
            modelDiscovery: dependencies.modelDiscovery
        )
        lifeDataSettingsFeature = LifeDataSettingsViewModel(
            repository: dependencies.profileRepository,
            coordinator: dependencies.lifeDataCoordinator
        )
        backupExportFeature = BackupExportViewModel(
            repository: dependencies.backupSnapshotRepository, archive: dependencies.backupArchive
        )
        backupRestoreFeature = BackupRestoreViewModel(service: dependencies.backupRestoreService)
        localIssuesFeature = LocalIssuesViewModel(recorder: dependencies.localIssueRecorder)
        localDataSettingsFeature = LocalDataSettingsViewModel(
            service: dependencies.localDataService, resourceUsage: dependencies.resourceUsageRepository
        )
        characterManagementFeature = CharacterManagementViewModel(
            characterRepository: dependencies.characterRepository,
            lifecycleService: dependencies.characterLifecycleService,
            importer: dependencies.characterCardImporter,
            assistant: CharacterDraftAssistant(
                configurations: dependencies.modelConfigurationRepository,
                client: dependencies.chatCompletion
            )
        )
        characterSocialFeature = CharacterSocialViewModel(
            characters: dependencies.characterRepository, activity: dependencies.characterActivityRepository,
            groups: dependencies.socialGroupRepository
        )
        accountSession = dependencies.accountSession
        let hasGroupChatAccess: @MainActor () -> Bool = { [weak account = dependencies.accountSession] in
            SubscriptionFeature.groupChat.isAvailable(to: account?.effectiveTier ?? .free)
        }
        messagesFeature.hasGroupChatAccess = hasGroupChatAccess
        characterSocialFeature.hasGroupChatAccess = hasGroupChatAccess
        automationSettingsFeature.onChange = { [weak self] in self?.cancelAutomaticWork() }
        messagesFeature.onInteractiveWorkStart = { [weak self] in self?.cancelAutomaticWork() }
        characterManagementFeature.onInteractiveWorkStart = { [weak self] in self?.cancelAutomaticWork() }
        modelServicesFeature.onInteractiveWorkStart = { [weak self] in self?.cancelAutomaticWork() }
        dependencies.automationBudget.hasInteractiveWork = { [weak self] in
            guard let self else { return false }
            return self.messagesFeature.hasInteractiveWork || self.characterManagementFeature.hasInteractiveWork
                || self.voiceCallTitle != nil || self.modelServicesFeature.connectionState == .loading
                || self.momentsFeature.retryingMomentID != nil || self.momentsFeature.isPublishing
        }
    }

    var conversations: [ConversationSummary] { messagesFeature.conversations }
    var likedMomentIDs: Set<String> { momentsFeature.likedMomentIDs }
    var personalProfileForDisplay: EverlyUserProfile {
        var profile = profileFeature.profile
        if accountSession.isAuthenticated { profile.nickname = accountSession.cloudNickname }
        return profile
    }
    var currentUser: PersonSummary { DomainPresentationMapper.currentUser(from: personalProfileForDisplay) }
    var currentUserAvatarData: Data? {
        accountSession.isAuthenticated ? accountSession.visibleCloudAvatarData : profileFeature.avatarData
    }
    var people: [PersonSummary] { relationshipsFeature.people }
    var moments: [MomentSummary] { momentsFeature.moments }
    var savedMomentCount: Int { momentsFeature.bookmarkedMomentIDs.count }
    var isPresentingSecondaryPage: Bool {
        switch selectedSection {
        case .messages:
            !messagePath.isEmpty
        case .relationships:
            !relationshipPath.isEmpty
        case .characters:
            !characterPath.isEmpty
        case .moments, .keepsakes:
            false
        case .profile, .settings:
            !profilePath.isEmpty
        }
    }

    func load() {
        guard !didLoad else { return }
        didLoad = true
        reload()
    }

    func reload() {
        loadState = .loading
        profileFeature.load()
        modelServicesFeature.load()
        lifeDataSettingsFeature.load()
        relationshipsFeature.load()
        characterManagementFeature.load()
        messagesFeature.load()
        loadLifeActivityTitles(at: .now)
        refreshVisibleChatGrowth()
        if let historyFocus {
            do {
                focusedMessages = try messagesFeature.focusedHistory(historyFocus)
            } catch {
                clearHistoryFocus()
                presentedError = userMessage(for: error)
            }
        }
        momentsFeature.load(currentUser: currentUser)
        if selectedSection == .keepsakes { keepsakesFeature.load() }

        let states = [
            profileFeature.loadState,
            relationshipsFeature.loadState,
            messagesFeature.loadState,
            momentsFeature.loadState
        ]
        if let errorMessage = states.compactMap(\.errorMessage).first {
            presentedError = errorMessage
            loadState = .failed(errorMessage)
        } else {
            loadState = .loaded
        }
    }

    func applicationDidBecomeInactive(at date: Date = .now) {
        dependencies.automationPreferencesStore.markInactive(at: date)
        companionAlarms.suspend()
        voiceCall.setApplicationActive(false)
        didStartForegroundPass = false
        cancelMutableTasks()
    }

    func applicationDidEnterBackground() {
        voiceCall.end()
        applicationDidBecomeInactive()
    }

    private func loadLifeActivityTitles(at date: Date) {
        do {
            lifeActivityTitles = try dependencies.characterActivityRepository.recentSoloActivityTitles(
                from: date.addingTimeInterval(-Self.recentLifeActivityDuration), through: date
            )
        } catch {
            lifeActivityTitles = [:]
            SafeLogger(category: "LifeActivity").error("Unable to load visible activity titles")
        }
    }

    func applicationDidBecomeActive(at date: Date = .now) async {
        companionAlarms.resume()
        voiceCall.setApplicationActive(true)
        await recoverPendingMediaTransactions()
        guard didRecoverMedia, !backupRestoreFeature.isRestoring, voiceCallTitle == nil,
              !didStartForegroundPass, !Task.isCancelled else { return }
        didStartForegroundPass = true
        let lastInactiveAt = dependencies.automationPreferencesStore.takeLastInactiveDate()
        let maximumStarts = ForegroundAutomationAllowance.maximumStarts(lastInactiveAt: lastInactiveAt, activatedAt: date)
        let passID = dependencies.automationBudget.beginForegroundPass(maximumStarts: maximumStarts)
        foregroundPassID = passID
        defer {
            dependencies.automationBudget.endForegroundPass(passID)
            if foregroundPassID == passID { foregroundPassID = nil }
        }

        if ForegroundAutomationAllowance.shouldSupplementLife(lastInactiveAt: lastInactiveAt, activatedAt: date) {
            let changed = await dependencies.lifeEventCoordinator.supplement(at: date, passID: passID)
            guard foregroundPassID == passID, !Task.isCancelled else { return }
            let socialChanged = await dependencies.socialAutomationCoordinator.supplement(at: date, passID: passID)
            guard foregroundPassID == passID, !Task.isCancelled else { return }
            if changed || socialChanged { reload() }
        }
        let proactive = await dependencies.proactiveMessageCoordinator.processDueMessages(at: date, passID: passID)
        guard foregroundPassID == passID, !Task.isCancelled else { return }
        let moments = await dependencies.momentAutomationCoordinator.processDueMoments(at: date, passID: passID)
        guard foregroundPassID == passID, !Task.isCancelled else { return }
        if proactive.changedPersistence || moments.changedPersistence {
            reload()
        }
    }

    func recoverPendingMediaTransactions() async {
        guard !didRecoverMedia else { return }
        if let mediaRecovery {
            await mediaRecovery.value
            return
        }
        let recovery = Task { [weak self] in
            guard let self else { return }
            defer { self.mediaRecovery = nil }
            await self.dependencies.backupArchive.removeStaleExports()
            do {
                try await self.dependencies.backupRestoreService.recoverInterruptedRestore()
                try await self.localDataSettingsFeature.recoverPendingDeletions()
                self.didRecoverMedia = true
            } catch {
                self.presentedError = self.userMessage(for: error)
            }
        }
        mediaRecovery = recovery
        await recovery.value
    }

    func prepareForBackupRestore() async {
        dismissVoiceCall()
        cancelMutableTasks()
        await characterManagementFeature.cancelPendingCreationAndImportAndWait()
    }

    func backupDidRestore() async {
        displaySettingsFeature.reload()
        automationSettingsFeature.reload()
        clearHistoryFocus()
        messagePath = []
        relationshipPath = []
        characterPath = []
        activeSheet = nil
        reload()
        await profileFeature.loadAvatarData()
    }

    func select(_ section: RootSection) {
        if selectedSection != section { momentsFeature.cancelImageRetry() }
        if selectedSection == .messages, section != .messages {
            releaseVisibleConversationResources()
        }
        if section == .messages, case .conversation(let id) = messagePath.last {
            do {
                try messagesFeature.prepareHistory(conversationID: id)
            } catch {
                presentedError = userMessage(for: error)
            }
        }
        if section != selectedSection {
            modelServicesFeature.selectedCapability = nil
        }
        selectedSection = section
        isSidebarPresented = false
        if section == .messages { refreshVisibleChatGrowth() }
        if section == .keepsakes { keepsakesFeature.load() }
    }

    func openPersonalArea(_ area: RootSection, route: ProfileRoute? = nil) {
        guard area == .profile || area == .settings else { return }
        modelServicesFeature.selectedCapability = nil
        profilePath = route.map { [$0] } ?? []
        select(area)
    }

    func showCharacterLibrary() {
        characterPath.removeAll()
        activeSheet = nil
        select(.characters)
    }

    // MARK: - Cloud account

    func prepareForSignOut() {
        companionAlarms.suspend()
        activeSheet = nil
        dismissVoiceCall()
        cancelMutableTasks()
    }

    func presentSidebar() {
        isSidebarPresented = true
    }

    func dismissSidebar() {
        isSidebarPresented = false
    }

    func present(_ sheet: AppSheet) {
        activeSheet = sheet
    }

    func openConversation(id: String) {
        if case .conversation(let currentID) = messagePath.last, currentID != id {
            releaseVisibleConversationResources()
        }
        do {
            try messagesFeature.prepareHistory(conversationID: id)
            try messagesFeature.markRead(conversationID: id)
        } catch {
            presentedError = userMessage(for: error)
        }
        clearHistoryFocus()
        showConversation(id)
    }

    func openSearchMessage(_ focus: ConversationHistoryFocus) {
        do {
            let messages = try messagesFeature.focusedHistory(focus)
            if case .conversation(let currentID) = messagePath.last, currentID != focus.conversationID {
                releaseVisibleConversationResources()
            }
            focusedMessages = messages
            historyFocus = focus
            showConversation(focus.conversationID)
        } catch {
            activeSheet = nil
            presentedError = userMessage(for: error)
        }
    }

    private func clearHistoryFocus() {
        historyFocus = nil
        focusedMessages = []
    }

    private func showConversation(_ id: String) {
        withAnimation(EverlyKitMotion.page) {
            selectedSection = .messages
            messagePath = [.conversation(id)]
            isSidebarPresented = false
            activeSheet = nil
        }
        refreshVisibleChatGrowth()
    }

    func refreshVisibleChatGrowth() {
        guard selectedSection == .messages,
              case .conversation(let id) = messagePath.last,
              let chat = conversation(id: id), chat.kind == .direct else {
            relationshipsFeature.loadChatGrowth(characterID: nil)
            return
        }
        relationshipsFeature.loadChatGrowth(characterID: chat.participantIDs.first)
    }

    func openChatRelationship(conversationID: String) {
        guard let chat = conversation(id: conversationID), chat.kind == .direct,
              let characterID = chat.participantIDs.first, person(id: characterID) != nil else { return }
        select(.relationships)
        relationshipPath = [.person(characterID)]
    }

    func loadOlderHistory(conversationID: String) -> Bool {
        do {
            try messagesFeature.loadOlderHistory(conversationID: conversationID)
            return true
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
    }

    func openConversation(with person: PersonSummary) {
        do {
            let conversationID = try messagesFeature.openOrCreateDirectConversation(person: person)
            openConversation(id: conversationID)
        } catch {
            presentedError = EverlyError.persistenceFailed.localizedDescription
        }
    }

    func startConversation(with participants: [PersonSummary]) {
        guard let firstParticipant = participants.first else { return }
        guard participants.count > 1 else {
            openConversation(with: firstParticipant)
            return
        }

        do {
            let conversationID = try messagesFeature.createGroup(participants: participants)
            openConversation(id: conversationID)
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    func subscriptionTierDidChange(from previous: SubscriptionTier, to current: SubscriptionTier) {
        if SubscriptionFeature.voiceCall.isAvailable(to: previous), !SubscriptionFeature.voiceCall.isAvailable(to: current) {
            dismissVoiceCall()
            dependencies.proactiveMessageCoordinator.cancel()
        }
        if SubscriptionFeature.groupChat.isAvailable(to: previous), !SubscriptionFeature.groupChat.isAvailable(to: current) {
            dependencies.momentAutomationCoordinator.cancel()
            for conversation in conversations where conversation.kind == .group {
                messagesFeature.cancelConversationTasks(conversationID: conversation.id)
            }
            if case let .conversation(id) = messagePath.last, conversation(id: id)?.kind == .group {
                microphoneRequestID = nil
                voiceSubmissionID = nil
                cancelVoiceRecording()
            }
        }
    }

    func openSubscriptionPlans() {
        activeSheet = nil
        openPersonalArea(.profile, route: .subscriptionPlans)
    }

    func openSocialGroup(id: String) {
        messagesFeature.load()
        openConversation(id: id)
    }

    func openRelationship(id: String) {
        withAnimation(EverlyKitMotion.page) {
            if selectedSection == .characters { characterPath.append(.person(id)) }
            else { relationshipPath.append(.person(id)) }
        }
    }

    func openProfileRoute(_ route: ProfileRoute) {
        withAnimation(EverlyKitMotion.page) {
            profilePath.append(route)
        }
    }

    func popMessageRoute() {
        popMessageRoute(animated: true)
    }

    func popMessageRoute(animated: Bool) {
        guard !messagePath.isEmpty else { return }
        if animated {
            withAnimation(EverlyKitMotion.page) {
                releaseVisibleConversationResources()
                messagePath.removeLast()
            }
        } else {
            releaseVisibleConversationResources()
            messagePath.removeLast()
        }
    }

    func popRelationshipRoute() {
        popRelationshipRoute(animated: true)
    }

    func popRelationshipRoute(animated: Bool) {
        let isCharacter = selectedSection == .characters
        guard isCharacter ? !characterPath.isEmpty : !relationshipPath.isEmpty else { return }
        let removeRoute = {
            if isCharacter { _ = self.characterPath.removeLast() }
            else { _ = self.relationshipPath.removeLast() }
        }
        if animated {
            withAnimation(EverlyKitMotion.page) {
                removeRoute()
            }
        } else {
            removeRoute()
        }
    }

    func popProfileRoute() {
        popProfileRoute(animated: true)
    }

    func popProfileRoute(animated: Bool) {
        guard !profilePath.isEmpty else { return }
        if profilePath.last == .modelServices {
            modelServicesFeature.selectedCapability = nil
        }
        if animated {
            withAnimation(EverlyKitMotion.page) {
                _ = profilePath.removeLast()
            }
        } else {
            profilePath.removeLast()
        }
    }

    func navigateBackFromCurrentSection(animated: Bool = true) {
        switch selectedSection {
        case .messages:
            popMessageRoute(animated: animated)
        case .relationships, .characters:
            popRelationshipRoute(animated: animated)
        case .moments, .keepsakes:
            break
        case .profile, .settings:
            if modelServicesFeature.selectedCapability != nil {
                if animated {
                    withAnimation(EverlyKitMotion.page) {
                        modelServicesFeature.selectedCapability = nil
                    }
                } else {
                    modelServicesFeature.selectedCapability = nil
                }
            } else {
                popProfileRoute(animated: animated)
            }
        }
    }


    func profileDidChange() {
        momentsFeature.load(currentUser: currentUser)
    }

    func conversation(id: String) -> ConversationSummary? {
        messagesFeature.conversation(id: id)
    }

    func person(id: String) -> PersonSummary? {
        relationshipsFeature.person(id: id)
    }

    func messages(for conversationID: String) -> [ChatMessage] {
        messagesFeature.messages(conversationID: conversationID)
    }

    func groupSettings(for conversationID: String) -> GroupConversationSettings? {
        messagesFeature.groupSettings(conversationID: conversationID)
    }

    func updateGroup(_ settings: GroupConversationSettings, conversationID: String) {
        performMessageMutation {
            try messagesFeature.updateGroup(conversationID: conversationID, settings: settings)
        }
    }

    func sendMessage(_ text: String, to conversationID: String) {
        do {
            try messagesFeature.sendMessage(text, conversationID: conversationID, user: currentUser)
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    func saveChatKeepsake(_ source: ConversationHistoryFocus) {
        do {
            try dependencies.chatKeepsakeRepository.save(source)
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    func removeChatKeepsake(_ source: ConversationHistoryFocus) {
        do {
            try dependencies.chatKeepsakeRepository.remove(source)
            keepsakesFeature.load()
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    func prepareChatExcerpt(_ source: ConversationHistoryFocus) -> ChatExcerptDraft? {
        do {
            return try dependencies.chatExcerptRepository.prepare(source: source)
        } catch {
            presentedError = userMessage(for: error)
            return nil
        }
    }

    func publishChatExcerpt(
        _ draft: ChatExcerptDraft, destination: ChatExcerptDraft.Destination, text: String
    ) throws {
        try messagesFeature.requireConversationWriteAccess(destination.id)
        try messagesFeature.prepareHistory(conversationID: destination.id)
        let published = try dependencies.chatExcerptRepository.publish(
            draft: draft, destination: destination, excerpt: text, userName: currentUser.name
        )
        messagesFeature.cacheConversation(published.conversation)
        messagesFeature.cache(published.message)
        messagesFeature.rebuildPresentation()
    }

    func sendMessage(
        _ text: String,
        images: [PendingChatImage],
        forceImageGeneration: Bool,
        to conversationID: String
    ) async -> Bool {
        do {
            try await messagesFeature.sendMessage(
                text,
                images: images,
                forceImageGeneration: forceImageGeneration,
                conversationID: conversationID,
                user: currentUser
            )
            return true
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
    }

    func prepareSelectedPhotos(_ items: [PhotosPickerItem]) async throws -> [PendingChatImage] {
        var images: [PendingChatImage] = []
        for item in items {
            let data = try await dependencies.photoLibraryImageLoader.data(for: item)
            images.append(try messagesFeature.prepareImage(data))
        }
        return images
    }

    func prepareDocument(at url: URL) async throws -> PendingChatDocument {
        try await messagesFeature.prepareDocument(at: url)
    }

    var supportedDocumentTypes: [UTType] {
        dependencies.documentImportService.supportedTypes()
    }

    func sendDocumentMessage(
        _ text: String,
        documents: [PendingChatDocument],
        to conversationID: String
    ) async -> Bool {
        do {
            try await messagesFeature.sendDocumentMessage(
                text,
                documents: documents,
                conversationID: conversationID,
                user: currentUser
            )
            return true
        } catch is CancellationError {
            return false
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
    }

    func prepareCapturedImage(_ data: Data) throws -> PendingChatImage {
        try messagesFeature.prepareImage(data)
    }

    func requestCameraAccess() async -> CameraAccessResult {
        await dependencies.cameraAccessAuthorizer.requestAccess()
    }

    func startVoiceRecording(conversationID: String) async -> Bool {
        do {
            try messagesFeature.requireConversationWriteAccess(conversationID)
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
        let requestID = UUID()
        microphoneRequestID = requestID
        let result = await dependencies.microphoneAccessAuthorizer.requestAccess()
        guard microphoneRequestID == requestID,
              case .conversation(conversationID) = messagePath.last,
              selectedSection == .messages else {
            return false
        }
        microphoneRequestID = nil
        guard (try? messagesFeature.requireConversationWriteAccess(conversationID)) != nil else { return false }
        guard result == .granted else {
            presentedError = EverlyError.microphonePermissionDenied.localizedDescription
            return false
        }
        do {
            messagesFeature.stopAudioPlayback()
            try dependencies.voiceRecorder.start()
            messagesFeature.markRecordingStarted()
            return true
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
    }

    func cancelVoiceRecording() {
        dependencies.voiceRecorder.cancel()
        messagesFeature.markRecordingCancelled()
    }

    func sendVoiceRecording(to conversationID: String) async -> Bool {
        let submissionID = UUID()
        voiceSubmissionID = submissionID
        do {
            let recording = try await dependencies.voiceRecorder.finish()
            guard voiceSubmissionID == submissionID,
                  case .conversation(conversationID) = messagePath.last,
                  selectedSection == .messages else {
                return false
            }
            messagesFeature.markRecordingProcessing()
            try await messagesFeature.sendVoiceMessage(
                recording,
                conversationID: conversationID,
                user: currentUser
            )
            guard voiceSubmissionID == submissionID else { return false }
            voiceSubmissionID = nil
            return true
        } catch is CancellationError {
            if voiceSubmissionID == submissionID { voiceSubmissionID = nil }
            messagesFeature.markRecordingCancelled()
            return false
        } catch {
            if voiceSubmissionID == submissionID { voiceSubmissionID = nil }
            messagesFeature.markRecordingCancelled()
            presentedError = userMessage(for: error)
            return false
        }
    }

    func startVoiceCall(conversationID: String) {
        guard voiceCallTitle == nil, historyFocus == nil, selectedSection == .messages,
              case .conversation(conversationID) = messagePath.last,
              let conversation = conversation(id: conversationID), conversation.kind == .direct,
              messagesFeature.voiceRecordingState == .idle else { return }
        guard SubscriptionFeature.voiceCall.isAvailable(to: accountSession.effectiveTier) else {
            presentedError = SubscriptionFeature.voiceCall.localizedDescription
            return
        }
        cancelMutableTasks()
        messagesFeature.stopAudioPlayback()
        guard voiceCall.start(turns: VoiceCallConversationTurns(
            conversationID: conversationID, user: currentUser, feature: messagesFeature,
            hasCallAccess: { [weak accountSession] in
                SubscriptionFeature.voiceCall.isAvailable(to: accountSession?.effectiveTier ?? .free)
            }
        ), onConnected: { [weak accountSession] id in
            accountSession?.recordCompanionInteraction(
                id: id.uuidString, kind: "call", companionID: conversation.participantIDs.first
            )
        }) else { return }
        voiceCallTitle = conversation.title
    }

    func dismissVoiceCall() {
        voiceCall.end()
        voiceCallTitle = nil
    }

    func toggleAudioPlayback(attachmentID: String) {
        guard voiceCallTitle == nil else { return }
        audioPlaybackTask?.cancel()
        let taskID = UUID()
        audioPlaybackTaskID = taskID
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.audioPlaybackTaskID == taskID {
                    self.audioPlaybackTask = nil
                    self.audioPlaybackTaskID = nil
                }
            }
            do {
                try await self.messagesFeature.toggleAudioPlayback(attachmentID: attachmentID)
            } catch is CancellationError {
            } catch {
                self.presentedError = self.userMessage(for: error)
            }
        }
        audioPlaybackTask = task
    }

    func setConversationVoiceReplies(_ isEnabled: Bool, conversationID: String) {
        performMessageMutation {
            try messagesFeature.setGeneratesVoiceReplies(isEnabled, conversationID: conversationID)
        }
    }

    func chatImageData(attachmentID: String, thumbnail: Bool) async throws -> Data {
        try await messagesFeature.imageData(attachmentID: attachmentID, thumbnail: thumbnail)
    }

    func documentThumbnailData(attachmentID: String) async -> Data? {
        await messagesFeature.documentThumbnailData(attachmentID: attachmentID)
    }

    func documentFileURL(attachmentID: String) async -> URL? {
        await messagesFeature.documentFileURL(attachmentID: attachmentID)
    }

    var documentProgress: [String: DocumentProcessingProgress] { messagesFeature.documentProgress }

    func continueDocumentOCR(attachmentID: String, conversationID: String) {
        messagesFeature.continueDocumentOCR(attachmentID: attachmentID, conversationID: conversationID)
    }

    func retryDocumentParse(attachmentID: String, conversationID: String) {
        messagesFeature.retryDocumentParse(attachmentID: attachmentID, conversationID: conversationID)
    }

    func stopGenerating(conversationID: String) {
        messagesFeature.stopGeneration(conversationID: conversationID)
    }

    func retryMessage(_ messageID: String, conversationID: String) {
        performMessageMutation {
            try messagesFeature.retryFailedResponse(messageID: messageID, conversationID: conversationID)
        }
    }

    func regenerateMessage(_ messageID: String, conversationID: String) {
        Task {
            await performAsyncMessageMutation {
                try await self.messagesFeature.regenerateResponse(
                    messageID: messageID,
                    conversationID: conversationID
                )
            }
        }
    }

    func editAndResendMessage(_ messageID: String, text: String, conversationID: String) {
        Task {
            await performAsyncMessageMutation {
                try await self.messagesFeature.editUserMessageAndResend(
                    messageID: messageID,
                    text: text,
                    conversationID: conversationID
                )
            }
        }
    }

    func deleteMessage(_ messageID: String, conversationID: String) {
        Task {
            await performAsyncMessageMutation {
                try await self.messagesFeature.deleteMessage(
                    messageID: messageID,
                    conversationID: conversationID
                )
            }
        }
    }

    func clearConversation(_ conversationID: String) {
        dependencies.voiceRecorder.cancel()
        messagesFeature.markRecordingCancelled()
        Task {
            await performAsyncMessageMutation {
                try await self.messagesFeature.clearConversation(conversationID: conversationID)
            }
        }
    }

    func deleteConversation(_ conversationID: String) {
        dependencies.voiceRecorder.cancel()
        messagesFeature.markRecordingCancelled()
        Task {
            do {
                try await messagesFeature.deleteConversation(conversationID: conversationID)
                if case .conversation(let visibleID) = messagePath.last, visibleID == conversationID {
                    withAnimation(EverlyKitMotion.page) {
                        _ = messagePath.removeLast()
                    }
                }
            } catch {
                presentedError = userMessage(for: error)
            }
        }
    }

    func toggleConversationPin(_ conversationID: String) {
        guard let conversation = messagesFeature.conversation(id: conversationID) else { return }
        performMessageMutation {
            try messagesFeature.setPinned(!conversation.isPinned, conversationID: conversationID)
        }
    }

    func showUnsupportedFeature() {
        presentedError = AppLocalization.string("暂不支持")
    }

    func copyMessageText(_ text: String) {
        dependencies.clipboardWriter.write(text)
    }

    func clearGenerationError(conversationID: String) {
        messagesFeature.clearGenerationError(conversationID: conversationID)
    }

    private func releaseVisibleConversationResources() {
        dismissVoiceCall()
        clearHistoryFocus()
        relationshipsFeature.loadChatGrowth(characterID: nil)
        microphoneRequestID = nil
        voiceSubmissionID = nil
        audioPlaybackTask?.cancel()
        audioPlaybackTask = nil
        audioPlaybackTaskID = nil
        guard case .conversation(let conversationID) = messagePath.last else { return }
        messagesFeature.cancelConversationTasks(conversationID: conversationID)
        messagesFeature.stopAudioPlayback()
        dependencies.voiceRecorder.cancel()
        messagesFeature.markRecordingCancelled()
        messagesFeature.releaseHistory(conversationID: conversationID)
    }

    func clearLocalData(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) async -> Bool {
        dismissVoiceCall()
        cancelMutableTasks()
        await characterManagementFeature.cancelPendingCreationAndImportAndWait()
        await Task.yield()
        let didClear = await localDataSettingsFeature.clear(
            categories: categories,
            deletesAllBusinessData: deletesAllBusinessData
        )
        if didClear {
            clearHistoryFocus()
            messagePath = []
            relationshipPath = []
            characterPath = []
            activeSheet = nil
            reload()
        }
        return didClear
    }

    func deleteAllModelConfigurations() async -> Bool {
        dismissVoiceCall()
        cancelMutableTasks()
        await characterManagementFeature.cancelPendingCreationAndImportAndWait()
        await Task.yield()
        let didDelete = await localDataSettingsFeature.deleteModelConfigurations()
        if didDelete { modelServicesFeature.load() }
        return didDelete
    }

    private func cancelMutableTasks() {
        dependencies.modelUsageTracker.invalidatePendingResults()
        visibleContentSearch.reset()
        cancelAutomaticWork()
        microphoneRequestID = nil
        voiceSubmissionID = nil
        audioPlaybackTask?.cancel()
        audioPlaybackTask = nil
        audioPlaybackTaskID = nil
        momentPublicationTask?.cancel()
        momentPublicationTask = nil
        momentPublicationID = nil
        momentsFeature.cancelTasks()
        messagesFeature.cancelAllTasks()
        modelServicesFeature.cancelDiscovery()
        characterManagementFeature.cancelPendingCreationAndImport()
        dependencies.voiceRecorder.cancel()
    }

    private func cancelAutomaticWork() {
        if let foregroundPassID {
            dependencies.automationBudget.endForegroundPass(foregroundPassID)
            self.foregroundPassID = nil
        }
        dependencies.proactiveMessageCoordinator.cancel()
        dependencies.momentAutomationCoordinator.cancel()
        dependencies.lifeEventCoordinator.cancel()
        dependencies.socialAutomationCoordinator.cancel()
    }

    private func performMessageMutation(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    private func performAsyncMessageMutation(
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            refreshVisibleChatGrowth()
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }

    func toggleLike(momentID: String) {
        do {
            try momentsFeature.toggleLike(momentID: momentID, currentUser: currentUser)
        } catch {
            presentedError = EverlyError.persistenceFailed.localizedDescription
        }
    }

    func publishMoment(_ draft: MomentComposerDraft) async -> Bool {
        guard momentPublicationTask == nil else { return false }
        cancelAutomaticWork()
        let publicationID = UUID()
        let user = currentUser
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            do {
                let momentID = try await self.momentsFeature.publish(
                    draft: draft,
                    currentUser: user
                )
                try Task.checkCancellation()
                await self.momentsFeature.processInteractions(
                    momentID: momentID,
                    triggeredByCommentID: nil,
                    currentUser: user
                )
                return true
            } catch is CancellationError {
                return false
            } catch {
                self.presentedError = self.userMessage(for: error)
                return false
            }
        }
        momentPublicationTask = task
        momentPublicationID = publicationID
        let result = await task.value
        if momentPublicationID == publicationID {
            momentPublicationTask = nil
            momentPublicationID = nil
        }
        return result
    }

    func prepareMomentPhotos(_ items: [PhotosPickerItem]) async throws -> [PendingChatImage] {
        var images: [PendingChatImage] = []
        for item in items {
            let data = try await dependencies.photoLibraryImageLoader.data(for: item)
            images.append(try momentsFeature.prepareImage(data))
        }
        return images
    }

    func toggleMomentBookmark(momentID: String) {
        do {
            try momentsFeature.toggleBookmark(momentID: momentID, currentUser: currentUser)
        } catch {
            presentedError = userMessage(for: error)
        }
    }

    func addMomentComment(_ text: String, momentID: String, replyingTo commentID: String?) async -> Bool {
        do {
            let createdID = try momentsFeature.addComment(
                text,
                momentID: momentID,
                replyingTo: commentID,
                currentUser: currentUser
            )
            await momentsFeature.processInteractions(
                momentID: momentID,
                triggeredByCommentID: createdID,
                currentUser: currentUser
            )
            return true
        } catch {
            presentedError = userMessage(for: error)
            return false
        }
    }

    func momentImageData(attachmentID: String, thumbnail: Bool) async throws -> Data {
        try await momentsFeature.imageData(attachmentID: attachmentID, thumbnail: thumbnail)
    }

    func retryMomentImage(momentID: String) async {
        cancelAutomaticWork()
        await momentsFeature.retryImage(momentID: momentID, currentUser: currentUser)
    }

}

private extension FeatureLoadState {
    var errorMessage: String? {
        guard case .failed(let message) = self else { return nil }
        return message
    }
}
