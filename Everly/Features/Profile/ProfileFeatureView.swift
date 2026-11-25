import EverlyKit
import SwiftUI

struct ProfileFeatureView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: AppShellViewModel
    @ObservedObject var account: AccountSessionStore
    let accountAppearance: AccountAppearance
    @Environment(\.everlyBackGestureProgress) private var backProgress
    @Environment(\.everlyBackGestureWidth) private var backWidth
    @Environment(\.everlyBackGestureTarget) private var backGestureTarget

    @State private var showsExchange = false
    @State private var pullDistance: CGFloat = 0
    @State private var pullRefresh: Task<Void, Never>?
    private let refreshThreshold: CGFloat = 64

    var body: some View {
        ZStack {
            profileRoot
                .id("profile-root")
                .offset(x: rootOffset)
                .allowsHitTesting(viewModel.profilePath.isEmpty)
                .accessibilityHidden(!viewModel.profilePath.isEmpty)
                .zIndex(0)

            let top = viewModel.profilePath.indices.last
            ForEach(Array(viewModel.profilePath.enumerated()), id: \.offset) { index, route in
                profileDestination(route)
                    .id(route)
                    .offset(x: index == top ? destinationOffset : underlayOffset)
                    .allowsHitTesting(index == top)
                    .accessibilityHidden(index != top)
                    .transition(reduceMotion ? .identity : EverlyNavigationTransition.secondaryPage)
                    .zIndex(Double(index + 1))
            }
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: viewModel.profilePath)
        .everlyFadingDialog("兑换积分", isPresented: $showsExchange) {
            PeachExchangeControls(account: account, close: { showsExchange = false }, openStore: {
                showsExchange = false
                viewModel.openProfileRoute(.peachCoinStore)
            })
        }
        .task(id: viewModel.profileFeature.profile.avatarPath) {
            await viewModel.profileFeature.loadAvatarData()
        }
    }

    private var outerBackProgress: CGFloat {
        backGestureTarget == .modelServiceEditor ? 0 : backProgress
    }

    private var rootOffset: CGFloat {
        if outerBackProgress > 0 {
            return -EverlyNavigationTransition.parallaxDistance * (1 - outerBackProgress)
        }
        return viewModel.profilePath.isEmpty ? 0 : -EverlyNavigationTransition.parallaxDistance
    }

    private var underlayOffset: CGFloat {
        -EverlyNavigationTransition.parallaxDistance * (1 - outerBackProgress)
    }

    private var destinationOffset: CGFloat {
        outerBackProgress > 0 ? outerBackProgress * backWidth : 0
    }

    private var profileRoot: some View {
        EverlyScreen(title: viewModel.selectedSection == .settings ? "设置" : "我的", openSidebar: viewModel.presentSidebar) {
            ScrollView {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    if viewModel.selectedSection == .settings {
                        settingsGroup(title: "陪伴与服务", items: serviceItems)
                        settingsGroup(title: "久伴与数据", items: dataItems)
                    } else {
                        resources
                        VStack(spacing: 14) {
                            profileHeader
                            membershipCard
                            shortcuts
                        }
                        .padding(14)
                        .everlySurface(tint: EverlyTheme.roseSoft, radius: 24)
                        personalMenu
                    }
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, -geometry.contentOffset.y - geometry.contentInsets.top)
            } action: { _, distance in
                pullDistance = distance
            }
            .onScrollPhaseChange { previous, phase, context in
                guard previous == .interacting, phase != .interacting,
                      -context.geometry.contentOffset.y - context.geometry.contentInsets.top >= refreshThreshold else { return }
                startPullRefresh()
            }
            .overlay(alignment: .top) {
                if viewModel.selectedSection == .profile, account.isAuthenticated,
                   pullRefresh != nil || pullDistance > 14 {
                    EverlyProgressView()
                        .padding(8)
                        .background(EverlyTheme.surface, in: Capsule())
                        .padding(.top, 4)
                        .opacity(pullRefresh != nil ? 1 : min(1, pullDistance / refreshThreshold))
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("profile.pullRefresh")
                }
            }
            .accessibilityAction(named: Text("刷新")) { startPullRefresh() }
            .onDisappear {
                pullRefresh?.cancel()
                pullRefresh = nil
            }
            .task(id: viewModel.selectedSection) { await refreshPersonalPage() }
        }
    }

    @ViewBuilder
    private func profileDestination(_ route: ProfileRoute) -> some View {
        switch route {
        case .peachCoinStore:
            CloudAccountView(store: account, section: .store, onBack: { viewModel.popProfileRoute() })
        case .achievements, .announcements:
            ProfileRewardsAndAnnouncementsView(
                isAnnouncements: route == .announcements, account: account,
                onBack: { viewModel.popProfileRoute() }
            )
        case .settingsIndex:
            SettingsPage(title: "设置", onBack: { viewModel.popProfileRoute() }) {
                settingsGroup(title: "陪伴与服务", items: serviceItems)
                settingsGroup(title: "久伴与数据", items: dataItems)
            }
        case .companionAlarms:
            CompanionAlarmView(
                model: viewModel.companionAlarms, people: viewModel.people,
                onBack: { viewModel.popProfileRoute() }
            )
        default:
            SettingsDestinationView(
                route: route,
                modelServicesViewModel: viewModel.modelServicesFeature,
                profileViewModel: viewModel.profileFeature,
                displayViewModel: viewModel.displaySettingsFeature,
                automationViewModel: viewModel.automationSettingsFeature,
                lifeDataViewModel: viewModel.lifeDataSettingsFeature,
                localDataViewModel: viewModel.localDataSettingsFeature,
                localIssuesViewModel: viewModel.localIssuesFeature,
                backupExportViewModel: viewModel.backupExportFeature,
                backupRestoreViewModel: viewModel.backupRestoreFeature,
                accountSession: viewModel.accountSession,
                beforeRestore: viewModel.prepareForBackupRestore,
                onRestored: viewModel.backupDidRestore,
                onClearLocalData: viewModel.clearLocalData,
                onDeleteModelConfigurations: viewModel.deleteAllModelConfigurations,
                onProfileSaved: viewModel.profileDidChange,
                onBack: {
                    guard viewModel.profilePath.last == route else { return }
                    viewModel.popProfileRoute()
                }
            )
        }
    }

    private func startPullRefresh() {
        guard pullRefresh == nil, viewModel.selectedSection == .profile, account.isAuthenticated else { return }
        pullRefresh = Task {
            await refreshPersonalPage()
            if !Task.isCancelled { pullRefresh = nil }
        }
    }

    private func refreshPersonalPage() async {
        guard viewModel.selectedSection == .profile, account.isAuthenticated else { return }
        account.syncPendingCompanionInteractions()
        async let accountData: Void = account.refreshAccountData()
        do {
            async let progress: Void = account.updateProfileProgress()
            async let announcements: Void = account.loadAnnouncements()
            _ = try await (progress, announcements)
        } catch is CancellationError {
            return
        } catch {
            SafeLogger(category: "Profile").error("Profile data could not refresh.")
        }
        await accountData
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button { viewModel.openProfileRoute(.cloudAccount) } label: {
                    UserAvatarView(
                        data: viewModel.currentUserAvatarData,
                        shortName: viewModel.currentUser.shortName,
                        size: 64, avatarFrame: accountAppearance.avatarFrame
                    )
                }
                .accessibilityLabel("云端账户")
                .accessibilityIdentifier("profile.cloudAccount")
                VStack(alignment: .leading, spacing: 5) {
                    Text(viewModel.currentUser.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(accountAppearance.goldNickname ? EverlyKitTheme.goldThread : EverlyTheme.textPrimary)
                    Text(profileSubtitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(EverlyTheme.rose)
                    Text(viewModel.currentUser.status)
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let progress = account.profileProgress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(progress.levelXP), total: Double(progress.nextLevelXP))
                        .tint(EverlyTheme.rose)
                        .accessibilityLabel(Text("升级进度"))
                    Text("Lv. \(progress.level) · \(progress.levelXP)/\(progress.nextLevelXP) XP")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
            }
        }
    }

    private var resources: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            resource(account.availableCredits.formatted(), title: "积分", artwork: .credits, route: .creditStatement)
            resource(account.peachCoinBalance.formatted(), title: "桃心币余额", artwork: .peachCoin, route: .cloudAccount)
                .accessibilityIdentifier("profile.peachBalance")
            resource(account.effectiveTier.displayName, title: "会员", artwork: AccountArtwork(tier: account.effectiveTier), route: .subscriptionPlans)
        }
    }

    private func resource(_ value: String, title: LocalizedStringKey, artwork: AccountArtwork?, route: ProfileRoute) -> some View {
        VStack(spacing: 4) {
            artwork?.icon(size: 26).allowsHitTesting(false)
            Text(title).font(.caption).foregroundStyle(EverlyTheme.textSecondary)
                .allowsHitTesting(false).accessibilityHidden(true)
            HStack(spacing: 2) {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsHitTesting(false).accessibilityHidden(true)
                if route == .creditStatement, viewModel.profilePath.isEmpty {
                    Button { showsExchange = true } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.body.weight(.medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(EverlyTheme.textPrimary, EverlyTheme.roseSoft)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle().inset(by: -8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("兑换积分")
                    .accessibilityIdentifier("peach.exchange.open")
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background {
            Button { viewModel.openProfileRoute(route) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: value))
        }
        .everlySurface(radius: 18)
    }

    private var membershipCard: some View {
        let subscribed = account.accountState?.subscription.isActive == true
        let benefits = SubscriptionFeature.allCases.filter { $0.minimumTier == account.effectiveTier }
            .prefix(3).map(\.title).joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            Label("Everly 会员", systemImage: "crown")
                .font(.caption.weight(.semibold))
                .foregroundStyle(EverlyKitTheme.goldThread)
            Text(subscribed ? account.effectiveTier.displayName : AppLocalization.string("解锁更多陪伴权益"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(subscribed ? benefits : AppLocalization.string("伴侣通话、专属装饰与每日积分"))
                .font(.footnote)
                .foregroundStyle(EverlyTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            EverlyButton(role: .prominent, action: { viewModel.openProfileRoute(.subscriptionPlans) }) {
                Text(LocalizedStringKey(subscribed ? "管理订阅" : "开通会员"))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .everlySurface(tint: EverlyTheme.roseSoft, radius: 18)
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(EverlyKitTheme.goldThread.opacity(0.55)) }
        .overlay(alignment: .topTrailing) {
            SatinRibbon().frame(width: 54, height: 33).padding(6)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var shortcuts: some View {
        HStack(alignment: .top, spacing: 8) {
            shortcut("资料", icon: "person.text.rectangle", identifier: "profile.personalProfile") {
                viewModel.openProfileRoute(.personalProfile)
            }
            shortcut("成就", icon: "rosette", identifier: "profile.achievements") {
                viewModel.openProfileRoute(.achievements)
            }
            shortcut("珍藏", icon: "bookmark", identifier: "profile.keepsakes") {
                viewModel.select(.keepsakes)
            }
        }
    }

    private func shortcut(_ title: LocalizedStringKey, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(EverlyTheme.rose)
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(EverlyTheme.textPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .everlySurface(radius: 14)
        }
        .accessibilityIdentifier(identifier)
    }

    private var personalMenu: some View {
        VStack(spacing: 1) {
            menuRow("邮件与公告", icon: "envelope", unread: account.announcements.filter { !$0.isRead }.count,
                    identifier: "profile.announcements") { viewModel.openProfileRoute(.announcements) }
            menuRow("闹钟", icon: "alarm", identifier: "profile.companionAlarms") { viewModel.openProfileRoute(.companionAlarms) }
            menuRow("积分明细", icon: "list.bullet.rectangle", identifier: "profile.creditStatement") { viewModel.openProfileRoute(.creditStatement) }
            menuRow("自主活动与免打扰", icon: "bell.slash", identifier: "profile.notifications") { viewModel.openProfileRoute(.notifications) }
            menuRow("设置", icon: "gearshape", identifier: "profile.settings") { viewModel.openProfileRoute(.settingsIndex) }
        }
        .everlySurface(radius: 18)
    }

    private func menuRow(_ title: LocalizedStringKey, icon: String, unread: Int = 0,
                         identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon).foregroundStyle(EverlyTheme.rose).frame(width: 22)
                Text(title).foregroundStyle(EverlyTheme.textPrimary)
                Spacer(minLength: 8)
                if unread > 0 {
                    Text(unread.formatted()).font(.caption.weight(.semibold))
                        .padding(6).background(EverlyTheme.roseSoft, in: Capsule())
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(EverlyTheme.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 49)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(identifier)
    }

    private var profileSubtitle: String {
        AppLocalization.format(
            "profile_pace_format",
            UserRelationshipPace.resolved(
                from: viewModel.profileFeature.profile.relationshipPace
            ).localizedTitle
        )
    }

    private func settingsGroup(title: String, items: [ProfileSettingItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EverlySectionHeader(title: title)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.route) { index, item in
                    EverlyPressable(action: {
                        viewModel.openProfileRoute(item.route)
                    }) {
                        HStack(spacing: 12) {
                            Image(systemName: item.icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(item.tint)
                                .frame(width: 34, height: 34)
                                .background(item.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(item.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(EverlyTheme.textPrimary)
                                Text(LocalizedStringKey(item.detail))
                                    .font(.caption)
                                    .foregroundStyle(EverlyTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(EverlyTheme.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 58)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("profile.\(item.route.rawValue)")

                    if index < items.count - 1 {
                        EverlyDivider(inset: 58)
                    }
                }
            }
            .everlySurface()
        }
    }

    private var serviceItems: [ProfileSettingItem] {
        [
            ProfileSettingItem(route: .modelServices, title: "模型服务", detail: "管理对话与多媒体模型", icon: "cpu", tint: EverlyTheme.blue),
            ProfileSettingItem(route: .notifications, title: "自主活动与免打扰", detail: "管理自动联系、动态和活动时段", icon: "bell.slash.fill", tint: EverlyTheme.violet),
            ProfileSettingItem(route: .media, title: "语音与媒体", detail: "转写、播放与缓存", icon: "waveform", tint: EverlyTheme.mint),
            ProfileSettingItem(route: .permissions, title: "权限与生活数据", detail: "位置、天气、日历与健康", icon: "hand.raised.fill", tint: EverlyTheme.amber)
        ]
    }

    private var dataItems: [ProfileSettingItem] {
        [
            ProfileSettingItem(route: .display, title: "外观与语言", detail: "主题、聊天字号、背景与界面语言", icon: "paintbrush", tint: EverlyTheme.violet),
            ProfileSettingItem(route: .localData, title: "本地数据", detail: "查看或清理本机内容", icon: "externaldrive.fill", tint: EverlyTheme.blue),
            ProfileSettingItem(route: .about, title: "帮助与反馈", detail: "EverlyAI · 久伴", icon: "info.circle.fill", tint: EverlyTheme.rose)
        ]
    }
}

private struct ProfileSettingItem {
    let route: ProfileRoute
    let title: String
    let detail: String
    let icon: String
    let tint: Color
}
