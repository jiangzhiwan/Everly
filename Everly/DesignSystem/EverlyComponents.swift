import SwiftUI
import UIKit
import EverlyKit

// Compatibility name kept for feature files while the implementation lives in EverlyKit.
typealias EverlyIconButton = EverlyKit.EverlyIconButton

struct EverlyBrandMark: View {
    var size: CGFloat = 36

    var body: some View {
        EverlySilkHeart()
            .frame(width: size * 0.77, height: size * 0.50)
            .frame(width: size, height: size)
            .everlySurface(tint: EverlyTheme.roseSoft, radius: 8)
            .accessibilityHidden(true)
    }
}

struct EverlyAvatar: View {
    let shortName: String
    let style: AvatarStyle
    var size: CGFloat = 48
    var isOnline = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Text(shortName)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(style.tint)
                .frame(width: size, height: size)
                .background(style.background, in: Circle())
                .overlay { Circle().stroke(style.tint.opacity(0.16), lineWidth: 0.8) }

            if isOnline {
                Circle()
                    .fill(EverlyTheme.mint)
                    .frame(width: max(10, size * 0.23), height: max(10, size * 0.23))
                    .overlay { Circle().stroke(EverlyTheme.surface, lineWidth: 2) }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct EverlySearchField: View {
    @Binding var text: String
    var placeholder = "搜索"

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(EverlyTheme.textSecondary)
            EverlyTextField(placeholder: AppLocalization.string(placeholder), text: $text)
        }
    }
}

struct EverlyScreen<Content: View, Trailing: View>: View {
    let title: String
    let openSidebar: () -> Void
    private let backgroundPalette: EverlyBackgroundPalette
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        openSidebar: @escaping () -> Void,
        backgroundPalette: EverlyBackgroundPalette = .standard,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.openSidebar = openSidebar
        self.backgroundPalette = backgroundPalette
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                EverlyIconButton(icon: "line.3.horizontal", accessibilityLabel: "打开导航", action: openSidebar)
                    .accessibilityIdentifier("navigation.open")
                Text(LocalizedStringKey(title))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 6)
            .frame(height: EverlyMetrics.topBarHeight)
            // Keep the menu button's accessibility frame inside the header
            // when the surrounding page artwork is transformed.
            .accessibilityElement(children: .contain)
            .overlay(alignment: .bottom) {
                EverlyStitchedRule(ornament: true)
                    .opacity(0.52)
                    .padding(.horizontal, EverlyMetrics.pagePadding)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .everlyPageBackground(palette: backgroundPalette)
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension EverlyScreen where Trailing == EmptyView {
    init(
        title: String,
        openSidebar: @escaping () -> Void,
        backgroundPalette: EverlyBackgroundPalette = .standard,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, openSidebar: openSidebar, backgroundPalette: backgroundPalette, trailing: { EmptyView() }, content: content)
    }
}

struct EverlySectionHeader: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(spacing: 7) {
            EverlySilkHeart().frame(width: 23, height: 12)
            Text(LocalizedStringKey(title))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EverlyTheme.textPrimary)
            Spacer()
            if let detail {
                Text(LocalizedStringKey(detail))
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
        }
    }
}

/// Drawn replacement for the system LabeledContent row: label on the leading
/// edge, value trailing, both using theme text roles.
struct EverlyLabeledRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .foregroundStyle(EverlyTheme.textSecondary)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(EverlyTheme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
    }
}

struct EverlyUnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : String(count))
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 6 : 0)
            .frame(minWidth: 20, minHeight: 20)
            .background(EverlyTheme.rose, in: Capsule())
            .accessibilityLabel(AppLocalization.format("unread_count_format", count))
    }
}

struct EverlyEmptyState: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(EverlyKitTheme.thread)
                .frame(width: 60, height: 54)
                .everlySurface(tint: EverlyTheme.roseSoft, radius: 15)
                .overlay(alignment: .topTrailing) {
                    EverlyFloralCorner().frame(width: 24, height: 24).offset(x: 11, y: -8)
                }
                .accessibilityHidden(true)
            Text(LocalizedStringKey(title))
                .font(.headline)
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(LocalizedStringKey(subtitle))
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottomLeading) {
            EverlyFloralCorner()
                .frame(width: 42, height: 42)
                .rotationEffect(.degrees(180))
                .opacity(0.44)
                .padding(8)
        }
    }
}

extension View {
    /// Ends editing when a form surface receives a tap outside its active field.
    func dismissKeyboardOnTap() -> some View {
        // A regular gesture lets controls such as TextField keep their own tap
        // recognizer. A simultaneous gesture would resign the field during the
        // same event that is trying to focus it, making the keyboard disappear
        // immediately on some form surfaces.
        contentShape(Rectangle())
            .gesture(
                TapGesture().onEnded {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                }
            )
    }
}
