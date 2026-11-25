import EverlyKit
import SwiftUI

/// Re-renders once a minute so sidebar conversation timestamps move the same
/// way the chat list rows do.
private struct SidebarMinuteRefreshing<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(context.date)
        }
    }
}

/// The top-level destinations step to the right as they descend.
struct SidebarView: View {
    let selectedSection: RootSection
    let currentUser: PersonSummary
    let currentUserAvatarData: Data?
    let currentUserUID: Int?
    let accountAppearance: AccountAppearance
    let conversations: [ConversationSummary]
    let headerInset: CGFloat
    let selectSection: (RootSection) -> Void
    let openProfile: () -> Void
    let openSettings: () -> Void
    let openHelp: () -> Void
    let openConversation: (String) -> Void
    let newConversation: () -> Void
    let close: () -> Void
    var body: some View {
        GeometryReader { proxy in
            ScrollView(showsIndicators: false) {
                content(width: proxy.size.width)
            }
            .accessibilityIdentifier("navigation.sidebar")
        }
    }

    private func content(width: CGFloat) -> some View {
        let firstRowInset = min(32, width * 0.12)
        let rowStep = min(24, width * 0.088)

        return VStack(alignment: .leading, spacing: 0) {
            profileHeader
                .padding(.bottom, 8)
            EverlyStitchedRule(ornament: true)
                .opacity(0.68)
                .padding(.trailing, 20)
                .padding(.bottom, 13)
            backToChatButton
                .padding(.leading, 10)
                .padding(.bottom, 36)

            VStack(alignment: .leading, spacing: 24) {
                ForEach(Array(navigationSections.enumerated()), id: \.element) { index, section in
                    navigationButton(section)
                        .padding(.leading, firstRowInset + CGFloat(index) * rowStep)
                }
            }

            historyHeader
                .padding(.top, 34)
                .padding(.bottom, 8)
                .padding(.leading, 26)

            LazyVStack(spacing: 5) {
                ForEach(conversations) { conversation in
                    conversationButton(conversation)
                }
            }

            EverlyDivider()
                .padding(.vertical, 16)
            auxiliaryButton("设置", icon: "gearshape", id: "navigation.settings", action: openSettings)
            auxiliaryButton("帮助与反馈", icon: "questionmark.circle", id: "navigation.help", action: openHelp)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, headerInset)
        .padding(.bottom, 44)
    }

    private var navigationSections: [RootSection] {
        RootSection.primary.filter { $0 != .messages }
    }

    private var profileHeader: some View {
        EverlyPressable(action: openProfile) {
            HStack(spacing: 10) {
                UserAvatarView(
                    data: currentUserAvatarData,
                    shortName: currentUser.shortName,
                    size: 52,
                    avatarFrame: accountAppearance.avatarFrame
                )
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.86), lineWidth: 1)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(currentUser.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(accountAppearance.goldNickname ? EverlyKitTheme.goldThread : EverlyTheme.ink)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    if let currentUserUID {
                        Text(verbatim: "UID \(currentUserUID)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(accountAppearance.goldUID ? EverlyKitTheme.goldThread : EverlyTheme.textSecondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityHint(Text("我的"))
        .accessibilityIdentifier("navigation.profile")
    }

    private var backToChatButton: some View {
        EverlyPressable(action: {
            selectSection(.messages)
            close()
        }) {
            HStack(spacing: 8) {
                Text("聊天")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(EverlyTheme.ink)
                Image(systemName: "chevron.right.2")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(EverlyTheme.ink.opacity(0.72))
            }
            .frame(height: 48)
        }
        .accessibilityIdentifier("navigation.messages")
    }

    private func navigationButton(_ section: RootSection) -> some View {
        EverlyPressable(action: {
            selectSection(section)
            close()
        }) {
            HStack(spacing: 14) {
                Image(systemName: navigationIcon(section))
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(EverlyTheme.ink.opacity(0.72))
                    .frame(width: 44, height: 44)
                    .background(
                        .white.opacity(selectedSection == section ? 0.28 : 0.15),
                        in: Circle()
                    )
                    .overlay { Circle().strokeBorder(EverlyKitTheme.goldThread.opacity(0.43), lineWidth: 0.75) }
                    .overlay(alignment: .topTrailing) {
                        if selectedSection == section {
                            Circle()
                                .fill(EverlyTheme.pinkDeep)
                                .frame(width: 7, height: 7)
                                .offset(x: 1, y: -1)
                        }
                    }
                Text(verbatim: section.title)
                    .font(.body.weight(selectedSection == section ? .semibold : .regular))
                    .foregroundStyle(EverlyTheme.ink)
                Spacer()
            }
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("navigation.\(section.rawValue)")
    }

    private func navigationIcon(_ section: RootSection) -> String {
        switch section {
        case .moments: "text.bubble"
        case .relationships: "person.2"
        case .keepsakes: "bookmark"
        default: section.icon
        }
    }

    private func auxiliaryButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        EverlyPressable(action: action) {
            Label(LocalizedStringKey(title), systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: EverlyMetrics.minimumTapSize, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    private var historyHeader: some View {
        HStack {
            Text("聊天记录")
                .font(.caption.weight(.semibold))
                .foregroundStyle(EverlyTheme.muted)
            Spacer()
            EverlyIconButton(icon: "square.and.pencil", accessibilityLabel: "新建会话", action: newConversation)
            .accessibilityIdentifier("navigation.newConversation")
        }
    }

    private func conversationButton(_ conversation: ConversationSummary) -> some View {
        EverlyPressable(action: {
            openConversation(conversation.id)
            close()
        }) {
            HStack(spacing: 11) {
                Image(systemName: conversation.kind == .group ? "person.2.fill" : "bubble.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EverlyTheme.muted)
                    .frame(width: 30, height: 30)
                    .background(EverlyTheme.cardSurfaceStrong.opacity(0.28), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(EverlyTheme.ink)
                        .lineLimit(1)
                    SidebarMinuteRefreshing { now in
                        Text(DomainPresentationMapper.relativeTime(conversation.activityDate, relativeTo: now))
                            .font(.caption2)
                            .foregroundStyle(EverlyTheme.muted)
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("drawer.conversation.\(conversation.id)")
    }
}
