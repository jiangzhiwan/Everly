import EverlyKit
import SwiftUI

struct AdminCanvas: View {
    var body: some View {
        EverlyKitTheme.canvas
            .overlay { EverlyStationery.paper(strength: 0.43) }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

struct AdminPageHeading: View {
    let title: String
    let symbol: String

    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(EverlyKitTheme.thread)
                .frame(width: 38, height: 38)
                .background(EverlyKitTheme.roseSoft, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 27, weight: .semibold, design: .serif))
                .foregroundStyle(EverlyKitTheme.ink)
                .accessibilityAddTraits(.isHeader)
            EverlyStitchedRule(ornament: true)
        }
    }
}

extension View {
    func adminPaper(radius: CGFloat = 18) -> some View {
        background {
            let outline = EverlyStationery.outline(radius: radius)
            outline.fill(EverlyKitTheme.canvas)
            outline.fill(EverlyStationery.paper())
            outline.strokeBorder(EverlyKitTheme.paperEdge.opacity(0.45), lineWidth: 1)
        }
    }
}
