import EverlyKit
import SwiftUI

struct SettingsPage<Content: View, Trailing: View>: View {
    let title: String
    let onBack: () -> Void
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        onBack: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.onBack = onBack
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                EverlyIconButton(icon: "chevron.left", accessibilityLabel: "返回", action: onBack)
                Text(LocalizedStringKey(title))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Spacer()
                trailing
            }
            .padding(.horizontal, 6)
            .frame(height: EverlyMetrics.topBarHeight)
            .overlay(alignment: .bottom) {
                EverlyStitchedRule(ornament: true)
                    .opacity(0.52)
                    .padding(.horizontal, EverlyMetrics.pagePadding)
            }

            ScrollView {
                VStack(spacing: EverlyMetrics.sectionSpacing) {
                    content
                }
                .padding(EverlyMetrics.pagePadding)
                .padding(.bottom, EverlyMetrics.scrollBottomPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnTap()
            .scrollIndicators(.hidden)
        }
        .everlyPageBackground()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension SettingsPage where Trailing == EmptyView {
    init(title: String, onBack: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, onBack: onBack, trailing: { EmptyView() }, content: content)
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    var detail: String?
    private let content: Content

    init(title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EverlySectionHeader(title: title, detail: detail)
            VStack(spacing: 0) {
                content
            }
            .everlySurface()
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let detail: String
    let icon: String
    let tint: Color
    var accessibilityIdentifier: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text(LocalizedStringKey(detail))
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            EverlyToggle(isOn: $isOn)
                .accessibilityLabel(Text(LocalizedStringKey(title)))
                .accessibilityIdentifier(accessibilityIdentifier ?? title)
        }
        .padding(12)
    }
}

struct SettingsActionRow: View {
    let title: String
    let detail: String
    let icon: String
    let tint: Color
    var action: () -> Void

    var body: some View {
        EverlyPressable(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EverlyTheme.textPrimary)
                    Text(LocalizedStringKey(detail))
                        .font(.caption)
                        .foregroundStyle(EverlyTheme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
    }
}

struct SettingsDivider: View {
    var body: some View {
        EverlyDivider(inset: 58)
    }
}
