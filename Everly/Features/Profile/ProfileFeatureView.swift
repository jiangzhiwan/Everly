import SwiftUI

struct ProfileFeatureView: View {
    @Bindable var viewModel: AppShellViewModel
    @Environment(\.everlyBackGestureProgress) private var backProgress
    @Environment(\.everlyBackGestureWidth) private var backWidth
    @Environment(\.everlyBackGestureTarget) private var backGestureTarget

    var body: some View {
        ZStack {
            profileRoot
                .id("profile-root")
                .offset(x: rootOffset)
                .allowsHitTesting(viewModel.profilePath.isEmpty || outerBackProgress >= 0.999)
                .accessibilityHidden(!viewModel.profilePath.isEmpty && outerBackProgress < 0.999)
                .accessibilityElement(children: viewModel.profilePath.isEmpty ? .contain : .ignore)
                .zIndex(0)

            if let route = viewModel.profilePath.last {
                profileDestination(route)
                    .id(route)
                    .offset(x: destinationOffset)
                    .transition(EverlyNavigationTransition.secondaryPage)
                    .zIndex(1)
            }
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

    private var destinationOffset: CGFloat {
        outerBackProgress > 0 ? outerBackProgress * backWidth : 0
    }

    private var profileRoot: some View {
        EverlyScreen(title: viewModel.selectedSection == .settings ? "设置" : "我的", openSidebar: viewModel.presentSidebar) {
            ScrollView {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    profileHeader
                    cloudAccountCard
                    if viewModel.selectedSection == .profile { profileStats }
                    settingsGroup(title: "陪伴与服务", items: serviceItems)
                    settingsGroup(title: "久伴与数据", items: dataItems)
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func profileDestination(_ route: ProfileRoute) -> some View {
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
            onCloudLoggedOut: { viewModel.openCloudAccount() },
            onBack: viewModel.popProfileRoute
        )
    }

    private var profileHeader: some View {
        HStack(spacing: 14) {
            UserAvatarView(
                data: viewModel.profileFeature.avatarData,
                shortName: viewModel.currentUser.shortName,
                size: 72
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.currentUser.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text(profileSubtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(EverlyTheme.rose)
                Text(viewModel.currentUser.status)
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            EverlyIconButton(
                icon: "pencil",
                accessibilityLabel: "编辑资料",
                tint: EverlyTheme.blue,
                action: { viewModel.openProfileRoute(.personalProfile) }
            )
            .accessibilityIdentifier("profile.personalProfile")
        }
        .padding(14)
        .background(EverlyTheme.surfaceStrong, in: RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous)
                .stroke(EverlyTheme.rose.opacity(0.18), lineWidth: 0.8)
        }
    }

    private var profileSubtitle: String {
        AppLocalization.format(
            "profile_pace_format",
            UserRelationshipPace.resolved(
                from: viewModel.profileFeature.profile.relationshipPace
            ).localizedTitle
        )
    }

    private var profileStats: some View {
        HStack(spacing: 0) {
            ProfileStat(value: "\(viewModel.people.count)", label: "关系", icon: "person.2.fill", tint: EverlyTheme.blue)
            Rectangle()
                .fill(EverlyTheme.ink.opacity(0.12))
                .frame(width: 0.8, height: 44)
            ProfileStat(value: "\(viewModel.moments.count)", label: "动态", icon: "text.bubble.fill", tint: EverlyTheme.rose)
            Rectangle()
                .fill(EverlyTheme.ink.opacity(0.12))
                .frame(width: 0.8, height: 44)
            ProfileStat(value: "\(viewModel.savedMomentCount)", label: "珍藏", icon: "bookmark", tint: EverlyTheme.amber)
        }
        .padding(.vertical, 12)
        .everlySurface()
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

    /// Cloud account entry: login prompt when signed out, tier + credits when
    /// signed in.
    private var cloudAccountCard: some View {
        Button(action: viewModel.openCloudAccount) {
            HStack(spacing: 12) {
                Image(systemName: viewModel.accountSession.isAuthenticated ? "crown.fill" : "person.crop.circle.badge.plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(EverlyTheme.violet)
                    .frame(width: 40, height: 40)
                    .background(EverlyTheme.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.accountSession.isAuthenticated
                         ? AppLocalization.string("云端账户")
                         : AppLocalization.string("登录云端账户"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Text(cloudAccountDetail)
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .padding(14)
            .background(EverlyTheme.surfaceStrong, in: RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous)
                    .stroke(EverlyTheme.violet.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.cloudAccount")
    }

    private var cloudAccountDetail: String {
        guard viewModel.accountSession.isAuthenticated else {
            return AppLocalization.string("同步资料、使用平台 AI 与订阅")
        }
        let tier = viewModel.accountSession.effectiveTier.displayName
        let credits = viewModel.accountSession.availableCredits
        return "\(tier) · \(AppLocalization.format("%d 积分", credits))"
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

private struct ProfileStat: View {
    let value: String
    let label: String
    let icon: String
    let tint: Color

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.headline.weight(.bold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(LocalizedStringKey(label))
                .font(.caption)
                .foregroundStyle(EverlyTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}
