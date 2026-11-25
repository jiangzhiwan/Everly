import EverlyKit
import SwiftUI

// MARK: - Credits & subscription ops module

struct CreditsView: View {
    @EnvironmentObject private var model: AppModel

    /// Optional preset (jumped from user detail).
    var presetUserID: String?

    @State private var searchText = ""
    @State private var searchResults: [JSONValue] = []
    @State private var selectedUser: JSONValue?
    @State private var balance: Int?
    @State private var grants: [JSONValue] = []
    @State private var ledger: [JSONValue] = []
    @State private var subscription: JSONValue?
    @State private var plans: [JSONValue] = []
    @State private var isLoading = false
    @State private var isSearching = false
    @State private var actionMessage: String?

    // Grant form
    @State private var grantAmount = "100"
    @State private var grantKind = "promotion"
    @State private var grantExpires = ""
    @State private var grantReference = ""

    // Deduct form
    @State private var deductAmount = "10"
    @State private var deductReference = ""

    // Subscription form
    @State private var simulateAction = "activate"
    @State private var simulatePlan = "base"
    @State private var simulateDays = "30"

    private let kinds = ["promotion", "purchase", "refund", "signup", "subscription"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    userSearchCard
                    if let user = selectedUser {
                        balanceCard(user)
                        grantCard
                        deductCard
                        subscriptionCard
                        grantsLedgerCards
                    }
                    if let actionMessage {
                        Label(actionMessage, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .navigationTitle("积分与订阅")
            .task {
                await loadPlans()
                if let preset = presetUserID {
                    searchText = preset
                    await search()
                }
            }
        }
    }

    // MARK: Cards

    private var userSearchCard: some View {
        SectionCard(title: "选择用户", systemImage: "magnifyingglass") {
            HStack(spacing: 10) {
                EverlyTextField(placeholder: "邮箱 / UID（数字）/ UUID", text: $searchText)
                    .frame(maxWidth: 340)
                    .onSubmit { Task { await search() } }
                Button("搜索") { Task { await search() } }
                    .disabled(isSearching || searchText.isEmpty)
                if isSearching { ProgressView().controlSize(.small) }
            }
            if !searchResults.isEmpty {
                ForEach(searchResults.indices, id: \.self) { index in
                    let user = searchResults[index]
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user["email"]?.stringValue ?? "(无邮箱)")
                                .font(.callout.weight(selectedUser?["id"] == user["id"] ? .bold : .regular))
                            HStack(spacing: 8) {
                                Text("UID \(user["uid"]?.cellText ?? "—")")
                                Text(user["id"]?.stringValue ?? "")
                                    .truncationMode(.middle)
                            }
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(selectedUser?["id"] == user["id"] ? "已选择" : "选择") {
                            selectedUser = user
                            Task { await loadUserDetails() }
                        }
                        .disabled(selectedUser?["id"] == user["id"])
                    }
                    .padding(.vertical, 3)
                }
            } else if !searchText.isEmpty && !isSearching {
                Text("没有匹配的用户")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func balanceCard(_ user: JSONValue) -> some View {
        SectionCard(title: "账户概况", systemImage: "creditcard") {
            HStack(spacing: 32) {
                VStack(alignment: .leading) {
                    Text("可用余额").font(.caption).foregroundStyle(.secondary)
                    Text(balance.map(String.init) ?? "…")
                        .font(.title.monospacedDigit().weight(.bold))
                }
                VStack(alignment: .leading) {
                    Text("邮箱").font(.caption).foregroundStyle(.secondary)
                    Text(user["email"]?.stringValue ?? "—")
                }
                VStack(alignment: .leading) {
                    Text("UUID").font(.caption).foregroundStyle(.secondary)
                    Text(user["id"]?.stringValue ?? "—")
                        .font(.caption.monospaced())
                        .truncationMode(.middle)
                }
                Spacer()
            }
        }
    }

    private var grantCard: some View {
        SectionCard(title: "发放积分（走 grant_credits RPC，保证账目一致）", systemImage: "plus.circle") {
            HStack(spacing: 10) {
                EverlyTextField(placeholder: "数量", text: $grantAmount)
                    .frame(width: 112)
                Picker("类型", selection: $grantKind) {
                    ForEach(kinds, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 140)
                if grantKind == "subscription" {
                    EverlyTextField(placeholder: "过期时间（如 2026-12-31T00:00:00Z）", text: $grantExpires)
                        .frame(maxWidth: 260)
                } else {
                    EverlyTextField(placeholder: "备注引用（可空）", text: $grantReference)
                        .frame(maxWidth: 260)
                }
                Button("发放") { Task { await grantCredits() } }
                    .disabled(canGrant == false)
            }
            if grantKind == "subscription" {
                EverlyTextField(placeholder: "备注引用（可空）", text: $grantReference)
                    .frame(maxWidth: 400)
            }
            Text("signup / purchase 类型永不过期；promotion / refund 可带过期时间；subscription 必须带过期时间。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var canGrant: Bool {
        guard let amount = Int(grantAmount), amount > 0,
              let user = selectedUser, let userId = user["id"]?.stringValue else { return false }
        if grantKind == "subscription" && grantExpires.isEmpty { return false }
        return true
    }

    private var deductCard: some View {
        SectionCard(title: "扣减积分（FIFO 扣减 + 账本 adjustment 记录）", systemImage: "minus.circle") {
            HStack(spacing: 10) {
                EverlyTextField(placeholder: "数量", text: $deductAmount)
                    .frame(width: 112)
                EverlyTextField(placeholder: "备注（可空）", text: $deductReference)
                    .frame(maxWidth: 260)
                Button("扣减", role: .destructive) { Task { await deductCredits() } }
                    .disabled((Int(deductAmount) ?? 0) <= 0)
            }
            Text("按过期时间从近到远扣减可用额度；不足时整笔回滚并报错。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var subscriptionCard: some View {
        SectionCard(title: "订阅管理", systemImage: "calendar.badge.clock") {
            if let sub = subscription {
                HStack(spacing: 24) {
                    VStack(alignment: .leading) {
                        Text("计划").font(.caption).foregroundStyle(.secondary)
                        Text(sub["plan_code"]?.stringValue ?? "—")
                    }
                    VStack(alignment: .leading) {
                        Text("状态").font(.caption).foregroundStyle(.secondary)
                        Text(sub["status"]?.stringValue ?? "—")
                    }
                    VStack(alignment: .leading) {
                        Text("本期结束").font(.caption).foregroundStyle(.secondary)
                        Text(Format.timestamp(sub["current_period_end"]?.stringValue))
                    }
                    VStack(alignment: .leading) {
                        Text("到期自动取消").font(.caption).foregroundStyle(.secondary)
                        Text((sub["cancel_at_period_end"]?.boolValue ?? false) ? "是" : "否")
                    }
                    Spacer()
                }
            } else {
                Text("该用户当前没有订阅记录")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Text("模拟订阅（走 admin_simulate_subscription RPC）")
                .font(.callout.weight(.medium))
            HStack(spacing: 10) {
                Picker("动作", selection: $simulateAction) {
                    Text("激活").tag("activate")
                    Text("升级").tag("upgrade")
                    Text("排期降级").tag("schedule_downgrade")
                }
                .frame(width: 150)
                Picker("计划", selection: $simulatePlan) {
                    ForEach(planCodes, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 120)
                EverlyTextField(placeholder: "天数", text: $simulateDays)
                    .frame(width: 70)
                Button("执行") { Task { await simulateSubscription() } }
                    .disabled(selectedUser == nil)
            }
        }
    }

    private var planCodes: [String] {
        let codes = plans.compactMap { $0["code"]?.stringValue }
        return codes.isEmpty ? ["free", "base", "pro", "ultra"] : codes
    }

    private var grantsLedgerCards: some View {
        HStack(alignment: .top, spacing: 16) {
            SectionCard(title: "额度记录（credit_grants）", systemImage: "list.bullet.rectangle") {
                simpleRowsTable(grants, columns: ["grant_type", "original_amount", "remaining_amount", "reserved_amount", "expires_at"])
                    .frame(minHeight: 160)
            }
            SectionCard(title: "流水（credit_ledger，最近 30 条）", systemImage: "list.number") {
                simpleRowsTable(ledger, columns: ["entry_type", "amount", "reference", "created_at"])
                    .frame(minHeight: 160)
            }
        }
    }

    private func simpleRowsTable(_ rows: [JSONValue], columns: [String]) -> some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    ForEach(columns, id: \.self) { column in
                        Text(column).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Divider().gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(rows.indices, id: \.self) { index in
                    GridRow {
                        ForEach(columns, id: \.self) { column in
                            Text(rows[index][column]?.cellText ?? "")
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 220, alignment: .leading)
                        }
                    }
                }
            }
            .padding(8)
        }
        .overlay {
            if rows.isEmpty { EmptyStateView(text: "无记录") }
        }
    }

    // MARK: Actions

    private var selectedUserID: String? {
        selectedUser?["id"]?.stringValue
    }

    private func loadPlans() async {
        guard let management = model.management else { return }
        do {
            plans = try await management.executeSQL(
                "select code, display_name, monthly_grant_credits from everly_private.subscription_plans order by sort_order")
        } catch {
            model.report(error, context: "读取订阅计划")
        }
    }

    private func search() async {
        guard let management = model.management else { return }
        let needle = searchText.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let clause: String
            if Int(needle) != nil {
                clause = "u.uid = \(Int(needle)!)"
            } else if needle.count == 36 {
                clause = "u.user_id::text = '\(needle)'"
            } else {
                clause = "u.email ilike '\(needle.replacingOccurrences(of: "'", with: "''"))%'"
            }
            searchResults = try await management.executeSQL(
                """
                select u.user_id as id, u.email, u.uid
                from (
                    select a.user_id, a.uid, au.email
                    from everly_private.account_uids a
                    join auth.users au on au.id = a.user_id
                ) u
                where \(clause)
                limit 20
                """)
        } catch {
            model.report(error, context: "搜索用户")
        }
    }

    private func loadUserDetails() async {
        guard let management = model.management, let userId = selectedUserID else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let balanceTask = management.executeScalarSQL(
                "select coalesce(sum(remaining_amount - reserved_amount), 0)::bigint as balance from everly_private.credit_grants where user_id = '\(userId)'")
            async let grantsTask = management.executeSQL(
                """
                select grant_type, original_amount, remaining_amount, reserved_amount, expires_at
                from everly_private.credit_grants
                where user_id = '\(userId)' and remaining_amount > reserved_amount
                order by coalesce(expires_at, 'infinity'::timestamptz)
                """)
            async let ledgerTask = management.executeSQL(
                """
                select entry_type, amount, reference, created_at
                from everly_private.credit_ledger
                where user_id = '\(userId)'
                order by created_at desc limit 30
                """)
            async let subTask = management.executeSQL(
                """
                select s.id, p.code as plan_code, s.status, s.current_period_start, s.current_period_end,
                       s.cancel_at_period_end, s.next_credit_grant_at
                from everly_private.user_subscriptions s
                join everly_private.subscription_plans p on p.id = s.plan_id
                where s.user_id = '\(userId)' limit 1
                """)

            if let value = try await balanceTask, let number = value.intValue { balance = number }
            grants = try await grantsTask
            ledger = try await ledgerTask
            subscription = (try await subTask).first
        } catch {
            model.report(error, context: "加载用户积分信息")
        }
    }

    private func grantCredits() async {
        guard let management = model.management, let userId = selectedUserID,
              let amount = Int(grantAmount), amount > 0 else { return }
        do {
            let expiresPart = grantExpires.isEmpty
                ? "null::timestamptz"
                : SQL.literal(grantExpires) + "::timestamptz"
            let referencePart = grantReference.isEmpty
                ? "null"
                : SQL.literal(grantReference)
            let sql = "select everly_private.grant_credits('\(userId)'::uuid, \(amount), '\(grantKind)', \(expiresPart), \(referencePart), null)"
            _ = try await management.executeSQL(sql)
            actionMessage = "已发放 \(amount) 积分"
            grantReference = ""
            await loadUserDetails()
        } catch {
            model.report(error, context: "发放积分")
        }
    }

    private func deductCredits() async {
        guard let management = model.management, let userId = selectedUserID,
              let amount = Int(deductAmount), amount > 0 else { return }
        do {
            let reference = "admin_console_deduct:\(UUID().uuidString)"
            let remark = deductReference.isEmpty ? "admin console 手动扣减" : deductReference
            let sql = """
            do $$
            declare
              need bigint := \(amount);
              g record;
              deducted bigint := 0;
              take bigint;
            begin
              if need <= 0 then raise exception 'invalid_credit_amount'; end if;
              for g in
                select id, remaining_amount - reserved_amount as avail
                from everly_private.credit_grants
                where user_id = '\(userId)'::uuid
                  and coalesce(expires_at, 'infinity'::timestamptz) >= now()
                  and remaining_amount > reserved_amount
                order by coalesce(expires_at, 'infinity'::timestamptz), created_at
                for update
              loop
                exit when deducted >= need;
                take := least(g.avail, need - deducted);
                if take > 0 then
                  update everly_private.credit_grants
                  set remaining_amount = remaining_amount - take
                  where id = g.id;
                  insert into everly_private.credit_ledger
                    (user_id, grant_id, entry_type, amount, reference, metadata)
                  values
                    ('\(userId)'::uuid, g.id, 'adjustment', -take, '\(reference)',
                     jsonb_build_object('source', 'admin_console', 'remark', '\(remark.replacingOccurrences(of: "'", with: "''"))'));
                  deducted := deducted + take;
                end if;
              end loop;
              if deducted < need then
                raise exception 'insufficient_credits: only % available', deducted;
              end if;
            end $$;
            """
            _ = try await management.executeSQL(sql)
            actionMessage = "已扣减 \(amount) 积分"
            deductReference = ""
            await loadUserDetails()
        } catch {
            model.report(error, context: "扣减积分")
        }
    }

    private func simulateSubscription() async {
        guard let management = model.management, let userId = selectedUserID,
              let days = Int(simulateDays), days > 0 else { return }
        do {
            let sql = "select public.admin_simulate_subscription('\(userId)'::uuid, '\(simulateAction)', '\(simulatePlan)', \(days), null)"
            _ = try await management.executeSQL(sql)
            actionMessage = "已执行订阅操作（\(simulateAction) / \(simulatePlan) / \(days) 天）"
            await loadUserDetails()
        } catch {
            model.report(error, context: "模拟订阅")
        }
    }
}
