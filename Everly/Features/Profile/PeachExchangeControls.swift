import EverlyKit
import SwiftUI

struct PeachExchangeControls: View {
    @ObservedObject var account: AccountSessionStore
    let close: () -> Void
    let openStore: () -> Void

    @State private var quantity = "1"
    @State private var feedback: String?
    @State private var submitting = false
    @FocusState private var editingQuantity: Bool

    private var upper: Int64 {
        min(account.peachCoinBalance, Int64.max / PeachCoinRules.creditsPerCoin)
    }

    private var selected: Int64? {
        guard let value = Int64(quantity), value > 0, upper > 0 else { return nil }
        return min(value, upper)
    }

    var body: some View {
        VStack(spacing: 12) {
            if let pending = account.pendingPeachExchange {
                preview(pending)
                exchangeButton("重试兑换", amount: pending)
            } else if upper > 0 {
                preview(selected ?? 0)
                quantityControls
                exchangeButton("确认兑换", amount: selected)
            } else {
                Text("桃心币余额不足。")
                    .foregroundStyle(EverlyTheme.textSecondary)
                EverlyButton(role: .prominent, action: openStore) { Text("去充值") }
            }
            if let feedback {
                Text(feedback).font(.footnote).foregroundStyle(EverlyTheme.textPrimary)
            }
            EverlyButton(role: .quiet, action: close) { Text("取消") }
        }
        .disabled(submitting)
        .onChange(of: upper) { _, limit in
            if limit > 0, let value = Int64(quantity), value > limit { quantity = String(limit) }
        }
    }

    private func preview(_ amount: Int64) -> some View {
        HStack(spacing: 6) {
            AccountArtwork.peachCoin.icon(size: 28)
            Text(AppLocalization.format("用 %lld 枚桃心币兑换 %lld 积分", amount, PeachCoinRules.credits(for: amount) ?? 0))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .accessibilityIdentifier("peach.exchange.preview")
            AccountArtwork.credits.icon(size: 28)
        }
    }

    private var quantityControls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                EverlyIconButton(icon: "minus.circle", accessibilityLabel: AppLocalization.string("减少数量"), tint: EverlyKitTheme.goldThread) {
                    setQuantity((selected ?? 1) - 1)
                }
                .disabled((selected ?? 1) <= 1)
                .accessibilityIdentifier("peach.exchange.decrease")
                TextField("兑换数量", text: $quantity)
                    .onChange(of: quantity) { previous, input in
                        quantity = normalizedQuantity(input) ?? previous
                    }
                    .keyboardType(.numberPad)
                    .focused($editingQuantity)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 44)
                    .background(EverlyTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(EverlyKitTheme.goldThread.opacity(0.4)).allowsHitTesting(false) }
                    .accessibilityLabel("兑换数量")
                    .accessibilityIdentifier("peach.exchange.input")
                EverlyIconButton(icon: "plus.circle", accessibilityLabel: AppLocalization.string("增加数量"), tint: EverlyKitTheme.goldThread) {
                    setQuantity((selected ?? 0) + 1)
                }
                .disabled((selected ?? 0) >= upper)
                .accessibilityIdentifier("peach.exchange.increase")
            }
            EverlyIntegerSlider(value: Binding(get: { selected ?? 1 }, set: setQuantity),
                                in: 1...max(1, upper), label: AppLocalization.string("兑换数量"))
                .accessibilityIdentifier("peach.exchange.amount")
                .disabled(upper <= 1)
        }
        .disabled(account.isCloudBusy)
    }

    private func normalizedQuantity(_ input: String) -> String? {
        guard !input.isEmpty else { return "" }
        var digits = ""
        for character in input {
            guard let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
            digits.append(String(digit))
        }
        return String(min(upper, max(1, Int64(digits) ?? upper)))
    }

    private func setQuantity(_ value: Int64) {
        editingQuantity = false
        quantity = String(min(upper, max(1, value)))
    }

    private func exchangeButton(_ title: LocalizedStringKey, amount: Int64?) -> some View {
        EverlyButton(role: .prominent) {
            guard let amount, !submitting else { return }
            editingQuantity = false
            submitting = true
            feedback = nil
            Task {
                let succeeded = await account.exchangePeachCoins(amount)
                submitting = false
                if succeeded { close() } else { feedback = account.lastMessage }
            }
        } label: { Text(title) }
        .disabled(amount == nil || account.isCloudBusy)
        .accessibilityIdentifier("peach.exchange.confirm")
    }
}
