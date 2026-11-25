import EverlyKit
import SwiftUI

/// Relationship overview data for the detail page; nil keeps the plain layout
/// used by the character library.
struct RelationshipDetailOverview {
    struct EventRow: Identifiable {
        let id: UUID
        let title: String
        let dateText: String
    }

    let kindLabel: String?
    let availabilityLabel: String
    let isPaused: Bool
    let stageLabel: String?
    let anniversaryText: String?
    let experiences: [SharedRelationshipExperience]
    let pendingProposal: RelationshipProposal?
    let events: [EventRow]
    let canAdjust: Bool
    let upgradeTargets: [RelationshipKind]
    let reductionTargets: [RelationshipKind]
}

struct RelationshipDetailView: View {
    let person: PersonSummary
    let relationshipLabel: String?
    let isCharacterLibrary: Bool
    let appearance: CharacterAppearance
    let onAppearance: () -> Void
    var accountSession: AccountSessionStore? = nil
    var overview: RelationshipDetailOverview?
    var onOpenExperience: (ConversationHistoryFocus) -> Void = { _ in }
    var onPropose: (RelationshipKind) -> Void = { _ in }
    var onRespond: (Bool) -> Void = { _ in }
    var onWithdraw: () -> Void = {}
    var onReduce: (RelationshipKind?) -> Void = { _ in }
    var onPause: () -> Void = {}
    var onResume: () -> Void = {}
    var onEnd: () -> Void = {}
    var onOpenSocial: () -> Void = {}
    let onBack: () -> Void
    let onMessage: () -> Void
    let onEdit: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void

    @State private var showsDates = false
    @State private var isConfirmingEnd = false
    @State private var isConfirmingPause = false
    @State private var isChoosingReduction = false
    @State private var isChoosingUpgrade = false

    var body: some View {
        VStack(spacing: 0) {
            detailTopBar
            ScrollView {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    profileHeader
                    EverlyButton(action: onAppearance) {
                        Label("角色装扮", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("character.appearance.open")
                    if let overview {
                        overviewSection(overview)
                        proposalSection(overview)
                        growthSection(overview)
                        controlsSection(overview)
                        sharedExperienceSection(overview.experiences)
                    }
                    if accountSession != nil, !isCharacterLibrary {
                        EverlyButton { showsDates = true } label: { Label("约会剧情", systemImage: "heart.text.clipboard") }
                    }
                    aboutSection
                    if isCharacterLibrary {
                        EverlyButton(action: onOpenSocial) {
                            Label("角色社交", systemImage: "person.2")
                        }
                        .accessibilityIdentifier("character.social.open")
                    }
                    messageButton
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollIndicators(.hidden)
        }
        .everlySecondaryPage(isPresented: $showsDates) {
            if let accountSession { PeachDatesView(store: accountSession, companionID: person.id) }
        }
        .everlyPageBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .everlyDialog(
            "结束这段关系？",
            isPresented: $isConfirmingEnd
        ) {
            EverlyDialogAction("结束关系", role: .destructive, action: onEnd)
            EverlyDialogAction("取消", role: .cancel) {}
        } message: {
            Text("结束后，对方会停止主动私聊。你仍可以发消息或查看聊天记录。")
        }
        .everlyDialog(
            "暂停这段关系？",
            isPresented: $isConfirmingPause
        ) {
            EverlyDialogAction("暂停关系", role: .destructive, action: onPause)
            EverlyDialogAction("取消", role: .cancel) {}
        } message: {
            Text("暂停期间，对方会停止主动私聊。你仍可以发消息，也可以随时恢复关系。")
        }
        .everlyDialog(
            "提议升级到哪种关系？",
            isPresented: $isChoosingUpgrade
        ) {
            ForEach(overview?.upgradeTargets ?? [], id: \.self) { target in
                EverlyDialogAction(overviewKindLabel(target)) { onPropose(target) }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        }
        .everlyDialog(
            "降级到哪种关系？",
            isPresented: $isChoosingReduction
        ) {
            ForEach(overview?.reductionTargets ?? [], id: \.self) { target in
                EverlyDialogAction(overviewKindLabel(target)) { onReduce(target) }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        }
    }

    private func overviewKindLabel(_ kind: RelationshipKind) -> String {
        kindText(kind)
    }

    private var detailTopBar: some View {
        HStack(spacing: 6) {
            EverlyIconButton(icon: "chevron.left", accessibilityLabel: "返回", action: onBack)
            Text(LocalizedStringKey(isCharacterLibrary ? "角色详情" : "关系详情"))
                .font(.headline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            if isCharacterLibrary {
                EverlyActionMenu(labelIcon: "ellipsis", accessibilityLabel: "更多", actions: [
                    EverlyActionMenu.Action(title: "角色活动设置", systemImage: "slider.horizontal.3", action: onEdit),
                    EverlyActionMenu.Action(title: "归档角色", systemImage: "archivebox", action: onArchive),
                    EverlyActionMenu.Action(title: "永久删除", systemImage: "trash", action: onDelete)
                ])
                .accessibilityIdentifier("characters.detailMenu")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: EverlyMetrics.topBarHeight)
    }

    private var profileHeader: some View {
        VStack(spacing: 12) {
            EverlyAvatar(shortName: person.shortName, style: person.avatarStyle, size: 86, isOnline: person.isOnline)
            VStack(spacing: 4) {
                Text(person.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                if let relationshipLabel {
                    Text(relationshipLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(person.avatarStyle.tint)
                }
                Text(person.status)
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .everlySurface(tint: person.avatarStyle.background, radius: 17)
        .overlay { CharacterProfileDecorationOverlay(style: appearance.profileDecoration) }
        .overlay(alignment: .topTrailing) {
            EverlyFloralCorner()
                .frame(width: 43, height: 43)
                .padding(9)
        }
    }

    private func overviewSection(_ overview: RelationshipDetailOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlySectionHeader(title: "关系概览")
            VStack(alignment: .leading, spacing: 8) {
                labeledRow("关系", value: overview.kindLabel ?? AppLocalization.string("尚未确认关系"))
                labeledRow("状态", value: overview.availabilityLabel)
                if let stageLabel = overview.stageLabel {
                    labeledRow("成长阶段", value: stageLabel)
                        .accessibilityIdentifier("relationship.growthStage")
                }
                if let anniversary = overview.anniversaryText {
                    labeledRow("关系纪念日", value: anniversary)
                        .accessibilityIdentifier("relationship.anniversary")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .everlySurface()
        }
    }

    private func labeledRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(AppLocalization.string(title))
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func proposalSection(_ overview: RelationshipDetailOverview) -> some View {
        if let proposal = overview.pendingProposal {
            VStack(alignment: .leading, spacing: 10) {
                EverlySectionHeader(title: "待确认提议")
                VStack(spacing: 12) {
                    switch proposal.initiatedBy {
                    case .character:
                        Text(AppLocalization.format("对方提议成为%@，是否接受？", kindText(proposal.target)))
                            .font(.subheadline)
                            .foregroundStyle(EverlyTheme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 10) {
                            EverlyButton(role: .prominent, action: { onRespond(true) }) {
                                Label("接受", systemImage: "checkmark")
                            }
                            EverlyButton(role: .quiet, action: { onRespond(false) }) {
                                Label("拒绝", systemImage: "xmark")
                            }
                        }
                    case .user:
                        Text(AppLocalization.format("你已提议成为%@，等待对方确认。", kindText(proposal.target)))
                            .font(.subheadline)
                            .foregroundStyle(EverlyTheme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        EverlyButton(role: .quiet, action: onWithdraw) {
                            Label("撤回提议", systemImage: "arrow.uturn.backward")
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .everlySurface()
                .accessibilityIdentifier("relationship.pendingProposal")
            }
        }
    }

    private func kindText(_ kind: RelationshipKind) -> String {
        AppLocalization.string(kindMapping(kind))
    }

    private func kindMapping(_ kind: RelationshipKind) -> String {
        switch kind {
        case .friend: "朋友"
        case .confidant: "知己"
        case .ambiguous: "暧昧对象"
        case .lover: "恋人"
        case .partner: "伴侣"
        case .family: "家人"
        }
    }

    private func growthSection(_ overview: RelationshipDetailOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlySectionHeader(title: "成长记录")
            if overview.events.isEmpty {
                Text("暂无关系事件")
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .everlySurface()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(overview.events) { event in
                        HStack(alignment: .firstTextBaseline) {
                            Text(event.title)
                                .font(.subheadline)
                                .foregroundStyle(EverlyTheme.textPrimary)
                            Spacer(minLength: 12)
                            Text(event.dateText)
                                .font(.caption2)
                                .foregroundStyle(EverlyTheme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .everlySurface()
            }
        }
    }

    @ViewBuilder
    private func sharedExperienceSection(_ experiences: [SharedRelationshipExperience]) -> some View {
        if !experiences.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                EverlySectionHeader(title: "共同经历")
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(experiences) { experience in
                        Button {
                            onOpenExperience(experience.source)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(experience.excerpt)
                                        .font(.subheadline)
                                        .foregroundStyle(EverlyTheme.textPrimary)
                                        .lineLimit(2)
                                    Text(experience.occurredAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption)
                                        .foregroundStyle(EverlyTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(EverlyTheme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(EverlyKitPressStyle())
                        .accessibilityIdentifier("relationship.experience.\(experience.id)")
                    }
                }
                .padding(14)
                .everlySurface()
            }
        }
    }

    @ViewBuilder
    private func controlsSection(_ overview: RelationshipDetailOverview) -> some View {
        if overview.canAdjust {
            VStack(alignment: .leading, spacing: 10) {
                EverlySectionHeader(title: "关系调整")
                HStack(spacing: 10) {
                    EverlyButton(role: .quiet, action: { isChoosingUpgrade = true }) {
                        Label("提议升级", systemImage: "arrow.up.heart")
                    }
                    if !overview.reductionTargets.isEmpty {
                        EverlyButton(role: .quiet, action: { isChoosingReduction = true }) {
                            Label("降级", systemImage: "arrow.down")
                        }
                    }
                    EverlyActionMenu(labelIcon: "ellipsis.circle", accessibilityLabel: "更多关系调整", actions: [
                        overview.isPaused
                            ? EverlyActionMenu.Action(title: "恢复关系", systemImage: "play", action: onResume)
                            : EverlyActionMenu.Action(title: "暂停关系", systemImage: "pause", action: { isConfirmingPause = true }),
                        EverlyActionMenu.Action(title: "结束关系", systemImage: "heart.slash", action: { isConfirmingEnd = true }),
                    ])
                    .accessibilityIdentifier("relationship.controls")
                }
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlySectionHeader(title: "关于")
            Text(person.note)
                .font(.body)
                .foregroundStyle(EverlyTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .everlySurface()
        }
    }

    private var messageButton: some View {
        EverlyButton(role: .prominent, action: onMessage) {
            Label("发消息", systemImage: "message.fill")
                .font(.body.weight(.semibold))
        }
    }

}
