import EverlyKit
import SwiftUI

// MARK: - Users module

struct UsersView: View {
    @EnvironmentObject private var model: AppModel

    @State private var users: [ServiceRoleClient.AdminUser] = []
    @State private var page = 1
    @State private var totalUsers: Int?
    @State private var isLoading = false
    @State private var searchText = ""

    private var filtered: [ServiceRoleClient.AdminUser] {
        guard !searchText.isEmpty else { return users }
        let needle = searchText.lowercased()
        return users.filter {
            ($0.email ?? "").lowercased().contains(needle) || $0.id.lowercased().contains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toolbar
                Divider()
                userPanel
                pager
            }
            .navigationTitle("用户管理")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationDestination(for: ServiceRoleClient.AdminUser.self) { user in
                UserDetailView(userId: user.id)
            }
            .task { await load() }
        }
        .frame(minWidth: 700)
    }

    private var userPanel: some View {
        Group {
            if isLoading {
                LoadingIndicator()
            } else if filtered.isEmpty {
                EmptyStateView(text: "没有用户")
            } else {
                List(filtered) { user in
                    NavigationLink(value: user) {
                        UserRow(user: user)
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .adminPaper()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            EverlyTextField(placeholder: "本页内搜索邮箱 / UUID", text: $searchText)
                .frame(maxWidth: 320)
            Spacer()
            if let total = totalUsers {
                Text("共 \(total) 个用户")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(isLoading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var pager: some View {
        HStack {
            Button("上一页") {
                if page > 1 {
                    page -= 1
                    Task { await load() }
                }
            }
            .disabled(page <= 1 || isLoading)
            Text("第 \(page) 页（每页 50）")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("下一页") {
                page += 1
                Task { await load() }
            }
            .disabled(users.count < 50 || isLoading)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func load() async {
        guard let service = model.service else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await service.listUsers(page: page)
            users = result.users
            if let total = result.total { totalUsers = total }
        } catch {
            model.report(error, context: "获取用户列表")
        }
    }
}

private struct UserRow: View {
    let user: ServiceRoleClient.AdminUser

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(user.email ?? user.phone ?? "(无邮箱)")
                    .font(.callout.weight(.medium))
                Text(user.id)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                StatusBadge(user: user)
                if let last = user.lastSignInAt {
                    Text("最近登录 \(Format.timestamp(last))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - User detail

struct UserDetailView: View {
    @EnvironmentObject private var model: AppModel

    let userId: String

    @State private var authUser: ServiceRoleClient.AdminUser?
    @State private var profile: JSONValue?
    @State private var uidRow: JSONValue?
    @State private var balance: Int?
    @State private var planName: String?
    @State private var subscriptionStatus: String?
    @State private var sessions: [ServiceRoleClient.SessionRow] = []
    @State private var isLoading = true
    @State private var actionMessage: String?
    @State private var pendingAction: PendingAction?
    @State private var resetLink: String?
    @State private var newPassword = ""
    @State private var deleting = false

    private enum PendingAction: Identifiable, Hashable {
        case delete(String)
        case revokeAllSessions

        var id: String {
            switch self {
            case .delete(let text): return "delete-\(text)"
            case .revokeAllSessions: return "revoke-all"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isLoading {
                    LoadingIndicator()
                } else {
                    identityCard
                    profileCard
                    creditsCard
                    actionsCard
                    sessionsCard
                    dangerZone
                }
                if let actionMessage {
                    Label(actionMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle("用户详情")
        .background { AdminCanvas() }
        .task { await load() }
        .sheet(item: $pendingAction) { action in
            typedConfirm(for: action)
        }
    }

    // MARK: Cards

    private var identityCard: some View {
        SectionCard(title: "账户", systemImage: "person.crop.circle") {
            if let user = authUser {
                CopyableRow(label: "UUID", value: user.id)
                CopyableRow(label: "邮箱", value: user.email ?? "—")
                CopyableRow(label: "UID", value: uidRow?["uid"]?.stringValue ?? uidRow?["uid"]?.cellText ?? "—")
                HStack {
                    Text("状态").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    StatusBadge(user: user)
                    if let banned = user.bannedUntil {
                        Text("封禁至 \(Format.timestamp(banned))")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                CopyableRow(label: "注册时间", value: Format.timestamp(user.createdAt))
                CopyableRow(label: "最近登录", value: Format.timestamp(user.lastSignInAt))
            }
        }
    }

    private var profileCard: some View {
        SectionCard(title: "Profile", systemImage: "text.bubble") {
            if let profile {
                CopyableRow(label: "昵称", value: profile["nickname"]?.stringValue ?? "—")
                CopyableRow(label: "常在地", value: profile["preferred_address"]?.stringValue ?? "—")
                CopyableRow(label: "互动节奏", value: profile["interaction_pace"]?.stringValue ?? "—")
                CopyableRow(label: "兴趣", value: profile["interests"]?.stringValue ?? "—")
            } else {
                EmptyStateView(text: "没有 profile 记录")
            }
        }
    }

    private var creditsCard: some View {
        SectionCard(title: "积分与订阅", systemImage: "creditcard") {
            HStack(spacing: 24) {
                VStack(alignment: .leading) {
                    Text("可用余额").font(.caption).foregroundStyle(.secondary)
                    Text(balance.map(String.init) ?? "—")
                        .font(.title2.monospacedDigit().weight(.semibold))
                }
                VStack(alignment: .leading) {
                    Text("订阅计划").font(.caption).foregroundStyle(.secondary)
                    Text(planName ?? "—").font(.title2.weight(.semibold))
                }
                VStack(alignment: .leading) {
                    Text("订阅状态").font(.caption).foregroundStyle(.secondary)
                    Text(subscriptionStatus ?? "—").font(.title2.weight(.semibold))
                }
                Spacer()
            }
            NavigationLink("在积分与订阅模块中运营该用户 →") {
                CreditsView(presetUserID: userId)
            }
            .font(.callout)
        }
    }

    private var actionsCard: some View {
        SectionCard(title: "操作", systemImage: "wrench.and.screwdriver") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if authUser?.isBanned == true {
                        Button("解除封禁") { Task { await setBan(nil) } }
                    } else {
                        Menu("封禁…") {
                            Button("封禁 1 天") { Task { await setBan("24h") } }
                            Button("封禁 7 天") { Task { await setBan("168h") } }
                            Button("封禁 30 天") { Task { await setBan("720h") } }
                            Button("永久封禁") { Task { await setBan("876000h") } }
                        }
                    }
                    if authUser?.isEmailConfirmed == false {
                        Button("手动确认邮箱") { Task { await confirmEmail() } }
                    }
                    Button("生成密码重置链接") { Task { await generateResetLink() } }
                }
                if let resetLink {
                    VStack(alignment: .leading, spacing: 6) {
                        CopyableRow(label: "重置链接", value: resetLink)
                        Text("链接直接发给用户，打开后可设置新密码。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    EverlyTextField(placeholder: "直接设置新密码", text: $newPassword)
                        .frame(maxWidth: 260)
                    Button("设置密码") { Task { await setPassword() } }
                        .disabled(newPassword.count < 6)
                }
            }
        }
    }

    private var sessionsCard: some View {
        SectionCard(title: "会话（\(sessions.count)）", systemImage: "laptop.and.iphone") {
            if sessions.isEmpty {
                EmptyStateView(text: "没有活跃会话")
            } else {
                ForEach(sessions) { session in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.userAgent ?? "未知设备")
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("创建于 \(Format.timestamp(session.createdAt))  ·  IP \(session.ip ?? "—")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("吊销", role: .destructive) {
                            Task { await revokeSession(session.id) }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    Divider()
                }
                Button("吊销全部会话", role: .destructive) {
                    pendingAction = .revokeAllSessions
                }
                .font(.callout)
            }
        }
    }

    private var dangerZone: some View {
        SectionCard(title: "危险操作", systemImage: "trash") {
            VStack(alignment: .leading, spacing: 8) {
                Text("删除账号会级联清除 profiles、积分、订阅与全部使用记录，不可恢复。与 App 内删除（走 delete-account 函数）效果一致。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("删除该账号…", role: .destructive) {
                    deleting = true
                    pendingAction = .delete(authUser?.email ?? userId)
                }
            }
        }
    }

    // MARK: Confirmation

    @ViewBuilder
    private func typedConfirm(for action: PendingAction) -> some View {
        switch action {
        case .delete(let email):
            TypedConfirmSheet(
                title: "删除账号",
                message: "将永久删除 \(email)（\(userId)）及其全部数据。此操作不可恢复。",
                requiredText: email,
                confirmLabel: "永久删除",
                onConfirm: {
                    pendingAction = nil
                    Task { await deleteUser() }
                },
                onCancel: {
                    pendingAction = nil
                    deleting = false
                })
        case .revokeAllSessions:
            VStack(spacing: 16) {
                Text("确认吊销该用户的全部会话？其所有设备将被强制登出。")
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { pendingAction = nil }
                    Button("吊销全部", role: .destructive) {
                        pendingAction = nil
                        Task { await revokeAllSessions() }
                    }
                }
            }
            .padding(24)
            .frame(width: 420)
        }
    }

    // MARK: Data

    private func load() async {
        guard let service = model.service, let management = model.management else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let userTask = fetchUser(service)
            async let profileTask = management.executeSQL(
                "select * from public.profiles where id = '\(userId)' limit 1")
            async let uidTask = management.executeSQL(
                "select uid from everly_private.account_uids where user_id = '\(userId)' limit 1")
            async let balanceTask = management.executeScalarSQL(
                "select coalesce(sum(remaining_amount - reserved_amount), 0)::bigint as balance from everly_private.credit_grants where user_id = '\(userId)'")
            async let subTask = management.executeSQL(
                """
                select p.display_name, s.status
                from everly_private.user_subscriptions s
                join everly_private.subscription_plans p on p.id = s.plan_id
                where s.user_id = '\(userId)' limit 1
                """)
            async let sessionsTask = try? service.listSessions(userId: userId)

            try? await userTask
            let profileRows = try await profileTask
            profile = profileRows.first
            let uidRows = try await uidTask
            uidRow = uidRows.first
            if let value = try await balanceTask, let number = value.intValue { balance = number }
            if let sub = (try await subTask).first {
                planName = sub["display_name"]?.stringValue
                subscriptionStatus = sub["status"]?.stringValue
            }
            sessions = (await sessionsTask) ?? []
        } catch {
            model.report(error, context: "加载用户详情")
        }
        isLoading = false
    }

    private func fetchUser(_ service: ServiceRoleClient) async throws {
        // Fetch the page containing this user, then filter (admin API has no
        // get-by-id without a dedicated endpoint here).
        var currentPage = 1
        while currentPage <= 20 {
            let (users, _) = try await service.listUsers(page: currentPage)
            if let match = users.first(where: { $0.id == userId }) {
                authUser = match
                return
            }
            if users.count < 50 { break }
            currentPage += 1
        }
    }

    private func setBan(_ duration: String?) {
        guard let service = model.service else { return }
        Task {
            do {
                let payload: JSONValue = .object([
                    "ban_duration": duration.map { .string($0) } ?? .string(""),
                ])
                try await service.updateUser(userId, payload: payload)
                actionMessage = duration == nil ? "已解除封禁" : "已封禁"
                await load()
            } catch {
                model.report(error, context: "封禁操作")
            }
        }
    }

    private func confirmEmail() {
        guard let service = model.service else { return }
        Task {
            do {
                try await service.updateUser(userId, payload: .object(["email_confirm": .bool(true)]))
                actionMessage = "已确认邮箱"
                await load()
            } catch {
                model.report(error, context: "确认邮箱")
            }
        }
    }

    private func generateResetLink() {
        guard let service = model.service, let email = authUser?.email else { return }
        Task {
            do {
                resetLink = try await service.generateLink(type: "recover", email: email)
                actionMessage = nil
            } catch {
                model.report(error, context: "生成重置链接")
            }
        }
    }

    private func setPassword() {
        guard let service = model.service else { return }
        Task {
            do {
                try await service.updateUser(
                    userId, payload: .object(["password": .string(newPassword)]))
                newPassword = ""
                actionMessage = "密码已更新"
            } catch {
                model.report(error, context: "设置密码")
            }
        }
    }

    private func revokeSession(_ sessionId: String) {
        guard let service = model.service else { return }
        Task {
            do {
                try await service.revokeSession(userId: userId, sessionId: sessionId)
                actionMessage = "已吊销会话"
                await load()
            } catch {
                model.report(error, context: "吊销会话")
            }
        }
    }

    private func revokeAllSessions() {
        guard let service = model.service else { return }
        Task {
            do {
                try await service.revokeAllSessions(userId: userId)
                actionMessage = "已吊销全部会话"
                await load()
            } catch {
                model.report(error, context: "吊销会话")
            }
        }
    }

    private func deleteUser() {
        guard let service = model.service else { return }
        Task {
            do {
                try await service.deleteUser(userId)
                actionMessage = "账号已删除"
            } catch {
                deleting = false
                model.report(error, context: "删除账号")
            }
        }
    }
}
