import EverlyKit
import SwiftUI

private struct EverlyDialogDismissKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

struct EverlyDialogAction: View {
    @Environment(\.everlyDialogDismiss) private var dismiss
    private let title: Text
    private let role: ButtonRole?
    private let action: () -> Void

    init(_ title: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = Text(title)
        self.role = role
        self.action = action
    }

    init(_ title: some StringProtocol, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = Text(String(title))
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role) {
            action()
            dismiss()
        } label: {
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(role == .destructive ? EverlyTheme.destructive : EverlyTheme.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(role == .cancel ? EverlyTheme.canvas : EverlyTheme.roseSoft, in: RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(EverlyKitTheme.goldThread.opacity(0.35)) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private extension EnvironmentValues {
    var everlyDialogDismiss: @MainActor @Sendable () -> Void {
        get { self[EverlyDialogDismissKey.self] }
        set { self[EverlyDialogDismissKey.self] = newValue }
    }
}

private struct EverlyDialog<Actions: View, Message: View>: View {
    let title: LocalizedStringKey
    let actions: Actions
    let message: Message
    @Binding var isPresented: Bool
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea().accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                card.fixedSize(horizontal: false, vertical: true)
                ScrollView { card }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: 410)
            .padding(24)
        }
        .environment(\.everlyDialogDismiss, { isPresented = false })
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("everly.dialog")
        .onAppear { titleFocused = true }
    }

    private var card: some View {
        VStack(spacing: 12) {
            Image(systemName: "heart.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(EverlyKitTheme.goldThread)
                .frame(width: 36, height: 36)
                .background(EverlyTheme.roseSoft, in: Circle())
                .overlay { Circle().strokeBorder(EverlyKitTheme.goldThread.opacity(0.45)) }
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(EverlyTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            message
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textSecondary)
            VStack(spacing: 8) { actions }.padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 28)
                .fill(LinearGradient(colors: [EverlyTheme.surface, EverlyTheme.canvas], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.18), radius: 22, y: 10)
        }
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(EverlyKitTheme.goldThread.opacity(0.55)) }
        .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(EverlyKitTheme.goldThread.opacity(0.18)).padding(5).allowsHitTesting(false) }
    }
}

extension View {
    func everlyFadingDialog<Actions: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        modifier(FadingEverlyDialog(title: title, isPresented: isPresented, actions: actions))
    }

    func everlyDialog<Actions: View, Message: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder message: @escaping () -> Message
    ) -> some View {
        fullScreenCover(isPresented: isPresented) {
            EverlyDialog(title: title, actions: actions(), message: message(), isPresented: isPresented)
                .presentationBackground(.clear)
                .interactiveDismissDisabled()
        }
    }

    func everlyDialog<Actions: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        everlyDialog(title, isPresented: isPresented, actions: actions) { EmptyView() }
    }

    func everlyDialog<Item, Actions: View, Message: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        presenting item: Item?,
        @ViewBuilder actions: @escaping (Item) -> Actions,
        @ViewBuilder message: @escaping (Item) -> Message
    ) -> some View {
        everlyDialog(title, isPresented: isPresented) {
            if let item { actions(item) }
        } message: {
            if let item { message(item) }
        }
    }
}

private struct FadingEverlyDialog<Actions: View>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: LocalizedStringKey
    @Binding var isPresented: Bool
    @ViewBuilder let actions: () -> Actions

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isPresented)
            .accessibilityHidden(isPresented)
            .overlay {
                if isPresented {
                    EverlyDialog(title: title, actions: actions(), message: EmptyView(), isPresented: $isPresented)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isPresented)
    }
}
