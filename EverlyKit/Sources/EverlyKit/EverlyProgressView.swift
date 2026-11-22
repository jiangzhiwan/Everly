import SwiftUI

/// Shared indeterminate progress indicator.
public struct EverlyProgressView: View {
    public enum Size {
        case compact
        case large

        fileprivate var width: CGFloat { self == .compact ? 34 : 88 }
        fileprivate var height: CGFloat { self == .compact ? 18 : 44 }
        fileprivate var lineWidth: CGFloat { self == .compact ? 1.15 : 2.05 }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private let label: String?
    private let size: Size
    private let onDarkBackground: Bool

    public init(_ label: String? = nil, size: Size = .compact, onDarkBackground: Bool = false) {
        self.label = label
        self.size = size
        self.onDarkBackground = onDarkBackground
    }

    public var body: some View {
        HStack(spacing: 9) {
            indicator
            if let label {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(EverlyKitTheme.muted)
            }
        }
        .accessibilityRepresentation {
            if let label {
                ProgressView { Text(label) }
            } else {
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        if reduceMotion || scenePhase != .active {
            stroke(visible: 0...1)
        } else {
            AnimatedStroke(draw: stroke(visible:))
        }
    }

    private func stroke(visible: ClosedRange<CGFloat>) -> some View {
        let dark = onDarkBackground || colorScheme == .dark
        let rose = dark ? Color(red: 1, green: 0.60, blue: 0.75) : Color(red: 0.77, green: 0.29, blue: 0.47)
        let gold = dark ? Color(red: 0.98, green: 0.82, blue: 0.55) : Color(red: 0.71, green: 0.49, blue: 0.22)

        return Canvas { context, bounds in
            guard visible.lowerBound < visible.upperBound else { return }
            let path = EverlyHeartLine().path(in: CGRect(origin: .zero, size: bounds))
            context.stroke(
                path.trimmedPath(from: visible.lowerBound, to: visible.upperBound),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: rose, location: 0),
                        .init(color: rose, location: 0.54),
                        .init(color: gold, location: 1)
                    ]),
                    startPoint: CGPoint(x: bounds.width * 0.05, y: 0),
                    endPoint: CGPoint(x: bounds.width * 0.95, y: 0)
                ),
                style: StrokeStyle(lineWidth: size.lineWidth, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: size.width, height: size.height)
    }

    private struct AnimatedStroke<Content: View>: View {
        @State private var start = Date.now
        let draw: (ClosedRange<CGFloat>) -> Content

        var body: some View {
            // Timeline updates stay separate from page and thumbnail transitions.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                draw(Self.visibleRange(elapsed: context.date.timeIntervalSince(start)))
            }
        }

        private static func visibleRange(elapsed: TimeInterval) -> ClosedRange<CGFloat> {
            let drawDuration = 0.95
            let eraseStart = drawDuration + 0.22
            let eraseDuration = 0.78
            let cycleDuration = eraseStart + eraseDuration + 0.10
            let phase = max(0, elapsed).truncatingRemainder(dividingBy: cycleDuration)

            let end = easedProgress(phase / drawDuration)
            let start = easedProgress((phase - eraseStart) / eraseDuration)
            return start...end
        }

        private static func easedProgress(_ progress: Double) -> CGFloat {
            let t = min(1, max(0, progress))
            return CGFloat(t * t * (3 - 2 * t))
        }
    }
}

public struct EverlyHeartLine: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }

        let leftJoin = point(0.45, 0.83)
        let rightJoin = point(0.55, 0.83)
        var path = Path()
        path.move(to: point(0.05, 0.83))
        path.addLine(to: leftJoin)
        // The horizontal lines connect to the outline, leaving the heart open between the joins.
        path.addCurve(to: point(0.25, 0.32), control1: point(0.35, 0.67), control2: point(0.25, 0.52))
        path.addCurve(to: point(0.50, 0.29), control1: point(0.25, 0.08), control2: point(0.42, 0.02))
        path.addCurve(to: point(0.75, 0.32), control1: point(0.58, 0.02), control2: point(0.75, 0.08))
        path.addCurve(to: rightJoin, control1: point(0.75, 0.52), control2: point(0.65, 0.67))
        path.addLine(to: point(0.95, 0.83))
        return path
    }
}
