import EverlyKit
import SwiftUI

/// Account page shown from the profile area when signed in: identity,
/// credits, subscription, store and statement.
struct CloudAccountView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: AccountSessionStore
    let onBack: () -> Void
    private let initialSection: AccountSection

    @State private var statement: [EverlyCreditStatementEntry] = []
    @State private var isLoadingStatement = false
    @State private var section: AccountSection

    init(store: AccountSessionStore, section: AccountSection = .overview, onBack: @escaping () -> Void) {
        self.store = store
        initialSection = section
        self.onBack = onBack
        _section = State(initialValue: section)
    }

    enum AccountSection: String, CaseIterable, Identifiable {
        case overview, store, statement

        var id: Self { self }

        var title: String {
            switch self {
            case .overview: return AppLocalization.string("账户")
            case .store: return AppLocalization.string("订阅与积分")
            case .statement: return AppLocalization.string("积分明细")
            }
        }
    }

    var body: some View {
        // Secondary page chrome: back button and title share the top bar, so
        // no dead hamburger control is rendered above the content.
        SettingsPage(title: section == .overview ? "云端账户" : section.title, onBack: handleBack) {
            ZStack {
                Group {
                    switch section {
                    case .overview:
                        overviewSection
                    case .store:
                        StoreSectionView(store: store)
                    case .statement:
                        statementSection
                    }
                }
                .id(section)
                .transition(.opacity)
            }
            .animation(reduceMotion ? nil : EverlyKitMotion.page, value: section)
        }
        .task { await store.refreshAccountData() }
        .task(id: section == .statement ? store.dailyRewardStatementRevision : nil) {
            guard section == .statement else { return }
            isLoadingStatement = true
            let updated = await store.loadCreditStatement()
            guard !Task.isCancelled else { return }
            statement = updated
            isLoadingStatement = false
        }
    }

    private func handleBack() {
        guard section != initialSection else {
            onBack()
            return
        }
        withAnimation(reduceMotion ? nil : EverlyKitMotion.page) {
            section = .overview
        }
    }

    // MARK: - Overview

    private var overviewSection: some View {
        VStack(spacing: EverlyMetrics.sectionSpacing) {
            identityCard
            accountNavigationCard
            appearanceCard
            creditsCard
            limitsCard
            accountActionsCard
        }
    }

    private var accountNavigationCard: some View {
        VStack(spacing: 0) {
            accountNavigationRow(.store, icon: "crown")
            SettingsDivider()
            accountNavigationRow(.statement, icon: "list.bullet.rectangle")
        }
        .padding(.horizontal, 16)
        .everlySurface()
    }

    private func accountNavigationRow(_ destination: AccountSection, icon: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : EverlyKitMotion.page) {
                section = destination
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(EverlyTheme.rose)
                Text(destination.title)
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(destination == .store ? "cloudAccount.openStore" : "cloudAccount.openStatement")
    }

    private var identityCard: some View {
        VStack(spacing: 10) {
            accountAvatar
                .overlay {
                    UserAvatarFrameOverlay(style: store.visibleAppearance.avatarFrame, size: 64)
                }
            if store.isSyncingAvatar {
                EverlyProgressView().frame(height: 18)
            }
            if let message = store.avatarSyncMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .multilineTextAlignment(.center)
                EverlyButton(role: .quiet) {
                    Task { await store.retryAvatarSync() }
                } label: {
                    Text("重试头像同步")
                }
            }
            Text(displayNickname)
                .font(.headline.weight(.bold))
                .foregroundStyle(store.visibleAppearance.goldNickname ? EverlyKitTheme.goldThread : EverlyTheme.textPrimary)
            Text(store.userEmail ?? "")
                .font(.caption)
                .foregroundStyle(EverlyTheme.textSecondary)
            if let uid = store.userUID {
                Text(verbatim: "UID \(uid)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(store.visibleAppearance.goldUID ? EverlyKitTheme.goldThread : EverlyTheme.textSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("cloudAccount.uid")
            }
            tierBadge
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .everlySurface(tint: EverlyTheme.roseSoft, radius: 14)
    }

    private var accountAvatar: some View {
        UserAvatarView(data: store.visibleCloudAvatarData, shortName: String(displayNickname.prefix(1)), size: 64)
    }

    private var displayNickname: String {
        store.cloudNickname.isEmpty ? AppLocalization.string("你") : store.cloudNickname
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppLocalization.string("账户装扮"), systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)

            if SubscriptionFeature.avatarFrame.isAvailable(to: store.effectiveTier) {
                HStack {
                    Text(SubscriptionFeature.avatarFrame.title)
                    Spacer()
                    Picker(SubscriptionFeature.avatarFrame.title, selection: appearanceSelection(\.avatarFrame)) {
                        ForEach(AccountAppearance.AvatarFrame.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("cloudAccount.appearance.avatarFrame")
                }
            } else {
                appearanceUpgradeButton(.avatarFrame)
                    .accessibilityIdentifier("cloudAccount.appearance.avatarFrameLocked")
            }

            if SubscriptionFeature.goldIdentity.isAvailable(to: store.effectiveTier) {
                Toggle("昵称使用金丝线色", isOn: appearanceSelection(\.goldNickname))
                    .accessibilityIdentifier("cloudAccount.appearance.goldNickname")
                Toggle("UID 使用金丝线色", isOn: appearanceSelection(\.goldUID))
                    .accessibilityIdentifier("cloudAccount.appearance.goldUID")
            } else {
                appearanceUpgradeButton(.goldIdentity)
                    .accessibilityIdentifier("cloudAccount.appearance.goldIdentityLocked")
            }
        }
        .font(.subheadline)
        .padding(16)
        .everlySurface()
    }

    private func appearanceSelection<Value>(_ field: WritableKeyPath<AccountAppearance, Value>) -> Binding<Value> {
        Binding {
            store.visibleAppearance[keyPath: field]
        } set: { value in
            store.setAppearance(field, to: value)
        }
    }

    private func appearanceUpgradeButton(_ feature: SubscriptionFeature) -> some View {
        Button {
            section = .store
        } label: {
            HStack {
                Label(feature.localizedDescription, systemImage: "lock")
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(EverlyTheme.textSecondary)
    }

    @ViewBuilder
    private var tierBadge: some View {
        HStack(spacing: 6) {
            if let artwork = AccountArtwork(tier: store.effectiveTier) {
                artwork.icon(size: 28)
            } else {
                Image(systemName: "crown.fill").font(.caption2).accessibilityHidden(true)
            }
            Text(store.effectiveTier.displayName)
                .font(.footnote.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(tierColor, in: Capsule())
    }

    private var tierColor: Color {
        switch store.effectiveTier {
        case .free: EverlyTheme.muted
        case .base: EverlyTheme.blue
        case .pro: EverlyTheme.violet
        case .ultra: EverlyTheme.amber
        }
    }

    private var creditsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label { Text("积分余额") } icon: { AccountArtwork.credits.icon(size: 30) }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer()
                Text(store.availableCredits.formatted())
                    .font(.title2.weight(.bold))
                    .foregroundStyle(EverlyKitTheme.goldThread)
            }
            HStack {
                Label { Text("桃心币余额") } icon: { AccountArtwork.peachCoin.icon(size: 30) }
                Spacer()
                Text(store.peachCoinBalance.formatted())
                    .font(.title2.weight(.bold))
                    .foregroundStyle(EverlyTheme.rose)
                    .accessibilityIdentifier("peach.balance")
            }
            .font(.subheadline.weight(.semibold))
            if let subscription = store.accountState?.subscription, subscription.isActive {
                if let interval = subscription.billingInterval {
                    limitRow(AppLocalization.string("订阅周期"), value: interval.title)
                }
                HStack {
                    Text(AppLocalization.string("订阅到期"))
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                    Spacer()
                    if let periodEnd = subscription.periodEnd {
                        Text(periodEnd, style: .date)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(EverlyTheme.textSecondary)
                    }
                }
            }
        }
        .padding(16)
        .everlySurface()
    }

    private var limitsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppLocalization.string("当前等级权益"), systemImage: "shield.checkerboard")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)

            if let limits = store.accountState?.limits {
                limitRow(
                    AppLocalization.string("角色数量"),
                    value: limits.maxCharacters.map { "\($0)" } ?? AppLocalization.string("不限")
                )
                limitRow(
                    AppLocalization.string("每角色会话"),
                    value: limits.maxConversationsPerCharacter.map { "\($0)" } ?? AppLocalization.string("不限")
                )
                limitRow(
                    AppLocalization.string("大文件解析"),
                    value: limits.largeDocumentParsing ? AppLocalization.string("可用") : AppLocalization.string("未开放")
                )
                limitRow(
                    AppLocalization.string("每日自主互动"),
                    value: limits.dailyAutonomousInteractions.map { "\($0) \(AppLocalization.string("次"))" }
                        ?? AppLocalization.string("不限")
                )
            }
        }
        .padding(16)
        .everlySurface()
    }

    private func limitRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.footnote)
                .foregroundStyle(EverlyTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
        }
    }

    private var accountActionsCard: some View {
        VStack(spacing: 10) {
            if let message = store.lastMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            EverlyButton(role: .normal) {
                Task { await store.refreshAccountData() }
            } label: {
                if store.isCloudBusy {
                    EverlyProgressView().frame(height: 20)
                } else {
                    Text("刷新账户状态")
                }
            }
            .disabled(store.isCloudBusy)

            EverlyButton(role: .destructive) {
                store.logout()
            } label: {
                Text("退出登录")
            }
            .disabled(store.isCloudBusy)

            AccountDeletionButton(store: store)
        }
        .padding(16)
        .everlySurface()
    }

    // MARK: - Statement

    private var statementSection: some View {
        VStack(spacing: 10) {
            if isLoadingStatement && statement.isEmpty {
                EverlyProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
            } else if statement.isEmpty {
                Text(AppLocalization.string("暂无积分记录。"))
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .padding(.vertical, 30)
            } else {
                ForEach(statement) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.displayCategory)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(EverlyTheme.textPrimary)
                            Text(entry.occurredAt, style: .date)
                                .font(.caption2)
                                .foregroundStyle(EverlyTheme.textSecondary)
                        }
                        Spacer()
                        Text(entry.amount > 0 ? "+\(entry.amount)" : "\(entry.amount)")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(entry.amount > 0 ? EverlyTheme.mint : EverlyTheme.rose)
                    }
                    .padding(12)
                    .everlySurface(radius: 12)
                }
            }
        }
    }
}

// MARK: - Store section

private struct StoreSectionView: View {
    @ObservedObject var store: AccountSessionStore

    /// Client-side presentation catalog. Prices mirror the server catalog;
    /// the server decides the final charge at checkout.
    private static let subscriptionProducts: [EverlyStoreProduct] = [
        EverlyStoreProduct(
            productCode: "base", kind: .subscription(tier: .base, interval: .monthly),
            priceCNY: 69, displayOrder: 1
        ),
        EverlyStoreProduct(
            productCode: "pro", kind: .subscription(tier: .pro, interval: .monthly),
            priceCNY: 129, displayOrder: 2
        ),
        EverlyStoreProduct(
            productCode: "ultra", kind: .subscription(tier: .ultra, interval: .monthly),
            priceCNY: 239, displayOrder: 3
        ),
        EverlyStoreProduct(
            productCode: "base", kind: .subscription(tier: .base, interval: .annual),
            priceCNY: 587, displayOrder: 4
        ),
        EverlyStoreProduct(
            productCode: "pro", kind: .subscription(tier: .pro, interval: .annual),
            priceCNY: 1097, displayOrder: 5
        ),
        EverlyStoreProduct(
            productCode: "ultra", kind: .subscription(tier: .ultra, interval: .annual),
            priceCNY: 2032, displayOrder: 6
        ),
    ]

    private static let peachCoinPacks = PeachCoinRules.packs.map { pack in
        EverlyStoreProduct(productCode: pack.productCode, kind: .peachCoins(amount: pack.amount),
                           priceCNY: Double(pack.priceCNY), displayOrder: pack.displayOrder)
    }

    var body: some View {
        VStack(spacing: EverlyMetrics.sectionSpacing) {
            if let message = store.lastMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            StoreSubscriptionSection(
                products: Self.subscriptionProducts,
                subscription: store.accountState?.subscription,
                isBusy: store.isCloudBusy,
                onBuy: buy
            )
            peachCoinGroup
            if store.accountState?.subscription.isActive == true {
                cancelRenewalButton
            }
            simulationNotice
        }
    }

    private var peachCoinGroup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text("桃心币充值包（模拟支付）") } icon: { AccountArtwork.peachCoin.icon(size: 30) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)

            productRail(Self.peachCoinPacks) { product in
                PeachCoinPackCard(
                    product: product,
                    isBusy: store.isCloudBusy,
                    onBuy: { Task { await store.buyPeachCoinPack(productCode: product.productCode) } }
                )
            }
        }
        .padding(16)
        .everlySurface()
    }

    /// Products render as boxed cards in a horizontally scrollable rail so the
    /// full catalog stays discoverable without a tall vertical list.
    private func productRail<Card: View>(
        _ products: [EverlyStoreProduct],
        @ViewBuilder card: @escaping (EverlyStoreProduct) -> Card
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(products) { product in
                    card(product)
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)
        }
    }

    private var cancelRenewalButton: some View {
        EverlyButton(role: .normal) {
            Task { await store.cancelSubscriptionAtPeriodEnd() }
        } label: {
            Text("取消自动续订")
        }
        .disabled(store.isCloudBusy)
    }

    private var simulationNotice: some View {
        Text(AppLocalization.string("当前为模拟支付阶段，购买不产生真实扣款。接入正式支付后此流程不变。"))
            .font(.caption2)
            .foregroundStyle(EverlyTheme.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func buy(_ product: EverlyStoreProduct) {
        let interval: String?
        if case .subscription(_, let billingInterval) = product.kind {
            interval = billingInterval.rawValue
        } else {
            interval = nil
        }
        Task {
            await store.checkout(productCode: product.productCode, billingInterval: interval)
        }
    }
}

private struct PeachCoinPackCard: View {
    let product: EverlyStoreProduct
    let isBusy: Bool
    let onBuy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(AppLocalization.string("永久有效"))
                .font(.caption2)
                .foregroundStyle(EverlyTheme.textSecondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            EverlyButton(role: .prominent, action: onBuy) {
                Text("¥\(formatPrice)")
            }
            .accessibilityIdentifier(product.productCode)
            .disabled(isBusy)
        }
        .padding(12)
        .frame(width: 150, height: 136, alignment: .topLeading)
        .everlySurface(radius: 14)
    }

    private var title: String {
        guard case .peachCoins(let amount) = product.kind else { return product.productCode }
        return AppLocalization.format("%lld 枚桃心币", amount)
    }

    private var formatPrice: String {
        product.priceCNY.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(product.priceCNY))
            : String(format: "%.2f", product.priceCNY)
    }
}

// MARK: - Account deletion

private struct AccountDeletionButton: View {
    @ObservedObject var store: AccountSessionStore
    @State private var isPresented = false
    @State private var confirmEmail = ""

    var body: some View {
        EverlyButton(role: .quiet) {
            confirmEmail = ""
            isPresented = true
        } label: {
            Text("注销账号")
                .font(.footnote)
                .foregroundStyle(EverlyTheme.destructive)
        }
        .everlySecondaryPage(isPresented: $isPresented) {
            AccountDeletionSheet(
                store: store,
                confirmEmail: $confirmEmail,
                onDeleted: {
                    isPresented = false
                },
                onCancel: { isPresented = false }
            )
            .everlyPageBackDisabled(store.isCloudBusy)
        }
    }
}

private struct AccountDeletionSheet: View {
    @ObservedObject var store: AccountSessionStore
    @Binding var confirmEmail: String
    let onDeleted: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(EverlyTheme.destructive)
            Text("注销云端账号")
                .font(.headline.weight(.bold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(AppLocalization.string("将永久删除云端账号、积分和订阅记录；本机的聊天与角色数据不受影响。输入注册邮箱以确认。"))
                .font(.footnote)
                .foregroundStyle(EverlyTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)

            EverlyTextField(placeholder: AppLocalization.string("注册邮箱"), text: $confirmEmail)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)

            if let message = store.lastMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                EverlyButton(role: .normal, action: onCancel) {
                    Text("取消")
                }
                EverlyButton(role: .destructive) {
                    Task {
                        if await store.deleteAccount(confirmEmail: confirmEmail) {
                            onDeleted()
                        }
                    }
                } label: {
                    if store.isCloudBusy {
                        EverlyProgressView().frame(height: 20)
                    } else {
                        Text("确认注销")
                    }
                }
                .disabled(!emailMatches || store.isCloudBusy)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .everlyPageBackground()
    }

    private var emailMatches: Bool {
        guard let accountEmail = store.userEmail else { return false }
        return confirmEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == accountEmail.lowercased()
    }
}
