import SwiftUI

/// A scene-local presentation above any open SwiftUI sheet or full-screen cover.
struct DailyLetterPresenter: UIViewRepresentable {
    let store: AccountSessionStore
    let isPresented: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.update(store: store, isPresented: isPresented)
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: Void) {
        anchor.removeLetter()
    }

    final class Anchor: UIView {
        private weak var store: AccountSessionStore?
        private weak var previousKeyWindow: UIWindow?
        private var letterWindow: UIWindow?
        private var wantsLetter = false

        func update(store: AccountSessionStore, isPresented: Bool) {
            self.store = store
            wantsLetter = isPresented
            // Window changes can synchronously reenter SwiftUI layout.
            Task { @MainActor [weak self] in self?.presentIfNeeded() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            presentIfNeeded()
        }

        private func presentIfNeeded() {
            guard wantsLetter, let store, let sourceWindow = window, let scene = sourceWindow.windowScene else {
                removeLetter()
                return
            }
            guard letterWindow == nil else { return }

            let host = UIHostingController(rootView: LaunchLetterContent(store: store))
            host.view.backgroundColor = .clear
            host.view.accessibilityViewIsModal = true

            let overlay = UIWindow(windowScene: scene)
            overlay.windowLevel = .alert + 1
            overlay.backgroundColor = .clear
            overlay.rootViewController = host
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow) ?? sourceWindow
            previousKeyWindow?.endEditing(true)
            letterWindow = overlay
            overlay.makeKeyAndVisible()
        }

        func removeLetter() {
            guard let overlay = letterWindow else { return }
            let wasKey = overlay.isKeyWindow
            letterWindow = nil
            overlay.isHidden = true
            if wasKey { previousKeyWindow?.makeKey() }
            previousKeyWindow = nil
        }
    }
}

private struct LaunchLetterContent: View {
    @ObservedObject var store: AccountSessionStore

    var body: some View {
        if let activity = store.launchActivities.first {
            LaunchActivityView(activity: activity, store: store)
                .id(activity.id)
        } else {
            DailyLetterView(store: store)
        }
    }
}
