import EverlyKit
import SwiftUI

struct DailyLetterView: View {
    @ObservedObject var store: AccountSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusesLetter: Bool
    @State private var openedDay: String?
    @State private var stage = Stage.sealed
    @Namespace private var paperTransition

    private enum Stage: Int {
        case sealed, unsealing, extracting, reading
    }

    private var offerDay: String? {
        guard case let .offer(status, _, _) = store.dailyLetter else { return nil }
        return status.day
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.40)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                switch store.dailyLetter {
                case .checking:
                    ProgressView()
                        .tint(.white)
                        .accessibilityLabel(AppLocalization.string("正在查看今日来信…"))
                case .unavailable:
                    letterPage(height: geometry.size.height) {
                        Text(AppLocalization.string("暂时无法查看来信，请检查网络后重试。"))
                            .font(.subheadline)
                        action("重试", identifier: "dailyLetter.retry") { await store.checkDailyLetter() }
                    }
                case let .offer(status, isClaiming, failed):
                    if stage == .reading, openedDay == status.day {
                        letterPage(height: geometry.size.height) {
                            Text(AppLocalization.string("今日来信"))
                                .font(.system(.title, design: .serif, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityFocused($focusesLetter)
                            Text(AppLocalization.format("今日可领 %lld 积分", status.amount))
                                .font(.system(.title3, design: .serif, weight: .semibold))
                                .accessibilityIdentifier("dailyLetter.offer")

                            if failed {
                                Text(AppLocalization.string("暂时无法领取，请重试。"))
                                    .font(.subheadline)
                                    .foregroundStyle(CloudLoginPalette.accent)
                            }
                            action(failed ? "重试" : "领取", identifier: "dailyLetter.claim", isBusy: isClaiming) {
                                await store.claimDailyLetter()
                            }
                            .padding(.top, 6)
                        }
                        .transition(.opacity)
                    } else {
                        envelope(for: status.day, size: geometry.size)
                            .transition(.opacity)
                    }
                case let .received(amount):
                    letterPage(height: geometry.size.height) {
                        Text(AppLocalization.format("+%lld 积分", amount))
                            .font(.system(.largeTitle, design: .serif, weight: .semibold))
                            .foregroundStyle(CloudLoginPalette.accent)
                        Text(AppLocalization.string("积分已到账"))
                            .font(.subheadline)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("dailyLetter.received")
                case nil:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: offerDay) { _, day in
            if let day, day != openedDay {
                openedDay = nil
                stage = .sealed
            }
        }
        .task(id: openedDay) {
            guard let openedDay else { return }
            await openEnvelope(for: openedDay)
        }
        .task(id: store.dailyLetter) {
            guard case .received = store.dailyLetter else { return }
            do {
                try await Task.sleep(for: .seconds(1.45))
            } catch {
                return
            }
            await store.closeReceivedDailyLetter()
        }
    }

    private func envelope(for day: String, size: CGSize) -> some View {
        let width = min(310, size.width * 0.76, size.height * 0.65)
        let height = width * 0.62
        return Button {
            guard stage == .sealed else { return }
            openedDay = day
        } label: {
            EnvelopeArtwork(
                isOpen: stage.rawValue >= Stage.unsealing.rawValue,
                paperIsRising: stage == .extracting,
                paperTransition: paperTransition,
                width: width,
                height: height
            )
            .rotationEffect(.degrees(stage == .sealed ? -6 : 0))
            .offset(y: stage == .extracting ? height * 0.34 : 0)
            .contentShape(.rect)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(stage == .sealed)
        .accessibilityHidden(stage != .sealed)
        .accessibilityLabel(AppLocalization.string("打开信封"))
        .accessibilityIdentifier("dailyLetter.open")
    }

    private func openEnvelope(for day: String) async {
        if reduceMotion {
            stage = .reading
        } else {
            withAnimation(.easeInOut(duration: 0.38)) { stage = .unsealing }
            do {
                try await Task.sleep(for: .milliseconds(380))
                guard openedDay == day else { return }
                withAnimation(.easeInOut(duration: 0.43)) { stage = .extracting }
                try await Task.sleep(for: .milliseconds(430))
                guard openedDay == day else { return }
                withAnimation(.easeInOut(duration: 0.36)) { stage = .reading }
            } catch {
                return
            }
        }
        focusesLetter = true
    }

    private func letterPage<Content: View>(
        height: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                EverlySilkHeart(tint: CloudLoginPalette.accent)
                    .frame(width: 48, height: 25)
                content()
            }
            .foregroundStyle(CloudLoginPalette.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)
            .padding(.vertical, 36)
            .frame(maxWidth: 320)
            .background {
                DailyStationery.paper
                    .matchedGeometryEffect(id: "paper", in: paperTransition)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, minHeight: height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func action(
        _ title: String, identifier: String, isBusy: Bool = false, onTap: @escaping @MainActor () async -> Void
    ) -> some View {
        CloudLoginButton(role: .prominent, action: {
            Task { await onTap() }
        }) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().tint(CloudLoginPalette.ink)
                }
                Text(AppLocalization.string(title))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(isBusy)
        .accessibilityIdentifier(identifier)
    }
}
