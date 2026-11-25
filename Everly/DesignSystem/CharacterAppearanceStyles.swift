import EverlyKit
import SwiftUI

extension CharacterAppearance.Wallpaper {
    var title: String {
        let key = switch self {
        case .standard: "默认"
        case .rose: "玫瑰信纸"
        case .lilac: "丁香花影"
        case .moon: "月光缎面"
        }
        return AppLocalization.string(key)
    }

    var tint: Color {
        switch self {
        case .standard: .clear
        case .rose: EverlyTheme.pinkDeep
        case .lilac: .purple
        case .moon: EverlyTheme.blue
        }
    }

    var symbol: String {
        switch self {
        case .standard: "rectangle"
        case .rose: "leaf.fill"
        case .lilac: "flower"
        case .moon: "moon.stars"
        }
    }
}

extension AccountAppearance.AvatarFrame {
    var title: String {
        let key = switch self {
        case .standard: "默认"
        case .ribbon: "粉缎蝴蝶结"
        case .blossom: "丁香花环"
        case .pearl: "珍珠金边"
        }
        return AppLocalization.string(key)
    }
}

extension CharacterAppearance.ProfileDecoration {
    var title: String {
        let key = switch self {
        case .standard: "默认"
        case .lace: "蕾丝花边"
        case .stationery: "压纹信笺"
        }
        return AppLocalization.string(key)
    }
}

struct UserAvatarFrameOverlay: View {
    let style: AccountAppearance.AvatarFrame
    let size: CGFloat

    private var tint: Color {
        switch style {
        case .standard: .clear
        case .ribbon: EverlyTheme.pinkDeep
        case .blossom: .purple
        case .pearl: EverlyKitTheme.goldThread
        }
    }

    var body: some View {
        if style != .standard {
            Circle()
                .strokeBorder(tint, style: StrokeStyle(
                    lineWidth: max(1, size * 0.022), lineCap: .round,
                    dash: style == .pearl ? [0.5, size * 0.07] : []
                ))
                .padding(-size * 0.045)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: style == .ribbon ? "gift.fill" : style == .blossom ? "flower" : "sparkle")
                        .font(.system(size: max(9, size * 0.20), weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(2)
                        .background(EverlyTheme.canvas, in: Circle())
                        .offset(x: size * 0.05, y: size * 0.04)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct CharacterProfileDecorationOverlay: View {
    let style: CharacterAppearance.ProfileDecoration

    var body: some View {
        if style != .standard {
            let tint = style == .lace ? EverlyTheme.pinkDeep : EverlyKitTheme.goldThread
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(tint.opacity(0.58), style: StrokeStyle(
                    lineWidth: 1, lineCap: .round, dash: style == .lace ? [1, 3] : []
                ))
                .padding(5)
                .overlay(alignment: .bottom) {
                    EverlyStitchedRule(color: tint, ornament: true)
                        .frame(width: 118)
                        .padding(10)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct CharacterChatWallpaper: View {
    let style: CharacterAppearance.Wallpaper

    var body: some View {
        ZStack {
            EverlyTheme.canvas
            LinearGradient(colors: [style.tint.opacity(0.21), style.tint.opacity(0.05)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            GeometryReader { geometry in
                ForEach(0..<18, id: \.self) { position in
                    let column = CGFloat(position % 3)
                    let row = CGFloat(position / 3)
                    Image(systemName: style.symbol)
                        .font(.system(size: position.isMultiple(of: 2) ? 29 : 18, weight: .ultraLight))
                        .rotationEffect(.degrees(Double((position % 4) - 2) * 14))
                        .foregroundStyle(style.tint.opacity(0.19))
                        .position(
                            x: geometry.size.width * (0.12 + column * 0.36 + row.truncatingRemainder(dividingBy: 2) * 0.07),
                            y: geometry.size.height * (0.09 + row * 0.166)
                        )
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
