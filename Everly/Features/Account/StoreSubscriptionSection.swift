import EverlyKit
import SwiftUI

struct StoreSubscriptionSection: View {
    let products: [EverlyStoreProduct]
    let subscription: EverlyAccountState.Subscription?
    let isBusy: Bool
    let onBuy: (EverlyStoreProduct) -> Void

    @State private var billingInterval: EverlyStoreProduct.BillingInterval?
    @State private var selectedTier: SubscriptionTier?
    @ScaledMetric(relativeTo: .caption) private var minimumCardWidth = 94.0

    private var interval: EverlyStoreProduct.BillingInterval {
        billingInterval ?? activeSubscription?.billingInterval ?? .monthly
    }

    private var activeSubscription: EverlyAccountState.Subscription? {
        guard let subscription, subscription.isActive else { return nil }
        return subscription
    }

    private var selection: SubscriptionTier {
        selectedTier ?? activeSubscription.flatMap { SubscriptionTier(rawValue: $0.plan) } ?? .base
    }

    private var visibleProducts: [EverlyStoreProduct] {
        products.filter { product in
            guard case let .subscription(_, period) = product.kind else { return false }
            return period == interval
        }
    }

    private var selectedProduct: EverlyStoreProduct? {
        visibleProducts.first { product in
            guard case let .subscription(tier, _) = product.kind else { return false }
            return tier == selection
        }
    }

    private var isChangingPeriod: Bool {
        guard let subscription = activeSubscription, let activePeriod = subscription.billingInterval else { return false }
        return subscription.plan == selection.rawValue && activePeriod != interval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppLocalization.string("订阅（模拟支付）"), systemImage: "crown")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .padding(.horizontal, 4)

            EverlySegmentedControl(
                selection: Binding(get: { interval }, set: { billingInterval = $0 }),
                items: EverlyStoreProduct.BillingInterval.allCases,
                title: { $0.title },
                accessibilityIdentifier: "subscription.billing"
            )
            .disabled(isBusy)

            ViewThatFits(in: .horizontal) {
                cards
                ScrollView(.horizontal) {
                    cards.fixedSize(horizontal: true, vertical: false)
                }
            }

            if let product = selectedProduct {
                selectedFeatures
                purchaseButton(for: product)
            }
        }
    }

    private var selectedFeatures: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(SubscriptionFeature.allCases.filter { $0.isAvailable(to: selection) }, id: \.self) { feature in
                Label(feature.title, systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .everlySurface()
        .accessibilityIdentifier("subscription.features")
    }

    private var cards: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(visibleProducts) { product in
                if case let .subscription(tier, _) = product.kind {
                    SubscriptionLetterCard(
                        tier: tier,
                        product: product,
                        isSelected: tier == selection,
                        isCurrent: subscription?.matches(product) == true
                    ) {
                        selectedTier = tier
                    }
                    .frame(minWidth: minimumCardWidth, maxWidth: .infinity)
                }
            }
        }
    }

    private func purchaseButton(for product: EverlyStoreProduct) -> some View {
        let isCurrent = subscription?.matches(product) == true
        return VStack(spacing: 6) {
            if isChangingPeriod {
                Text(AppLocalization.string("切换后，新订阅周期立即开始。"))
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            EverlyButton(role: .prominent) {
                onBuy(product)
            } label: {
                Text(isCurrent
                    ? AppLocalization.string("当前订阅")
                    : AppLocalization.format("模拟购买 %@ · %@", selection.displayName, interval.title))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .disabled(isCurrent || isBusy)
            .accessibilityIdentifier("subscription.purchase")
        }
    }
}

private struct SubscriptionLetterCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let tier: SubscriptionTier
    let product: EverlyStoreProduct
    let isSelected: Bool
    let isCurrent: Bool
    let onSelect: () -> Void

    private var accent: Color {
        switch (tier, colorScheme) {
        case (.base, .dark): Color(red: 1, green: 0.70, blue: 0.78)
        case (.pro, .dark): Color(red: 1, green: 0.61, blue: 0.72)
        case (.ultra, .dark): Color(red: 1, green: 0.80, blue: 0.52)
        case (.base, _): Color(red: 0.65, green: 0.31, blue: 0.43)
        case (.pro, _): Color(red: 0.66, green: 0.23, blue: 0.38)
        case (.ultra, _): Color(red: 0.57, green: 0.35, blue: 0.15)
        default: EverlyTheme.textSecondary
        }
    }

    private var benefits: SubscriptionBenefits { SubscriptionBenefits(tier: tier) }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 10) {
                header
                EverlyStitchedRule(color: accent.opacity(0.57), ornament: true)
                VStack(spacing: 13) {
                    benefit("角色数量", limit(benefits.characters))
                    benefit("每角色会话", limit(benefits.conversations))
                    benefit("大文件解析", AppLocalization.string(benefits.largeFiles ? "可用" : "未开放"))
                    benefit("每日自主互动", limit(benefits.interactions))
                    benefit("每月赠送积分", benefits.credits.formatted())
                }
                selectionMark
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background {
                letterOutline.fill(EverlyTheme.canvas)
                letterOutline.fill(EverlyStationery.paper(accent, strength: colorScheme == .dark ? 0.13 : 0.17))
                letterOutline.strokeBorder(accent.opacity(isSelected ? 0.86 : 0.25), lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(letterOutline)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("subscription.plan.\(tier.rawValue)")
    }

    private var letterOutline: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 19, bottomLeadingRadius: 9, bottomTrailingRadius: 19, topTrailingRadius: 9)
    }

    private var header: some View {
        VStack(spacing: 4) {
            AccountArtwork(tier: tier)?.icon(size: 48)
            Text(tier.displayName)
                .font(.headline.weight(.semibold))
                .foregroundStyle(accent)
            Text("¥\(product.priceCNY.formatted(.number.precision(.fractionLength(0...2))))")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(EverlyTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private var selectionMark: some View {
        VStack(spacing: 3) {
            Image(systemName: isSelected ? "checkmark.seal.fill" : "seal")
                .font(.footnote)
                .accessibilityHidden(true)
            Text(AppLocalization.string("当前订阅"))
                .fixedSize(horizontal: false, vertical: true)
                .opacity(isCurrent ? 1 : 0)
                .accessibilityHidden(!isCurrent)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(accent)
    }

    private func benefit(_ title: String, _ value: String) -> some View {
        let label = Text(AppLocalization.string(title))
            .font(.caption2)
            .foregroundStyle(EverlyTheme.textSecondary)
            .multilineTextAlignment(.center)

        return VStack(spacing: 2) {
            // Reserve two lines across tiers, with any extra space above the label.
            label.lineLimit(2, reservesSpace: true)
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .bottom) {
                    label.lineLimit(2)
                }
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(EverlyTheme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func limit(_ count: Int?) -> String {
        count?.formatted() ?? AppLocalization.string("不限")
    }
}

private struct SubscriptionBenefits {
    let characters: Int?
    let conversations: Int?
    let largeFiles: Bool
    let interactions: Int?
    let credits: Int

    // Mirrors subscription_plans and tier_limits in the account catalog.
    init(tier: SubscriptionTier) {
        switch tier {
        case .free: (characters, conversations, largeFiles, interactions, credits) = (3, 1, false, 10, 0)
        case .base: (characters, conversations, largeFiles, interactions, credits) = (10, 3, false, 30, 200)
        case .pro: (characters, conversations, largeFiles, interactions, credits) = (23, 6, true, 60, 500)
        case .ultra: (characters, conversations, largeFiles, interactions, credits) = (nil, nil, true, nil, 1200)
        }
    }
}
