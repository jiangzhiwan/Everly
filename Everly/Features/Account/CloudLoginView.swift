import SwiftUI

/// Entry point for the whole login flow: password login, code login,
/// registration with email confirmation, and password reset.
struct CloudLoginView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mode: LoginMode = .password
    @ObservedObject var store: AccountSessionStore

    enum LoginMode: String, CaseIterable, Identifiable {
        case password
        case code
        case register
        case reset

        var id: Self { self }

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
        ScrollView {
            VStack(spacing: 0) {
                header
                EverlySegmentedControl(
                    selection: Binding(get: { mode }, set: selectMode),
                    items: [LoginMode.password, .code],
                    title: { $0.title }
                )
                .disabled(store.isCloudBusy)
                .frame(maxWidth: 460)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)

                ZStack {
                    form
                        .id(mode)
                        .transition(.opacity)
                }
                .animation(reduceMotion ? nil : EverlyKitMotion.page, value: mode)
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .dismissKeyboardOnTap()
        .background {
            EverlyBackground()
                .ignoresSafeArea()
        }
    }

    @ViewBuilder private var form: some View {
        switch mode {
        case .password:
            PasswordLoginForm(
                store: store,
                switchToReset: { selectMode(.reset) },
                switchToRegister: { selectMode(.register) }
            )
        case .code:
            CodeLoginForm(
                store: store,
                switchToRegister: { selectMode(.register) }
            )
        case .register:
            RegisterForm(
                store: store,
                switchToLogin: { selectMode(.password) }
            )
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

    private var header: some View {
        VStack(spacing: 10) {
            EverlyBrandMark(size: 54)
            Text(mode.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(EverlyTheme.textPrimary)
        }
        .padding(.top, 40)
        .padding(.bottom, 26)
    }
}

// MARK: - Shared field styling

private struct FormCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(18)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
        .everlySurface(tint: EverlyTheme.roseSoft, radius: 14)
        .padding(.horizontal, 20)
    }
}

private struct FormMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(EverlyTheme.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Shared focus plumbing

/// Fields that can hold keyboard focus across the login forms.
private enum LoginField: Hashable {
    case email, password, confirm, code, newPassword
}

// MARK: - Password login

private struct PasswordLoginForm: View {
    // Observing the store is required: lastMessage / isCloudBusy changes must
    // re-render the form or the feedback message never appears.
    @ObservedObject var store: AccountSessionStore
    let switchToReset: () -> Void
    let switchToRegister: () -> Void

    @State private var account = ""
    @State private var password = Self.usesFixturePassword ? "fixture-password" : ""
    @FocusState private var activeField: LoginField?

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
        FormCard {
            EverlyTextField(
                placeholder: AppLocalization.string("邮箱或 7 位 UID"),
                text: $account,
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
            .focused($activeField, equals: .email)
            if !Self.usesFixturePassword {
                EverlyTextField(
                    placeholder: AppLocalization.string("密码"),
                    text: $password,
                    isSecure: true,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performLogin() }
                )
                .textContentType(.password)
                .focused($activeField, equals: .password)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            EverlyButton(role: .prominent) {
                activeField = nil
                performLogin()
            } label: {
                if store.isCloudBusy {
                    EverlyProgressView().frame(height: 20)
                } else {
                    Text("登录")
                }
            }
            .disabled(!isFormValid || store.isCloudBusy)

            EverlyButton(role: .quiet, action: switchToReset) {
                Text("忘记密码？")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)

            EverlyButton(role: .quiet, action: switchToRegister) {
                Text("没有账号？注册")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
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
                Text(title)
            }
        }
    }
}

// MARK: - Code login (passwordless)

private struct CodeLoginForm: View {
    @ObservedObject var store: AccountSessionStore
    let switchToRegister: () -> Void

    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: LoginField?

    var body: some View {
        FormCard {
            EverlyTextField(
                placeholder: AppLocalization.string("邮箱"),
                text: $email,
                submitLabel: .next,
                onSubmit: { activeField = codeSent ? .code : nil }
            )
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($activeField, equals: .email)

            if codeSent {
                EverlyTextField(
                    placeholder: AppLocalization.string("6 位验证码"),
                    text: $code,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performLogin() }
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($activeField, equals: .code)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            if !codeSent {
                EverlyButton(role: .prominent) {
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
                EverlyButton(role: .prominent) {
                    activeField = nil
                    performLogin()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "登录")
                }
                .disabled(code.count < 6 || store.isCloudBusy)

                EverlyButton(role: .quiet) {
                    resendCooldown.start()
                    Task {
                        _ = await store.sendLoginCode(email: email)
                    }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            }

            EverlyButton(role: .quiet, action: switchToRegister) {
                Text("没有账号？注册")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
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
    let switchToLogin: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var verificationCode = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var submittedEmail: String?
    @State private var validationFeedback: String?
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: LoginField?

    private var needsVerification: Bool { submittedEmail != nil }

    var body: some View {
        FormCard {
            if let submittedEmail {
                Text(submittedEmail)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .textSelection(.enabled)
            } else {
                registrationFields
            }

            if needsVerification {
                EverlyTextField(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $verificationCode,
                    submitLabel: .go,
                    onSubmit: verify
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($activeField, equals: .code)
                .transition(.opacity)
            }

            if let message = validationFeedback ?? store.lastMessage {
                FormMessage(text: message)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            if let submittedEmail {
                EverlyButton(role: .prominent, action: verify) {
                    EverlyBusyButtonLabel(store: store, title: "验证并登录")
                }
                .disabled(verificationCode.count < 6 || store.isCloudBusy)

                EverlyButton(role: .quiet) {
                    resendCooldown.start()
                    Task { _ = await store.resendRegistrationEmail(email: submittedEmail) }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            } else {
                EverlyButton(role: .prominent, action: register) {
                    EverlyBusyButtonLabel(store: store, title: "注册")
                }
                .disabled(store.isCloudBusy)
            }

            EverlyButton(role: .quiet, action: switchToLogin) {
                Text("已有账号？返回登录")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
            .disabled(store.isCloudBusy)
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: needsVerification)
    }

    @ViewBuilder private var registrationFields: some View {
        EverlyTextField(
            placeholder: AppLocalization.string("邮箱"),
            text: $email,
            submitLabel: .next,
            onSubmit: { activeField = .password }
        )
        .textContentType(.username)
        .keyboardType(.emailAddress)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .focused($activeField, equals: .email)
        EverlyTextField(
            placeholder: AppLocalization.string("密码（至少 6 位）"),
            text: $password,
            isSecure: true,
            submitLabel: .next,
            onSubmit: { activeField = .confirm }
        )
        .textContentType(.newPassword)
        .focused($activeField, equals: .password)
        EverlyTextField(
            placeholder: AppLocalization.string("确认密码（再次输入密码）"),
            text: $confirmPassword,
            isSecure: true,
            submitLabel: .go,
            onSubmit: register
        )
        .focused($activeField, equals: .confirm)
    }

    private var normalizedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validationIssue: LoginField? {
        let addressParts = normalizedEmail.split(separator: "@", omittingEmptySubsequences: false)
        guard addressParts.count == 2, addressParts.allSatisfy({ !$0.isEmpty }),
              !normalizedEmail.contains(where: \.isWhitespace) else { return .email }
        guard password.count >= 6 else { return .password }
        guard confirmPassword == password else { return .confirm }
        return nil
    }

    private func validationMessage(for issue: LoginField) -> String? {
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
    @FocusState private var activeField: LoginField?

    var body: some View {
        FormCard {
            EverlyTextField(
                placeholder: AppLocalization.string("注册邮箱"),
                text: $email,
                submitLabel: .next,
                onSubmit: { activeField = codeSent ? .code : nil }
            )
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($activeField, equals: .email)

            if codeSent {
                EverlyTextField(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $code,
                    submitLabel: .next,
                    onSubmit: { activeField = .newPassword }
                )
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($activeField, equals: .code)
                EverlyTextField(
                    placeholder: AppLocalization.string("新密码（至少 6 位）"),
                    text: $newPassword,
                    isSecure: true,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performReset() }
                )
                .textContentType(.newPassword)
                .focused($activeField, equals: .newPassword)
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            if !codeSent {
                EverlyButton(role: .prominent) {
                    resendCooldown.start()
                    Task { codeSent = await store.requestPasswordReset(email: email) }
                } label: {
                    EverlyBusyButtonLabel(store: store, cooldown: resendCooldown, title: "发送重置验证码")
                }
                .disabled(!email.contains("@") || store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            } else {
                EverlyButton(role: .prominent) {
                    activeField = nil
                    performReset()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "重置密码并登录")
                }
                .disabled(code.count < 6 || newPassword.count < 6 || store.isCloudBusy)

                EverlyButton(role: .quiet) {
                    resendCooldown.start()
                    Task { _ = await store.requestPasswordReset(email: email) }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            }

            EverlyButton(role: .quiet, action: switchToLogin) {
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
