import SwiftUI

/// The transform shared by the drawer host and each page's artwork layer.
/// Keeping it in the design system makes the decorative strokes stable while
/// the page is translated, tilted, and scaled during an interactive reveal.
struct EverlyDrawerTransform: Equatable {
    let progress: CGFloat
    let drawerWidth: CGFloat

    var pageScale: CGFloat { 1 - EverlyDrawerMetrics.pageScaleReduction * progress }
    var inverseScale: CGFloat { 1 / max(0.001, pageScale) }
    var pageRotation: Angle { .degrees(-EverlyDrawerMetrics.pageRotationDegrees * Double(progress)) }
    var inverseRotation: Angle { .degrees(EverlyDrawerMetrics.pageRotationDegrees * Double(progress)) }
    var pageOffset: CGFloat { drawerWidth * progress }
    var inverseOffset: CGFloat { -drawerWidth * progress }
}

private enum EverlyDrawerMetrics {
    static let pageScaleReduction: CGFloat = 0.08
    static let pageRotationDegrees: Double = 5
}

private struct EverlyDrawerTransformKey: EnvironmentKey {
    static let defaultValue = EverlyDrawerTransform(progress: 0, drawerWidth: EverlyMetrics.sidebarMaximumWidth)
}

extension EnvironmentValues {
    var everlyDrawerTransform: EverlyDrawerTransform {
        get { self[EverlyDrawerTransformKey.self] }
        set { self[EverlyDrawerTransformKey.self] = newValue }
    }
}

private struct EverlyPageTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var everlyPageTopInset: CGFloat {
        get { self[EverlyPageTopInsetKey.self] }
        set { self[EverlyPageTopInsetKey.self] = newValue }
    }
}

/// EverlyAI's light sakura portrait artwork. The canvas derives its height from the
/// viewport width (2.97:1) so the strokes keep the same pixel positions on
/// every page, regardless of the page's content height.
struct EverlyBackground: View {
    private let referenceCanvasAspectRatio: CGFloat = 2.97
    private let highlights: [(CGFloat, CGFloat, CGFloat, Double)] = [
        (0.10, 0.20, 3, 0.46), (0.82, 0.24, 2, 0.40), (0.22, 0.43, 4, 0.36),
        (0.72, 0.52, 3, 0.42), (0.15, 0.68, 2, 0.38), (0.86, 0.73, 5, 0.30),
        (0.39, 0.82, 3, 0.38), (0.68, 0.91, 2, 0.40)
    ]
    private let glowDots: [(CGFloat, CGFloat, CGFloat, Double)] = [
        (0.13, 0.30, 11, 0.16), (0.82, 0.39, 16, 0.13),
        (0.24, 0.61, 9, 0.18), (0.76, 0.70, 13, 0.15),
        (0.18, 0.88, 15, 0.14), (0.88, 0.92, 10, 0.16)
    ]

    var body: some View {
        EverlyTheme.mobileGradient
            .overlay {
                GeometryReader { proxy in
                    let canvasHeight = proxy.size.width * referenceCanvasAspectRatio

                    ZStack {
                        RadialGradient(
                            colors: [
                                EverlyTheme.pinkDeep.opacity(0.25),
                                EverlyTheme.pink.opacity(0.14),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: proxy.size.width * 0.72
                        )
                        .frame(width: proxy.size.width * 1.45, height: proxy.size.width * 1.45)
                        .position(x: proxy.size.width * 0.92, y: canvasHeight * 0.16)

                        RadialGradient(
                            colors: [
                                EverlyTheme.warmGold.opacity(0.30),
                                EverlyTheme.warmGold.opacity(0.12),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: proxy.size.width * 0.82
                        )
                        .frame(width: proxy.size.width * 1.65, height: proxy.size.width * 1.65)
                        .position(x: proxy.size.width * 0.06, y: canvasHeight * 0.62)

                        RadialGradient(
                            colors: [
                                Color.white.opacity(0.82),
                                Color.white.opacity(0.22),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: proxy.size.width * 0.64
                        )
                        .frame(width: proxy.size.width * 1.25, height: proxy.size.width * 1.25)
                        .position(x: proxy.size.width * 0.72, y: canvasHeight * 0.39)

                        RoundedRectangle(cornerRadius: 52, style: .continuous)
                            .fill(.white.opacity(0.055))
                            .overlay {
                                RoundedRectangle(cornerRadius: 52, style: .continuous)
                                    .stroke(.white.opacity(0.52), lineWidth: 0.9)
                            }
                            .frame(width: proxy.size.width * 0.88, height: canvasHeight * 0.92)
                            .rotationEffect(.degrees(-6))
                            .offset(x: -proxy.size.width * 0.25, y: canvasHeight * 0.20)

                        RoundedRectangle(cornerRadius: 48, style: .continuous)
                            .fill(.white.opacity(0.025))
                            .overlay {
                                RoundedRectangle(cornerRadius: 48, style: .continuous)
                                    .stroke(EverlyTheme.pink.opacity(0.18), lineWidth: 0.8)
                            }
                            .frame(width: proxy.size.width * 0.72, height: canvasHeight * 0.82)
                            .rotationEffect(.degrees(-6))
                            .offset(x: proxy.size.width * 0.42, y: canvasHeight * 0.12)

                        LinearGradient(
                            colors: [.clear, .white.opacity(0.22), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .rotationEffect(.degrees(-6))
                        .offset(x: -proxy.size.width * 0.20)

                        ForEach(Array(glowDots.enumerated()), id: \.offset) { _, dot in
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [.white.opacity(dot.3), .white.opacity(dot.3 * 0.42), .clear],
                                        center: .center,
                                        startRadius: 0,
                                        endRadius: dot.2 * 0.9
                                    )
                                )
                                .frame(width: dot.2 * 1.8, height: dot.2 * 1.8)
                                .position(x: proxy.size.width * dot.0, y: canvasHeight * dot.1)
                        }

                        ForEach(Array(highlights.enumerated()), id: \.offset) { _, highlight in
                            Circle()
                                .fill(.white.opacity(highlight.3))
                                .frame(width: highlight.2, height: highlight.2)
                                .position(x: proxy.size.width * highlight.0, y: canvasHeight * highlight.1)
                                .shadow(color: .white.opacity(0.58), radius: highlight.2)
                        }
                    }
                    .frame(width: proxy.size.width, height: canvasHeight, alignment: .top)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    .clipped()
                }
            }
            .allowsHitTesting(false)
    }
}

/// The cream-to-coral artwork visible beneath the open drawer.
struct EverlyDrawerBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    private let sparkles: [(CGFloat, CGFloat, CGFloat)] = [
        (0.08, 0.18, 2), (0.24, 0.25, 4), (0.16, 0.42, 2), (0.39, 0.49, 3),
        (0.10, 0.61, 3), (0.28, 0.69, 5), (0.44, 0.77, 2), (0.19, 0.87, 4),
        (0.55, 0.31, 2), (0.62, 0.56, 4), (0.49, 0.66, 2), (0.67, 0.89, 3)
    ]
    private let glowDots: [(CGFloat, CGFloat, CGFloat, Double)] = [
        (0.14, 0.54, 14, 0.20), (0.31, 0.60, 8, 0.30), (0.49, 0.63, 18, 0.24),
        (0.21, 0.72, 10, 0.27), (0.58, 0.76, 13, 0.22), (0.38, 0.82, 7, 0.32),
        (0.12, 0.91, 12, 0.20), (0.63, 0.94, 17, 0.25)
    ]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: colorScheme == .dark ? EverlyTheme.canvas : Color(red: 1.0, green: 0.985, blue: 0.96), location: 0),
                        .init(color: colorScheme == .dark ? EverlyTheme.surfaceStrong : Color(red: 1.0, green: 0.89, blue: 0.86), location: 0.48),
                        .init(color: colorScheme == .dark ? EverlyTheme.roseSoft : Color(red: 1.0, green: 0.68, blue: 0.72), location: 1)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [.white.opacity(colorScheme == .dark ? 0.08 : 0.72), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: proxy.size.width * 0.58
                )
                .frame(width: proxy.size.width * 1.15, height: proxy.size.width * 1.15)
                .position(x: proxy.size.width * 0.16, y: proxy.size.height * 0.20)

                RoundedRectangle(cornerRadius: 54, style: .continuous)
                    .fill(.white.opacity(0.07))
                    .overlay {
                        RoundedRectangle(cornerRadius: 54, style: .continuous)
                            .stroke(.white.opacity(0.46), lineWidth: 1)
                    }
                    .frame(width: proxy.size.width * 0.92, height: proxy.size.height * 1.02)
                    .rotationEffect(.degrees(-7))
                    .offset(x: -proxy.size.width * 0.20, y: proxy.size.height * 0.19)

                LinearGradient(
                    colors: [.white.opacity(0), .white.opacity(0.18), .white.opacity(0)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .rotationEffect(.degrees(-8))
                .offset(x: -proxy.size.width * 0.22)

                ForEach(Array(glowDots.enumerated()), id: \.offset) { _, dot in
                    Circle()
                        .fill(.white.opacity(dot.3))
                        .frame(width: dot.2, height: dot.2)
                        .blur(radius: dot.2 * 0.32)
                        .position(x: proxy.size.width * dot.0, y: proxy.size.height * dot.1)
                }

                ForEach(Array(sparkles.enumerated()), id: \.offset) { _, sparkle in
                    Circle()
                        .fill(.white.opacity(0.68))
                        .frame(width: sparkle.2, height: sparkle.2)
                        .position(x: proxy.size.width * sparkle.0, y: proxy.size.height * sparkle.1)
                        .shadow(color: .white.opacity(0.82), radius: sparkle.2 * 1.4)
                }
            }
            .compositingGroup()
            // The artwork is static while the drawer progress animates.
            // Rasterizing it keeps slow drags from re-running ~25 layer
            // trees (blurs and shadows included) every frame, which showed
            // up as skipped frames on a mid-range drag.
            .drawingGroup()
        }
        .allowsHitTesting(false)
    }
}

private struct EverlyContentBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct EverlyPageBackgroundModifier: ViewModifier {
    @Environment(\.everlyPageTopInset) private var topInset
    @Environment(\.everlyDrawerTransform) private var transform
    var usesArtwork = true
    /// Manually measured keyboard overlap with the content bottom. The page
    /// opts out of system keyboard avoidance entirely because the child-level
    /// `.ignoresSafeArea(.keyboard)` is unreliable for the taller password
    /// AutoFill keyboard — measuring the frame keeps the artwork full-bleed
    /// while the content avoids by exactly the overlap height.
    @State private var keyboardOverlap: CGFloat = 0
    @State private var keyboardAnimationDuration: Double = 0.25
    /// The content's natural bottom edge in window coordinates, measured
    /// before the keyboard padding is applied. Overlap must be computed from
    /// this edge rather than the window bottom: sheets (login, search) end
    /// above the home-indicator band or lift above the keyboard as a whole,
    /// so padding the full keyboard height would leave a blank gap between
    /// the content and the keyboard.
    @State private var contentBottomInWindow: CGFloat = 0
    /// Keyboard top edge in window coordinates while the keyboard is visible.
    @State private var keyboardTopInWindow: CGFloat?

    private static let probeLogger = SafeLogger(category: "KeyboardProbe")
    private static let probeEnabled = ProcessInfo.processInfo.arguments.contains("-ui-keyboard-probe")

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Use the actual window safe-area height captured by the shell.
            // safeAreaPadding is zero here because the shell is full-screen.
            .padding(.top, topInset)
            // Probe the natural content bottom before the keyboard padding is
            // applied; see contentBottomInWindow for why the overlap can't be
            // derived from the window bottom alone. The probe sits before the
            // padding, so recomputing the overlap never feeds back into the
            // measured geometry.
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: EverlyContentBottomKey.self,
                        value: geo.frame(in: .global).maxY
                    )
                }
            }
            .onPreferenceChange(EverlyContentBottomKey.self) { bottom in
                contentBottomInWindow = bottom
                syncKeyboardOverlap(animated: false)
            }
            .padding(.bottom, keyboardOverlap)
            .background {
                ZStack {
                    if usesArtwork {
                        // The artwork counteracts the page's 2D drawer transform
                        // so the decorative strokes stay visually stable while the
                        // page translates, rotates and scales during the drawer.
                        EverlyBackground()
                            .ignoresSafeArea()
                            .offset(x: transform.inverseOffset)
                            .rotationEffect(transform.inverseRotation, anchor: .leading)
                            .scaleEffect(transform.inverseScale, anchor: .leading)
                    } else {
                        Color(uiColor: .systemBackground)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .ignoresSafeArea(.container)
            // The background layer fills the whole window; keyboard avoidance is
            // applied to the content only, via the measured overlap padding.
            .ignoresSafeArea(.keyboard)
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.keyboardWillChangeFrameNotification
            )) { notification in
                guard let info = notification.userInfo,
                      let endFrame = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                keyboardAnimationDuration = duration
                keyboardTopInWindow = endFrame.minY
                syncKeyboardOverlap(animated: true)
                Self.probe("keyboardWillChangeFrame top=\(endFrame.minY) bottom=\(contentBottomInWindow)")
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.keyboardWillHideNotification
            )) { _ in
                keyboardTopInWindow = nil
                syncKeyboardOverlap(animated: true)
                Self.probe("keyboardWillHide overlap=0")
            }
    }

    /// Overlap = how far the keyboard rises above the content's own bottom
    /// edge. Recomputed both when the keyboard frame changes and when the
    /// content's laid-out bottom moves (e.g. a sheet lifting above the
    /// keyboard), so the two edges always meet without a blank band.
    private func syncKeyboardOverlap(animated: Bool) {
        let windowBounds = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.bounds ?? UIScreen.main.bounds
        let contentBottom = contentBottomInWindow > 0
            ? min(contentBottomInWindow, windowBounds.maxY)
            : windowBounds.maxY
        let target: CGFloat
        if let keyboardTop = keyboardTopInWindow {
            target = max(0, contentBottom - keyboardTop)
        } else {
            target = 0
        }
        guard keyboardOverlap != target else { return }
        if animated {
            withTransaction(transaction(duration: keyboardAnimationDuration)) { keyboardOverlap = target }
        } else {
            var t = Transaction()
            t.animation = nil
            withTransaction(t) { keyboardOverlap = target }
        }
        Self.probe("overlap=\(target) contentBottom=\(contentBottom) keyboardTop=\(keyboardTopInWindow.map(String.init(describing:)) ?? "hidden")")
    }

    private func transaction(duration: Double) -> Transaction {
        var t = Transaction()
        t.animation = duration > 0 ? .easeInOut(duration: duration) : nil
        return t
    }

    private static func probe(_ message: String) {
        guard probeEnabled else { return }
        probeLogger.info(message)
        // Mirror to stdout so the probe is visible in the plain Xcode console.
        print("[KeyboardProbe] \(message)")
    }
}

private struct EverlyBackGestureProgressKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct EverlyBackGestureWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

enum EverlyBackGestureTarget: Equatable {
    case secondaryPage
    case modelServiceEditor
}

private struct EverlyBackGestureTargetKey: EnvironmentKey {
    static let defaultValue: EverlyBackGestureTarget?
        = nil
}

extension EnvironmentValues {
    var everlyBackGestureProgress: CGFloat {
        get { self[EverlyBackGestureProgressKey.self] }
        set { self[EverlyBackGestureProgressKey.self] = newValue }
    }

    var everlyBackGestureWidth: CGFloat {
        get { self[EverlyBackGestureWidthKey.self] }
        set { self[EverlyBackGestureWidthKey.self] = newValue }
    }

    var everlyBackGestureTarget: EverlyBackGestureTarget? {
        get { self[EverlyBackGestureTargetKey.self] }
        set { self[EverlyBackGestureTargetKey.self] = newValue }
    }
}

extension View {
    func everlyPageBackground(usesArtwork: Bool = true) -> some View {
        modifier(EverlyPageBackgroundModifier(usesArtwork: usesArtwork))
    }

    func everlyMainPageBackground() -> some View {
        modifier(EverlyPageBackgroundModifier())
    }
}

/// Push-style transitions used by the hand-built secondary-page stacks.
/// The outgoing page moves a short distance to create the slower iOS Settings
/// parallax while the incoming page travels the full screen width and covers it.
enum EverlyNavigationTransition {
    static let parallaxDistance: CGFloat = 72

    // A secondary page always travels the full container width. SwiftUI's
    // move transition derives that width from the mounted page itself and
    // keeps accessibility hit frames aligned during the entrance animation.
    static let secondaryPage: AnyTransition = .move(edge: .trailing)
}
