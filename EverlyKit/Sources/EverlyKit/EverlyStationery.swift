import SwiftUI

/// Surface treatments shared by controls, cards, and feature-specific layouts.
public enum EverlyStationery {
    public static func paper(_ tint: Color = EverlyKitTheme.roseSoft, strength: Double = 0.30) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(strength), location: 0),
                .init(color: EverlyKitTheme.canvas.opacity(0.2), location: 0.54),
                .init(color: EverlyKitTheme.goldWash.opacity(0.48), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static func outline(radius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: radius + 4,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius + 4,
            topTrailingRadius: radius,
            style: .continuous
        )
    }
}

public struct EverlyStitchedRule: View {
    var color: Color
    var ornament: Bool

    public init(color: Color = EverlyKitTheme.goldThread, ornament: Bool = false) {
        self.color = color
        self.ornament = ornament
    }

    public var body: some View {
        HStack(spacing: 5) {
            stitch
            if ornament {
                Rectangle()
                    .fill(color)
                    .frame(width: 3, height: 3)
                    .rotationEffect(.degrees(45))
                stitch
            }
        }
        .frame(height: ornament ? 5 : 1)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var stitch: some View {
        GeometryReader { proxy in
            Path { path in
                let y = proxy.size.height / 2
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: proxy.size.width, y: y))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 0.7, lineCap: .round, dash: [2.5, 3]))
        }
    }
}

public struct EverlySilkHeart: View {
    var tint: Color

    public init(tint: Color = EverlyKitTheme.thread) {
        self.tint = tint
    }

    public var body: some View {
        EverlyHeartLine()
            .stroke(tint, style: StrokeStyle(lineWidth: 0.95, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
