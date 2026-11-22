import SwiftUI

private struct EverlyColorComponents {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

enum EverlyTheme {
    // EverlyAI's mobile canvas is deliberately warm and low contrast. Keeping
    // the named aliases below lets existing feature views share the original
    // palette without each feature knowing about the artwork implementation.
    static let pink = adaptive(light: .init(1.0, 0.88, 0.92), dark: .init(0.42, 0.20, 0.29))
    static let pinkDeep = adaptive(light: .init(0.98, 0.62, 0.76), dark: .init(1.0, 0.60, 0.76))
    static let warmGold = adaptive(light: .init(0.96, 0.78, 0.42), dark: .init(0.56, 0.40, 0.19))
    static let blueDeep = adaptive(light: .init(0.42, 0.62, 0.94), dark: .init(0.55, 0.72, 1.0))
    static let cream = adaptive(light: .init(1.0, 0.98, 0.96), dark: .init(0.075, 0.07, 0.09))
    static let sky = adaptive(light: .init(0.96, 0.94, 1.0), dark: .init(0.12, 0.13, 0.20))
    static let ink = adaptive(light: .init(0.24, 0.23, 0.31), dark: .init(0.94, 0.93, 0.97))
    static let muted = adaptive(light: .init(0.50, 0.48, 0.58), dark: .init(0.70, 0.68, 0.77))
    static let cardSurface = adaptive(light: .init(1.0, 0.93, 0.95), dark: .init(0.13, 0.12, 0.18))
    static let cardSurfaceStrong = adaptive(light: .init(1.0, 0.87, 0.92), dark: .init(0.18, 0.16, 0.24))
    static let cardStroke = adaptive(light: .init(0.74, 0.86, 1.0), dark: .init(0.40, 0.34, 0.52))

    // Compatibility names used by the current UI feature modules.
    static let canvas = cream
    static let canvasRaised = cream.opacity(0.94)
    static let surface = cardSurface
    static let surfaceStrong = cardSurfaceStrong
    static let textPrimary = ink
    static let textSecondary = muted
    static let border = cardStroke
    static let rose = pinkDeep
    static let roseSoft = pink
    static let blue = blueDeep
    static let blueSoft = sky
    static let mint = adaptive(light: .init(0.33, 0.70, 0.62), dark: .init(0.35, 0.76, 0.67))
    static let amber = adaptive(light: .init(0.91, 0.64, 0.25), dark: .init(0.96, 0.69, 0.31))
    static let violet = adaptive(light: .init(0.62, 0.49, 0.82), dark: .init(0.68, 0.57, 0.90))
    static let destructive = adaptive(light: .init(0.79, 0.23, 0.24), dark: .init(1.0, 0.43, 0.44))

    static let mobileGradient = LinearGradient(
        stops: [
            .init(color: adaptive(light: .init(1.0, 0.90, 0.94), dark: .init(0.16, 0.09, 0.13)), location: 0),
            .init(color: adaptive(light: .init(1.0, 0.985, 0.975), dark: .init(0.13, 0.10, 0.12)), location: 0.34),
            .init(color: adaptive(light: .init(1.0, 0.91, 0.73), dark: .init(0.20, 0.15, 0.09)), location: 0.70),
            .init(color: adaptive(light: .init(1.0, 0.94, 0.96), dark: .init(0.11, 0.08, 0.11)), location: 1)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let drawerCanvasTop = adaptive(light: .init(0.92, 0.91, 0.91), dark: .init(0.075, 0.07, 0.09))
    static let mainPageGradient = LinearGradient(
        stops: [
            .init(color: drawerCanvasTop, location: 0),
            .init(color: adaptive(light: .init(0.96, 0.94, 0.93), dark: .init(0.13, 0.105, 0.12)), location: 0.42),
            .init(color: adaptive(light: .init(0.96, 0.85, 0.83), dark: .init(0.23, 0.135, 0.16)), location: 1)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    static let mainPageGlow = adaptive(light: .init(0.91, 0.70, 0.66), dark: .init(0.50, 0.26, 0.30))

    private static func adaptive(light: EverlyColorComponents, dark: EverlyColorComponents) -> Color {
        Color(
            uiColor: UIColor { traits in
                let value = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: value.red, green: value.green, blue: value.blue, alpha: 1)
            }
        )
    }
}

enum EverlyMetrics {
    static let pagePadding: CGFloat = 16
    static let scrollBottomPadding: CGFloat = 52
    static let sectionSpacing: CGFloat = 20
    static let rowSpacing: CGFloat = 12
    static let cardRadius: CGFloat = 8
    static let controlRadius: CGFloat = 8
    static let topBarHeight: CGFloat = 54
    static let minimumTapSize: CGFloat = 44
    static let sidebarMaximumWidth: CGFloat = 330
    static let sidebarWidthRatio: CGFloat = 0.76
    static let drawerCornerRadius: CGFloat = 28
}

/// Shared easing math for interactive and animated motion. Keeping the curve
/// in the design system lets the drawer transform and the gesture policy map
/// progress with the same feel without duplicating the function.
enum EverlyAnimationCurves {
    /// Symmetric cubic smoothstep: fast through the middle, gentle at both
    /// ends, continuous first derivative everywhere on [0, 1]. The zero
    /// velocity at the boundaries matters for slow drags and staged phases:
    /// a piecewise curve makes the content visibly jump as the finger crawls
    /// across a joint.
    static func smoothstep(_ value: CGFloat) -> CGFloat {
        let clamped = min(1, max(0, value))
        return clamped * clamped * (3 - 2 * clamped)
    }
}

extension AvatarStyle {
    var tint: Color {
        switch self {
        case .rose: EverlyTheme.rose
        case .blue: EverlyTheme.blue
        case .mint: EverlyTheme.mint
        case .amber: EverlyTheme.amber
        case .violet: EverlyTheme.violet
        case .graphite: EverlyTheme.textSecondary
        }
    }

    var background: Color {
        switch self {
        case .rose: EverlyTheme.roseSoft
        case .blue: EverlyTheme.blueSoft
        case .mint: EverlyTheme.mint.opacity(0.16)
        case .amber: EverlyTheme.amber.opacity(0.17)
        case .violet: EverlyTheme.violet.opacity(0.16)
        case .graphite: EverlyTheme.border.opacity(0.62)
        }
    }
}
