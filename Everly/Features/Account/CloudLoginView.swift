import SwiftUI

/// Entry point for the whole login flow: password login, code login,
/// registration with email confirmation, and password reset.
struct CloudLoginView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var formHeight: CGFloat? = nil
    @State private var mode: LoginMode = .password
    @ObservedObject var store: AccountSessionStore

    enum LoginMode: CaseIterable {
        case password
        case code
        case register
        case reset

        var title: String {
            switch self {
            case .password: return AppLocalization.string("登录 Everly")
            case .code: return AppLocalization.string("验证码登录")
            case .register: return AppLocalization.string("注册账号")
            case .reset: return AppLocalization.string("重置密码")
            }
        }
    }

    var body: some View {
        // Let SwiftUI size one scroll viewport to the system keyboard,
        // including AutoFill. Only the artwork extends into the safe area.
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 10) {
                        CloudLoginHeader(title: mode.title, layoutTitles: LoginMode.allCases.map(\.title))
                            .padding(.horizontal, 17)
                            .padding(.top, min(116, viewport.size.width * 0.28))
                            .padding(.bottom, 6)
                            .id(AuthScrollAnchor.header)

                        VStack(spacing: 0) {
                            accountTabs
                                .padding(.horizontal, 17)
                                .padding(.top, 12)

                            animatedForm
                        }
                        .background { CloudLoginGlass() }
                    }
                    .frame(maxWidth: 460)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
                .dismissKeyboardOnTap()
                .onChange(of: mode) {
                    scroll.scrollTo(AuthScrollAnchor.header, anchor: .top)
                }
            }
        }
        .background {
            CloudLoginArtwork().ignoresSafeArea()
        }
        .environment(\.colorScheme, .light)
        .tint(CloudLoginPalette.accent)
    }

    private enum AuthScrollAnchor {
        case header
    }

    private var accountTabs: some View {
        HStack(spacing: 4) {
            accountTab(
                "登录", icon: "person", identifier: "auth.tab.login",
                isSelected: mode != .register
            ) {
                if mode == .register || mode == .reset { selectMode(.password) }
            }
            accountTab(
                "注册", icon: "person.badge.plus", identifier: "auth.tab.register",
                isSelected: mode == .register
            ) {
                selectMode(.register)
            }
        }
        .padding(4)
        .background {
            Capsule().fill(CloudLoginPalette.accent.opacity(0.06))
            Capsule().strokeBorder(CloudLoginPalette.accent.opacity(0.12), lineWidth: 1)

            GeometryReader { geometry in
                let thumbWidth = (geometry.size.width - 12) / 2
                let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1

                Capsule().fill(CloudLoginPalette.petalGradient.opacity(0.78))
                    .overlay { Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1) }
                    .frame(width: max(0, thumbWidth))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: mode == .register ? direction * (thumbWidth + 4) : 0)
                    .padding(4)
                    .animation(reduceMotion ? nil : .spring(duration: 0.43, bounce: 0.22),
                               value: mode == .register)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .disabled(store.isCloudBusy)
        .accessibilityElement(children: .contain)
    }

    private func accountTab(
        _ title: LocalizedStringKey,
        icon: String,
        identifier: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(isSelected ? CloudLoginPalette.ink : CloudLoginPalette.muted)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(EverlyKitPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var animatedForm: some View {
        ZStack(alignment: .topLeading) {
            form
                .id(mode)
                .transition(reduceMotion ? .identity : .asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.34), value: mode)
        // Measure the form at its natural height before clipping it to the animated frame.
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: FormHeightKey.self, value: geometry.size.height)
            }
        }
        .modifier(FormReveal(height: formHeight ?? 0, usesNaturalHeight: reduceMotion || formHeight == nil))
        .onPreferenceChange(FormHeightKey.self) { height in
            guard let height, height > 0, formHeight != height else { return }
            let animation: Animation? = reduceMotion || formHeight == nil ? nil : .easeInOut(duration: 0.36)
            withAnimation(animation) {
                formHeight = height
            }
        }
    }

    private struct FormReveal: AnimatableModifier {
        var height: CGFloat
        let usesNaturalHeight: Bool

        var animatableData: CGFloat {
            get { height }
            set { height = newValue }
        }

        func body(content: Content) -> some View {
            content
                .frame(height: usesNaturalHeight ? nil : max(0, height), alignment: .top)
                .clipped()
        }
    }

    private struct FormHeightKey: PreferenceKey {
        static let defaultValue: CGFloat? = nil

        static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
            value = nextValue() ?? value
        }
    }

    @ViewBuilder private var form: some View {
        switch mode {
        case .password:
            PasswordLoginForm(
                store: store,
                switchToReset: { selectMode(.reset) },
                switchToCode: { selectMode(.code) }
            )
        case .code:
            CodeLoginForm(
                store: store,
                switchToPassword: { selectMode(.password) }
            )
        case .register:
            RegisterForm(store: store)
        case .reset:
            ResetPasswordForm(
                store: store,
                switchToLogin: { selectMode(.password) }
            )
        }
    }

    private func selectMode(_ next: LoginMode) {
        guard next != mode, !store.isCloudBusy else { return }
        store.lastMessage = nil
        mode = next
    }
}

// MARK: - Shared field styling

private struct FormFields<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(17)
        .frame(maxWidth: .infinity)
    }
}

private struct LoginMethodLink: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        CloudLoginButton(role: .quiet, action: action) {
            Text(title)
                .font(.footnote)
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("login.changeMethod")
    }
}

private struct FormMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(CloudLoginPalette.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Password login

private struct PasswordLoginForm: View {
    // Observing the store is required: lastMessage / isCloudBusy changes must
    // re-render the form or the feedback message never appears.
    @ObservedObject var store: AccountSessionStore
    let switchToReset: () -> Void
    let switchToCode: () -> Void

    @State private var account = ""
    @State private var password = Self.usesFixturePassword ? "fixture-password" : ""
    @FocusState private var activeField: CloudLoginField?

    private static var usesFixturePassword: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-ui-testing"), arguments.contains("-ui-credential-fixture") {
            // Avoid the system password-save prompt in the session lifecycle test.
            return true
        }
        #endif
        return false
    }

    var body: some View {
        FormFields {
            CloudLoginInput(
                placeholder: AppLocalization.string("邮箱或 7 位 UID"),
                text: $account,
                field: .email,
                focus: $activeField,
                submitLabel: .next,
                onSubmit: {
                    if Self.usesFixturePassword { performLogin() } else { activeField = .password }
                }
            )
            .accessibilityIdentifier("login.account")
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            if !Self.usesFixturePassword {
                CloudLoginInput(
                    placeholder: AppLocalization.string("密码"),
                    text: $password,
                    isSecure: true,
                    allowsReveal: true,
                    field: .password,
                    focus: $activeField,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performLogin() }
                )
                .textContentType(.password)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            CloudLoginButton(role: .prominent) {
                activeField = nil
                performLogin()
            } label: {
                if store.isCloudBusy {
                    EverlyProgressView().frame(height: 20)
                } else {
                    Text("登录")
                }
            }
            .accessibilityIdentifier("login.submit")
            .disabled(!isFormValid || store.isCloudBusy)

            CloudLoginButton(role: .quiet, action: switchToReset) {
                Text("忘记密码？")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)

            LoginMethodLink(title: "改用验证码登录", action: switchToCode)
                .disabled(store.isCloudBusy)
        }
    }

    private var isFormValid: Bool {
        PasswordLoginIdentifier(account) != nil && !password.isEmpty
    }

    private func performLogin() {
        guard let identifier = PasswordLoginIdentifier(account), !password.isEmpty else { return }
        let password = password
        Task { await store.login(identifier, password: password) }
    }
}

// MARK: - Resend cooldown

/// GoTrue rejects repeated confirmation emails within a ~60-second window
/// (`over_email_send_rate_limit`), which surfaced as "操作过于频繁" errors.
/// This countdown disables resend buttons until the window passes.
@MainActor
final class ResendCooldown: ObservableObject {
    @Published private(set) var secondsRemaining = 0
    private var tick: Task<Void, Never>?

    func start(seconds: Int = 60) {
        tick?.cancel()
        secondsRemaining = seconds
        tick = Task { [weak self] in
            while let self, !Task.isCancelled, self.secondsRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.secondsRemaining -= 1
            }
        }
    }
}

private struct ResendButtonLabel: View {
    @ObservedObject var cooldown: ResendCooldown

    var body: some View {
        Group {
            if cooldown.secondsRemaining > 0 {
                Text(AppLocalization.format("resend_cooldown_format", cooldown.secondsRemaining))
            } else {
                Text("重新发送验证码")
            }
        }
        .font(.footnote)
    }
}

// MARK: - Shared button feedback

/// Label for prominent form buttons: an in-flight spinner while a cloud
/// request runs, the active 60s resend-cooldown countdown when present, and
/// otherwise the plain title. Every tap therefore has visible feedback and a
/// rate-limited resend is obviously blocked.
private struct EverlyBusyButtonLabel: View {
    @ObservedObject var store: AccountSessionStore
    // Not observed: the owning form holds the cooldown in @StateObject and
    // re-renders this label as the countdown ticks.
    var cooldown: ResendCooldown?
    let title: String

    var body: some View {
        Group {
            if store.isCloudBusy {
                EverlyProgressView().frame(height: 20)
            } else if let cooldown, cooldown.secondsRemaining > 0 {
                Text(AppLocalization.format("resend_cooldown_format", cooldown.secondsRemaining))
            } else {
                Text(LocalizedStringKey(title))
            }
        }
    }
}

// MARK: - Code login (passwordless)

private struct CodeLoginForm: View {
    @ObservedObject var store: AccountSessionStore
    let switchToPassword: () -> Void

    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: CloudLoginField?

    var body: some View {
        FormFields {
            CloudLoginInput(
                placeholder: AppLocalization.string("邮箱"),
                text: $email,
                field: .email,
                focus: $activeField,
                submitLabel: .next,
                onSubmit: { activeField = codeSent ? .code : nil }
            )
            .accessibilityIdentifier("login.code.email")
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            if codeSent {
                CloudLoginInput(
                    placeholder: AppLocalization.string("6 位验证码"),
                    text: $code,
                    field: .code,
                    focus: $activeField,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performLogin() }
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            if !codeSent {
                CloudLoginButton(role: .prominent) {
                    // GoTrue opens its ~60s resend-rate window the moment the
                    // send is attempted, so the cooldown starts at tap time —
                    // on success and on failure — not after the response.
                    resendCooldown.start()
                    Task {
                        codeSent = await store.sendLoginCode(email: email)
                    }
                } label: {
                    EverlyBusyButtonLabel(store: store, cooldown: resendCooldown, title: "发送验证码")
                }
                .disabled(!email.contains("@") || store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            } else {
                CloudLoginButton(role: .prominent) {
                    activeField = nil
                    performLogin()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "登录")
                }
                .disabled(code.count < 6 || store.isCloudBusy)

                CloudLoginButton(role: .quiet) {
                    resendCooldown.start()
                    Task {
                        _ = await store.sendLoginCode(email: email)
                    }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            }

            LoginMethodLink(title: "改用密码登录", action: switchToPassword)
                .disabled(store.isCloudBusy)
        }
    }

    private func performLogin() {
        guard code.count >= 6 else { return }
        Task {
            await store.loginWithCode(email: email, code: code)
        }
    }
}

// MARK: - Registration

private struct RegisterForm: View {
    // Observing the store is required: lastMessage / isCloudBusy changes must
    // re-render the form or the feedback message never appears.
    @ObservedObject var store: AccountSessionStore

    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var verificationCode = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var submittedEmail: String?
    @State private var validationFeedback: String?
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: CloudLoginField?

    private var needsVerification: Bool { submittedEmail != nil }

    var body: some View {
        FormFields {
            if let submittedEmail {
                Text(submittedEmail)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CloudLoginPalette.ink)
                    .textSelection(.enabled)
            } else {
                registrationFields
            }

            if needsVerification {
                CloudLoginInput(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $verificationCode,
                    field: .code,
                    focus: $activeField,
                    submitLabel: .go,
                    onSubmit: verify
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .transition(.opacity)
            }

            if let message = validationFeedback ?? store.lastMessage {
                FormMessage(text: message)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            if let submittedEmail {
                CloudLoginButton(role: .prominent, action: verify) {
                    EverlyBusyButtonLabel(store: store, title: "验证并登录")
                }
                .disabled(verificationCode.count < 6 || store.isCloudBusy)

                CloudLoginButton(role: .quiet) {
                    resendCooldown.start()
                    Task { _ = await store.resendRegistrationEmail(email: submittedEmail) }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            } else {
                CloudLoginButton(role: .prominent, action: register) {
                    EverlyBusyButtonLabel(store: store, title: "注册")
                }
                .accessibilityIdentifier("register.submit")
                .disabled(store.isCloudBusy)
            }
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: needsVerification)
    }

    @ViewBuilder private var registrationFields: some View {
        CloudLoginInput(
            placeholder: AppLocalization.string("邮箱"),
            text: $email,
            field: .email,
            focus: $activeField,
            submitLabel: .next,
            onSubmit: { activeField = .password }
        )
        .accessibilityIdentifier("register.email")
        .textContentType(.username)
        .keyboardType(.emailAddress)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        CloudLoginInput(
            placeholder: AppLocalization.string("密码（至少 6 位）"),
            text: $password,
            isSecure: true,
            field: .password,
            focus: $activeField,
            submitLabel: .next,
            onSubmit: { activeField = .confirm }
        )
        .textContentType(.newPassword)
        CloudLoginInput(
            placeholder: AppLocalization.string("确认密码（再次输入密码）"),
            text: $confirmPassword,
            isSecure: true,
            field: .confirm,
            focus: $activeField,
            submitLabel: .go,
            onSubmit: register
        )
    }

    private var normalizedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validationIssue: CloudLoginField? {
        let addressParts = normalizedEmail.split(separator: "@", omittingEmptySubsequences: false)
        guard addressParts.count == 2, addressParts.allSatisfy({ !$0.isEmpty }),
              !normalizedEmail.contains(where: \.isWhitespace) else { return .email }
        guard password.count >= 6 else { return .password }
        guard confirmPassword == password else { return .confirm }
        return nil
    }

    private func validationMessage(for issue: CloudLoginField) -> String? {
        switch issue {
        case .email: AppLocalization.string("请输入有效的邮箱地址。")
        case .password: AppLocalization.string("密码至少需要 6 个字符。")
        case .confirm: AppLocalization.string("两次输入的密码不一致。")
        default: nil
        }
    }

    private func register() {
        guard !store.isCloudBusy, !needsVerification else { return }
        store.lastMessage = nil
        if let validationIssue {
            validationFeedback = validationMessage(for: validationIssue)
            return
        }

        validationFeedback = nil
        activeField = nil
        let email = normalizedEmail
        let password = password
        Task {
            guard !store.isCloudBusy, await store.register(email: email, password: password) else { return }
            if !store.isAuthenticated {
                submittedEmail = email
                self.password = ""
                confirmPassword = ""
                resendCooldown.start()
            }
        }
    }

    private func verify() {
        guard let submittedEmail, verificationCode.count >= 6, !store.isCloudBusy else { return }
        activeField = nil
        Task {
            guard !store.isCloudBusy else { return }
            await store.verifyRegistration(email: submittedEmail, code: verificationCode)
        }
    }
}

// MARK: - Password reset

private struct ResetPasswordForm: View {
    @ObservedObject var store: AccountSessionStore
    let switchToLogin: () -> Void

    @State private var email = ""
    @State private var code = ""
    @State private var newPassword = ""
    @State private var codeSent = false
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: CloudLoginField?

    var body: some View {
        FormFields {
            CloudLoginInput(
                placeholder: AppLocalization.string("注册邮箱"),
                text: $email,
                field: .email,
                focus: $activeField,
                submitLabel: .next,
                onSubmit: { activeField = codeSent ? .code : nil }
            )
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            if codeSent {
                CloudLoginInput(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $code,
                    field: .code,
                    focus: $activeField,
                    submitLabel: .next,
                    onSubmit: { activeField = .newPassword }
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                CloudLoginInput(
                    placeholder: AppLocalization.string("新密码（至少 6 位）"),
                    text: $newPassword,
                    isSecure: true,
                    field: .newPassword,
                    focus: $activeField,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performReset() }
                )
                .textContentType(.newPassword)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            if !codeSent {
                CloudLoginButton(role: .prominent) {
                    resendCooldown.start()
                    Task { codeSent = await store.requestPasswordReset(email: email) }
                } label: {
                    EverlyBusyButtonLabel(store: store, cooldown: resendCooldown, title: "发送重置验证码")
                }
                .disabled(!email.contains("@") || store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            } else {
                CloudLoginButton(role: .prominent) {
                    activeField = nil
                    performReset()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "重置密码并登录")
                }
                .disabled(code.count < 6 || newPassword.count < 6 || store.isCloudBusy)

                CloudLoginButton(role: .quiet) {
                    resendCooldown.start()
                    Task { _ = await store.requestPasswordReset(email: email) }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            }

            CloudLoginButton(role: .quiet, action: switchToLogin) {
                Text("返回登录")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func performReset() {
        guard code.count >= 6, newPassword.count >= 6 else { return }
        Task {
            await store.resetPassword(email: email, code: code, password: newPassword)
        }
    }
}
