import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Shared drawing tokens for the hand-built Everly controls.
/// Every token is adaptive so the drawn controls follow the same light/dark
/// palette as the app's EverlyTheme instead of staying light-only.
public enum EverlyKitTheme {
    private static func adaptive(
        light red: CGFloat, _ green: CGFloat, _ blue: CGFloat,
        dark dr: CGFloat, _ dg: CGFloat, _ db: CGFloat
    ) -> Color {
        #if os(iOS)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: dr, green: dg, blue: db, alpha: 1)
                    : UIColor(red: red, green: green, blue: blue, alpha: 1)
            }
        )
        #elseif os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: dr, green: dg, blue: db, alpha: 1)
            }
            return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        })
        #else
        Color(red: red, green: green, blue: blue)
        #endif
    }

    public static let canvas = adaptive(light: 1.0, 0.98, 0.96, dark: 0.075, 0.07, 0.09)
    public static let surface = adaptive(light: 1.0, 0.93, 0.95, dark: 0.13, 0.12, 0.18)
    public static let surfaceStrong = adaptive(light: 1.0, 0.87, 0.92, dark: 0.18, 0.16, 0.24)
    public static let ink = adaptive(light: 0.24, 0.23, 0.31, dark: 0.94, 0.93, 0.97)
    public static let muted = adaptive(light: 0.50, 0.48, 0.58, dark: 0.70, 0.68, 0.77)
    public static let rose = adaptive(light: 0.98, 0.62, 0.76, dark: 1.0, 0.60, 0.76)
    public static let roseSoft = adaptive(light: 1.0, 0.88, 0.92, dark: 0.42, 0.20, 0.29)
    public static let blue = adaptive(light: 0.42, 0.62, 0.94, dark: 0.55, 0.72, 1.0)
    public static let mint = adaptive(light: 0.33, 0.70, 0.62, dark: 0.35, 0.76, 0.67)
    public static let destructive = adaptive(light: 0.79, 0.23, 0.24, dark: 1.0, 0.43, 0.44)
    public static let thread = adaptive(light: 0.52, 0.20, 0.34, dark: 1.0, 0.72, 0.82)
    public static let ribbon = adaptive(light: 0.53, 0.23, 0.37, dark: 0.52, 0.24, 0.39)
    fileprivate static let primaryButtonRose = adaptive(light: 0.98, 0.81, 0.87, dark: 0.48, 0.31, 0.40)
    fileprivate static let primaryButtonApricot = adaptive(light: 1.0, 0.91, 0.81, dark: 0.42, 0.32, 0.31)
    fileprivate static let primaryButtonInk = adaptive(light: 0.38, 0.17, 0.27, dark: 1.0, 0.94, 0.93)
    public static let goldThread = adaptive(light: 0.68, 0.48, 0.29, dark: 0.79, 0.60, 0.39)
    public static let goldWash = adaptive(light: 1.0, 0.90, 0.71, dark: 0.29, 0.20, 0.15)
    public static let paperEdge = adaptive(light: 0.76, 0.50, 0.55, dark: 0.56, 0.35, 0.44)
    public static let border = adaptive(light: 0.74, 0.86, 1.0, dark: 0.40, 0.34, 0.52)
}

public enum EverlyKitMetrics {
    public static let controlHeight: CGFloat = 44
    public static let controlRadius: CGFloat = 10
    public static let minimumTapSize: CGFloat = 44
    public static let segmentedDragThreshold: CGFloat = 8
}

/// Motion tokens shared by every interactive EverlyKit surface.
public enum EverlyKitMotion {
    public static let press = Animation.easeOut(duration: 0.14)
    public static let control = Animation.easeInOut(duration: 0.2)
    public static let selection = Animation.spring(response: 0.24, dampingFraction: 0.82)
    public static let value = Animation.easeOut(duration: 0.18)
    public static let calendar = Animation.easeInOut(duration: 0.24)
    public static let page = Animation.easeInOut(duration: 0.28)
    public static let drawer = Animation.easeOut(duration: 0.34)
    public static let progress = Animation.linear(duration: 0.8)
}

private struct EverlyControlShape: InsettableShape {
    var radius: CGFloat = EverlyKitMetrics.controlRadius

    private var insetAmount: CGFloat = 0

    init(radius: CGFloat = EverlyKitMetrics.controlRadius) {
        self.radius = radius
    }

    func path(in rect: CGRect) -> Path {
        EverlyStationery.outline(radius: radius).inset(by: insetAmount).path(in: rect)
    }

    func inset(by amount: CGFloat) -> Self {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

private struct EverlyControlChrome: ViewModifier {
    var fill: Color = EverlyKitTheme.canvas
    var stroke: Color = EverlyKitTheme.paperEdge
    var isFocused = false

    func body(content: Content) -> some View {
        content
            .background {
                let shape = EverlyControlShape()
                shape.fill(fill)
                shape.fill(EverlyStationery.paper(strength: isFocused ? 0.62 : 0.32))
            }
            .overlay {
                EverlyControlShape()
                    .strokeBorder(isFocused ? EverlyKitTheme.goldThread : stroke.opacity(0.50),
                                  lineWidth: isFocused ? 1.2 : 0.8)
                    .allowsHitTesting(false)
            }
            .animation(EverlyKitMotion.control, value: isFocused)
    }
}

/// A button whose background, pressed state and icon treatment are drawn by EverlyKit.
public struct EverlyButton<Label: View>: View {
    public enum Role { case normal, prominent, destructive, quiet }

    private let role: Role
    private let action: () -> Void
    private let label: Label

    public init(role: Role = .normal, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.role = role
        self.action = action
        self.label = label()
    }

    public var body: some View {
        Button(action: action) {
            label
                .font(.body.weight(.semibold))
                .foregroundStyle(foreground)
                .frame(minHeight: EverlyKitMetrics.controlHeight)
                .frame(maxWidth: role == .quiet ? nil : .infinity)
                .padding(.horizontal, 16)
                .background {
                    let shape = EverlyControlShape(radius: role == .quiet ? 8 : EverlyKitMetrics.controlRadius)
                    switch role {
                    case .prominent:
                        shape.fill(
                            LinearGradient(
                                colors: [EverlyKitTheme.primaryButtonRose, EverlyKitTheme.primaryButtonApricot],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        shape.strokeBorder(EverlyKitTheme.paperEdge.opacity(0.62), lineWidth: 0.8)
                        shape.inset(by: 2)
                            .strokeBorder(EverlyKitTheme.goldThread.opacity(0.44), lineWidth: 0.55)
                    case .normal:
                        shape.fill(EverlyKitTheme.canvas)
                        shape.fill(EverlyStationery.paper())
                        shape.strokeBorder(EverlyKitTheme.paperEdge.opacity(0.48), lineWidth: 0.75)
                    case .destructive:
                        shape.fill(EverlyKitTheme.destructive.opacity(0.09))
                        shape.strokeBorder(EverlyKitTheme.destructive.opacity(0.29), lineWidth: 0.8)
                    case .quiet:
                        Color.clear
                    }
                }
        }
        .buttonStyle(EverlyKitPressStyle())
    }

    private var foreground: Color {
        switch role {
        case .prominent: EverlyKitTheme.primaryButtonInk
        case .destructive: EverlyKitTheme.destructive
        case .normal, .quiet: EverlyKitTheme.ink
        }
    }

}

/// A layout-neutral pressable wrapper for rows that provide their own chrome.
public struct EverlyPressable<Label: View>: View {
    private let action: () -> Void
    private let label: Label
    private let accessibilityIdentifier: String?

    public init(action: @escaping () -> Void, accessibilityIdentifier: String? = nil, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View {
        Button(action: action) { label }
            .buttonStyle(EverlyKitPressStyle())
            .frame(minHeight: EverlyKitMetrics.minimumTapSize, alignment: .leading)
            .contentShape(Rectangle())
            .applyAccessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Icon-only control with a stable 44pt hit target.
public struct EverlyIconButton: View {
    private let systemName: String
    private let accessibilityLabel: String
    private let tint: Color
    private let action: () -> Void

    public init(systemName: String, accessibilityLabel: String, tint: Color = EverlyKitTheme.ink, action: @escaping () -> Void) {
        self.systemName = systemName
        self.accessibilityLabel = accessibilityLabel
        self.tint = tint
        self.action = action
    }

    public init(icon: String, accessibilityLabel: String, tint: Color = EverlyKitTheme.ink, action: @escaping () -> Void) {
        self.init(systemName: icon, accessibilityLabel: accessibilityLabel, tint: tint, action: action)
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: EverlyKitMetrics.minimumTapSize, height: EverlyKitMetrics.minimumTapSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(EverlyKitPressStyle())
        .accessibilityLabel(Text(LocalizedStringKey(accessibilityLabel), bundle: .main))
    }
}

/// Custom chrome around the system text input bridge. The native editor is kept
/// only as the accessibility/IME bridge; every visible surface is drawn here.
public struct EverlyTextField: View {
    @Binding private var text: String
    private let placeholder: String
    private let title: String?
    private let isSecure: Bool
    private let axis: Axis
    private let submitLabel: SubmitLabel
    private let onSubmit: (() -> Void)?
    private let externalFocus: Binding<Bool>?
    @FocusState private var focused: Bool

    public init(
        _ title: String? = nil,
        placeholder: String = "",
        text: Binding<String>,
        isSecure: Bool = false,
        axis: Axis = .horizontal,
        submitLabel: SubmitLabel = .return,
        onSubmit: (() -> Void)? = nil,
        focus: Binding<Bool>? = nil
    ) {
        self.title = title
        self.placeholder = placeholder
        self._text = text
        self.isSecure = isSecure
        self.axis = axis
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
        self.externalFocus = focus
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, !title.isEmpty {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(EverlyKitTheme.muted)
            }
            HStack(spacing: 8) {
                Group {
                    if isSecure {
                        #if os(iOS)
                        SecureField(placeholder, text: $text).submitLabel(submitLabel)
                        #else
                        SecureField(placeholder, text: $text)
                        #endif
                    } else {
                        #if os(iOS)
                        TextField(placeholder, text: $text, axis: axis).submitLabel(submitLabel)
                        #else
                        TextField(placeholder, text: $text, axis: axis)
                        #endif
                    }
                }
                .textFieldStyle(.plain)
                .foregroundStyle(EverlyKitTheme.ink)
                .focused($focused)
                .onSubmit { onSubmit?() }
                if isSecure || !text.isEmpty {
                    EverlyIconButton(systemName: "xmark.circle.fill", accessibilityLabel: "清除", tint: EverlyKitTheme.muted) {
                        text = ""
                    }
                    .frame(width: 30, height: 30)
                    .opacity(text.isEmpty ? 0 : 1)
                    .allowsHitTesting(!text.isEmpty)
                    .accessibilityHidden(text.isEmpty)
                    .transition(.scale(scale: 0.72).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: axis == .vertical ? 84 : EverlyKitMetrics.controlHeight)
            .modifier(EverlyControlChrome(isFocused: focused))
            .animation(isSecure ? nil : EverlyKitMotion.control, value: text.isEmpty)
        }
        // Two-way sync between the field's own focus state and the caller's
        // binding: external writes move focus, internal focus changes are
        // reported back. SwiftUI has no public FocusState.Binding initializer,
        // so a plain Binding is mirrored here.
        .onAppear {
            if let externalFocus, externalFocus.wrappedValue, !focused {
                focused = true
            }
        }
        .everlyObserve(focused) { isFocused in
            guard let externalFocus, externalFocus.wrappedValue != isFocused else { return }
            externalFocus.wrappedValue = isFocused
        }
        .everlyObserve(externalFocus?.wrappedValue ?? false) { wantsFocus in
            guard externalFocus != nil, wantsFocus != focused else { return }
            focused = wantsFocus
        }
    }
}

/// Layout-neutral chat input bridge for a composer that draws its own shell.
/// Return submits outside IME composition, while pasted multi-line text grows
/// to a bounded number of lines before becoming internally scrollable.
public struct EverlyChatTextInput: View {
    @Binding private var text: String
    @Binding private var isFocused: Bool
    private let placeholder: String
    private let maximumLines: Int
    private let minimumHeight: CGFloat
    private let textColor: Color
    private let placeholderColor: Color
    private let accessibilityIdentifier: String?
    private let onSubmit: () -> Void

    public init(
        placeholder: String = "",
        text: Binding<String>,
        isFocused: Binding<Bool>,
        maximumLines: Int = 3,
        minimumHeight: CGFloat = EverlyKitMetrics.controlHeight,
        textColor: Color = EverlyKitTheme.ink,
        placeholderColor: Color = EverlyKitTheme.muted,
        accessibilityIdentifier: String? = nil,
        onSubmit: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self._text = text
        self._isFocused = isFocused
        self.maximumLines = max(1, maximumLines)
        self.minimumHeight = minimumHeight
        self.textColor = textColor
        self.placeholderColor = placeholderColor
        self.accessibilityIdentifier = accessibilityIdentifier
        self.onSubmit = onSubmit
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(placeholderColor.opacity(0.78))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            #if os(iOS)
            EverlyGrowingTextView(
                text: $text,
                isFocused: $isFocused,
                maximumLines: maximumLines,
                textColor: textColor,
                accessibilityLabel: placeholder.isEmpty ? "文本" : placeholder,
                accessibilityIdentifier: accessibilityIdentifier,
                onSubmit: onSubmit
            )
            #else
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...maximumLines)
                .foregroundStyle(textColor)
                .onSubmit(onSubmit)
                .applyAccessibilityIdentifier(accessibilityIdentifier)
            #endif
        }
        .padding(.horizontal, 12)
        .frame(minHeight: minimumHeight)
    }
}

#if os(iOS)
private struct EverlyGrowingTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let maximumLines: Int
    let textColor: Color
    let accessibilityLabel: String
    let accessibilityIdentifier: String?
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.returnKeyType = .send
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.lineBreakMode = .byWordWrapping
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.accessibilityLabel = accessibilityLabel
        textView.accessibilityIdentifier = accessibilityIdentifier
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if textView.text != text {
            textView.text = text
            textView.invalidateIntrinsicContentSize()
        }
        textView.textColor = UIColor(textColor)
        textView.accessibilityLabel = accessibilityLabel
        textView.accessibilityIdentifier = accessibilityIdentifier
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let measuredHeight = uiView.sizeThatFits(
            CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height
        let lineHeight = uiView.font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
        let maximumHeight = ceil(lineHeight * CGFloat(maximumLines))
        let targetHeight = min(max(measuredHeight, lineHeight), maximumHeight)
        uiView.isScrollEnabled = measuredHeight > maximumHeight
        return CGSize(width: width, height: targetHeight)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: EverlyGrowingTextView

        init(parent: EverlyGrowingTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard text == "\n", textView.markedTextRange == nil else { return true }
            parent.onSubmit()
            return false
        }
    }
}
#endif

/// Multi-line editor with the same drawn shell as EverlyTextField.
public struct EverlyTextEditor: View {
    @Binding private var text: String
    private let placeholder: String
    private let minHeight: CGFloat
    private let accessibilityIdentifier: String?
    private let externalFocus: Binding<Bool>?
    @FocusState private var focused: Bool

    public init(
        placeholder: String = "",
        text: Binding<String>,
        minHeight: CGFloat = 96,
        accessibilityIdentifier: String? = nil,
        focus: Binding<Bool>? = nil
    ) {
        self.placeholder = placeholder
        self._text = text
        self.minHeight = minHeight
        self.accessibilityIdentifier = accessibilityIdentifier
        self.externalFocus = focus
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(EverlyKitTheme.muted.opacity(0.78))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .foregroundStyle(EverlyKitTheme.ink)
                .padding(8)
                .focused($focused)
                .accessibilityLabel(placeholder.isEmpty ? "文本" : placeholder)
                .applyAccessibilityIdentifier(accessibilityIdentifier)
        }
        .frame(minHeight: minHeight)
        .modifier(EverlyControlChrome(isFocused: focused))
        .animation(EverlyKitMotion.control, value: text.isEmpty)
        .everlyObserve(focused) { isFocused in
            guard let externalFocus, externalFocus.wrappedValue != isFocused else { return }
            externalFocus.wrappedValue = isFocused
        }
        .everlyObserve(externalFocus?.wrappedValue ?? false) { wantsFocus in
            guard externalFocus != nil, wantsFocus != focused else { return }
            focused = wantsFocus
        }
    }
}

/// A popover dropdown that replaces platform-specific Picker menus.
public struct EverlyDropdown<Option: Hashable>: View {
    @Binding private var selection: Option
    private let title: String?
    private let options: [Option]
    private let optionTitle: (Option) -> String
    @State private var isPresented = false

    public init(_ title: String? = nil, selection: Binding<Option>, options: [Option], optionTitle: @escaping (Option) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.optionTitle = optionTitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, !title.isEmpty {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(EverlyKitTheme.muted)
            }
            Button { withAnimation(EverlyKitMotion.control) { isPresented = true } } label: {
                HStack(spacing: 8) {
                    Text(optionTitle(selection)).foregroundStyle(EverlyKitTheme.ink)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(EverlyKitTheme.muted)
                        .rotationEffect(.degrees(isPresented ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: EverlyKitMetrics.controlHeight)
                .modifier(EverlyControlChrome())
            }
            .buttonStyle(EverlyKitPressStyle())
            .accessibilityValue(Text(optionTitle(selection)))
            .animation(EverlyKitMotion.control, value: isPresented)
            .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(options, id: \.self) { option in
                            Button {
                                withAnimation(EverlyKitMotion.selection) {
                                    selection = option
                                    isPresented = false
                                }
                            } label: {
                                HStack {
                                    Text(optionTitle(option)).foregroundStyle(EverlyKitTheme.ink)
                                    Spacer()
                                    if option == selection { Image(systemName: "checkmark").foregroundStyle(EverlyKitTheme.blue) }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 42)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(EverlyKitPressStyle())
                        }
                    }
                    .padding(8)
                    .animation(EverlyKitMotion.selection, value: selection)
                }
                .frame(minWidth: 220, maxHeight: 280)
                .background(EverlyKitTheme.canvas)
                // On compact-width layouts (iPhone) a popover otherwise adapts
                // to a full-height sheet with a large blank header. Keep the
                // anchored popover form on every size class.
                .everlyKeepPopover()
            }
        }
    }
}

/// Action popover used for attachment and overflow menus.
public struct EverlyActionMenu: View {
    public struct Action: Identifiable {
        public let id: String
        public let title: String
        public let systemImage: String?
        public let isDestructive: Bool
        public let action: () -> Void

        public init(id: String? = nil, title: String, systemImage: String? = nil, isDestructive: Bool = false, action: @escaping () -> Void) {
            self.id = id ?? title
            self.title = title
            self.systemImage = systemImage
            self.isDestructive = isDestructive
            self.action = action
        }
    }

    private let labelIcon: String
    private let labelTitle: String?
    private let accessibilityLabel: String
    private let tint: Color
    private let actions: [Action]

    public init(
        labelIcon: String,
        label: String? = nil,
        accessibilityLabel: String,
        tint: Color = EverlyKitTheme.ink,
        actions: [Action]
    ) {
        self.labelIcon = labelIcon
        self.labelTitle = label
        self.accessibilityLabel = accessibilityLabel
        self.tint = tint
        self.actions = actions
    }

    public var body: some View {
        Menu {
            ForEach(actions) { item in
                Button(role: item.isDestructive ? .destructive : nil, action: item.action) {
                    let title = LocalizedStringKey(item.title)
                    if let systemImage = item.systemImage {
                        Label { Text(title, bundle: .main) } icon: { Image(systemName: systemImage) }
                    } else {
                        Text(title, bundle: .main)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                if let labelTitle {
                    Text(LocalizedStringKey(labelTitle), bundle: .main)
                        .font(.caption.weight(.medium))
                }
                Image(systemName: labelIcon)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, labelTitle == nil ? 0 : 10)
            .frame(minWidth: EverlyKitMetrics.minimumTapSize, minHeight: EverlyKitMetrics.minimumTapSize)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Text(LocalizedStringKey(accessibilityLabel), bundle: .main))
        .accessibilityValue(Text(LocalizedStringKey(labelTitle ?? ""), bundle: .main))
    }
}

/// A hand-drawn binary switch.
public struct EverlyToggle: View {
    @Binding private var isOn: Bool
    private let title: String?

    public init(_ title: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    public var body: some View {
        Button { withAnimation(EverlyKitMotion.selection) { isOn.toggle() } } label: {
            HStack(spacing: 9) {
                if let title { Text(title).foregroundStyle(EverlyKitTheme.ink) }
                Capsule()
                    .fill(isOn ? EverlyKitTheme.ribbon : EverlyKitTheme.muted.opacity(0.25))
                    .frame(width: 48, height: 28)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(EverlyKitTheme.canvas)
                            .overlay { Circle().strokeBorder(EverlyKitTheme.goldThread.opacity(0.65), lineWidth: 0.7) }
                            .frame(width: 22, height: 22)
                            .padding(3)
                    }
                    .overlay { Capsule().stroke(EverlyKitTheme.paperEdge.opacity(0.55), lineWidth: 0.8) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EverlyKitPressStyle())
        .animation(EverlyKitMotion.selection, value: isOn)
        .accessibilityValue(isOn ? "开启" : "关闭")
        .accessibilityRepresentation {
            Toggle(title ?? "", isOn: $isOn).labelsHidden()
        }
    }
}

/// Increment/decrement control with a stable layout.
public struct EverlyStepper: View {
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let title: String?
    private let accessibilityIdentifier: String?
    private let accessibilityLabel: String?
    private let accessibilityValue: String?

    public init(
        _ title: String? = nil,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        accessibilityIdentifier: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityValue: String? = nil
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
    }

    public var body: some View {
        ZStack {
            HStack(spacing: 10) {
                if let title { Text(title).foregroundStyle(EverlyKitTheme.ink) }
                Spacer(minLength: 4)
                stepButton("minus", enabled: value > range.lowerBound) {
                    withAnimation(EverlyKitMotion.value) { value = max(range.lowerBound, value - 1) }
                }
                Text(String(value))
                    .font(.body.monospacedDigit().weight(.semibold))
                    .foregroundStyle(EverlyKitTheme.ink)
                    .frame(minWidth: 34)
                    .animation(EverlyKitMotion.value, value: value)
                stepButton("plus", enabled: value < range.upperBound) {
                    withAnimation(EverlyKitMotion.value) { value = min(range.upperBound, value + 1) }
                }
            }
            .frame(minHeight: EverlyKitMetrics.controlHeight)
            .accessibilityHidden(true)

            // The proxy is transparent but exposes the same increment/decrement
            // children that XCTest and assistive technologies expect.
            Stepper(
                accessibilityLabel ?? title ?? "",
                onIncrement: {
                    guard value < range.upperBound else { return }
                    withAnimation(EverlyKitMotion.value) { value += 1 }
                },
                onDecrement: {
                    guard value > range.lowerBound else { return }
                    withAnimation(EverlyKitMotion.value) { value -= 1 }
                }
            )
                .opacity(0.01)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .allowsHitTesting(false)
                .accessibilityLabel(accessibilityLabel ?? title ?? "")
                .accessibilityValue(accessibilityValue ?? String(value))
                .applyAccessibilityIdentifier(accessibilityIdentifier)
        }
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        EverlyIconButton(systemName: icon, accessibilityLabel: icon == "plus" ? "增加" : "减少", tint: enabled ? EverlyKitTheme.blue : EverlyKitTheme.muted.opacity(0.4), action: action)
            .frame(width: 34, height: 34)
            .background(EverlyKitTheme.surfaceStrong, in: Circle())
            .disabled(!enabled)
    }
}

/// A compact custom tab bar suitable for the root navigation.
public struct EverlyTabBar<Item: Hashable>: View {
    @Binding private var selection: Item
    private let items: [Item]
    private let title: (Item) -> String
    private let icon: (Item) -> String

    public init(selection: Binding<Item>, items: [Item], title: @escaping (Item) -> String, icon: @escaping (Item) -> String) {
        self._selection = selection
        self.items = items
        self.title = title
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { item in
                Button { withAnimation(EverlyKitMotion.selection) { selection = item } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon(item)).font(.footnote.weight(.semibold))
                        Text(title(item)).font(.caption2.weight(.semibold)).lineLimit(1)
                    }
                    .foregroundStyle(selection == item ? EverlyKitTheme.thread : EverlyKitTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .modifier(EverlySelectedTabChrome(isSelected: selection == item))
                    .scaleEffect(selection == item ? 1.03 : 1)
                }
                .buttonStyle(EverlyKitPressStyle())
                .animation(EverlyKitMotion.selection, value: selection)
            }
        }
        .padding(6)
        .modifier(EverlyControlChrome())
    }
}

private struct EverlySelectedTabChrome: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content.background {
            if isSelected {
                let shape = EverlyControlShape(radius: 8)
                shape.fill(EverlyKitTheme.surfaceStrong)
                shape.fill(EverlyStationery.paper(strength: 0.6))
                shape.strokeBorder(EverlyKitTheme.goldThread.opacity(0.54), lineWidth: 0.65)
            }
        }
    }
}

/// Segmented control drawn as a row of equal-width tabs.
public struct EverlySegmentedControl<Item: Hashable>: View {
    @Binding private var selection: Item
    private let items: [Item]
    private let title: (Item) -> String
    private let accessibilityIdentifier: String?

    public init(selection: Binding<Item>, items: [Item], title: @escaping (Item) -> String, accessibilityIdentifier: String? = nil) {
        self._selection = selection
        self.items = items
        self.title = title
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View {
        ZStack {
            // The native picker supplies the standard segmented-control
            // accessibility tree. Its controls are covered by the hand-drawn
            // buttons below, which keep selection behavior deterministic.
            Picker("", selection: $selection) {
                ForEach(items, id: \.self) { item in
                    Text(title(item)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .opacity(0.01)
            .applyAccessibilityIdentifier(accessibilityIdentifier)

            GeometryReader { proxy in
                HStack(spacing: 3) {
                    ForEach(items, id: \.self) { item in
                        Button { withAnimation(EverlyKitMotion.selection) { selection = item } } label: {
                            Text(title(item))
                                .font(.subheadline.weight(selection == item ? .semibold : .regular))
                                .foregroundStyle(selection == item ? EverlyKitTheme.ink : EverlyKitTheme.muted)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .modifier(EverlySelectedTabChrome(isSelected: selection == item))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(EverlyKitPressStyle())
                        .accessibilityHidden(true)
                        .accessibilityLabel("")
                    }
                }
                .padding(4)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { value in
                    // A vertical list scroll should never be interpreted as a
                    // horizontal segment selection. Taps remain handled by
                    // the individual buttons above.
                    guard abs(value.translation.width) >= EverlyKitMetrics.segmentedDragThreshold,
                          abs(value.translation.width) > abs(value.translation.height) else { return }
                    let segmentWidth = proxy.size.width / CGFloat(max(items.count, 1))
                    let index = min(max(Int(value.location.x / max(segmentWidth, 1)), 0), items.count - 1)
                    if items.indices.contains(index) {
                        withAnimation(EverlyKitMotion.selection) { selection = items[index] }
                    }
                })
            }
            // A fixed height: GeometryReader is a greedy view, so a flexible
            // frame would let the control swallow all remaining space inside
            // height-unconstrained containers such as a root VStack.
            .frame(height: 46)
            .modifier(EverlyControlChrome())
            .accessibilityHidden(true)
            .zIndex(1)
            .animation(EverlyKitMotion.selection, value: selection)
        }
    }
}

/// Calendar grid with explicit day cells and no platform date picker chrome.
public struct EverlyCalendarPicker: View {
    @Binding private var date: Date
    private let calendar: Calendar
    @State private var month: Date
    @State private var monthTransitionDirection: CGFloat = 1

    public init(selection: Binding<Date>, calendar: Calendar = .autoupdatingCurrent) {
        self._date = selection
        self.calendar = calendar
        self._month = State(initialValue: calendar.date(from: calendar.dateComponents([.year, .month], from: selection.wrappedValue)) ?? selection.wrappedValue)
    }

    public var body: some View {
        VStack(spacing: 12) {
            HStack {
                EverlyIconButton(systemName: "chevron.left", accessibilityLabel: "上个月") { shiftMonth(-1) }
                Spacer()
                Text(month.formatted(.dateTime.year().month(.wide))).font(.headline.weight(.semibold)).foregroundStyle(EverlyKitTheme.ink)
                Spacer()
                EverlyIconButton(systemName: "chevron.right", accessibilityLabel: "下个月") { shiftMonth(1) }
            }
            HStack(spacing: 0) {
                ForEach(calendar.shortWeekdaySymbols, id: \.self) { day in
                    Text(day).font(.caption2.weight(.semibold)).foregroundStyle(EverlyKitTheme.muted).frame(maxWidth: .infinity)
                }
            }
            let days = monthDays()
            ZStack {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, value in
                        if let value {
                            dayCell(value)
                        } else {
                            Color.clear.frame(height: 36)
                        }
                    }
                }
                .id(month)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(x: monthTransitionDirection * 24)),
                    removal: .opacity.combined(with: .offset(x: -monthTransitionDirection * 24))
                ))
            }
            .animation(EverlyKitMotion.calendar, value: month)
        }
        .padding(14)
        .modifier(EverlyControlChrome())
    }

    private func dayCell(_ day: Date) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: date)
        return Button {
            withAnimation(EverlyKitMotion.selection) { date = day }
        } label: {
            Text(calendar.component(.day, from: day).description)
                .font(.subheadline.weight(selected ? .bold : .regular))
                .foregroundStyle(selected ? .white : EverlyKitTheme.ink)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? EverlyKitTheme.ribbon : .clear, in: Circle())
        }
        .buttonStyle(EverlyKitPressStyle())
        .animation(EverlyKitMotion.selection, value: date)
    }

    private func shiftMonth(_ offset: Int) {
        monthTransitionDirection = offset >= 0 ? 1 : -1
        withAnimation(EverlyKitMotion.calendar) {
            month = calendar.date(byAdding: .month, value: offset, to: month) ?? month
        }
    }

    private func monthDays() -> [Date?] {
        guard let range = calendar.range(of: .day, in: .month, for: month),
              let first = calendar.date(from: calendar.dateComponents([.year, .month], from: month)) else { return [] }
        let leading = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: leading) + range.compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: first) }
    }
}

public extension EnvironmentValues {
    /// Keeps control styling stable when a navigation gesture temporarily blocks input.
    @Entry var everlySuppressPressFeedback = false
}

public struct EverlyKitPressStyle: ButtonStyle {
    @Environment(\.everlySuppressPressFeedback) private var suppressPressFeedback
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(suppressPressFeedback ? 1 : (isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.5))
            .scaleEffect(configuration.isPressed && !reduceMotion && !suppressPressFeedback ? 0.985 : 1)
            .animation(EverlyKitMotion.press, value: configuration.isPressed)
    }
}

/// A drawn card container: rounded fill, hairline stroke and an optional soft
/// shadow, so grouped content everywhere shares one visual hierarchy.
public struct EverlyCard<Content: View>: View {
    private let fill: Color
    private let radius: CGFloat
    private let stroke: Color
    private let strokeWidth: CGFloat
    private let shadowColor: Color
    private let shadowRadius: CGFloat
    private let padding: CGFloat
    private let content: Content

    public init(
        fill: Color = EverlyKitTheme.canvas,
        radius: CGFloat = 18,
        stroke: Color = EverlyKitTheme.paperEdge.opacity(0.55),
        strokeWidth: CGFloat = 1,
        shadowColor: Color? = nil,
        shadowRadius: CGFloat = 12,
        padding: CGFloat = 14,
        @ViewBuilder content: () -> Content
    ) {
        self.fill = fill
        self.radius = radius
        self.stroke = stroke
        self.strokeWidth = strokeWidth
        self.shadowColor = shadowColor ?? .clear
        self.shadowRadius = shadowColor == nil ? 0 : shadowRadius
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background {
                let shape = EverlyStationery.outline(radius: radius)
                shape.fill(fill)
                shape.fill(EverlyStationery.paper())
                shape.strokeBorder(stroke, lineWidth: strokeWidth)
            }
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowRadius == 0 ? 0 : 5)
    }
}

/// A hairline separator drawn with theme tokens instead of the system divider.
public struct EverlyDivider: View {
    private let inset: CGFloat

    public init(inset: CGFloat = 0) {
        self.inset = inset
    }

    public var body: some View {
        EverlyStitchedRule(color: EverlyKitTheme.goldThread.opacity(0.42))
            .padding(.leading, inset)
    }
}

/// Determinate progress bar for bounded work (OCR pages, backup steps).
public struct EverlyProgressBar: View {
    private let value: Double
    private let total: Double
    private let label: String?
    private let tint: Color

    public init(value: Double, total: Double, label: String? = nil, tint: Color = EverlyKitTheme.thread) {
        self.value = value
        self.total = max(total, 1)
        self.label = label
        self.tint = tint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label {
                Text(LocalizedStringKey(label), bundle: .main)
                    .font(.caption2)
                    .foregroundStyle(EverlyKitTheme.muted)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(EverlyKitTheme.muted.opacity(0.20))
                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 6)
            .animation(EverlyKitMotion.value, value: fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LocalizedStringKey(label ?? "进度"), bundle: .main))
        .accessibilityValue(Text("\(Int(fraction * 100))%"))
    }

    private var fraction: Double {
        min(1, max(0, value / total))
    }
}

/// Date field that opens the drawn calendar in an anchored popover. The native
/// wheel picker stays only as the accessibility bridge through the calendar
/// buttons, and a provided range clamps any selection so business rules hold.
public struct EverlyDateField: View {
    @Binding private var date: Date
    private let title: String?
    private let range: ClosedRange<Date>?
    private let accessibilityIdentifier: String?
    @State private var isPresented = false

    public init(
        _ title: String? = nil,
        selection: Binding<Date>,
        in range: ClosedRange<Date>? = nil,
        accessibilityIdentifier: String? = nil
    ) {
        self.title = title
        self._date = selection
        self.range = range
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title, !title.isEmpty {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(EverlyKitTheme.muted)
            }
            Button {
                withAnimation(EverlyKitMotion.control) { isPresented = true }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(EverlyKitTheme.muted)
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .foregroundStyle(EverlyKitTheme.ink)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(EverlyKitTheme.muted)
                        .rotationEffect(.degrees(isPresented ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: EverlyKitMetrics.controlHeight)
                .modifier(EverlyControlChrome(isFocused: isPresented))
            }
            .buttonStyle(EverlyKitPressStyle())
            .applyAccessibilityIdentifier(accessibilityIdentifier)
            .accessibilityLabel(Text(LocalizedStringKey(title ?? "日期"), bundle: .main))
            .accessibilityValue(Text(date.formatted(date: .abbreviated, time: .omitted)))
            .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                EverlyCalendarPicker(selection: clampedBinding)
                    .padding(10)
                    .frame(maxWidth: 320)
                    .background(EverlyKitTheme.canvas)
                    .everlyKeepPopover()
            }
        }
    }

    private var clampedBinding: Binding<Date> {
        Binding(
            get: { date },
            set: { newValue in
                withAnimation(EverlyKitMotion.selection) {
                    if let range {
                        date = min(max(newValue, range.lowerBound), range.upperBound)
                    } else {
                        date = newValue
                    }
                }
            }
        )
    }
}

public extension View {
    /// Gives a feature view the same canvas used by all EverlyKit controls.
    func everlyKitCanvas() -> some View {
        background(EverlyKitTheme.canvas.ignoresSafeArea())
    }

    @ViewBuilder
    fileprivate func applyAccessibilityIdentifier(_ identifier: String?) -> some View {
        if let identifier, !identifier.isEmpty {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}

private extension View {
    @ViewBuilder
    func everlyObserve<Value: Equatable>(_ value: Value, action: @escaping (Value) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value) { _, current in action(current) }
        } else {
            onChange(of: value, perform: action)
        }
    }

    @ViewBuilder
    func everlyKeepPopover() -> some View {
        #if os(iOS)
        presentationCompactAdaptation(.popover)
        #else
        self
        #endif
    }
}
