import EverlyKit
import SwiftUI

extension View {
    func everlySurface(
        fill: Color = EverlyTheme.canvas,
        tint: Color = EverlyTheme.roseSoft,
        radius: CGFloat = 11,
        edge: Color = EverlyKitTheme.paperEdge.opacity(0.5)
    ) -> some View {
        background {
            let outline = EverlyStationery.outline(radius: radius)
            outline.fill(fill)
            outline.fill(EverlyStationery.paper(tint, strength: 0.65))
            outline.strokeBorder(edge, lineWidth: 0.75)
        }
    }
}

struct EverlyFloralCorner: View {
    var tint = EverlyKitTheme.goldThread

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let height = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * width, y: y * height)
            }

            var stems = Path()
            stems.move(to: point(0.94, 0.14))
            stems.addQuadCurve(to: point(0.14, 0.94), control: point(0.37, 0.30))

            for (start, tip, controlA, controlB) in [
                (point(0.45, 0.52), point(0.32, 0.18), point(0.25, 0.47), point(0.45, 0.28)),
                (point(0.33, 0.67), point(0.68, 0.60), point(0.51, 0.82), point(0.57, 0.54)),
                (point(0.63, 0.33), point(0.60, 0.04), point(0.50, 0.24), point(0.69, 0.15))
            ] {
                stems.move(to: start)
                stems.addQuadCurve(to: tip, control: controlA)
                stems.addQuadCurve(to: start, control: controlB)
            }
            var lace = Path()
            lace.move(to: point(0.27, 0.88))
            lace.addQuadCurve(to: point(0.49, 0.83), control: point(0.38, 1.02))
            lace.addQuadCurve(to: point(0.72, 0.70), control: point(0.67, 0.92))
            lace.addQuadCurve(to: point(0.89, 0.47), control: point(0.88, 0.67))
            context.stroke(stems, with: .color(tint), style: StrokeStyle(lineWidth: 0.8, lineCap: .round))
            context.stroke(lace, with: .color(tint.opacity(0.7)), style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
