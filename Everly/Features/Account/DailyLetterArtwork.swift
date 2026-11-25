import EverlyKit
import SwiftUI

enum DailyStationery {
    static let pearl = Color(red: 1, green: 0.978, blue: 0.968)
    static let blush = Color(red: 1, green: 0.888, blue: 0.939)
    static let rose = Color(red: 0.976, green: 0.714, blue: 0.822)
    static let lilac = Color(red: 0.862, green: 0.777, blue: 0.952)
    static let lining = Color(red: 0.73, green: 0.51, blue: 0.72)
    static let satin = Color(red: 0.895, green: 0.485, blue: 0.666)
    static let goldThread = EverlyKitTheme.goldThread

    static var paper: some View {
        let edge = RoundedRectangle(cornerRadius: 7)
        return edge
            .fill(LinearGradient(colors: [pearl, .white, blush.opacity(0.94)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { edge.strokeBorder(goldThread.opacity(0.56), lineWidth: 1) }
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(goldThread.opacity(0.30), lineWidth: 1)
                    .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                EverlyFloralCorner(tint: goldThread.opacity(0.59))
                    .frame(width: 29, height: 29)
                    .padding(13)
            }
            .overlay(alignment: .topTrailing) {
                EverlyFloralCorner(tint: goldThread.opacity(0.59))
                    .frame(width: 29, height: 29)
                    .rotationEffect(.degrees(180))
                    .padding(13)
            }
            .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct EnvelopeArtwork: View {
    let isOpen: Bool
    let paperIsRising: Bool
    let paperTransition: Namespace.ID
    let width: CGFloat
    let height: CGFloat

    private let edge = RoundedRectangle(cornerRadius: 9)

    var body: some View {
        ZStack {
            edge.fill(DailyStationery.lining)

            DailyStationery.paper
                .frame(width: width * 0.82, height: height * 0.88)
                .matchedGeometryEffect(id: "paper", in: paperTransition)
                .offset(y: paperIsRising ? -height * 0.90 : height * 0.01)
                .opacity(isOpen ? 1 : 0)
                .zIndex(1)

            pocket
                .zIndex(2)

            lid
                .rotation3DEffect(.degrees(isOpen ? 180 : 0), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.28)
                .zIndex(paperIsRising ? 0 : 3)

            ribbonAndSeal
                .scaleEffect(isOpen ? 0.78 : 1)
                .offset(y: height * (isOpen ? 0.27 : 0.125))
                .opacity(isOpen ? 0 : 1)
                .zIndex(4)
        }
        .frame(width: width, height: height)
        .shadow(color: Color.black.opacity(0.35), radius: 23, y: 16)
    }

    private var pocket: some View {
        ZStack {
            EnvelopeFold(side: .left)
                .fill(LinearGradient(colors: [DailyStationery.blush, DailyStationery.rose],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            EnvelopeFold(side: .right)
                .fill(LinearGradient(colors: [DailyStationery.blush, DailyStationery.lilac],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
            EnvelopeFold(side: .bottom)
                .fill(LinearGradient(colors: [DailyStationery.pearl, DailyStationery.blush, DailyStationery.lilac],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            EnvelopeFold(side: .bottom)
                .stroke(DailyStationery.goldThread.opacity(0.42), lineWidth: 0.8)
        }
        .clipShape(edge)
        .overlay { edge.strokeBorder(DailyStationery.goldThread.opacity(0.62), lineWidth: 0.9) }
        .overlay {
            pocketOrnaments
        }
    }

    private var pocketOrnaments: some View {
        HStack(alignment: .bottom, spacing: 8) {
            EverlyFloralCorner(tint: DailyStationery.goldThread.opacity(0.79))
                .frame(width: width * 0.112, height: width * 0.112)
            EverlyStitchedRule(color: DailyStationery.goldThread.opacity(0.70), ornament: true)
                .frame(width: width * 0.44)
                .padding(.bottom, 5)
            EverlyFloralCorner(tint: DailyStationery.goldThread.opacity(0.79))
                .frame(width: width * 0.112, height: width * 0.112)
                .scaleEffect(x: -1, y: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, height * 0.082)
    }

    private var lid: some View {
        let flap = EnvelopeFold(side: .top)
        return flap
            .fill(LinearGradient(colors: [DailyStationery.pearl, DailyStationery.blush, DailyStationery.lilac],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                flap.stroke(DailyStationery.goldThread.opacity(0.75), lineWidth: 1)
            }
            .overlay {
                flap.stroke(DailyStationery.goldThread.opacity(0.55),
                            style: StrokeStyle(lineWidth: 0.75, lineCap: .round, dash: [2.5, 3]))
                    .scaleEffect(x: 0.94, y: 0.88, anchor: .top)
                    .offset(y: height * 0.034)
            }
            .clipShape(edge)
            .shadow(color: CloudLoginPalette.accent.opacity(0.23), radius: 6, y: 4)
    }

    private var ribbonAndSeal: some View {
        ZStack {
            SatinRibbon()
                .frame(width: width * 0.55, height: height * 0.48)
                .offset(y: height * 0.054)
            waxSeal
        }
    }

    private var waxSeal: some View {
        let size = width * 0.127
        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [DailyStationery.rose, EverlyKitTheme.ribbon],
                                     center: .topLeading, startRadius: 0, endRadius: size))
            Circle().strokeBorder(DailyStationery.pearl.opacity(0.73), lineWidth: 0.8).padding(4)
            EverlySilkHeart(tint: DailyStationery.pearl)
                .frame(width: size * 0.65, height: size * 0.48)
        }
        .frame(width: size, height: size)
        .shadow(color: CloudLoginPalette.ink.opacity(0.42), radius: 5, y: 3)
    }
}

/// Silk loops and folded tails share the project's ribbon tint and gold thread.
struct SatinRibbon: View {
    var body: some View {
        let tail = RibbonFold(piece: .tail)
        let loop = RibbonFold(piece: .loop)
        ZStack {
            satin(tail)
            satin(tail).scaleEffect(x: -1, y: 1)
            satin(loop)
            satin(loop).scaleEffect(x: -1, y: 1)
        }
        .shadow(color: EverlyKitTheme.ribbon.opacity(0.29), radius: 4, y: 3)
    }

    private func satin(_ shape: RibbonFold) -> some View {
        shape
            .fill(LinearGradient(
                stops: [
                    .init(color: EverlyKitTheme.ribbon, location: 0),
                    .init(color: DailyStationery.satin, location: 0.23),
                    .init(color: DailyStationery.pearl, location: 0.44),
                    .init(color: DailyStationery.rose, location: 0.55),
                    .init(color: DailyStationery.satin, location: 0.78),
                    .init(color: EverlyKitTheme.ribbon, location: 1)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay { shape.stroke(DailyStationery.goldThread.opacity(0.80), lineWidth: 0.75) }
    }
}

private struct RibbonFold: Shape {
    enum Piece { case loop, tail }
    let piece: Piece

    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.width * x, y: rect.height * y)
        }

        return Path { path in
            path.move(to: point(0.50, 0.40))
            switch piece {
            case .loop:
                path.addCurve(to: point(0.06, 0.09), control1: point(0.36, 0.25), control2: point(0.14, -0.02))
                path.addCurve(to: point(0.09, 0.50), control1: point(-0.005, 0.20), control2: point(0.015, 0.43))
                path.addQuadCurve(to: point(0.50, 0.46), control: point(0.20, 0.64))
            case .tail:
                path.addCurve(to: point(0.15, 0.97), control1: point(0.40, 0.66), control2: point(0.22, 0.65))
                path.addLines([point(0.28, 0.90), point(0.31, 1.0)])
                path.addCurve(to: point(0.52, 0.44), control1: point(0.37, 0.77), control2: point(0.48, 0.76))
            }
            path.closeSubpath()
        }
    }
}

private struct EnvelopeFold: Shape {
    enum Side { case top, left, right, bottom }
    let side: Side

    func path(in rect: CGRect) -> Path {
        let topLeft = CGPoint.zero
        let topRight = CGPoint(x: rect.maxX, y: 0)
        let bottomLeft = CGPoint(x: 0, y: rect.maxY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let pocket = CGPoint(x: rect.midX, y: rect.height * 0.51)
        return Path { path in
            switch side {
            case .top:
                let tip = CGPoint(x: rect.midX, y: rect.height * 0.64)
                path.move(to: topLeft)
                path.addLine(to: topRight)
                path.addQuadCurve(to: tip, control: CGPoint(x: rect.width * 0.58, y: rect.height * 0.68))
                path.addQuadCurve(to: topLeft, control: CGPoint(x: rect.width * 0.42, y: rect.height * 0.68))
            case .left:
                path.move(to: topLeft)
                path.addLines([pocket, bottomLeft])
            case .right:
                path.move(to: topRight)
                path.addLines([pocket, bottomRight])
            case .bottom:
                path.move(to: bottomLeft)
                path.addLines([pocket, bottomRight])
            }
            path.closeSubpath()
        }
    }
}
