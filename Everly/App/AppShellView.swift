import SwiftUI

/// Hosts the feature page and EverlyAI's hand-built sliding drawer. The page
/// stays mounted during the reveal so its background can receive the inverse
/// transform and the artwork never jumps between coordinate spaces.
struct AppShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var systemLocale
    @Bindable var viewModel: AppShellViewModel
    @State private var visualProgress: CGFloat = 0
    @State private var dragStartProgress: CGFloat = 0
    @State private var isTrackingDrawerDrag = false
    @State private var isSettlingDrawer = false
    @State private var drawerInteractionID = 0
    @State private var leadingEdgeGestureMode: LeadingEdgeGestureMode?
    @State private var secondaryBackProgress: CGFloat = 0
    @State private var backGestureTarget: EverlyBackGestureTarget?

    var body: some View {
        GeometryReader { proxy in
            // Capture the real window safe area before ignoresSafeArea makes
            // the GeometryReader full-screen (its safeAreaInsets become zero).
            let topInset = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first?.safeAreaInsets.top ?? 59
            let drawerWidth = min(proxy.size.width * EverlyMetrics.sidebarWidthRatio, EverlyMetrics.sidebarMaximumWidth)

            ZStack(alignment: .leading) {
                // This copy covers the safe-area edges that the transformed
                // page cannot own, including the Home Indicator region.
                EverlyBackground()
                    .ignoresSafeArea()

                // Keep one page container mounted while routes change. The
                // drawer gesture is disabled by its own guard on secondary
                // pages, so changing route cannot insert/remove this layer
                // and trigger SwiftUI's default opacity transition.
                drawerLayer(proxy: proxy, width: drawerWidth, progress: visualProgress, topInset: topInset)
                    .environment(\.everlyPageTopInset, topInset)
                    // The gesture is simultaneous so a vertical drag remains
                    // available to feature ScrollViews. The gesture handler
                    // still accepts only horizontal translations, preserving
                    // the drawer's full-screen horizontal behavior.
                    .simultaneousGesture(
                        drawerPresentationGesture(
                            drawerWidth: drawerWidth,
                            containerWidth: proxy.size.width
                        ),
                        including: .all
                    )

                if viewModel.isPresentingSecondaryPage {
                    leadingEdgeBackGestureLayer(containerWidth: proxy.size.width)
                        .zIndex(4)
                }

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
        .sheet(item: $viewModel.activeSheet) { sheet in
            switch sheet {
            case .newConversation:
                NewConversationSheet(
                    people: viewModel.people,
                    onStart: viewModel.startConversation,
                    onOpenCharacters: viewModel.showCharacterLibrary
                )
            case .newMoment:
                MomentComposerSheet(
                    isPublishing: viewModel.momentsFeature.isPublishing,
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
            case .cloudLogin:
                CloudLoginView(
                    store: viewModel.accountSession,
                    onFinished: viewModel.cloudLoginDidFinish
                )
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { viewModel.voiceCallTitle != nil },
            set: { if !$0 { viewModel.dismissVoiceCall() } }
        )) {
            if let title = viewModel.voiceCallTitle {
                VoiceCallView(title: title, session: viewModel.voiceCall, onClose: viewModel.dismissVoiceCall)
            }
        }
        .alert("无法完成操作", isPresented: presentedErrorBinding) {
            Button("好") { viewModel.presentedError = nil }
        } message: {
            Text(viewModel.presentedError ?? AppLocalization.string("请稍后重试。"))
        }
        .task {
            viewModel.load()
            await viewModel.profileFeature.loadAvatarData()
            await viewModel.recoverPendingMediaTransactions()
            if scenePhase == .active && !Task.isCancelled {
                await viewModel.applicationDidBecomeActive()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    guard scenePhase == .active, !Task.isCancelled else { return }
                    await viewModel.applicationDidBecomeActive()
                }
            } else if phase == .background {
                viewModel.applicationDidEnterBackground()
            } else {
                viewModel.applicationDidBecomeInactive()
            }
        }
        .onDisappear {
            viewModel.dismissVoiceCall()
            viewModel.applicationDidBecomeInactive()
        }
        .environment(\.locale, viewModel.displaySettingsFeature.preferences.language.locale ?? systemLocale)
        .preferredColorScheme(preferredColorScheme)
        .onChange(of: viewModel.displaySettingsFeature.preferences.language) { _, _ in
            viewModel.reload()
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch viewModel.displaySettingsFeature.preferences.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private func drawerLayer(proxy: GeometryProxy, width: CGFloat, progress: CGFloat, topInset: CGFloat) -> some View {
        let transform = EverlyDrawerTransform(progress: progress, drawerWidth: width)

        return ZStack(alignment: .leading) {
            EverlyDrawerBackground()
                .ignoresSafeArea()
                .opacity(progress)

            // Explicit geometry instead of safe-area modifiers: the shell's
            // GeometryReader starts below the status bar, so this sheet is
            // one topInset taller and its bottom aligned to the screen. The
            // feature content is then bottom-aligned back to its original
            // safe-area height, leaving the title bar exactly where it was.
            // Rotation, scaling and clipping therefore cover the entire
            // physical screen, including the status-bar band.
            selectedFeature
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipShape(RoundedRectangle(cornerRadius: EverlyMetrics.drawerCornerRadius * progress, style: .continuous))
                .shadow(color: EverlyTheme.pinkDeep.opacity(0.18 * progress), radius: 18, x: -6, y: 8)
                .overlay {
                    Color.black.opacity(0.025 * progress)
                        .clipShape(RoundedRectangle(cornerRadius: EverlyMetrics.drawerCornerRadius * progress, style: .continuous))
                }
                // The page scales down and rotates around its leading (left)
                // edge while sliding right by the drawer width, matching the
                // Everly_old reveal. The artwork layer underneath applies the
                // inverse transform so the decorative strokes stay stable.
                .scaleEffect(transform.pageScale, anchor: .leading)
                .rotationEffect(transform.pageRotation, anchor: .leading)
                .offset(x: transform.pageOffset)
                .environment(\.everlyDrawerTransform, transform)
                .environment(\.everlyBackGestureProgress, secondaryBackProgress)
                .environment(\.everlyBackGestureWidth, proxy.size.width)
                .environment(\.everlyBackGestureTarget, backGestureTarget)
                .allowsHitTesting(progress < 0.001 && !isTrackingDrawerDrag)
                .accessibilityHidden(progress > 0.001)
                .zIndex(1)

            Color.clear
                // The transformed page can extend beyond the nominal drawer
                // boundary, so the dismissal hit target covers the whole
                // screen and lets the sidebar remain the topmost interactive layer.
                // It also stays active through the whole settle animation: without
                // this, touch-up during a closing drag can reach the page beneath.
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .allowsHitTesting(progress > 0.02 || isTrackingDrawerDrag || isSettlingDrawer)
                .accessibilityHidden(true)
                .zIndex(2)
                .onTapGesture { closeDrawer() }

            SidebarView(
                selectedSection: viewModel.selectedSection,
                currentUser: viewModel.currentUser,
                currentUserAvatarData: viewModel.profileFeature.avatarData,
                conversations: Array(viewModel.conversations.prefix(4)),
                selectSection: viewModel.select,
                openProfile: { viewModel.openPersonalArea(.profile) },
                openSettings: { viewModel.openPersonalArea(.settings) },
                openHelp: { viewModel.openPersonalArea(.settings, route: .about) },
                openConversation: viewModel.openConversation,
                newConversation: { viewModel.present(.newConversation) },
                close: closeDrawer,
                suppressTouches: isTrackingDrawerDrag || isSettlingDrawer
            )
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .padding(.top, topInset)
            .opacity(progress)
            .offset(x: EverlyMetrics.drawerContentEntranceOffset * (1 - progress))
            .allowsHitTesting(progress > 0.001 && !isTrackingDrawerDrag)
            .accessibilityHidden(progress <= 0.001)
            .zIndex(3)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var selectedFeature: some View {
        featureContent
            // A horizontal drawer drag can begin on top of a row or sidebar button.
            // Keep the covered page inert from drag start through the settle
            // animation so the gesture cannot be delivered as a tap.
            .disabled(isTrackingDrawerDrag || isSettlingDrawer)
    }

    @ViewBuilder
    private var featureContent: some View {
        switch viewModel.selectedSection {
        case .messages:
            MessagesFeatureView(viewModel: viewModel)
        case .relationships:
            RelationshipsFeatureView(viewModel: viewModel, isCharacterLibrary: false)
        case .characters:
            RelationshipsFeatureView(viewModel: viewModel, isCharacterLibrary: true)
        case .moments:
            MomentsFeatureView(viewModel: viewModel)
        case .keepsakes:
            KeepsakesFeatureView(viewModel: viewModel)
        case .profile, .settings:
            ProfileFeatureView(viewModel: viewModel)
        }
    }

    private func drawerPresentationGesture(drawerWidth: CGFloat, containerWidth: CGFloat) -> some Gesture {
        // A small activation distance: with the default 20pt the drawer
        // progress jumps straight to several percent once a slow drag
        // activates, which reads as a skipped frame. Vertical drags stay
        // with the feature ScrollViews via the horizontal-distance guard.
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                let horizontalDistance = abs(value.translation.width)
                let verticalDistance = abs(value.translation.height)
                guard horizontalDistance > verticalDistance else { return }

                // On a secondary page the same simultaneous delivery drives
                // the edge-back gesture: swipes that start on scrollable
                // page content (for example the chat timeline) still navigate
                // back, while vertical drags keep scrolling the page. The
                // leading-edge capture layer only covers the outermost strip,
                // so the two channels never handle the same touch twice.
                if viewModel.isPresentingSecondaryPage,
                   !viewModel.isSidebarPresented {
                    guard AppShellGesturePolicy.canBeginBackGesture(
                        startX: value.startLocation.x,
                        translation: value.translation.width
                    ) else { return }
                    if leadingEdgeGestureMode == nil {
                        leadingEdgeGestureMode = .back
                    }
                    if backGestureTarget == nil {
                        backGestureTarget = currentBackGestureTarget
                    }
                    secondaryBackProgress = min(
                        1,
                        max(0, value.translation.width / max(1, containerWidth))
                    )
                    return
                }

                guard !viewModel.isPresentingSecondaryPage else { return }

                if !isTrackingDrawerDrag || isSettlingDrawer {
                    drawerInteractionID &+= 1
                    isTrackingDrawerDrag = true
                    isSettlingDrawer = false
                    dragStartProgress = visualProgress
                }

                visualProgress = AppShellGesturePolicy.drawerProgress(
                    startProgress: dragStartProgress,
                    translation: value.translation.width,
                    drawerWidth: drawerWidth
                )
            }
            .onEnded { value in
                if leadingEdgeGestureMode == .back,
                   viewModel.isPresentingSecondaryPage {
                    defer { clearLeadingEdgeGestureAfterHandoff() }
                    guard AppShellGesturePolicy.shouldNavigateBack(
                          translation: value.translation.width,
                          predictedEndTranslation: value.predictedEndTranslation.width,
                          containerWidth: containerWidth
                    ),
                    AppShellGesturePolicy.canBeginBackGesture(
                          startX: value.startLocation.x,
                          translation: value.translation.width
                    ) else {
                        settleCancelledBackGesture()
                        return
                    }
                    settleCompletedBackGesture()
                    return
                }

                guard isTrackingDrawerDrag else { return }
                let shouldOpen = AppShellGesturePolicy.shouldPresentDrawer(
                    startProgress: dragStartProgress,
                    predictedEndTranslation: value.predictedEndTranslation.width,
                    drawerWidth: drawerWidth
                )
                settleDrawer(isPresented: shouldOpen, interactionID: drawerInteractionID)
            }
    }

    private func leadingEdgeBackGestureLayer(containerWidth: CGFloat) -> some View {
        Color.clear
            .frame(width: AppShellGesturePolicy.backGestureCaptureWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .highPriorityGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { value in
                        let horizontalDistance = abs(value.translation.width)
                        let verticalDistance = abs(value.translation.height)
                        guard horizontalDistance > verticalDistance,
                              AppShellGesturePolicy.canBeginBackGesture(
                                  startX: value.startLocation.x,
                                  translation: value.translation.width
                              ) else { return }

                        if leadingEdgeGestureMode == nil {
                            leadingEdgeGestureMode = .back
                        }
                        if backGestureTarget == nil {
                            backGestureTarget = currentBackGestureTarget
                        }
                        secondaryBackProgress = min(
                            1,
                            max(0, value.translation.width / max(1, containerWidth))
                        )
                    }
                    .onEnded { value in
                        let completedMode = leadingEdgeGestureMode
                        switch completedMode {
                        case .back:
                            defer { clearLeadingEdgeGestureAfterHandoff() }
                            guard AppShellGesturePolicy.shouldNavigateBack(
                                  translation: value.translation.width,
                                  predictedEndTranslation: value.predictedEndTranslation.width,
                                  containerWidth: containerWidth
                            ),
                            AppShellGesturePolicy.canBeginBackGesture(
                                  startX: value.startLocation.x,
                                  translation: value.translation.width
                            ) else {
                                settleCancelledBackGesture()
                                return
                            }
                            settleCompletedBackGesture()
                        case nil:
                            leadingEdgeGestureMode = nil
                            break
                        }
                    }
            )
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
            .easeOut(duration: EverlyMetrics.drawerAnimationDuration),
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
            .easeOut(duration: EverlyMetrics.drawerAnimationDuration),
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
            .easeOut(duration: 0.16),
            completionCriteria: .logicallyComplete
        ) {
            secondaryBackProgress = 0
        } completion: {
            backGestureTarget = nil
        }
    }

    private func settleCompletedBackGesture() {
        // Keep the route mounted until the explicit offset animation has
        // reached the edge. Removing it on a timer can cut off the final
        // presentation frames when the main thread is busy.
        withAnimation(
            .easeInOut(duration: EverlyMetrics.secondaryPageAnimationDuration),
            completionCriteria: .logicallyComplete
        ) {
            secondaryBackProgress = 1
        } completion: {
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                viewModel.navigateBackFromCurrentSection(animated: false)
            }

            // Reset on the next run-loop turn, after the outgoing route has
            // left the tree, so its completed position cannot fold back.
            DispatchQueue.main.async {
                var resetTransaction = Transaction()
                resetTransaction.animation = nil
                withTransaction(resetTransaction) {
                    secondaryBackProgress = 0
                    backGestureTarget = nil
                }
            }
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

    private func clearLeadingEdgeGestureAfterHandoff() {
        DispatchQueue.main.asyncAfter(
            deadline: .now() + AppShellGesturePolicy.gestureHandoffDuration
        ) {
            leadingEdgeGestureMode = nil
        }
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

private enum LeadingEdgeGestureMode: Equatable {
    case back
}
