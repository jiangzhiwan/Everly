import EverlyKit
import SwiftUI

enum CloudLoginPalette {
    static let ink = Color(red: 0.33, green: 0.20, blue: 0.32)
    static let muted = Color(red: 0.46, green: 0.32, blue: 0.43)
    static let accent = Color(red: 0.56, green: 0.16, blue: 0.36)
    static let rose = Color(red: 1, green: 0.71, blue: 0.82)
    static let peach = Color(red: 1, green: 0.87, blue: 0.73)
    static let gold = Color(red: 0.88, green: 0.66, blue: 0.40)

    static var petalGradient: LinearGradient {
        LinearGradient(colors: [rose, peach], startPoint: .leading, endPoint: .trailing)
    }
}

struct CloudLoginArtwork: View {
    var body: some View {
        GeometryReader { proxy in
            Image(.authFairytaleArtwork)
                .resizable()
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .clipped()
        }
        .background(CloudLoginPalette.peach)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct CloudLoginHeader: View {
    let title: String
    let layoutTitles: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            EverlySilkHeart(tint: CloudLoginPalette.ink)
                .frame(width: 54, height: 29)
                .frame(width: 68, height: 68)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 19)
                    shape.fill(.linearGradient(colors: [.white.opacity(0.88), CloudLoginPalette.peach.opacity(0.78)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                    shape.strokeBorder(.white, lineWidth: 1.4)
                    shape.inset(by: 2).strokeBorder(CloudLoginPalette.gold.opacity(0.4), lineWidth: 0.6)
                }
                .shadow(color: CloudLoginPalette.accent.opacity(0.14), radius: 13, y: 5)

            ZStack(alignment: .topLeading) {
                ForEach(layoutTitles.indices, id: \.self) { index in
                    Text(layoutTitles[index]).hidden()
                }
                Text(title)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.system(.largeTitle, design: .serif, weight: .semibold))
            .foregroundStyle(CloudLoginPalette.ink)

            HStack(spacing: 3) {
                Rectangle().frame(height: 0.6)
                Image(systemName: "sparkle").font(.system(size: 12))
                Rectangle().frame(height: 0.6)
            }
            .foregroundStyle(CloudLoginPalette.gold)
            .frame(width: 112)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CloudLoginGlass: View {
    var radius: CGFloat = 27

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        shape
            .fill(.linearGradient(colors: [.white.opacity(0.78), .white.opacity(0.46)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { shape.strokeBorder(.white.opacity(0.96), lineWidth: 1.4) }
            .overlay { shape.inset(by: 1.5).strokeBorder(CloudLoginPalette.gold.opacity(0.34), lineWidth: 0.65) }
            .shadow(color: CloudLoginPalette.accent.opacity(0.10), radius: 16, y: 7)
    }
}

struct CloudLoginButton<Label: View>: View {
    enum Role { case prominent, quiet }
    @Environment(\.isEnabled) private var isEnabled
    let role: Role
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .font(role == .prominent ? .system(.title3, design: .serif, weight: .semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(role == .prominent ? CloudLoginPalette.ink : CloudLoginPalette.accent)
                .padding(.horizontal, 22)
                .frame(minHeight: role == .prominent ? 53 : 44)
                .frame(maxWidth: role == .prominent ? .infinity : nil)
                .background {
                    if role == .prominent {
                        Capsule().fill(CloudLoginPalette.petalGradient.opacity(isEnabled ? 1 : 0.55))
                            .overlay { Capsule().strokeBorder(.white.opacity(0.92), lineWidth: 1.3) }
                            .shadow(color: CloudLoginPalette.accent.opacity(isEnabled ? 0.17 : 0), radius: 10, y: 5)
                    }
                }
                .overlay {
                    if role == .prominent {
                        HStack {
                            Image(systemName: "sparkle")
                            Spacer()
                            Image(systemName: "sparkle")
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    }
                }
                .opacity(isEnabled || role == .prominent ? 1 : 0.55)
                .contentShape(Capsule())
        }
        .buttonStyle(EverlyKitPressStyle())
    }
}

enum CloudLoginField: Hashable {
    case email, password, confirm, code, newPassword
}

struct CloudLoginInput: View {
    let placeholder: String
    @Binding var text: String
    var isSecure = false
    var allowsReveal = false
    let field: CloudLoginField
    let focus: FocusState<CloudLoginField?>.Binding
    let submitLabel: SubmitLabel
    let onSubmit: () -> Void
    @State private var isRevealed = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: field == .email ? "envelope" : field == .code ? "number" : "lock")
                .font(.body)
                .foregroundStyle(CloudLoginPalette.muted)
                .accessibilityHidden(true)

            Group {
                if isSecure && !isRevealed {
                    SecureField(placeholder, text: $text, prompt: prompt)
                } else {
                    TextField(placeholder, text: $text, prompt: prompt)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .foregroundStyle(CloudLoginPalette.ink)
            .focused(focus, equals: field)
            .submitLabel(submitLabel)
            .onSubmit(onSubmit)

            if allowsReveal {
                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye" : "eye.slash")
                        .foregroundStyle(CloudLoginPalette.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(isRevealed ? "隐藏密码" : "显示密码")))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, allowsReveal ? 4 : 14)
        .frame(minHeight: 49)
        .background(.white.opacity(0.32), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(CloudLoginPalette.accent.opacity(focus.wrappedValue == field ? 0.55 : 0.17), lineWidth: 1)
        }
    }

    private var prompt: Text { Text(placeholder).foregroundStyle(CloudLoginPalette.muted) }
}
