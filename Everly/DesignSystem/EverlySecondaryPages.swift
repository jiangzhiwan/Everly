import EverlyKit
import SwiftUI

/// Stack for feature-owned pages that can be opened from anywhere in the shell,
/// including the chat composer and nested detail pages.
@MainActor
@Observable
final class EverlySecondaryPages {
    struct Page: Identifiable {
        let id: UUID
        let content: AnyView
        let onClose: () -> Void
    }

    private(set) var pages: [Page] = []

    func push(_ page: Page) {
        guard !pages.contains(where: { $0.id == page.id }) else { return }
        pages.append(page)
    }

    func pop(from id: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        let removed = Array(pages[index...])
        pages.removeSubrange(index...)
        for page in removed.reversed() { page.onClose() }
    }
}

private struct EverlySecondaryPagesKey: EnvironmentKey {
    static let defaultValue: EverlySecondaryPages? = nil
}

private struct EverlyPageCloseKey: EnvironmentKey {
    static let defaultValue = EverlyPageCloseAction()
}

struct EverlyPageCloseAction {
    fileprivate var action: (() -> Void)?

    func callAsFunction() { action?() }
}

extension EnvironmentValues {
    fileprivate var everlySecondaryPages: EverlySecondaryPages? {
        get { self[EverlySecondaryPagesKey.self] }
        set { self[EverlySecondaryPagesKey.self] = newValue }
    }

    var everlyClosePage: EverlyPageCloseAction {
        get { self[EverlyPageCloseKey.self] }
        set { self[EverlyPageCloseKey.self] = newValue }
    }
}

enum EverlySecondaryPageHostPanRoute {
    case back
    case drawer
}

struct EverlySecondaryPageHost<Root: View>: View {
    let router: EverlySecondaryPages
    let canSwipeBackFromRoot: Bool
    let canSwipeDrawer: Bool
    let onRootPan: (EverlySecondaryPageHostPanRoute, UIGestureRecognizer.State, CGFloat, CGFloat, CGFloat) -> Void
    @ViewBuilder let root: () -> Root

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rootPanRoute: EverlySecondaryPageHostPanRoute?
    @State private var swipePageID: UUID?
    @State private var swipeDistance: CGFloat = 0
    @State private var blockedPages: Set<UUID> = []

    var body: some View {
        GeometryReader { proxy in
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first
            let topID = router.pages.last?.id
            ZStack {
                root()
                    .allowsHitTesting(topID == nil)
                    .accessibilityHidden(topID != nil)
                    .zIndex(0)

                ForEach(Array(router.pages.enumerated()), id: \.element.id) { index, page in
                    page.content
                        .environment(\.everlyPageTopInset, window?.safeAreaInsets.top ?? proxy.safeAreaInsets.top)
                        .environment(\.everlyPageBottomInset, window?.safeAreaInsets.bottom ?? proxy.safeAreaInsets.bottom)
                        .environment(\.everlyClosePage, EverlyPageCloseAction {
                            router.pop(from: page.id)
                        })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            EverlyBackground().ignoresSafeArea().allowsHitTesting(false)
                        }
                        .background {
                            EverlyTheme.canvas.ignoresSafeArea().allowsHitTesting(false)
                        }
                        .offset(x: swipePageID == page.id ? swipeDistance : 0)
                        .allowsHitTesting(topID == page.id && swipePageID == nil)
                        .accessibilityHidden(topID != page.id || swipePageID != nil)
                        .onPreferenceChange(EverlyPageBackDisabledKey.self) { isBlocked in
                            if isBlocked { blockedPages.insert(page.id) }
                            else { blockedPages.remove(page.id) }
                        }
                        .onDisappear { blockedPages.remove(page.id) }
                        .transition(reduceMotion ? .identity : EverlyNavigationTransition.secondaryPage)
                        .zIndex(Double(index + 1))
                }
            }
            .environment(\.everlySecondaryPages, router)
            .animation(reduceMotion ? nil : EverlyKitMotion.page, value: router.pages.map(\.id))
            .background {
                LeadingEdgeBackCapture(
                    isEnabled: topID.map { !blockedPages.contains($0) && swipePageID == nil }
                        ?? (canSwipeBackFromRoot || canSwipeDrawer),
                    allowsFullWidth: topID == nil && canSwipeDrawer
                ) { state, distance, velocity in
                    if state == .began, topID == nil {
                        rootPanRoute = canSwipeDrawer ? .drawer : .back
                    }
                    if let rootPanRoute {
                        onRootPan(rootPanRoute, state, distance, velocity, proxy.size.width)
                        if state == .ended || state == .cancelled || state == .failed {
                            self.rootPanRoute = nil
                        }
                        return
                    }
                    switch state {
                    case .began:
                        swipePageID = topID
                    case .changed:
                        swipeDistance = min(proxy.size.width, max(0, distance))
                    case .ended, .cancelled, .failed:
                        let shouldPop = state == .ended && AppShellGesturePolicy.shouldNavigateBack(
                            translation: distance, predictedEndTranslation: distance + velocity * 0.15,
                            containerWidth: proxy.size.width
                        )
                        withAnimation(reduceMotion ? nil : EverlyKitMotion.page) {
                            if shouldPop, let swipePageID, router.pages.last?.id == swipePageID {
                                router.pop(from: swipePageID)
                            }
                            swipeDistance = 0
                            swipePageID = nil
                        }
                    default:
                        break
                    }
                }
            }
        }
        .ignoresSafeArea(.keyboard)
    }
}

private struct EverlyPageBackDisabledKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct EverlySecondaryPageLink<Item, Destination: View>: ViewModifier {
    let item: Binding<Item?>
    let identity: (Item) -> AnyHashable
    let onDismiss: (() -> Void)?
    @ViewBuilder let destination: (Item) -> Destination

    @Environment(\.everlySecondaryPages) private var router
    @State private var routeID = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: item.wrappedValue.map(identity), initial: true) { old, new in
                guard let router else { return }
                if let new, let value = item.wrappedValue {
                    if old != nil && old != new {
                        router.pop(from: routeID)
                        routeID = UUID()
                    }
                    router.push(.init(id: routeID, content: AnyView(destination(value)), onClose: {
                        if item.wrappedValue.map(identity) == new { item.wrappedValue = nil }
                        onDismiss?()
                    }))
                } else {
                    router.pop(from: routeID)
                }
            }
            .onDisappear { router?.pop(from: routeID) }
    }
}

extension View {
    func everlySecondaryPage<Item: Identifiable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Destination
    ) -> some View {
        modifier(EverlySecondaryPageLink(item: item, identity: { AnyHashable($0.id) }, onDismiss: nil, destination: content))
    }

    func everlySecondaryPage<Destination: View>(
        isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Destination
    ) -> some View {
        let item = Binding<Bool?>(
            get: { isPresented.wrappedValue ? true : nil },
            set: { isPresented.wrappedValue = $0 == true }
        )
        return modifier(EverlySecondaryPageLink(item: item, identity: { AnyHashable($0) }, onDismiss: onDismiss) { _ in content() })
    }

    func everlyPageBackDisabled(_ isDisabled: Bool) -> some View {
        preference(key: EverlyPageBackDisabledKey.self, value: isDisabled)
    }
}
