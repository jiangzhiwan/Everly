import Foundation
import SwiftData

/// The composition root owns concrete infrastructure while features depend on protocols.
@MainActor
final class AppDependencies {
    let modelContainer: ModelContainer
    let characterRepository: any CharacterRepository
    let characterDeletionRepository: any CharacterDeletionRepository
    let conversationRepository: any ConversationRepository
    let visibleContentSearch: VisibleContentSearchService
    let chatKeepsakeRepository: any ChatKeepsakeRepository
    let chatExcerptRepository: any ChatExcerptRepository
    let attachmentRepository: any AttachmentRepository
    let documentAttachmentRepository: any DocumentAttachmentRepository
    let chatContentDeletionRepository: any ChatContentDeletionRepository
    let chatMediaMessageRepository: any ChatMediaMessageRepository
    let proactiveMessageMutationRepository: any ProactiveMessageMutationRepository
    let momentMutationRepository: any MomentMutationRepository
    let memoryRepository: any MemoryRepository
    let confirmedRelationshipRepository: any ConfirmedRelationshipRepository
    let characterActivityRepository: any CharacterActivityRepository
    let resourceUsageRepository: any ResourceUsageRepository
    let modelUsageTracker: ModelUsageTracker
    let conversationInsightMutationRepository: any ConversationInsightMutationRepository
    let momentRepository: any MomentRepository
    let profileRepository: any ProfileRepository
    let displayPreferencesStore: any DisplayPreferencesStoring
    let userProfileService: any UserProfileManaging
    let mediaDownloadPolicy: any MediaDownloadPolicyManaging
    let modelConfigurationRepository: any ModelConfigurationRepository
    let localDataRepository: any LocalDataRepository
    let backupArchive: BackupArchive
    let backupRestoreService: BackupRestoreService
    let backupSnapshotRepository: any BackupSnapshotReading
    let localDataService: any LocalDataManaging
    let localIssueRecorder: LocalIssueRecorder
    let mediaStore: any MediaStoring
    let modelDiscovery: any ModelDiscovering
    let chatCompletion: any ChatCompletionStreaming
    let imageGenerator: any ImageGenerating
    let chatImageService: any ChatImageHandling
    let documentImportService: any DocumentImporting
    let chatAudioService: any ChatAudioHandling
    let photoLibraryImageLoader: any PhotoLibraryImageLoading
    let cameraAccessAuthorizer: any CameraAccessAuthorizing
    let microphoneAccessAuthorizer: any MicrophoneAccessAuthorizing
    let voiceRecorder: any VoiceRecording
    let speechTranscriber: any SpeechTranscribing
    let speechSynthesizer: any SpeechSynthesizing
    let audioPlayer: any AudioPlaying
    let voiceCallAudio: any VoiceCallAudio
    let conversationInsightMaintainer: any ConversationInsightMaintaining
    let lifeContextProvider: any LifeContextProviding
    let lifeDataCoordinator: any LifeDataCoordinating
    let clipboardWriter: any ClipboardWriting
    let characterCardImporter: any CharacterCardImporting
    let characterLifecycleService: any CharacterLifecycleManaging
    let proactiveMessageCoordinator: any ProactiveMessageCoordinating
    let momentAutomationCoordinator: any MomentAutomationCoordinating
    let momentImageRetry: MomentImageRetryService
    let lifeEventCoordinator: LifeEventCoordinator
    let socialAutomationCoordinator: SocialAutomationCoordinator
    let socialGroupRepository: any SocialGroupRepository
    let automationBudget: AutomationBudget
    let automationPreferencesStore: any AutomationPreferencesStoring
    /// Cloud account session shared across features (login, billing, gateway).
    let accountSession: AccountSessionStore

    init(
        modelContainer: ModelContainer,
        mediaStore: any MediaStoring,
        modelDiscovery: any ModelDiscovering = OpenAICompatibleAPIClient(),
        chatCompletion: any ChatCompletionStreaming = OpenAICompatibleChatClient(),
        imageGenerator: (any ImageGenerating)? = nil,
        photoLibraryImageLoader: any PhotoLibraryImageLoading = PhotoLibraryImageLoader(),
        cameraAccessAuthorizer: any CameraAccessAuthorizing = CameraAccessService(),
        microphoneAccessAuthorizer: any MicrophoneAccessAuthorizing = MicrophoneAccessService(),
        voiceRecorder: (any VoiceRecording)? = nil,
        speechTranscriber: any SpeechTranscribing = OpenAICompatibleSpeechTranscriber(),
        speechSynthesizer: any SpeechSynthesizing = OpenAICompatibleSpeechSynthesizer(),
        audioPlayer: (any AudioPlaying)? = nil,
        voiceCallAudio: (any VoiceCallAudio)? = nil,
        conversationInsightAnalyzer: (any ConversationInsightAnalyzing)? = nil,
        momentContentGenerator: (any MomentContentGenerating)? = nil,
        momentInteractionPlanner: any MomentInteractionPlanning = SystemMomentInteractionPlanner(),
        lifeContextProvider: (any LifeContextProviding)? = nil,
        locationService: (any CityLocationServicing)? = nil,
        weatherService: (any WeatherServicing)? = nil,
        calendarService: (any CalendarServicing)? = nil,
        healthService: (any HealthSummaryServicing)? = nil,
        proactiveIntervalScheduler: any ProactiveIntervalScheduling = SystemProactiveIntervalScheduler(),
        clipboardWriter: (any ClipboardWriting)? = nil,
        characterCardImporter: (any CharacterCardImporting)? = nil,
        mediaDownloadPolicy: (any MediaDownloadPolicyManaging)? = nil,
        displayPreferencesStore: (any DisplayPreferencesStoring)? = nil,
        automationPreferencesStore: (any AutomationPreferencesStoring)? = nil,
        automationNow: @escaping @MainActor () -> Date = { .now },
        localIssueRecorder: LocalIssueRecorder = LocalIssueRecorder(),
        /// Shared cloud session. The root view owns one instance so the login
        /// gate, the shell features and the account pages observe the same
        /// session lifecycle.
        accountSession: AccountSessionStore? = nil
    ) {
        let context = modelContainer.mainContext
        self.localIssueRecorder = localIssueRecorder
        self.modelContainer = modelContainer
        self.mediaStore = mediaStore
        self.displayPreferencesStore = SwiftDataDisplayPreferencesStore(
            persisted: .init(context: context, kind: .display),
            fallback: displayPreferencesStore ?? TransientDisplayPreferencesStore()
        )
        self.modelDiscovery = modelDiscovery
        let usage = SwiftDataResourceUsageRepository(context: context)
        resourceUsageRepository = usage
        let tracker = ModelUsageTracker(repository: usage)
        modelUsageTracker = tracker
        let boundedChat = BoundedChatCompletion(
            client: MeteredChatCompletion(client: chatCompletion, tracker: tracker)
        )
        self.chatCompletion = boundedChat
        let resolvedMediaDownloadPolicy = mediaDownloadPolicy ?? MediaDownloadPolicy()
        self.mediaDownloadPolicy = resolvedMediaDownloadPolicy
        let resolvedImageGenerator = BoundedImageGenerator(
            client: MeteredImageGenerator(
                client: imageGenerator ?? OpenAICompatibleImageGenerator(
                    downloader: URLSessionGeneratedImageDownloader(downloadPolicy: resolvedMediaDownloadPolicy)
                ), tracker: tracker
            )
        )
        self.imageGenerator = resolvedImageGenerator
        self.photoLibraryImageLoader = photoLibraryImageLoader
        self.cameraAccessAuthorizer = cameraAccessAuthorizer
        self.microphoneAccessAuthorizer = microphoneAccessAuthorizer
        self.voiceRecorder = voiceRecorder ?? SystemVoiceRecorder()
        self.speechTranscriber = MeteredSpeechTranscriber(client: speechTranscriber, tracker: tracker)
        self.speechSynthesizer = MeteredSpeechSynthesizer(client: speechSynthesizer, tracker: tracker)
        self.audioPlayer = audioPlayer ?? SystemAudioPlayer()
        self.voiceCallAudio = voiceCallAudio ?? SystemVoiceCallAudio(logger: SafeLogger(category: "VoiceCall"))
        self.clipboardWriter = clipboardWriter ?? SystemClipboardWriter()
        self.characterCardImporter = characterCardImporter ?? CharacterCardImporter(
            remoteFetcher: URLSessionCharacterCardRemoteFetcher(downloadPolicy: resolvedMediaDownloadPolicy)
        )

        characterRepository = SwiftDataCharacterRepository(context: context)
        characterDeletionRepository = SwiftDataCharacterDeletionRepository(context: context)
        conversationRepository = SwiftDataConversationRepository(context: context)
        chatKeepsakeRepository = SwiftDataChatKeepsakeRepository(context: context)
        visibleContentSearch = VisibleContentSearchService(
            repository: SwiftDataVisibleContentRepository(context: context)
        )
        chatExcerptRepository = SwiftDataChatExcerptRepository(context: context)
        attachmentRepository = SwiftDataAttachmentRepository(context: context)
        chatContentDeletionRepository = SwiftDataChatContentDeletionRepository(context: context)
        let mediaMessageRepository = SwiftDataChatMediaMessageRepository(context: context)
        chatMediaMessageRepository = mediaMessageRepository
        documentAttachmentRepository = mediaMessageRepository
        let workTracker = SwiftDataLocalWorkTracker(context: context)
        let relationships = SwiftDataConfirmedRelationshipRepository(context: context)
        confirmedRelationshipRepository = relationships
        proactiveMessageMutationRepository = SwiftDataProactiveMessageMutationRepository(
            context: context, workTracker: workTracker, confirmedRelationships: relationships
        )
        momentMutationRepository = SwiftDataMomentMutationRepository(context: context, workTracker: workTracker)
        chatImageService = ChatImageService(mediaStore: mediaStore)
        documentImportService = DocumentImportService()
        chatAudioService = ChatAudioService(mediaStore: mediaStore)
        memoryRepository = SwiftDataMemoryRepository(context: context)
        characterActivityRepository = SwiftDataCharacterActivityRepository(context: context)
        self.automationPreferencesStore = SwiftDataAutomationPreferencesStore(
            persisted: .init(context: context, kind: .automation),
            fallback: automationPreferencesStore ?? TransientAutomationPreferencesStore()
        )
        self.accountSession = accountSession ?? AccountSessionStore()
        backupArchive = BackupArchive(mediaStore: mediaStore)
        backupSnapshotRepository = SwiftDataBackupSnapshotRepository(
            context: context, display: self.displayPreferencesStore, automation: self.automationPreferencesStore
        )
        socialGroupRepository = SwiftDataSocialGroupRepository(
            context: context, relationships: relationships, preferences: self.automationPreferencesStore
        )
        automationBudget = AutomationBudget(
            repository: resourceUsageRepository, now: automationNow, preferences: self.automationPreferencesStore
        )
        let entitlementAccount = self.accountSession
        automationBudget.hasSubscriptionAccess = { [weak entitlementAccount] work in
            let tier = entitlementAccount?.effectiveTier ?? .free
            switch work {
            case .proactiveMessage: return SubscriptionFeature.proactiveMessage.isAvailable(to: tier)
            case .momentPost: return SubscriptionFeature.automaticMoment.isAvailable(to: tier)
            case .momentInteraction, .lifeEvent, .socialIntroduction, .socialActivity: return true
            }
        }
        conversationInsightMutationRepository = SwiftDataConversationInsightMutationRepository(context: context)
        momentRepository = SwiftDataMomentRepository(context: context)
        profileRepository = SwiftDataProfileRepository(context: context)
        userProfileService = UserProfileService(repository: profileRepository, mediaStore: mediaStore)
        let resolvedLifeDataCoordinator = LifeDataCoordinator(
            profileRepository: profileRepository,
            locationService: locationService ?? SystemCityLocationService(logger: SafeLogger(category: "LifeData")),
            weatherService: weatherService ?? OpenMeteoWeatherService(),
            calendarService: calendarService ?? SystemCalendarService(),
            healthService: healthService ?? SystemHealthSummaryService()
        )
        lifeDataCoordinator = resolvedLifeDataCoordinator
        let resolvedLifeContextProvider = lifeContextProvider ?? resolvedLifeDataCoordinator
        self.lifeContextProvider = resolvedLifeContextProvider
        modelConfigurationRepository = SwiftDataModelConfigurationRepository(context: context)
        lifeEventCoordinator = LifeEventCoordinator(
            characters: characterRepository, activity: characterActivityRepository,
            configurations: modelConfigurationRepository, workTracker: workTracker,
            mutation: SwiftDataLifeEventMutationRepository(context: context, workTracker: workTracker),
            budget: automationBudget, client: boundedChat
        )
        let socialAutomation = SocialAutomationCoordinator(
            characters: characterRepository, activity: characterActivityRepository,
            relationships: relationships, preferences: self.automationPreferencesStore,
            configurations: modelConfigurationRepository, work: workTracker,
            budget: automationBudget, client: boundedChat
        )
        socialAutomationCoordinator = socialAutomation
        localDataRepository = SwiftDataLocalDataRepository(context: context)
        backupRestoreService = BackupRestoreService(
            archive: backupArchive,
            repository: SwiftDataBackupRestoreRepository(context: context, snapshots: backupSnapshotRepository),
            media: mediaStore as? any BackupMediaInstalling,
            references: localDataRepository
        )
        localDataService = LocalDataService(
            repository: localDataRepository,
            modelConfigurationRepository: modelConfigurationRepository,
            mediaStore: mediaStore
        )
        let resolvedInsightAnalyzer = conversationInsightAnalyzer
            ?? OpenAICompatibleConversationInsightAnalyzer(chatClient: boundedChat)
        conversationInsightMaintainer = ConversationInsightCoordinator(
            conversationRepository: conversationRepository,
            characterRepository: characterRepository,
            memoryRepository: memoryRepository,
            mutationRepository: conversationInsightMutationRepository,
            modelConfigurationRepository: modelConfigurationRepository,
            confirmedRelationships: confirmedRelationshipRepository,
            analyzer: resolvedInsightAnalyzer
        )
        characterLifecycleService = CharacterLifecycleService(
            characterRepository: characterRepository,
            deletionRepository: characterDeletionRepository,
            mediaStore: mediaStore,
            proactiveIntervalScheduler: proactiveIntervalScheduler
        )
        let proactiveContact = ProactiveMessageCoordinator(
            characterRepository: characterRepository,
            conversationRepository: conversationRepository,
            memoryRepository: memoryRepository,
            characterActivity: characterActivityRepository,
            confirmedRelationships: relationships,
            profileRepository: profileRepository,
            modelConfigurationRepository: modelConfigurationRepository,
            mutationRepository: proactiveMessageMutationRepository,
            workTracker: workTracker,
            budget: automationBudget,
            chatClient: boundedChat,
            lifeContextProvider: resolvedLifeContextProvider,
            intervalScheduler: proactiveIntervalScheduler
        )
        proactiveMessageCoordinator = proactiveContact
        relationships.onInteractionChange = { [weak proactiveContact, weak socialAutomation] characterID in
            proactiveContact?.cancelContact(characterID: characterID)
            socialAutomation?.cancel()
        }
        let momentImages = MomentImageService(generator: resolvedImageGenerator, media: chatImageService)
        momentImageRetry = MomentImageRetryService(
            repository: momentRepository, mutations: momentMutationRepository,
            configurations: modelConfigurationRepository, images: momentImages
        )
        momentAutomationCoordinator = MomentAutomationCoordinator(
            characterRepository: characterRepository,
            confirmedRelationships: relationships,
            momentRepository: momentRepository,
            modelConfigurationRepository: modelConfigurationRepository,
            mutationRepository: momentMutationRepository,
            workTracker: workTracker,
            budget: automationBudget,
            contentGenerator: momentContentGenerator
                ?? OpenAICompatibleMomentContentGenerator(chatClient: boundedChat),
            postContext: MomentPostContextProvider(activity: characterActivityRepository, memory: memoryRepository),
            images: momentImages,
            intervalScheduler: proactiveIntervalScheduler,
            interactionPlanner: momentInteractionPlanner
        )
    }

    static func live(accountSession: AccountSessionStore? = nil) throws -> AppDependencies {
        let storage = try EverlyStorageLocation.live()
        let container = try EverlyModelContainerFactory.make(storage: storage)
        try SwiftDataLocalWorkTracker(context: container.mainContext).recoverInterruptedWork(at: .now)
        return try AppDependencies(
            modelContainer: container,
            mediaStore: LocalMediaStore(applicationSupportURL: storage.directory),
            displayPreferencesStore: DefaultsDisplayPreferencesStore(),
            automationPreferencesStore: DefaultsAutomationPreferencesStore(),
            localIssueRecorder: LocalIssueRecorder(directory: storage.directory),
            accountSession: accountSession
        )
    }

    static func inMemory(
        applicationSupportURL: URL,
        modelDiscovery: any ModelDiscovering = OpenAICompatibleAPIClient(),
        chatCompletion: any ChatCompletionStreaming = OpenAICompatibleChatClient(),
        imageGenerator: (any ImageGenerating)? = nil,
        photoLibraryImageLoader: any PhotoLibraryImageLoading = PhotoLibraryImageLoader(),
        cameraAccessAuthorizer: any CameraAccessAuthorizing = CameraAccessService(),
        microphoneAccessAuthorizer: any MicrophoneAccessAuthorizing = MicrophoneAccessService(),
        voiceRecorder: (any VoiceRecording)? = nil,
        speechTranscriber: any SpeechTranscribing = OpenAICompatibleSpeechTranscriber(),
        speechSynthesizer: any SpeechSynthesizing = OpenAICompatibleSpeechSynthesizer(),
        audioPlayer: (any AudioPlaying)? = nil,
        voiceCallAudio: (any VoiceCallAudio)? = nil,
        conversationInsightAnalyzer: (any ConversationInsightAnalyzing)? = nil,
        momentContentGenerator: (any MomentContentGenerating)? = nil,
        momentInteractionPlanner: any MomentInteractionPlanning = SystemMomentInteractionPlanner(),
        lifeContextProvider: (any LifeContextProviding)? = nil,
        locationService: (any CityLocationServicing)? = nil,
        weatherService: (any WeatherServicing)? = nil,
        calendarService: (any CalendarServicing)? = nil,
        healthService: (any HealthSummaryServicing)? = nil,
        proactiveIntervalScheduler: any ProactiveIntervalScheduling = SystemProactiveIntervalScheduler(),
        clipboardWriter: (any ClipboardWriting)? = nil,
        characterCardImporter: (any CharacterCardImporting)? = nil,
        mediaDownloadPolicy: (any MediaDownloadPolicyManaging)? = nil,
        accountSession: AccountSessionStore? = nil
    ) throws -> AppDependencies {
        try AppDependencies(
            modelContainer: EverlyModelContainerFactory.make(isStoredInMemoryOnly: true),
            mediaStore: LocalMediaStore(applicationSupportURL: applicationSupportURL),
            modelDiscovery: modelDiscovery,
            chatCompletion: chatCompletion,
            imageGenerator: imageGenerator,
            photoLibraryImageLoader: photoLibraryImageLoader,
            cameraAccessAuthorizer: cameraAccessAuthorizer,
            microphoneAccessAuthorizer: microphoneAccessAuthorizer,
            voiceRecorder: voiceRecorder,
            speechTranscriber: speechTranscriber,
            speechSynthesizer: speechSynthesizer,
            audioPlayer: audioPlayer,
            voiceCallAudio: voiceCallAudio,
            conversationInsightAnalyzer: conversationInsightAnalyzer,
            momentContentGenerator: momentContentGenerator,
            momentInteractionPlanner: momentInteractionPlanner,
            lifeContextProvider: lifeContextProvider,
            locationService: locationService,
            weatherService: weatherService,
            calendarService: calendarService,
            healthService: healthService,
            proactiveIntervalScheduler: proactiveIntervalScheduler,
            clipboardWriter: clipboardWriter,
            characterCardImporter: characterCardImporter,
            mediaDownloadPolicy: mediaDownloadPolicy,
            accountSession: accountSession
        )
    }

    static func uiTesting(accountSession: AccountSessionStore? = nil) throws -> AppDependencies {
        let mediaURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Everly-UITests", isDirectory: true)
        let arguments = ProcessInfo.processInfo.arguments
        let usesImageFixture = arguments.contains("-ui-images")
        let usesCallFixture = arguments.contains("-ui-call")
        let usesCallAudioProbe = arguments.contains("-ui-call-audio-probe")
        let usesVoiceFixture = arguments.contains("-ui-voice") || usesCallFixture || usesCallAudioProbe
        let usesLongContentFixture = arguments.contains("-ui-long-content")
        let usesRelationshipOverviewFixture = arguments.contains("-ui-relationship-overview")
        let usesChatFixture = arguments.contains("-ui-chat")
            || usesRelationshipOverviewFixture
            || usesImageFixture
            || usesVoiceFixture
            || usesLongContentFixture
        let usesGroupFixture = arguments.contains("-ui-group")
        let usesMomentFixture = arguments.contains("-ui-moments")
        let usesLifeDataFixture = arguments.contains("-ui-life-data")
        let usesHistoryPagingFixture = arguments.contains("-ui-history-paging")
        let usesStreamingScrollFixture = arguments.contains("-ui-streaming-scroll")
        let usesHistoricalSearchFixture = arguments.contains("-ui-history-search")
        let usesCharacterCardFixture = arguments.contains("-ui-character-card")
        let usesCharacterDraftFixture = arguments.contains("-ui-character-draft")
        let chatBehavior: UITestingChatCompletionClient.Behavior
        if arguments.contains("-ui-chat-failure") {
            chatBehavior = .failure
        } else if arguments.contains("-ui-group-suspended") {
            chatBehavior = .suspended
        } else if usesStreamingScrollFixture {
            chatBehavior = .scrolling
        } else if usesCharacterDraftFixture {
            chatBehavior = .characterDraft
        } else {
            chatBehavior = .success
        }
        let testTier: SubscriptionTier? = if arguments.contains("-ui-free-subscription") {
            .free
        } else if usesGroupFixture || usesMomentFixture || arguments.contains("-ui-character-social") {
            .pro
        } else if usesCallFixture || usesCallAudioProbe {
            .base
        } else {
            nil
        }
        let dependencies = try inMemory(
            applicationSupportURL: mediaURL,
            chatCompletion: usesChatFixture || usesGroupFixture || usesCharacterDraftFixture || usesStreamingScrollFixture
                ? UITestingChatCompletionClient(behavior: chatBehavior)
                : OpenAICompatibleChatClient(),
            imageGenerator: usesImageFixture
                ? UITestingImageGenerator()
                : OpenAICompatibleImageGenerator(),
            microphoneAccessAuthorizer: usesVoiceFixture && !usesCallAudioProbe
                ? UITestingMicrophoneAuthorizer()
                : MicrophoneAccessService(),
            voiceRecorder: usesVoiceFixture ? UITestingVoiceRecorder() : nil,
            speechTranscriber: usesVoiceFixture
                ? UITestingSpeechTranscriber()
                : OpenAICompatibleSpeechTranscriber(),
            speechSynthesizer: usesVoiceFixture
                ? UITestingSpeechSynthesizer(usesPlayableAudio: usesCallAudioProbe)
                : OpenAICompatibleSpeechSynthesizer(),
            audioPlayer: usesVoiceFixture ? UITestingAudioPlayer() : nil,
            voiceCallAudio: usesCallFixture ? UITestingVoiceCallAudio() : nil,
            momentInteractionPlanner: usesMomentFixture
                ? UITestingMomentInteractionPlanner()
                : SystemMomentInteractionPlanner(),
            locationService: usesLifeDataFixture ? UITestingCityLocationService() : nil,
            weatherService: usesLifeDataFixture ? UITestingWeatherService() : nil,
            calendarService: usesLifeDataFixture ? UITestingCalendarService() : nil,
            healthService: usesLifeDataFixture ? UITestingHealthSummaryService() : nil,
            characterCardImporter: usesCharacterCardFixture
                ? CharacterCardImporter(remoteFetcher: UITestingCharacterCardFetcher())
                : nil,
            accountSession: testTier.map { AccountSessionStore(fixtureTier: $0) } ?? accountSession
        )
        if usesChatFixture {
            try dependencies.seedChatUITestFixture()
        }
        if usesRelationshipOverviewFixture {
            try dependencies.seedRelationshipOverviewUITestFixture()
            if arguments.contains("-ui-unread-group-for-chat-list") {
                try dependencies.seedUnreadGroupForChatListUITestFixture()
            }
        }
        if usesCharacterDraftFixture {
            try dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
                capability: .chat, baseURL: "https://example.com/v1", apiKey: "",
                modelName: "ui-draft-model", isEnabled: true, followsChatConfiguration: false, updatedAt: .now
            ))
        }
        if usesLongContentFixture {
            try dependencies.seedLongContentUITestFixture()
        }
        if usesImageFixture {
            try dependencies.seedImageUITestFixture()
        }
        if usesVoiceFixture {
            try dependencies.seedVoiceUITestFixture()
        }
        if usesGroupFixture {
            try dependencies.seedGroupChatUITestFixture()
        }
        if usesHistoryPagingFixture || usesHistoricalSearchFixture || usesStreamingScrollFixture {
            try dependencies.seedHistoryPagingUITestFixture(messagesPerConversation: usesHistoricalSearchFixture ? 100 : 60)
        }
        if usesMomentFixture {
            try dependencies.seedMomentUITestFixture()
        }
        return dependencies
    }
}
