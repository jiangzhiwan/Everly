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

/// EverlyAI's intentionally loose navigation composition. Every text block is
/// tilted around its leading edge and the top-level destinations step farther
/// right as they descend, matching the original hand-composed drawer.
struct SidebarView: View {
    let selectedSection: RootSection
    let currentUser: PersonSummary
    let currentUserAvatarData: Data?
    let conversations: [ConversationSummary]
    let selectSection: (RootSection) -> Void
    let openProfile: () -> Void
    let openSettings: () -> Void
    let openHelp: () -> Void
    let openConversation: (String) -> Void
    let newConversation: () -> Void
    let close: () -> Void
    /// Inert while a root drawer drag is settling so a drag cannot be delivered
    /// as a tap to the sidebar control under the touch.
    var suppressTouches: Bool = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            content
                .disabled(suppressTouches)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            profileHeader
                .padding(.bottom, 34)
            backToChatButton
                .padding(.bottom, 24)

            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(navigationSections.enumerated()), id: \.element) { index, section in
                    navigationButton(section)
                        .padding(.leading, CGFloat(index) * 22)
                }
            }

            historyHeader
                .padding(.top, 34)
                .padding(.bottom, 8)
                .padding(.leading, 58)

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
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 36)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.white.opacity(0.55))
                .frame(width: 0.8)
        }
    }

    private var navigationSections: [RootSection] {
        RootSection.primary.filter { $0 != .messages }
    }

    private var profileHeader: some View {
        // The profile block lives in its own card layer so it reads as the
        // first-class header of the drawer: a rounded surface above the
        // artwork, a white hairline stroke matching the row circles, and a
        // soft rose shadow that lifts it off the canvas. The card keeps an
        // explicit inset from the drawer border and a tight shadow so neither
        // the card nor its glow reaches past the drawer's hairline edge.
        EverlyCard(
            fill: EverlyTheme.cardSurface.opacity(0.92),
            radius: 18,
            stroke: .white.opacity(0.78),
            strokeWidth: 1,
            shadowColor: EverlyTheme.pinkDeep.opacity(0.12),
            shadowRadius: 7,
            padding: 14
        ) {
            EverlyPressable(action: openProfile) {
                HStack(spacing: 13) {
                    UserAvatarView(
                        data: currentUserAvatarData,
                        shortName: currentUser.shortName,
                        size: 54
                    )
                    .overlay {
                        Circle().stroke(.white.opacity(0.72), lineWidth: 1)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(currentUser.name)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(EverlyTheme.ink)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                        Text("我的")
                            .font(.caption)
                            .foregroundStyle(EverlyTheme.muted)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EverlyTheme.ink.opacity(0.55))
                }
                .contentShape(Rectangle())
            }
        }
        .accessibilityIdentifier("navigation.profile")
        .padding(.horizontal, 4)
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
                Image(systemName: section.icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(EverlyTheme.ink.opacity(0.72))
                    .frame(width: 42, height: 42)
                    .background(
                        EverlyTheme.cardSurfaceStrong.opacity(selectedSection == section ? 0.76 : 0.48),
                        in: Circle()
                    )
                    .overlay { Circle().stroke(.white.opacity(0.72), lineWidth: 1) }
                    .overlay(alignment: .topTrailing) {
                        if selectedSection == section {
                            Circle()
                                .fill(EverlyTheme.pinkDeep)
                                .frame(width: 7, height: 7)
                                .offset(x: 1, y: -1)
                        }
                    }
                Text(verbatim: section.title)
                    .font(.system(size: 17, weight: selectedSection == section ? .semibold : .regular))
                    .foregroundStyle(EverlyTheme.ink)
                Spacer()
            }
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("navigation.\(section.rawValue)")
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
