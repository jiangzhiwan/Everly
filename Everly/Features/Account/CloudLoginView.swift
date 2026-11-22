import SwiftUI

/// Entry point for the whole login flow: password login, code login,
/// registration with email confirmation, and password reset.
struct CloudLoginView: View {
    @State private var mode: LoginMode = .password
    @ObservedObject var store: AccountSessionStore
    let onFinished: () -> Void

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
        VStack(spacing: 0) {
            header
            EverlySegmentedControl(
                selection: $mode,
                items: [LoginMode.password, .code],
                title: { $0.title }
            )
            .disabled(store.isCloudBusy)
            .padding(.horizontal, 24)
            .padding(.bottom, 18)

            // Scrollable so the measured keyboard-overlap padding never clips
            // the form on short screens, and so dragging collapses the keyboard.
            ScrollView {
                VStack(spacing: 0) {
                    switch mode {
                    case .password:
                        PasswordLoginForm(
                            store: store, onFinished: onFinished,
                            switchToReset: { changeMode(to: .reset) },
                            switchToRegister: { changeMode(to: .register) }
                        )
                    case .code:
                        CodeLoginForm(
                            store: store, onFinished: onFinished,
                            switchToRegister: { changeMode(to: .register) }
                        )
                    case .register:
                        RegisterForm(
                            store: store, onFinished: onFinished,
                            switchToLogin: { changeMode(to: .password) }
                        )
                    case .reset:
                        ResetPasswordForm(
                            store: store, onFinished: onFinished,
                            switchToLogin: { changeMode(to: .password) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 0)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Tapping any blank surface resigns the active field so the keyboard
        // always collapses on an explicit blur, not just on scroll.
        .dismissKeyboardOnTap()
        .everlyPageBackground()
        .onChange(of: mode) {
            store.lastMessage = nil
        }
    }

    private func changeMode(to nextMode: LoginMode) {
        guard !store.isCloudBusy else { return }
        mode = nextMode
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
        .background(EverlyTheme.surfaceStrong, in: RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EverlyMetrics.cardRadius, style: .continuous)
                .stroke(EverlyTheme.rose.opacity(0.16), lineWidth: 0.8)
        }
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

/// Exposes one `Bool` focus binding per field so EverlyTextField can move and
/// clear focus deterministically (return key jumps, blur collapses keyboard).
private func loginFieldBinding(
    _ active: FocusState<LoginField?>.Binding,
    _ field: LoginField
) -> Binding<Bool> {
    Binding(
        get: { active.wrappedValue == field },
        set: {
            if $0 {
                active.wrappedValue = field
            } else if active.wrappedValue == field {
                active.wrappedValue = nil
            }
        }
    )
}

// MARK: - Password login

private struct PasswordLoginForm: View {
    // Observing the store is required: lastMessage / isCloudBusy changes must
    // re-render the form or the feedback message never appears.
    @ObservedObject var store: AccountSessionStore
    let onFinished: () -> Void
    let switchToReset: () -> Void
    let switchToRegister: () -> Void

    @State private var email = ""
    @State private var password = ""
    @FocusState private var activeField: LoginField?

    var body: some View {
        FormCard {
            EverlyTextField(
                placeholder: AppLocalization.string("邮箱"),
                text: $email,
                submitLabel: .next,
                onSubmit: { activeField = .password },
                focus: loginFieldBinding($activeField, .email)
            )
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            EverlyTextField(
                placeholder: AppLocalization.string("密码"),
                text: $password,
                isSecure: true,
                submitLabel: .go,
                onSubmit: { activeField = nil; performLogin() },
                focus: loginFieldBinding($activeField, .password)
            )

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
        email.contains("@") && !password.isEmpty
    }

    private func performLogin() {
        guard isFormValid else { return }
        Task {
            await store.login(email: email, password: password)
            if store.isAuthenticated { onFinished() }
        }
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
    let onFinished: () -> Void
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
                onSubmit: { activeField = codeSent ? .code : nil },
                focus: loginFieldBinding($activeField, .email)
            )
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            if codeSent {
                EverlyTextField(
                    placeholder: AppLocalization.string("6 位验证码"),
                    text: $code,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performLogin() },
                    focus: loginFieldBinding($activeField, .code)
                )
                .keyboardType(.numberPad)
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
            if store.isAuthenticated { onFinished() }
        }
    }
}

// MARK: - Registration

private struct RegisterForm: View {
    // Observing the store is required: lastMessage / isCloudBusy changes must
    // re-render the form or the feedback message never appears.
    @ObservedObject var store: AccountSessionStore
    let onFinished: () -> Void
    let switchToLogin: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var verificationCode = ""
    @State private var needsVerification = false
    @StateObject private var resendCooldown = ResendCooldown()
    @FocusState private var activeField: LoginField?

    var body: some View {
        FormCard {
            EverlyTextField(
                placeholder: AppLocalization.string("邮箱"),
                text: $email,
                submitLabel: .next,
                onSubmit: { activeField = .password },
                focus: loginFieldBinding($activeField, .email)
            )
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            EverlyTextField(
                placeholder: AppLocalization.string("密码（至少 6 位）"),
                text: $password,
                isSecure: true,
                submitLabel: .next,
                onSubmit: { activeField = .confirm },
                focus: loginFieldBinding($activeField, .password)
            )
            EverlyTextField(
                placeholder: AppLocalization.string("确认密码（再次输入密码）"),
                text: $confirmPassword,
                isSecure: true,
                submitLabel: needsVerification ? .next : .go,
                onSubmit: {
                    if needsVerification {
                        activeField = .code
                    } else {
                        activeField = nil
                        register()
                    }
                },
                focus: loginFieldBinding($activeField, .confirm)
            )

            // The verification field appears only after the registration
            // request succeeds and the code has actually been emailed.
            if needsVerification {
                EverlyTextField(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $verificationCode,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; verify() },
                    focus: loginFieldBinding($activeField, .code)
                )
                .keyboardType(.numberPad)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let message = store.lastMessage {
                FormMessage(text: message)
            }

            if !needsVerification {
                EverlyButton(role: .prominent) {
                    activeField = nil
                    register()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "注册")
                }
                .disabled(!isFormValid || store.isCloudBusy)
            } else {
                EverlyButton(role: .prominent) {
                    activeField = nil
                    verify()
                } label: {
                    EverlyBusyButtonLabel(store: store, title: "验证并登录")
                }
                .disabled(verificationCode.count < 6 || store.isCloudBusy)

                EverlyButton(role: .quiet) {
                    resendCooldown.start()
                    Task {
                        _ = await store.resendRegistrationEmail(email: email)
                    }
                } label: {
                    ResendButtonLabel(cooldown: resendCooldown)
                }
                .disabled(store.isCloudBusy || resendCooldown.secondsRemaining > 0)
            }

            EverlyButton(role: .quiet, action: switchToLogin) {
                Text("已有账号？返回登录")
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var isFormValid: Bool {
        email.contains("@") && password.count >= 6 && confirmPassword == password
    }

    private func register() {
        guard isFormValid else { return }
        Task {
            let registered = await store.register(email: email, password: password)
            if registered {
                if store.isAuthenticated {
                    onFinished()
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        needsVerification = true
                    }
                    // The signup request just emailed a code; the resend
                    // window is already open.
                    resendCooldown.start()
                    // Focus lands on the code field the moment it appears.
                    activeField = .code
                }
            }
        }
    }

    private func verify() {
        guard verificationCode.count >= 6 else { return }
        Task {
            await store.verifyRegistration(email: email, code: verificationCode)
            if store.isAuthenticated { onFinished() }
        }
    }
}

// MARK: - Password reset

private struct ResetPasswordForm: View {
    @ObservedObject var store: AccountSessionStore
    let onFinished: () -> Void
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
                onSubmit: { activeField = codeSent ? .code : nil },
                focus: loginFieldBinding($activeField, .email)
            )
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            if codeSent {
                EverlyTextField(
                    placeholder: AppLocalization.string("邮件中的 6 位验证码"),
                    text: $code,
                    submitLabel: .next,
                    onSubmit: { activeField = .newPassword },
                    focus: loginFieldBinding($activeField, .code)
                )
                .keyboardType(.numberPad)
                EverlyTextField(
                    placeholder: AppLocalization.string("新密码（至少 6 位）"),
                    text: $newPassword,
                    isSecure: true,
                    submitLabel: .go,
                    onSubmit: { activeField = nil; performReset() },
                    focus: loginFieldBinding($activeField, .newPassword)
                )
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
            if store.isAuthenticated { onFinished() }
        }
    }
}
