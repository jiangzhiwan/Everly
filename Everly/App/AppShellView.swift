import SwiftUI
import EverlyKit

/// Hosts the feature page and EverlyAI's hand-built sliding drawer. The page
/// stays mounted during the reveal so its background can receive the inverse
/// transform and the artwork never jumps between coordinate spaces.
struct AppShellView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var systemLocale
    @Bindable var viewModel: AppShellViewModel
    @ObservedObject private var accountSession: AccountSessionStore
    @State private var secondaryPages = EverlySecondaryPages()
    @State private var visualProgress: CGFloat = 0
    @State private var dragStartProgress: CGFloat = 0
    @State private var isTrackingDrawerDrag = false
    @State private var isSettlingDrawer = false
    @State private var drawerInteractionID = 0
    @State private var secondaryBackProgress: CGFloat = 0
    @State private var backGestureTarget: EverlyBackGestureTarget?

    init(viewModel: AppShellViewModel) {
        self.viewModel = viewModel
        self.accountSession = viewModel.accountSession
    }

    var body: some View {
        EverlySecondaryPageHost(
            router: secondaryPages,
            canSwipeBackFromRoot: canSwipeBack && backGestureTarget == nil,
            canSwipeDrawer: !viewModel.isPresentingSecondaryPage && backGestureTarget == nil,
            onRootPan: handleRootPan
        ) {
            shell.everlySecondaryPage(item: $viewModel.activeSheet, content: secondaryDestination)
        }
        .environment(\.locale, viewModel.displaySettingsFeature.preferences.language.locale ?? systemLocale)
        .preferredColorScheme(preferredColorScheme)
    }

    private var canSwipeBack: Bool {
        viewModel.isPresentingSecondaryPage && visualProgress < 0.001 && !isTrackingDrawerDrag
    }

    private var shell: some View {
        GeometryReader { proxy in
            // Capture the real window safe area before ignoresSafeArea makes
            // the GeometryReader full-screen (its safeAreaInsets become zero).
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first
            let topInset = window?.safeAreaInsets.top ?? 59
            let drawerWidth = min(proxy.size.width * EverlyMetrics.sidebarWidthRatio, EverlyMetrics.sidebarMaximumWidth)

            ZStack(alignment: .leading) {
                // This copy covers the safe-area edges that the transformed
                // page cannot own, including the Home Indicator region.
                EverlyBackground(palette: shellBackgroundPalette)
                    .ignoresSafeArea()

                // Keep one page container mounted while routes change. The
                // drawer gesture is disabled by its own guard on secondary
                // pages, so changing route cannot insert/remove this layer
                // and trigger SwiftUI's default opacity transition.
                drawerLayer(proxy: proxy, width: drawerWidth, progress: visualProgress, topInset: topInset)
                    .environment(\.everlyPageTopInset, topInset)
                    .environment(\.everlyPageBottomInset, window?.safeAreaInsets.bottom ?? 0)
            }
            .onAppear {
                let startsWithDrawer = ProcessInfo.processInfo.arguments.contains("-ui-drawer")
                if startsWithDrawer {
                    viewModel.isSidebarPresented = true
                }
                // TEMPORARY verification hook: opens the drawer shortly after
                // launch so the animated reveal can be recorded. Remove after
                // the drawer animation verification.
                if ProcessInfo.processInfo.arguments.contains("-ui-drawer-animated") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        viewModel.isSidebarPresented = true
                    }
                }
                visualProgress = (viewModel.isSidebarPresented || startsWithDrawer) ? 1 : 0
            }
            .onChange(of: viewModel.isSidebarPresented) { _, isPresented in
                guard !isSettlingDrawer else { return }
                animateDrawerVisibility(isPresented: isPresented)
            }
            .onChange(of: viewModel.messagesFeature.insightRevision) { _, _ in
                viewModel.relationshipsFeature.load()
                viewModel.refreshVisibleChatGrowth()
            }
        }
        // Measure the whole physical screen so the drawer sheet can clip and
        // rotate across the status-bar band. EverlyPageBackgroundModifier
        // restores the original top content inset inside each feature page.
        .ignoresSafeArea(.container)
        .fullScreenCover(isPresented: Binding(
            get: { viewModel.voiceCallTitle != nil },
            set: { if !$0 { viewModel.dismissVoiceCall() } }
        )) {
            if let title = viewModel.voiceCallTitle {
                VoiceCallView(title: title, session: viewModel.voiceCall, onClose: viewModel.dismissVoiceCall)
            }
        }
        .everlyDialog("无法完成操作", isPresented: presentedErrorBinding) {
            EverlyDialogAction("好") { viewModel.presentedError = nil }
        } message: {
            Text(viewModel.presentedError ?? AppLocalization.string("请稍后重试。"))
        }
        .task {
            viewModel.load()
            await viewModel.profileFeature.loadAvatarData()
            await viewModel.recoverPendingMediaTransactions()
        }
        .task(id: accountSession.avatarURL) { await accountSession.loadCloudAvatar() }
        .onChange(of: accountSession.cloudNickname) { _, _ in viewModel.profileDidChange() }
        .task(id: accountSession.subscriptionExpiration) {
            guard let expiration = accountSession.subscriptionExpiration else { return }
            let remaining = expiration.timeIntervalSinceNow
            guard remaining > 0 else { return }
            do {
                try await Task.sleep(for: .seconds(remaining))
                await accountSession.subscriptionDidReachExpiration()
            } catch {
                return
            }
        }
        .onChange(of: accountSession.effectiveTier) { previous, current in
            viewModel.subscriptionTierDidChange(from: previous, to: current)
        }
        .task(id: viewModel.isSidebarPresented) {
            guard viewModel.isSidebarPresented, accountSession.isAuthenticated else { return }
            await accountSession.refreshAccountData()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Resume the audio lifecycle immediately even if a cloud refresh is slow.
            viewModel.voiceCall.setApplicationActive(true)
            if accountSession.isAuthenticated {
                accountSession.syncPendingCompanionInteractions()
                await accountSession.refreshAccountData()
            }
            guard !Task.isCancelled else { return }
            await viewModel.applicationDidBecomeActive()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                viewModel.applicationDidEnterBackground()
            } else if phase == .inactive {
                viewModel.applicationDidBecomeInactive()
            }
        }
        .onDisappear {
            viewModel.dismissVoiceCall()
            viewModel.applicationDidBecomeInactive()
        }
        .onChange(of: viewModel.displaySettingsFeature.preferences.language) { _, _ in
            viewModel.reload()
        }
    }

    @ViewBuilder
    private func secondaryDestination(_ sheet: AppSheet) -> some View {
        switch sheet {
        case .newConversation:
            NewConversationSheet(
                people: viewModel.people,
                allowsGroupChat: SubscriptionFeature.groupChat.isAvailable(to: accountSession.effectiveTier),
                onOpenPlans: viewModel.openSubscriptionPlans,
                onStart: viewModel.startConversation,
                onOpenCharacters: viewModel.showCharacterLibrary
            )
        case .newMoment:
            MomentComposerSheet(
                viewModel: viewModel.momentsFeature,
                onPreparePhotos: viewModel.prepareMomentPhotos,
                onPublish: viewModel.publishMoment
            )
        case .visibleContentSearch:
            VisibleContentSearchSheet(
                viewModel: viewModel.visibleContentSearch,
                openConversation: viewModel.openSearchMessage,
                openKeepsakes: {
                    viewModel.activeSheet = nil
                    viewModel.select(.keepsakes)
                },
                loadFile: viewModel.documentFileURL,
                loadImage: viewModel.chatImageData
            )
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch viewModel.displaySettingsFeature.preferences.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var shellBackgroundPalette: EverlyBackgroundPalette {
        RootSection.primary.contains(viewModel.selectedSection) && !viewModel.isPresentingSecondaryPage
            ? .mainPage : .standard
    }

    private func drawerLayer(proxy: GeometryProxy, width: CGFloat, progress: CGFloat, topInset: CGFloat) -> some View {
        let viewport = proxy.size
        let transform = EverlyDrawerTransform(progress: progress, drawerWidth: width, viewportHeight: viewport.height)
        let pageShape = RoundedRectangle(cornerRadius: EverlyMetrics.drawerCornerRadius * progress, style: .continuous)
        let canDismiss = progress > 0.02 || isTrackingDrawerDrag || isSettlingDrawer

        return ZStack(alignment: .leading) {
            EverlyDrawerBackground(isVisible: progress > 0.02)
                .ignoresSafeArea()
                .opacity(progress)

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { closeDrawer() }
                .allowsHitTesting(canDismiss)
                .accessibilityHidden(true)

            EverlyDrawerBackplate(viewport: viewport, pageOffset: transform.pageOffset)
                .opacity(progress)

            if progress > 0.001 {
                SidebarView(
                    selectedSection: viewModel.selectedSection,
                    currentUser: viewModel.currentUser,
                    currentUserAvatarData: viewModel.currentUserAvatarData,
                    currentUserUID: accountSession.userUID,
                    accountAppearance: accountSession.visibleAppearance,
                    conversations: Array(viewModel.conversations.prefix(4)),
                    headerInset: max(22, viewport.height * 0.176 - topInset),
                    selectSection: viewModel.select,
                    openProfile: { viewModel.openPersonalArea(.profile) },
                    openSettings: { viewModel.openPersonalArea(.settings) },
                    openHelp: { viewModel.openPersonalArea(.settings, route: .about) },
                    openConversation: viewModel.openConversation,
                    newConversation: { viewModel.present(.newConversation) },
                    close: closeDrawer
                )
                .disabled(isTrackingDrawerDrag || isSettlingDrawer)
                .environment(\.everlySuppressPressFeedback, isTrackingDrawerDrag || isSettlingDrawer)
                .frame(width: width * 0.90)
                .clipped()
                .frame(maxHeight: .infinity)
                .padding(.top, topInset)
                .opacity(progress)
                .allowsHitTesting(progress > 0.001)
                .accessibilityHidden(progress <= 0.001 || isTrackingDrawerDrag || isSettlingDrawer)
            }

            // The foreground occludes the sidebar during the reveal. A shared
            // progress value lets its position and the sidebar fade reverse together.
            let isNavigationInProgress = isTrackingDrawerDrag || isSettlingDrawer || backGestureTarget != nil
            selectedFeature
                // Cancel presses already in flight and prevent new ones during the transition.
                .disabled(isNavigationInProgress)
                .environment(\.everlySuppressPressFeedback, isNavigationInProgress)
                .environment(\.everlyDrawerTransform, transform)
                .environment(\.everlyBackGestureProgress, secondaryBackProgress)
                .environment(\.everlyBackGestureWidth, proxy.size.width)
                .environment(\.everlyBackGestureTarget, backGestureTarget)
                .allowsHitTesting(progress < 0.001 && !isNavigationInProgress)
                .accessibilityHidden(progress > 0.001 || isNavigationInProgress)
                .frame(width: viewport.width, height: viewport.height)
                .background(EverlyTheme.canvas)
                .clipShape(pageShape)
                .shadow(color: EverlyTheme.pinkDeep.opacity(0.16 * progress), radius: 16, x: -4, y: 6)
                .scaleEffect(transform.pageScale, anchor: .topLeading)
                .rotationEffect(transform.pageRotation, anchor: .topLeading)
                .offset(transform.pageOffset)

            // A separate hit layer keeps its gesture out of the feature's accessibility tree.
            Color.clear
                .frame(width: viewport.width, height: viewport.height)
                .contentShape(pageShape)
                .onTapGesture { closeDrawer() }
                .scaleEffect(transform.pageScale, anchor: .topLeading)
                .rotationEffect(transform.pageRotation, anchor: .topLeading)
                .offset(transform.pageOffset)
                .allowsHitTesting(canDismiss)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            if progress > 0.001, accountSession.isAuthenticated, let balance = accountSession.accountState?.credits.available {
                sidebarBalance(balance)
                    .padding(.top, topInset + 8)
                    .padding(.trailing, EverlyMetrics.pagePadding)
                    .opacity(progress)
                    .allowsHitTesting(false)
                    .accessibilityHidden(!viewModel.isSidebarPresented || isTrackingDrawerDrag || isSettlingDrawer)
            }
        }
    }

    private func sidebarBalance(_ balance: Int64) -> some View {
        Label {
            Text(AppLocalization.format("sidebar_credit_balance_format", balance.formatted()))
                .font(.footnote.weight(.semibold).monospacedDigit())
        } icon: {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(EverlyTheme.textSecondary)
                .accessibilityHidden(true)
        }
        .foregroundStyle(EverlyTheme.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(EverlyTheme.canvas, in: Capsule())
        .overlay { Capsule().strokeBorder(EverlyTheme.border.opacity(0.55), lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("navigation.sidebarCredits")
    }

    @ViewBuilder
    private var selectedFeature: some View {
        ZStack {
            featureContent
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: viewModel.selectedSection)
    }

    @ViewBuilder
    private var featureContent: some View {
        switch viewModel.selectedSection {
        case .messages:
            MessagesFeatureView(
                viewModel: viewModel, tier: accountSession.effectiveTier,
                userAvatarFrame: accountSession.visibleAppearance.avatarFrame
            )
        case .relationships:
            RelationshipsFeatureView(viewModel: viewModel, isCharacterLibrary: false, tier: accountSession.effectiveTier)
        case .characters:
            RelationshipsFeatureView(viewModel: viewModel, isCharacterLibrary: true, tier: accountSession.effectiveTier)
        case .moments:
            MomentsFeatureView(viewModel: viewModel, accountAppearance: accountSession.visibleAppearance)
        case .keepsakes:
            KeepsakesFeatureView(viewModel: viewModel)
        case .profile, .settings:
            ProfileFeatureView(viewModel: viewModel, account: accountSession, accountAppearance: accountSession.visibleAppearance)
        }
    }

    private func handleRootPan(
        _ route: EverlySecondaryPageHostPanRoute, _ state: UIGestureRecognizer.State,
        _ translation: CGFloat, _ velocity: CGFloat, _ containerWidth: CGFloat
    ) {
        switch route {
        case .back:
            handleRootBackPan(state, translation, velocity, containerWidth)
        case .drawer:
            let drawerWidth = min(containerWidth * EverlyMetrics.sidebarWidthRatio, EverlyMetrics.sidebarMaximumWidth)
            switch state {
            case .began:
                drawerInteractionID &+= 1
                isTrackingDrawerDrag = true
                isSettlingDrawer = false
                dragStartProgress = visualProgress
            case .changed:
                guard isTrackingDrawerDrag else { return }
                visualProgress = AppShellGesturePolicy.drawerProgress(
                    startProgress: dragStartProgress, translation: translation, drawerWidth: drawerWidth
                )
            case .ended:
                guard isTrackingDrawerDrag else { return }
                let shouldOpen = AppShellGesturePolicy.shouldPresentDrawer(
                    startProgress: dragStartProgress,
                    predictedEndTranslation: translation + velocity * 0.15,
                    drawerWidth: drawerWidth
                )
                settleDrawer(isPresented: shouldOpen, interactionID: drawerInteractionID)
            case .cancelled, .failed:
                if isTrackingDrawerDrag {
                    settleDrawer(isPresented: viewModel.isSidebarPresented, interactionID: drawerInteractionID)
                }
            default:
                break
            }
        }
    }

    private func handleRootBackPan(
        _ state: UIGestureRecognizer.State, _ translation: CGFloat, _ velocity: CGFloat, _ containerWidth: CGFloat
    ) {
        switch state {
        case .began:
            guard backGestureTarget == nil else { return }
            backGestureTarget = currentBackGestureTarget
        case .changed:
            guard backGestureTarget != nil else { return }
            secondaryBackProgress = min(1, max(0, translation / max(1, containerWidth)))
        case .ended:
            guard backGestureTarget != nil else { return }
            if AppShellGesturePolicy.shouldNavigateBack(
                translation: translation,
                predictedEndTranslation: translation + velocity * 0.15,
                containerWidth: containerWidth
            ) {
                settleCompletedBackGesture()
            } else {
                settleCancelledBackGesture()
            }
        case .cancelled, .failed:
            if backGestureTarget != nil { settleCancelledBackGesture() }
        default:
            break
        }
    }

    private func settleDrawer(isPresented: Bool, interactionID: Int? = nil) {
        let currentInteractionID: Int
        if let interactionID {
            currentInteractionID = interactionID
        } else {
            drawerInteractionID &+= 1
            currentInteractionID = drawerInteractionID
            isTrackingDrawerDrag = true
        }
        isSettlingDrawer = true

        withAnimation(
            reduceMotion ? nil : EverlyKitMotion.drawer,
            completionCriteria: .logicallyComplete
        ) {
            visualProgress = isPresented ? 1 : 0
            viewModel.isSidebarPresented = isPresented
        } completion: {
            guard drawerInteractionID == currentInteractionID else { return }
            isTrackingDrawerDrag = false
            isSettlingDrawer = false
        }
    }

    private func animateDrawerVisibility(isPresented: Bool) {
        drawerInteractionID &+= 1
        let currentInteractionID = drawerInteractionID
        isTrackingDrawerDrag = true
        isSettlingDrawer = true

        withAnimation(
            reduceMotion ? nil : EverlyKitMotion.drawer,
            completionCriteria: .logicallyComplete
        ) {
            visualProgress = isPresented ? 1 : 0
        } completion: {
            guard drawerInteractionID == currentInteractionID else { return }
            isTrackingDrawerDrag = false
            isSettlingDrawer = false
        }
    }

    private func settleCancelledBackGesture() {
        withAnimation(
            reduceMotion ? nil : EverlyKitMotion.value,
            completionCriteria: .logicallyComplete
        ) {
            secondaryBackProgress = 0
        } completion: {
            backGestureTarget = nil
        }
    }

    private func settleCompletedBackGesture() {
        // Commit the route and reset the offset together. Keep the incoming
        // page locked until the transition settles.
        withAnimation(
            reduceMotion ? nil : EverlyKitMotion.page,
            completionCriteria: .logicallyComplete
        ) {
            secondaryBackProgress = 0
            viewModel.navigateBackFromCurrentSection(animated: false)
        } completion: {
            backGestureTarget = nil
        }
    }

    private var currentBackGestureTarget: EverlyBackGestureTarget {
        if viewModel.selectedSection == .profile || viewModel.selectedSection == .settings,
           viewModel.profilePath.last == .modelServices,
           viewModel.modelServicesFeature.selectedCapability != nil {
            return .modelServiceEditor
        }
        return .secondaryPage
    }

    private func closeDrawer() {
        settleDrawer(isPresented: false)
    }

    private var presentedErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.presentedError != nil },
            set: { isPresented in
                if !isPresented { viewModel.presentedError = nil }
            }
        )
    }
}

/// Recognizes edge swipes at the window so a page's scroll view cannot hide
/// the swipe target. The view itself never intercepts taps.
struct LeadingEdgeBackCapture: UIViewRepresentable {
    let isEnabled: Bool
    let allowsFullWidth: Bool
    let onPan: (UIGestureRecognizer.State, CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, allowsFullWidth: allowsFullWidth, onPan: onPan)
    }

    func makeUIView(context: Context) -> Attachment {
        let attachment = Attachment()
        attachment.isUserInteractionEnabled = false
        attachment.coordinator = context.coordinator
        return attachment
    }

    func updateUIView(_ view: Attachment, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.allowsFullWidth = allowsFullWidth
        context.coordinator.onPan = onPan
    }

    static func dismantleUIView(_ view: Attachment, coordinator: Coordinator) {
        coordinator.attach(to: nil)
    }

    final class Attachment: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var allowsFullWidth: Bool
        var onPan: (UIGestureRecognizer.State, CGFloat, CGFloat) -> Void
        private var startX: CGFloat = 0
        private weak var window: UIWindow?
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            recognizer.cancelsTouchesInView = true
            return recognizer
        }()

        init(isEnabled: Bool, allowsFullWidth: Bool, onPan: @escaping (UIGestureRecognizer.State, CGFloat, CGFloat) -> Void) {
            self.isEnabled = isEnabled
            self.allowsFullWidth = allowsFullWidth
            self.onPan = onPan
        }

        func attach(to window: UIWindow?) {
            guard self.window !== window else { return }
            self.window?.removeGestureRecognizer(pan)
            self.window = window
            window?.addGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, let window, window.rootViewController?.presentedViewController == nil else { return false }
            startX = touch.location(in: window).x
            return allowsFullWidth || AppShellGesturePolicy.isInBackGestureEdge(startX)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: window)
            guard isEnabled, abs(velocity.x) > abs(velocity.y) else { return false }
            return allowsFullWidth || AppShellGesturePolicy.canBeginBackGesture(startX: startX, translation: velocity.x)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Page gestures wait for the edge pan to reject the touch.
            // A tap or a vertical drag can then continue as usual.
            guard isEnabled, let window, let otherView = otherGestureRecognizer.view else { return false }
            return otherView !== window && otherView.isDescendant(of: window)
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            let translation = pan.location(in: window).x - startX
            onPan(pan.state, translation, pan.velocity(in: window).x)
        }
    }
}
