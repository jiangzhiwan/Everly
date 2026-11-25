import Foundation
import SwiftUI

/// Owns the cloud session lifecycle: login, restore, token refresh, profile
/// sync, account state and logout. The login UI and the account pages observe
/// this store; nothing else talks to Supabase directly.
@MainActor
final class AccountSessionStore: ObservableObject, CloudChatServing {
    // MARK: - Published state

    private(set) var session: SupabaseAuthSession?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isRestoring = false
    @Published private(set) var isCloudBusy = false
    @Published private(set) var profileProgress: ProfileProgress?
    @Published private(set) var announcements: [ProfileAnnouncement] = []
    private let profileRPC: SupabaseAccountService
    @Published private(set) var launchActivities: [LaunchActivity] = []
    @Published private(set) var didResolveLaunchActivities = false
    private var checkedLaunchActivities = false
    private var progressSyncTask: Task<Void, Never>?
    private var progressOperation = 0
    private var appliedProgressOperation = 0
    @Published private(set) var accountState: EverlyAccountState?
    @Published private(set) var peachCoinBalance: Int64 = 0
    @Published private(set) var cloudProfile: SupabaseProfile?
    @Published private(set) var cloudAvatarData: Data?
    private var loadedAvatarURL: URL?

    var cloudNickname: String {
        cloudProfile?.nickname.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var visibleCloudAvatarData: Data? {
        guard avatarURL == loadedAvatarURL else { return nil }
        return cloudAvatarData
    }

    func loadCloudAvatar() async {
        guard let userID = session?.user.id, let url = avatarURL, url != loadedAvatarURL else { return }
        let generation = sessionGeneration
        do {
            let data = try await profileService.downloadAvatar(from: url, userID: userID)
            guard !Task.isCancelled, sessionGeneration == generation, avatarURL == url else { return }
            loadedAvatarURL = url
            cloudAvatarData = data
        } catch {
            return
        }
    }
    @Published var lastMessage: String?
    @Published private(set) var avatarPreview: AvatarEdit?
    @Published private(set) var avatarSyncMessage: String?
    @Published private(set) var isSyncingAvatar = false

    enum DailyLetter: Equatable {
        case checking
        case unavailable
        case offer(DailyLoginRewardStatus, isClaiming: Bool, failed: Bool)
        case received(Int64)
    }

    @Published private(set) var dailyLetter: DailyLetter? = .checking
    @Published private(set) var dailyRewardStatementRevision = 0
    private let dailyRewardClock = ContinuousClock()
    @Published private(set) var dailyRewardReset: ContinuousClock.Instant?
    private var dailyRewardRevision = 0

    enum AvatarEdit {
        case replacement(Data)
        case removal
    }

    var avatarURL: URL? {
        guard let id = session?.user.id, let value = cloudProfile?.avatarURL else { return nil }
        return SupabaseProfileService.publicAvatarURL(value, userID: id)
    }
    @Published private(set) var userUID: Int?
    @Published private var accountAppearance = AccountAppearance()
    private let appearanceDefaults: UserDefaults

    var visibleAppearance: AccountAppearance {
        accountAppearance.visible(to: effectiveTier)
    }

    func setAppearance<Value>(_ field: WritableKeyPath<AccountAppearance, Value>, to value: Value) {
        let feature: SubscriptionFeature
        switch field {
        case \AccountAppearance.avatarFrame: feature = .avatarFrame
        case \AccountAppearance.goldNickname, \AccountAppearance.goldUID: feature = .goldIdentity
        default: return
        }
        guard let accountID = session?.user.id, feature.isAvailable(to: effectiveTier) else { return }
        accountAppearance[keyPath: field] = value
        accountAppearance.save(for: accountID, defaults: appearanceDefaults)
    }

    var userEmail: String? { session?.user.email }

    var effectiveTier: SubscriptionTier {
        if let fixtureTier { return fixtureTier }
        return accountState?.tier(at: .now) ?? .free
    }

    var subscriptionExpiration: Date? {
        guard let accountState, accountState.access.tier != .free else { return nil }
        return accountState.subscription.periodEnd
    }

    func subscriptionDidReachExpiration() async {
        objectWillChange.send()
        await refreshAccountData()
    }

    private let fixtureTier: SubscriptionTier?

    var availableCredits: Int64 {
        accountState?.credits.available ?? 0
    }

    private func peachOperationKey(_ intent: String, accountID: UUID) -> String {
        "everly.peach.pending.\(accountID.uuidString).\(intent)"
    }

    private func peachOperation(_ intent: String, accountID: UUID) -> UUID {
        let key = peachOperationKey(intent, accountID: accountID)
        if let saved = appearanceDefaults.string(forKey: key), let operation = UUID(uuidString: saved) {
            return operation
        }
        let operation = UUID()
        appearanceDefaults.set(operation.uuidString, forKey: key)
        return operation
    }

    private func finishPeachOperation(_ intent: String, accountID: UUID) {
        appearanceDefaults.removeObject(forKey: peachOperationKey(intent, accountID: accountID))
    }

    var pendingPeachExchange: Int64? {
        guard let id = session?.user.id else { return nil }
        return appearanceDefaults.string(forKey: peachOperationKey("exchange-amount", accountID: id)).flatMap { Int64($0) }
    }

    private func giftIntent(_ recipient: String, item: Int) -> String {
        "gift.\(recipient.lowercased()).\(item)"
    }

    func hasPendingPeachGift(_ recipient: String, item: Int) -> Bool {
        guard let accountID = session?.user.id else { return false }
        return appearanceDefaults.string(forKey: peachOperationKey(giftIntent(recipient, item: item), accountID: accountID)) != nil
    }

    func sendPeachGift(_ recipient: String, item: Int, record: (UUID) throws -> Void) async throws {
        guard let accountID = session?.user.id else { throw SupabaseError.authenticationRequired }
        guard !isCloudBusy else { throw SupabaseError.duplicateRequest }
        let intent = giftIntent(recipient, item: item)
        let operation = peachOperation(intent, accountID: accountID)
        do {
            _ = try await peachCompanion(recipient, action: "gift", item: item, key: operation)
            try record(operation)
            finishPeachOperation(intent, accountID: accountID)
        } catch SupabaseError.insufficientPeachCoins {
            finishPeachOperation(intent, accountID: accountID)
            throw SupabaseError.insufficientPeachCoins
        }
    }

    func exchangePeachCoins(_ amount: Int64) async -> Bool {
        guard !isCloudBusy, let accountID = session?.user.id, amount > 0 else { return false }
        let pending = pendingPeachExchange
        guard pending.map({ $0 == amount }) ?? (amount <= peachCoinBalance) else { return false }
        let amountKey = peachOperationKey("exchange-amount", accountID: accountID)
        let intent = "exchange.\(amount)"
        let operation = peachOperation(intent, accountID: accountID)
        appearanceDefaults.set(String(amount), forKey: amountKey)
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            let token = try await currentAccessToken()
            guard sessionGeneration == generation else { return false }
            let receipt = try await accountService.exchangePeachCoins(
                amount: amount, eventKey: operation.uuidString, accessToken: token
            )
            guard sessionGeneration == generation else { return false }
            finishPeachOperation(intent, accountID: accountID)
            appearanceDefaults.removeObject(forKey: amountKey)
            peachCoinRevision += 1
            peachCoinBalance = receipt.peachCoinBalance
            accountRevision += 1
            await fetchAccountState(token: token, generation: generation, revision: accountRevision)
            guard sessionGeneration == generation else { return false }
            dailyRewardStatementRevision += 1
            lastMessage = AppLocalization.format("已兑换 %lld 积分。", receipt.creditsAdded)
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            if (error as? SupabaseError) == .insufficientPeachCoins {
                finishPeachOperation(intent, accountID: accountID)
                appearanceDefaults.removeObject(forKey: amountKey)
                await refreshAccountData()
                guard sessionGeneration == generation else { return false }
            }
            lastMessage = friendlyMessage(for: error)
            return false
        }
    }

    func buyPeachCoinPack(productCode: String) async {
        guard !isCloudBusy, let accountID = session?.user.id else { return }
        let intent = "purchase.\(productCode)"
        let operation = peachOperation(intent, accountID: accountID)
        let generation = sessionGeneration
        isCloudBusy = true
        defer { endBusyOperation(generation) }
        do {
            let token = try await currentAccessToken()
            guard sessionGeneration == generation else { return }
            let balance = try await accountService.buyPeachCoinPack(
                productCode: productCode, eventKey: operation.uuidString, accessToken: token
            )
            guard sessionGeneration == generation else { return }
            finishPeachOperation(intent, accountID: accountID)
            peachCoinRevision += 1
            peachCoinBalance = balance
            lastMessage = AppLocalization.string("桃心币到账成功。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func peachCompanion(_ id: String, action: String = "read", item: Int? = nil, key: UUID? = nil) async throws -> PeachCompanionProgress {
        guard let companion = UUID(uuidString: id), session != nil else { throw SupabaseError.authenticationRequired }
        let isWrite = action != "read"
        guard !isWrite || !isCloudBusy else { throw SupabaseError.duplicateRequest }
        let generation = sessionGeneration
        let revision = peachCoinRevision
        if isWrite { isCloudBusy = true }
        defer { if isWrite { endBusyOperation(generation) } }
        let token = try await currentAccessToken()
        guard sessionGeneration == generation else { throw CancellationError() }
        let progress = try await accountService.peachCompanion(id: companion, action: action, item: item, key: key, accessToken: token)
        guard sessionGeneration == generation else { throw CancellationError() }
        if isWrite { peachCoinRevision += 1 }
        if isWrite || peachCoinRevision == revision { peachCoinBalance = progress.balance }
        return progress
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
    private var pendingAvatarNickname: String?
    private var accountRevision = 0

    init(
        authService: any SupabaseAuthServicing = SupabaseAuthService(),
        profileService: any SupabaseProfileServicing = SupabaseProfileService(),
        accountService: any SupabaseAccountServicing = SupabaseAccountService(),
        profileRPC: SupabaseAccountService = SupabaseAccountService(),
        cloudChat: EverlyCloudChatService = EverlyCloudChatService(),
        credentials: CloudCredentialStore = CloudCredentialStore(),
        fixtureTier: SubscriptionTier? = nil,
        appearanceDefaults: UserDefaults = .standard
    ) {
        self.authService = authService
        self.profileService = profileService
        self.accountService = accountService
        self.profileRPC = profileRPC
        self.cloudChat = cloudChat
        self.credentials = credentials
        self.fixtureTier = fixtureTier
        self.appearanceDefaults = appearanceDefaults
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
            if let accountID = session?.user.id {
                AccountAppearance.remove(for: accountID, defaults: appearanceDefaults)
                appearanceDefaults.removeObject(forKey: progressOutboxKey(for: accountID))
            }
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
        async let peachCoins: Void = fetchPeachCoinBalance(token: token, generation: generation, revision: peachCoinRevision)
        async let profile: Void = fetchProfile(userID: userID, token: token, generation: generation, revision: profileRevision)
        let uidValue = await uid
        guard sessionGeneration == generation else { return }
        if let uidValue { userUID = uidValue }
        _ = await (state, peachCoins, profile)
    }

    private var peachCoinRevision = 0

    private func fetchPeachCoinBalance(token: String, generation: Int, revision: Int) async {
        guard let balance = try? await accountService.peachCoinBalance(accessToken: token),
              sessionGeneration == generation, peachCoinRevision == revision else { return }
        peachCoinBalance = balance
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
        } catch {
            invalidateSessionIfRequired(error, token: token, generation: generation)
        }
    }

    func syncAvatar(_ edit: AvatarEdit, nickname: String) async {
        let identityName = cloudProfile == nil ? nickname : nil
        _ = await syncIdentity(nickname: identityName, avatar: edit)
    }

    @discardableResult
    func syncIdentity(nickname: String?, avatar: AvatarEdit?) async -> Bool {
        guard session != nil, !isSyncingAvatar else { return false }
        guard nickname != nil || avatar != nil else { return true }
        avatarPreview = avatar
        pendingAvatarNickname = nickname.map { String($0.prefix(30)) }
        return await retryAvatarSync()
    }

    @discardableResult
    func retryAvatarSync() async -> Bool {
        let edit = avatarPreview
        let nickname = pendingAvatarNickname
        guard !isSyncingAvatar, let session, edit != nil || nickname != nil else { return false }
        let generation = sessionGeneration
        profileRevision += 1
        isSyncingAvatar = true
        avatarSyncMessage = nil
        defer {
            if sessionGeneration == generation { isSyncingAvatar = false }
        }

        do {
            let token = try await currentAccessToken()
            let avatarUpdate: CloudAvatarUpdate
            switch edit {
            case .replacement(let data):
                let jpeg = try await Task.detached(priority: .userInitiated) {
                    try CloudAvatarImage.jpeg(from: data)
                }.value
                guard sessionGeneration == generation else { return false }
                avatarUpdate = .set(try await profileService.uploadAvatar(jpeg, userID: session.user.id, accessToken: token))
            case .removal:
                avatarUpdate = .set(nil)
            case nil:
                avatarUpdate = .unchanged
            }
            guard sessionGeneration == generation else { return false }
            let saved = try await profileService.saveIdentity(
                nickname: nickname, avatar: avatarUpdate, userID: session.user.id, accessToken: token
            )
            guard sessionGeneration == generation else { return false }
            profileRevision += 1
            cloudProfile = saved
            if case .removal = edit {
                loadedAvatarURL = nil
                cloudAvatarData = nil
            }
            pendingAvatarNickname = nil
            avatarPreview = nil
            return true
        } catch {
            guard sessionGeneration == generation else { return false }
            avatarSyncMessage = friendlyMessage(for: error)
            return false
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
            lastMessage = AppLocalization.string("已取消自动续订，到期后降为免费档。")
        } catch {
            guard sessionGeneration == generation else { return }
            lastMessage = friendlyMessage(for: error)
        }
    }

    func checkDailyLetter(at reset: ContinuousClock.Instant) async {
        do {
            try await dailyRewardClock.sleep(until: reset)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        await checkDailyLetter()
    }

    func checkDailyLetter() async {
        guard session != nil else { return }
        switch dailyLetter {
        case .offer(_, true, _), .received:
            return
        default:
            break
        }
        let generation = sessionGeneration
        dailyRewardRevision += 1
        let revision = dailyRewardRevision
        let expired = dailyRewardReset.map { $0 <= dailyRewardClock.now } ?? true
        if expired { dailyLetter = .checking }
        var requestToken: String?
        do {
            let token = try await currentAccessToken()
            requestToken = token
            let status = try await accountService.dailyLoginReward(accessToken: token)
            guard sessionGeneration == generation, dailyRewardRevision == revision, !Task.isCancelled else { return }
            applyDailyRewardStatus(status)
        } catch {
            guard sessionGeneration == generation, dailyRewardRevision == revision, !Task.isCancelled else { return }
            if let token = requestToken {
                invalidateSessionIfRequired(error, token: token, generation: generation)
            }
            guard sessionGeneration == generation else { return }
            if expired || dailyRewardReset.map({ $0 <= dailyRewardClock.now }) == true {
                dailyRewardReset = nil
                dailyLetter = .unavailable
            }
        }
    }

    func claimDailyLetter() async {
        guard case let .offer(status, false, _) = dailyLetter, session != nil else { return }
        let generation = sessionGeneration
        dailyRewardRevision += 1
        dailyLetter = .offer(status, isClaiming: true, failed: false)
        var requestToken: String?
        do {
            let token = try await currentAccessToken()
            requestToken = token
            let receipt = try await accountService.claimDailyLoginReward(day: status.day, accessToken: token)
            guard sessionGeneration == generation else { return }
            if let state = receipt.accountState {
                accountRevision += 1
                accountState = state
            }
            applyDailyRewardStatus(receipt.status)
            if receipt.status.claimed { dailyRewardStatementRevision += 1 }
            if receipt.grantedAmount > 0 { dailyLetter = .received(receipt.grantedAmount) }
        } catch {
            guard sessionGeneration == generation else { return }
            if let token = requestToken {
                invalidateSessionIfRequired(error, token: token, generation: generation)
            }
            guard sessionGeneration == generation else { return }
            dailyLetter = .offer(status, isClaiming: false, failed: !Task.isCancelled)
        }
    }

    func closeReceivedDailyLetter() async {
        guard case .received = dailyLetter else { return }
        dailyLetter = nil
        if let dailyRewardReset, dailyRewardReset <= dailyRewardClock.now {
            await checkDailyLetter()
        }
    }

    private func applyDailyRewardStatus(_ status: DailyLoginRewardStatus) {
        // A small floor covers requests that started just before midnight.
        let seconds = status.resetInSeconds.isFinite ? status.resetInSeconds : 0
        dailyRewardReset = dailyRewardClock.now.advanced(by: .seconds(min(86_400, max(0.25, seconds))))
        dailyLetter = status.claimed ? nil : .offer(status, isClaiming: false, failed: false)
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

    func updateProfileProgress(
        _ endpoint: String = "get_my_profile_progress",
        arguments: [String: Any?] = [:]
    ) async throws {
        guard let accountID = session?.user.id else { return }
        progressOperation += 1
        let operation = progressOperation
        let token = try await currentAccessToken()
        let data = try await profileRPC.rpc(endpoint, arguments: arguments, accessToken: token)
        let progress = try JSONDecoder.everly.decode(ProfileProgress.self, from: data)
        guard session?.user.id == accountID, operation > appliedProgressOperation else { return }
        appliedProgressOperation = operation
        profileProgress = progress
    }

    private struct PendingCompanionInteraction: Codable {
        let id: UUID
        let kind: String
        let companionID: UUID?
        let stage: String?
    }

    private func progressOutboxKey(for accountID: UUID) -> String {
        "everly.profileProgress.outbox." + accountID.uuidString
    }

    private func pendingCompanionInteractions(for key: String) -> [PendingCompanionInteraction] {
        guard let data = appearanceDefaults.data(forKey: key) else { return [] }
        do { return try JSONDecoder().decode([PendingCompanionInteraction].self, from: data) }
        catch {
            SafeLogger(category: "ProfileProgress").error("Could not read pending interactions.")
            return []
        }
    }

    private func savePendingCompanionInteractions(_ events: [PendingCompanionInteraction], for key: String) {
        if events.isEmpty { appearanceDefaults.removeObject(forKey: key); return }
        do { appearanceDefaults.set(try JSONEncoder().encode(events), forKey: key) }
        catch { SafeLogger(category: "ProfileProgress").error("Could not save pending interactions.") }
    }

    func recordCompanionInteraction(id: String, kind: String, companionID: String?, stage: String? = nil) {
        guard let accountID = session?.user.id, let eventID = UUID(uuidString: id) else { return }
        let key = progressOutboxKey(for: accountID)
        var events = pendingCompanionInteractions(for: key)
        guard !events.contains(where: { $0.id == eventID }) else { return }
        events.append(PendingCompanionInteraction(
            id: eventID, kind: kind, companionID: companionID.flatMap(UUID.init(uuidString:)), stage: stage
        ))
        savePendingCompanionInteractions(Array(events.suffix(300)), for: key)
        syncPendingCompanionInteractions()
    }

    func syncPendingCompanionInteractions() {
        guard let accountID = session?.user.id, progressSyncTask == nil else { return }
        let key = progressOutboxKey(for: accountID)
        guard !pendingCompanionInteractions(for: key).isEmpty else { return }
        progressSyncTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if session?.user.id == accountID, !Task.isCancelled { progressSyncTask = nil }
            }
            while session?.user.id == accountID, !Task.isCancelled,
                  let event = pendingCompanionInteractions(for: key).first {
                do {
                    try await updateProfileProgress("record_my_companion_interaction", arguments: [
                        "p_event_id": event.id.uuidString, "p_kind": event.kind,
                        "p_stage": event.stage as Any? ?? NSNull(),
                        "p_companion_id": event.companionID?.uuidString as Any? ?? NSNull()
                    ])
                    guard !Task.isCancelled, session?.user.id == accountID else { return }
                    let remaining = pendingCompanionInteractions(for: key).filter { $0.id != event.id }
                    savePendingCompanionInteractions(remaining, for: key)
                } catch is CancellationError {
                    return
                } catch {
                    SafeLogger(category: "ProfileProgress").error("Companion interaction will be retried.")
                    return
                }
            }
        }
    }

    func claimAchievement(_ code: String) async throws {
        try await updateProfileProgress("claim_my_companion_achievement", arguments: ["p_code": code])
        await refreshAccountData()
    }

    func loadAnnouncements() async throws {
        guard let accountID = session?.user.id else { return }
        let token = try await currentAccessToken()
        let data = try await profileRPC.rpc("get_my_announcements", arguments: [:], accessToken: token)
        let updated = try JSONDecoder.everly.decode([ProfileAnnouncement].self, from: data)
        guard session?.user.id == accountID else { return }
        announcements = updated
    }

    func markAnnouncementRead(_ id: UUID) async throws {
        guard let accountID = session?.user.id else { return }
        let token = try await currentAccessToken()
        _ = try await profileRPC.rpc("read_my_announcement", arguments: ["p_id": id.uuidString], accessToken: token)
        guard session?.user.id == accountID,
              let index = announcements.firstIndex(where: { $0.id == id }) else { return }
        announcements[index].isRead = true
    }

    func claimMailReward(_ id: UUID) async throws {
        guard announcements.contains(where: { $0.id == id && $0.hasReward }) else { return }
        let generation = sessionGeneration
        let token = try await currentAccessToken()
        _ = try await profileRPC.rpc("claim_my_operations_mail", arguments: ["p_id": id.uuidString], accessToken: token)
        guard sessionGeneration == generation else { return }
        if let index = announcements.firstIndex(where: { $0.id == id }) {
            announcements[index].isClaimed = true
        }
        accountRevision += 1
        peachCoinRevision += 1
        async let state: Void = fetchAccountState(token: token, generation: generation, revision: accountRevision)
        async let wallet: Void = fetchPeachCoinBalance(token: token, generation: generation, revision: peachCoinRevision)
        _ = await (state, wallet)
    }

    /// Once per process, independently of scene activation and daily reward reset.
    func checkLaunchActivities() async {
        guard !checkedLaunchActivities, session != nil else { return }
        checkedLaunchActivities = true
        defer { didResolveLaunchActivities = true }
        let generation = sessionGeneration
        do {
            let token = try await currentAccessToken()
            let data = try await profileRPC.rpc("get_my_launch_activities", arguments: [:], accessToken: token, timeout: 8)
            guard sessionGeneration == generation, !Task.isCancelled else { return }
            launchActivities = try JSONDecoder.everly.decode([LaunchActivity].self, from: data)
                .filter { $0.endsAt > .now }
        } catch {
            // The inbox remains available if the optional launch check fails.
        }
    }

    func closeLaunchActivity(_ id: UUID) {
        launchActivities.removeAll { $0.id == id || $0.endsAt <= .now }
    }

    func snoozeLaunchActivity(_ id: UUID) async throws {
        let generation = sessionGeneration
        let token = try await currentAccessToken()
        _ = try await profileRPC.rpc("snooze_my_launch_activity", arguments: ["p_id": id.uuidString], accessToken: token)
        guard sessionGeneration == generation else { return }
        closeLaunchActivity(id)
    }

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
        capability: EverlyCloudCapability
    ) async throws -> AsyncThrowingStream<String, Error> {
        let generation = sessionGeneration
        let token = try await currentAccessToken()
        try Task.checkCancellation()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    guard generation == sessionGeneration else { throw CancellationError() }
                    let stream = cloudChat.streamChat(
                        messages: messages, model: nil, capability: capability,
                        accessToken: token, requestID: UUID().uuidString
                    )
                    for try await delta in stream {
                        try Task.checkCancellation()
                        guard generation == sessionGeneration else { throw CancellationError() }
                        continuation.yield(delta)
                    }
                    try Task.checkCancellation()
                    guard generation == sessionGeneration else { throw CancellationError() }
                    refreshCloudCredits(generation: generation)
                    continuation.finish()
                } catch {
                    invalidateSessionIfRequired(error, token: token, generation: generation)
                    if error as? SupabaseError == .insufficientCredits {
                        refreshCloudCredits(generation: generation)
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Generates an image through the billing gateway.
    func generateCloudImage(prompt: String) async throws -> GeneratedImagePayload {
        let generation = sessionGeneration
        let token = try await currentAccessToken()
        try Task.checkCancellation()
        do {
            let result = try await cloudChat.generateImage(
                prompt: prompt, model: nil, accessToken: token, requestID: UUID().uuidString
            )
            guard generation == sessionGeneration else { throw CancellationError() }
            refreshCloudCredits(generation: generation)
            return result
        } catch {
            invalidateSessionIfRequired(error, token: token, generation: generation)
            if error as? SupabaseError == .insufficientCredits {
                refreshCloudCredits(generation: generation)
            }
            if let error = error as? URLError, error.code == .cancelled { throw CancellationError() }
            throw error
        }
    }

    private func refreshCloudCredits(generation: Int) {
        guard generation == sessionGeneration else { return }
        accountRevision += 1
        let revision = accountRevision
        Task { [weak self] in
            guard let self, generation == sessionGeneration,
                  let token = try? await currentAccessToken(), generation == sessionGeneration else { return }
            await fetchAccountState(token: token, generation: generation, revision: revision)
        }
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
        accountAppearance = AccountAppearance.load(for: session.user.id, defaults: appearanceDefaults)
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
        progressSyncTask?.cancel()
        progressSyncTask = nil
        profileProgress = nil
        announcements = []
        launchActivities = []
        credentials.clear()
        session = nil
        isAuthenticated = false
        accountState = nil
        peachCoinBalance = 0
        dailyLetter = .checking
        dailyRewardReset = nil
        cloudProfile = nil
        loadedAvatarURL = nil
        cloudAvatarData = nil
        avatarPreview = nil
        avatarSyncMessage = nil
        isSyncingAvatar = false
        pendingAvatarNickname = nil
        userUID = nil
        accountAppearance = AccountAppearance()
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
            case .insufficientPeachCoins:
                return AppLocalization.string("桃心币余额不足。")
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
