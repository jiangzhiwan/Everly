import SwiftUI

struct ProfileRewardsAndAnnouncementsView: View {
    let isAnnouncements: Bool
    @ObservedObject var account: AccountSessionStore
    let onBack: () -> Void

    @State private var selectedAnnouncementID: UUID?
    private var selectedAnnouncement: ProfileAnnouncement? {
        account.announcements.first { $0.id == selectedAnnouncementID }
    }
    @State private var isLoading = true
    @State private var isClaiming = false
    @State private var error: String?

    private struct Badge: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let description: LocalizedStringKey
        let xp: Int
        let credits: Int
    }

    private let badges = [
        Badge(id: "first_call", title: "第一次通话", description: "首次成功接通伴侣通话", xp: 20, credits: 0),
        Badge(id: "seven_days", title: "相伴七日", description: "与同一位伴侣互动满 7 天", xp: 30, credits: 5),
        Badge(id: "thirty_days", title: "相伴一月", description: "与同一位伴侣互动满 30 天", xp: 80, credits: 15)
    ]

    var body: some View {
        SettingsPage(title: isAnnouncements ? "邮件与公告" : "成就", onBack: {
            if selectedAnnouncementID != nil { selectedAnnouncementID = nil; error = nil } else { onBack() }
        }) {
            if let error {
                Text(error).foregroundStyle(EverlyTheme.destructive)
                Button("重试") { Task { await load() } }
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else if let selectedAnnouncement {
                VStack(alignment: .leading, spacing: 12) {
                    Text(selectedAnnouncement.title).font(.title2.weight(.semibold))
                    Text(selectedAnnouncement.publishedAt, style: .date).foregroundStyle(.secondary)
                    Text(selectedAnnouncement.body).textSelection(.enabled)
                    if selectedAnnouncement.hasReward {
                        Divider()
                        if let amount = selectedAnnouncement.rewardCredits, amount > 0 {
                            Text(AppLocalization.format("+%lld 积分", amount))
                        }
                        if let amount = selectedAnnouncement.rewardPeachCoins, amount > 0 {
                            Text(AppLocalization.format("+%lld 桃心币", amount))
                        }
                        if selectedAnnouncement.isClaimed == true {
                            Label("已领取", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(EverlyTheme.textSecondary)
                                .accessibilityIdentifier("operationsMail.claimed")
                        } else {
                            EverlyButton(role: .prominent, action: { claimMail(selectedAnnouncement.id) }) {
                                if isClaiming { ProgressView() } else { Text("领取") }
                            }
                            .disabled(isClaiming)
                            .accessibilityIdentifier("operationsMail.claim")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .everlySurface()
            } else if isAnnouncements {
                if account.announcements.isEmpty, error == nil {
                    Text("暂无邮件或公告").foregroundStyle(.secondary)
                }
                ForEach(account.announcements) { announcement in
                    Button {
                        selectedAnnouncementID = announcement.id
                        error = nil
                        Task {
                            do { try await account.markAnnouncementRead(announcement.id) }
                            catch { self.error = account.friendlyMessage(for: error) }
                        }
                    } label: {
                        HStack {
                            if !announcement.isRead {
                                Circle().fill(EverlyTheme.rose).frame(width: 8, height: 8)
                            }
                            Image(systemName: announcement.kind == "mail" ? "envelope" : "megaphone")
                                .foregroundStyle(EverlyTheme.rose)
                                .accessibilityHidden(true)
                            Text(announcement.title).font(.headline)
                            Spacer()
                            Text(announcement.publishedAt, style: .date).font(.caption)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .padding(14)
                        .everlySurface()
                    }
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .accessibilityIdentifier("operationsMail.item.\(announcement.id.uuidString)")
                }
            } else {
                ForEach(badges) { badge in
                    let achievement = account.profileProgress?.achievements.first { $0.code == badge.id }
                    HStack(spacing: 12) {
                        Image(systemName: achievement == nil ? "lock" : "rosette")
                            .font(.title2)
                            .foregroundStyle(achievement == nil ? EverlyTheme.textSecondary : EverlyTheme.rose)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(badge.title).font(.headline)
                            Text(badge.description).font(.footnote)
                            Text(badge.credits > 0 ? "+\(badge.xp) XP · \(badge.credits) 积分" : "+\(badge.xp) XP")
                                .font(.caption)
                        }
                        Spacer(minLength: 2)
                        if let achievement, badge.credits > 0 {
                            if achievement.claimed {
                                Text("已领取").font(.caption)
                            } else {
                                EverlyButton(role: .prominent, action: { claim(badge.id) }) { Text("领取") }
                                    .disabled(isClaiming)
                            }
                        }
                    }
                    .padding(14)
                    .everlySurface()
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            if isAnnouncements { try await account.loadAnnouncements() }
            else { try await account.updateProfileProgress() }
        } catch is CancellationError {
            return
        } catch { self.error = account.friendlyMessage(for: error) }
    }

    private func claimMail(_ id: UUID) {
        isClaiming = true
        error = nil
        Task {
            defer { isClaiming = false }
            do { try await account.claimMailReward(id) }
            catch { self.error = account.friendlyMessage(for: error) }
        }
    }

    private func claim(_ code: String) {
        isClaiming = true
        Task {
            defer { isClaiming = false }
            do {
                try await account.claimAchievement(code)
                error = nil
            } catch { self.error = account.friendlyMessage(for: error) }
        }
    }
}
