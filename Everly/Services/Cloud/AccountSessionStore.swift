import Foundation
import SwiftUI

/// Owns the cloud session lifecycle: login, restore, token refresh, profile
/// sync, account state and logout. The login UI and the account pages observe
/// this store; nothing else talks to Supabase directly.
@MainActor
final class AccountSessionStore: ObservableObject {
    // MARK: - Published state

    private(set) var session: SupabaseAuthSession?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isRestoring = false
    @Published private(set) var isCloudBusy = false
    @Published private(set) var accountState: EverlyAccountState?
    @Published private(set) var cloudProfile: SupabaseProfile?
    @Published var lastMessage: String?
    @Published private(set) var avatarURL: String?
    @Published private(set) var userUID: Int?

    var userEmail: String? { session?.user.email }

    var effectiveTier: SubscriptionTier {
        accountState?.access.tier ?? .free
    }

    var availableCredits: Int64 {
        accountState?.credits.available ?? 0
    }

    // MARK: - Dependencies

    private let authService: any SupabaseAuthServicing
    private let profileService: any SupabaseProfileServicing
    private let accountService: any SupabaseAccountServicing
    private let credentials: CloudCredentialStore
    private let cloudChat: EverlyCloudChatService

    // MARK: - Session operation isolation

    /// Generation counter so a stale async operation cannot overwrite state
    /// after logout or a newer login.
    private var sessionGeneration = 0
    private var accountRefreshTask: Task<Void, Never>?
    private var tokenRefreshTask: Task<SupabaseAuthSession, Error>?
    private var profileRevision = 0
    private var accountRevision = 0

    init(
        authService: any SupabaseAuthServicing = SupabaseAuthService(),
        profileService: any SupabaseProfileServicing = SupabaseProfileService(),
        accountService: any SupabaseAccountServicing = SupabaseAccountService(),
        cloudChat: EverlyCloudChatService = EverlyCloudChatService(),
        credentials: CloudCredentialStore = CloudCredentialStore()
    ) {
        self.authService = authService
        self.profileService = profileService
        self.accountService = accountService
        self.cloudChat = cloudChat
        self.credentials = credentials
    }

    // MARK: - Restore

    /// Restores the session from the stored refresh token at launch.
    func restoreIfNeeded() async {
        guard !isAuthenticated, !isRestoring else { return }
        guard let refreshToken = credentials.loadRefreshToken() else { return }

        let generation = beginSessionOperation()
        isRestoring = true
        defer {
            if sessionGeneration == generation { isRestoring = false }
        }

        do {
            let session = try await authService.refresh(refreshToken: refreshToken)
            guard sessionGeneration == generation else { return }
            adopt(session: session)
        } catch {
            guard sessionGeneration == generation else { return }
            if case SupabaseError.authenticationRequired = error {
                credentials.clear()
            }
        }
    }

    // MARK: - Login / register / reset

    func login(_ identifier: PasswordLoginIdentifier, password: String) async {
        guard let generation = beginAuthOperation() else { return }
        defer { endBusyOperation(generation) }
        do {
            let session: SupabaseAuthSession
            switch identifier {
            case .email(let email):
                session = try await authService.login(email: email, password: password)
            case .uid(let uid):
                session = try await authService.login(uid: uid, password: password)
            }
            guard sessionGeneration == generation else { return }
            adopt(session: session)
            lastMessage = AppLocalization.string("登录成功。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func loginWithCode(email: String, code: String) async {
        guard let generation = beginAuthOperation() else { return }
        defer { endBusyOperation(generation) }
        do {
            let session = try await authService.loginWithOTP(email: email, code: code)
            guard sessionGeneration == generation else { return }
            adopt(session: session)
            lastMessage = AppLocalization.string("登录成功。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func sendLoginCode(email: String) async -> Bool {
        guard let generation = beginAuthOperation() else { return false }
        defer { endBusyOperation(generation) }
        do {
            try await authService.sendOTP(email: email)
            guard sessionGeneration == generation else { return false }
            lastMessage = AppLocalization.string("验证码已发送，请查收邮件。")
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    func register(email: String, password: String) async -> Bool {
        guard let generation = beginAuthOperation() else { return false }
        defer { endBusyOperation(generation) }
        do {
            let response = try await authService.register(email: email, password: password)
            guard sessionGeneration == generation else { return false }
            if let session = response.session {
                // Auto-confirm configuration: logged in immediately.
                adopt(session: session)
                lastMessage = AppLocalization.string("注册成功。")
            } else {
                lastMessage = AppLocalization.string("注册成功，验证码已发送到邮箱。")
            }
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    func verifyRegistration(email: String, code: String) async {
        guard let generation = beginAuthOperation() else { return }
        defer { endBusyOperation(generation) }
        do {
            let session = try await authService.verifyRegistration(email: email, code: code)
            guard sessionGeneration == generation else { return }
            adopt(session: session)
            lastMessage = AppLocalization.string("邮箱验证成功。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    @discardableResult
    func resendRegistrationEmail(email: String) async -> Bool {
        guard let generation = beginAuthOperation() else { return false }
        defer { endBusyOperation(generation) }
        do {
            try await authService.resendRegistrationEmail(email: email)
            guard sessionGeneration == generation else { return false }
            lastMessage = AppLocalization.string("验证码已重新发送。")
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    func requestPasswordReset(email: String) async -> Bool {
        guard let generation = beginAuthOperation() else { return false }
        defer { endBusyOperation(generation) }
        do {
            try await authService.requestPasswordReset(email: email)
            guard sessionGeneration == generation else { return false }
            lastMessage = AppLocalization.string("重置验证码已发送，请查收邮件。")
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    func resetPassword(email: String, code: String, password: String) async {
        guard let generation = beginAuthOperation() else { return }
        defer { endBusyOperation(generation) }
        do {
            let session = try await authService.resetPassword(email: email, code: code, password: password)
            guard sessionGeneration == generation else { return }
            adopt(session: session)
            lastMessage = AppLocalization.string("密码已重置并登录。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    // MARK: - Logout / delete

    func logout() {
        _ = beginSessionOperation()
        if let session {
            let service = authService
            Task.detached { await service.logout(accessToken: session.accessToken) }
        }
        clearSession()
        lastMessage = AppLocalization.string("已退出登录。")
    }

    /// Deletes the cloud account. Local data is untouched; the caller offers
    /// the user that choice separately.
    func deleteAccount(confirmEmail: String) async -> Bool {
        guard session != nil, !isCloudBusy else { return false }
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            let token = try await currentAccessToken()
            try await accountService.deleteAccount(email: confirmEmail, accessToken: token)
            guard sessionGeneration == generation else { return false }
            _ = beginSessionOperation()
            clearSession()
            lastMessage = AppLocalization.string("账号已注销，云端数据已删除。")
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    // MARK: - Account data

    /// Refreshes state + profile. Any caller of a cloud-capable feature can
    /// request this to re-sync balances.
    func refreshAccountData() async {
        await startAccountRefresh()?.value
    }

    @discardableResult
    private func startAccountRefresh() -> Task<Void, Never>? {
        if let accountRefreshTask { return accountRefreshTask }
        guard let session else { return nil }
        let generation = sessionGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchAccountData(userID: session.user.id, generation: generation)
            if self.sessionGeneration == generation { self.accountRefreshTask = nil }
        }
        accountRefreshTask = task
        return task
    }

    private func fetchAccountData(userID: UUID, generation: Int) async {
        let token: String
        do {
            token = try await currentAccessToken()
        } catch {
            return
        }
        guard sessionGeneration == generation else { return }
        async let uid: Int? = try? accountService.userUID(accessToken: token)
        async let state: Void = fetchAccountState(token: token, generation: generation, revision: accountRevision)
        async let profile: Void = fetchProfile(userID: userID, token: token, generation: generation, revision: profileRevision)
        let uidValue = await uid
        guard sessionGeneration == generation else { return }
        if let uidValue { userUID = uidValue }
        _ = await (state, profile)
    }

    private func fetchAccountState(token: String, generation: Int, revision: Int) async {
        do {
            let value = try await accountService.accountState(accessToken: token)
            guard sessionGeneration == generation, accountRevision == revision else { return }
            accountState = value
        } catch {
            invalidateSessionIfRequired(error, token: token, generation: generation)
        }
    }

    private func fetchProfile(userID: UUID, token: String, generation: Int, revision: Int) async {
        do {
            let value = try await profileService.fetch(userID: userID, accessToken: token)
            guard sessionGeneration == generation, profileRevision == revision else { return }
            cloudProfile = value
            avatarURL = value?.avatarURL
        } catch {
            invalidateSessionIfRequired(error, token: token, generation: generation)
        }
    }

    /// Pushes the local profile to the cloud (called after the user edits
    /// their profile while signed in).
    func syncProfile(
        nickname: String,
        preferredAddress: String?,
        interactionPace: String?,
        interests: String?,
        avatarJPEG: Data?
    ) async {
        guard let session else { return }
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            var profile = cloudProfile ?? SupabaseProfile(
                id: session.user.id,
                nickname: nickname,
                avatarURL: nil,
                preferredAddress: nil,
                interactionPace: nil,
                interests: nil
            )
            profile.nickname = nickname
            profile.preferredAddress = preferredAddress
            profile.interactionPace = interactionPace
            profile.interests = interests
            if let avatarJPEG {
                profile.avatarURL = try await profileService.uploadAvatar(
                    avatarJPEG, userID: session.user.id, accessToken: session.accessToken
                )
            }
            let saved = try await profileService.save(profile, accessToken: session.accessToken)
            guard sessionGeneration == generation else { return }
            profileRevision += 1
            cloudProfile = saved
            avatarURL = saved.avatarURL
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = AppLocalization.string("资料同步失败：") + friendlyMessage(for: error)
        }
    }

    // MARK: - Store actions

    func checkout(productCode: String, billingInterval: String?) async {
        guard let session else { return }
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            let state = try await accountService.checkout(
                productCode: productCode,
                billingInterval: billingInterval,
                accessToken: session.accessToken
            )
            guard sessionGeneration == generation else { return }
            accountRevision += 1
            accountState = state
            lastMessage = AppLocalization.string("购买成功。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func cancelSubscriptionAtPeriodEnd() async {
        guard let session else { return }
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            let state = try await accountService.cancelSubscriptionAtPeriodEnd(
                accessToken: session.accessToken
            )
            guard sessionGeneration == generation else { return }
            accountRevision += 1
            accountState = state
            lastMessage = AppLocalization.string("已取消自动续订，到期后降为 Free。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func loadCreditStatement() async -> [EverlyCreditStatementEntry] {
        guard let session else { return [] }
        do {
            return try await accountService.creditStatement(
                direction: "all",
                limit: 50,
                before: nil,
                accessToken: session.accessToken
            )
        } catch {
            return []
        }
    }

    // MARK: - Gateway access for feature services

    /// Returns a fresh access token, refreshing when close to expiry.
    func currentAccessToken() async throws -> String {
        guard let session else { throw SupabaseError.authenticationRequired }
        guard session.isExpiring else { return session.accessToken }
        let generation = sessionGeneration
        if tokenRefreshTask == nil {
            tokenRefreshTask = Task { [weak self] in
                guard let self else { throw CancellationError() }
                defer {
                    if generation == self.sessionGeneration { self.tokenRefreshTask = nil }
                }
                do {
                    let refreshed = try await self.authService.refresh(refreshToken: session.refreshToken)
                    guard generation == self.sessionGeneration else { throw CancellationError() }
                    guard refreshed.user.id == session.user.id else { throw SupabaseError.authenticationRequired }
                    self.persistRefreshToken(refreshed.refreshToken)
                    self.session = refreshed
                    return refreshed
                } catch {
                    self.invalidateSessionIfRequired(error, token: session.accessToken, generation: generation)
                    throw error
                }
            }
        }
        guard let task = tokenRefreshTask else { throw CancellationError() }
        let refreshed = try await task.value
        guard generation == sessionGeneration else { throw CancellationError() }
        return refreshed.accessToken
    }

    /// Streams a chat completion through the billing gateway.
    func streamCloudChat(
        messages: [ChatCompletionMessage],
        model: String?,
        capability: EverlyCloudCapability
    ) async throws -> AsyncThrowingStream<String, Error> {
        let token = try await currentAccessToken()
        return cloudChat.streamChat(
            messages: messages,
            model: model,
            capability: capability,
            accessToken: token,
            requestID: UUID().uuidString
        )
    }

    /// Generates an image through the billing gateway.
    func generateCloudImage(prompt: String, model: String?) async throws -> GeneratedImagePayload {
        let token = try await currentAccessToken()
        return try await cloudChat.generateImage(
            prompt: prompt,
            model: model,
            accessToken: token,
            requestID: UUID().uuidString
        )
    }

    // MARK: - Helpers

    private func beginSessionOperation() -> Int {
        sessionGeneration += 1
        accountRefreshTask?.cancel()
        accountRefreshTask = nil
        tokenRefreshTask?.cancel()
        tokenRefreshTask = nil
        isRestoring = false
        isCloudBusy = false
        return sessionGeneration
    }

    private func adopt(session: SupabaseAuthSession) {
        persistRefreshToken(session.refreshToken)
        self.session = session
        isAuthenticated = true
        startAccountRefresh()
    }

    private func persistRefreshToken(_ token: String) {
        do {
            try credentials.save(refreshToken: token)
        } catch {
            credentials.clear()
        }
    }

    private func invalidateSessionIfRequired(_ error: Error, token: String, generation: Int) {
        guard generation == sessionGeneration, session?.accessToken == token,
              case SupabaseError.authenticationRequired = error else { return }
        _ = beginSessionOperation()
        clearSession()
        lastMessage = AppLocalization.string("登录已过期，请重新登录。")
    }

    private func clearSession() {
        credentials.clear()
        session = nil
        isAuthenticated = false
        accountState = nil
        cloudProfile = nil
        avatarURL = nil
        userUID = nil
    }

    private func beginAuthOperation() -> Int? {
        guard !isCloudBusy, !isAuthenticated else { return nil }
        let generation = beginSessionOperation()
        isCloudBusy = true
        lastMessage = nil
        return generation
    }

    private func endBusyOperation(_ generation: Int) {
        if sessionGeneration == generation {
            isCloudBusy = false
        }
    }

    func friendlyMessage(for error: Error) -> String {
        if let supabaseError = error as? SupabaseError {
            switch supabaseError {
            case .networkUnavailable:
                return AppLocalization.string("网络不可用，请检查网络后重试。")
            case .invalidResponse:
                return AppLocalization.string("服务响应异常，请稍后重试。")
            case .authenticationRequired:
                return AppLocalization.string("请先登录或重新登录。")
            case .emailNotConfirmed:
                return AppLocalization.string("邮箱尚未验证，请先查收验证邮件。")
            case .invalidCredentials:
                return AppLocalization.string("邮箱或密码不正确。")
            case .userAlreadyExists:
                return AppLocalization.string("该邮箱已注册，请直接登录。")
            case .rateLimited:
                return AppLocalization.string("操作过于频繁，请稍后再试。")
            case .weakPassword:
                return AppLocalization.string("密码强度不足，至少 6 位。")
            case .verificationCodeInvalid:
                return AppLocalization.string("验证码无效或已过期，请重新发送。")
            case .insufficientCredits:
                return AppLocalization.string("积分不足，请先获取积分。")
            case .featureLimitReached:
                return AppLocalization.string("今日额度已用完，升级订阅可提升额度。")
            case .featureNotAvailable:
                return AppLocalization.string("当前订阅等级不含此功能。")
            case .requestTooLarge:
                return AppLocalization.string("请求内容过大。")
            case .duplicateRequest:
                return AppLocalization.string("重复请求，请稍后重试。")
            case .accountDeletionFailed:
                return AppLocalization.string("账号注销失败，请稍后重试。")
            case .simulationDisabled:
                return AppLocalization.string("商店模拟已关闭。")
            case .serverError:
                return AppLocalization.string("服务暂时不可用，请稍后重试。")
            }
        }
        if error is CancellationError {
            return AppLocalization.string("已取消。")
        }
        return AppLocalization.string("操作失败，请稍后重试。")
    }
}
