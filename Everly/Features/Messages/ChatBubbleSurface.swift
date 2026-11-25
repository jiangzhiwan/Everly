import SwiftUI

/// The ribbon marks the start of a turn. Every bubble carries the same fine gold edge.
struct ChatBubbleSurface: ViewModifier {
    let isCurrentUser: Bool
    let showsRibbon: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var fillColors: [Color] {
        switch (colorScheme, isCurrentUser) {
        case (.dark, true): [Color(red: 0.27, green: 0.16, blue: 0.22), Color(red: 0.34, green: 0.20, blue: 0.27)]
        case (.dark, false): [Color(red: 0.22, green: 0.18, blue: 0.32), Color(red: 0.28, green: 0.22, blue: 0.37)]
        case (_, true): [Color(red: 1.00, green: 0.98, blue: 0.98), Color(red: 0.99, green: 0.90, blue: 0.93)]
        case (_, false): [Color(red: 0.99, green: 0.98, blue: 1.00), Color(red: 0.94, green: 0.91, blue: 0.99)]
        }
    }

    private var gold: Color {
        colorScheme == .dark
            ? Color(red: 0.86, green: 0.70, blue: 0.48)
            : Color(red: 0.70, green: 0.52, blue: 0.29)
    }

    func body(content: Content) -> some View {
        let outline = ChatPaperShape(foldOnTrailing: isCurrentUser)
        content
            .background {
                outline
                    .fill(LinearGradient(colors: fillColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: gold.opacity(0.09), radius: 3, x: 0, y: 2)
            }
            .overlay {
                outline.stroke(
                    LinearGradient(colors: [gold.opacity(0.62), gold.opacity(0.24), gold.opacity(0.54)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
            }
            .overlay {
                ChatPaperShape(foldOnTrailing: isCurrentUser, drawsFold: true)
                    .fill(gold.opacity(0.13))
                    .overlay {
                        ChatPaperShape(foldOnTrailing: isCurrentUser, drawsFold: true)
                            .stroke(gold.opacity(0.49), lineWidth: 0.65)
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: isCurrentUser ? .topTrailing : .topLeading) {
                if showsRibbon {
                    ChatRibbon(highlight: fillColors[0], satin: isCurrentUser ? EverlyTheme.rose : EverlyTheme.violet, gold: gold)
                        .offset(x: isCurrentUser ? -15 : 15, y: -5)
                }
            }
    }
}

private struct ChatPaperShape: Shape {
    let foldOnTrailing: Bool
    var drawsFold = false

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let corner = min(11, width / 4, height / 3)
        let fold = min(10, corner)
        let rise = min(2, height / 10)

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: foldOnTrailing ? rect.maxX - x : rect.minX + x, y: rect.minY + y)
        }

        var path = Path()
        path.move(to: point(fold, 1))
        if drawsFold {
            path.addQuadCurve(to: point(fold - 1, fold - 1), control: point(fold - 1.5, fold / 2))
            path.addQuadCurve(to: point(1, fold + 2), control: point(fold / 2, fold))
        } else {
            path.addCurve(to: point(width - corner, 2),
                          control1: point(width * 0.36, -rise), control2: point(width * 0.71, rise * 2))
            path.addQuadCurve(to: point(width - 1, corner + 1), control: point(width - 1, 2))
            path.addQuadCurve(to: point(width - 2, height - corner),
                              control: point(width - rise * 2, height * 0.56))
            path.addQuadCurve(to: point(width - corner - 3, height - 2), control: point(width - 2, height - 1))
            path.addCurve(to: point(corner, height - 2),
                          control1: point(width * 0.68, height - rise * 2), control2: point(width * 0.33, height + rise))
            path.addQuadCurve(to: point(2, height - corner + 1), control: point(2, height - 1))
            path.addQuadCurve(to: point(1, fold + 2), control: point(rise * 2, height * 0.57))
        }
        path.closeSubpath()
        return path
    }
}

struct ChatRibbon: View {
    let highlight: Color
    let satin: Color
    let gold: Color

    var body: some View {
        ChatRibbonShape()
            .fill(LinearGradient(colors: [highlight, satin], startPoint: .top, endPoint: .bottom))
            .overlay { ChatRibbonShape().stroke(gold.opacity(0.68), lineWidth: 0.55) }
            .overlay(alignment: .top) {
                Capsule().fill(satin).frame(width: 3, height: 4).offset(y: 3)
            }
            .frame(width: 17, height: 12)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

private struct ChatRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }

        var path = Path()
        path.move(to: point(0.50, 0.42))
        path.addQuadCurve(to: point(0.05, 0.24), control: point(0.12, -0.22))
        path.addQuadCurve(to: point(0.44, 0.54), control: point(-0.08, 0.67))
        path.addQuadCurve(to: point(0.20, 0.91), control: point(0.35, 0.77))
        path.addLines([point(0.33, 0.86), point(0.36, 1.00)])
        path.addQuadCurve(to: point(0.50, 0.58), control: point(0.48, 0.80))
        path.addQuadCurve(to: point(0.64, 1.00), control: point(0.52, 0.80))
        path.addLines([point(0.67, 0.86), point(0.80, 0.91)])
        path.addQuadCurve(to: point(0.56, 0.54), control: point(0.65, 0.77))
        path.addQuadCurve(to: point(0.95, 0.24), control: point(1.08, 0.67))
        path.addQuadCurve(to: point(0.50, 0.42), control: point(0.88, -0.22))
        path.closeSubpath()
        return path
    }
}
