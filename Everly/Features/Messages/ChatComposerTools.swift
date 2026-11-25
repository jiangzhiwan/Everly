import EverlyKit
import SwiftUI

struct ChatComposerTools<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let gold = EverlyKitTheme.goldThread
        HStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            outline
                .fill(LinearGradient(
                    colors: [
                        colorScheme == .dark ? EverlyTheme.cardSurfaceStrong : Color(red: 1, green: 0.985, blue: 0.984),
                        EverlyTheme.roseSoft
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .shadow(color: gold.opacity(0.16), radius: 8, y: 3)
        }
        .overlay { outline.strokeBorder(gold.opacity(0.58), lineWidth: 0.8).allowsHitTesting(false) }
        .overlay(alignment: .bottomLeading) {
            ChatRibbon(highlight: EverlyTheme.cream, satin: EverlyTheme.rose, gold: gold)
                .offset(x: 18, y: 5)
        }
    }
}

struct ChatComposerToolsReveal: ViewModifier, Animatable {
    var progress: CGFloat

    static var transition: AnyTransition {
        .modifier(active: Self(progress: 0), identity: Self(progress: 1))
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.clipShape(RevealMask(progress: progress))
    }

    private struct RevealMask: Shape {
        let progress: CGFloat

        func path(in rect: CGRect) -> Path {
            // Include the ribbon and shadow when the reveal is complete.
            let bounds = rect.insetBy(dx: -16, dy: -16)
            return Path(CGRect(
                x: bounds.minX, y: bounds.minY,
                width: bounds.width * min(max(progress, 0), 1), height: bounds.height
            ))
        }
    }
}

struct ChatComposerToolIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(EverlyTheme.textPrimary)
            .frame(width: 35, height: 35)
            .background(EverlyTheme.cream.opacity(0.52), in: Circle())
            .overlay {
                Circle().strokeBorder(EverlyKitTheme.goldThread.opacity(0.52), lineWidth: 0.75)
            }
            .frame(width: EverlyMetrics.minimumTapSize, height: EverlyMetrics.minimumTapSize)
            .contentShape(Rectangle())
    }
}
