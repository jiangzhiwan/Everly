import EverlyKit
import SwiftUI

/// A full-screen scrim with a stationery card drawn from the daily letter palette.
struct LaunchActivityView: View {
    let activity: LaunchActivity
    let store: AccountSessionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusesTitle: Bool
    @State private var appeared = false
    @State private var isSnoozing = false
    @State private var error: String?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.52)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                ScrollView {
                    card
                        .frame(maxWidth: 390)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                        .opacity(appeared ? 1 : 0)
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.96)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : EverlyKitMotion.page) { appeared = true }
            focusesTitle = true
        }
        .task(id: activity.id) {
            let remaining = activity.endsAt.timeIntervalSinceNow
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return }
            }
            store.closeLaunchActivity(activity.id)
        }
        .accessibilityAction(.escape) { if !isSnoozing { store.closeLaunchActivity(activity.id) } }
    }

    private var card: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(RadialGradient(colors: [DailyStationery.rose, EverlyKitTheme.ribbon], center: .topLeading, startRadius: 4, endRadius: 46))
                Circle().strokeBorder(DailyStationery.pearl.opacity(0.75), lineWidth: 1).padding(4)
                EverlySilkHeart(tint: DailyStationery.pearl).frame(width: 29, height: 15)
            }
            .frame(width: 54, height: 54)
            .accessibilityHidden(true)
            Text("活动公告")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CloudLoginPalette.accent)
            Text(activity.title)
                .font(.system(.title, design: .serif, weight: .semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($focusesTitle)
                .accessibilityIdentifier("launchActivity.title")
            EverlyStitchedRule(ornament: true)
            Text(activity.body)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(.footnote).foregroundStyle(CloudLoginPalette.accent)
            }
            CloudLoginButton(role: .prominent, action: { store.closeLaunchActivity(activity.id) }) {
                Text("关闭活动公告")
            }
            .disabled(isSnoozing)
            .accessibilityIdentifier("launchActivity.close")
            Button {
                isSnoozing = true
                error = nil
                Task {
                    defer { isSnoozing = false }
                    do { try await store.snoozeLaunchActivity(activity.id) }
                    catch { self.error = AppLocalization.string("暂时无法保存，请重试。") }
                }
            } label: {
                if isSnoozing { ProgressView() }
                else { Text("今日不再弹出").font(.subheadline.weight(.semibold)) }
            }
            .tint(CloudLoginPalette.accent)
            .disabled(isSnoozing)
            .accessibilityIdentifier("launchActivity.snooze")
        }
        .foregroundStyle(CloudLoginPalette.ink)
        .padding(.horizontal, 28)
        .padding(.vertical, 28)
        .background { DailyStationery.paper }
    }
}
