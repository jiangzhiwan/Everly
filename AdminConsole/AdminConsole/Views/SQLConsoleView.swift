import EverlyKit
import SwiftUI

// MARK: - SQL console

struct SQLConsoleView: View {
    @EnvironmentObject private var model: AppModel

    @State private var sqlText = ""
    @State private var fullPermission = false
    @State private var confirmFullPermission = false
    @State private var rows: [JSONValue] = []
    @State private var lastError: OpError?
    @State private var lastRunSummary: String?
    @State private var isRunning = false
    @State private var history: [HistoryEntry] = []

    struct HistoryEntry: Identifiable {
        let id = UUID()
        let sql: String
        let summary: String
        let failed: Bool
        let at: Date
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            Divider()
            HSplitView {
                editorPane
                    .frame(minWidth: 420, maxWidth: 620, maxHeight: .infinity)
                resultPane
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("SQL 控制台")
        .sheet(isPresented: $confirmFullPermission) {
            fullPermissionConfirm
        }
    }

    // MARK: Mode bar

    private var modeBar: some View {
        HStack(spacing: 14) {
            Picker("模式", selection: Binding(
                get: { fullPermission },
                set: { newValue in
                    if newValue && !fullPermission {
                        confirmFullPermission = true
                    } else if !newValue {
                        fullPermission = false
                    }
                })) {
                Text("只读模式").tag(false)
                Text("全权限模式").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 240)

            StatusBadge(
                text: fullPermission ? "⚠️ 可执行任意 SQL" : "仅允许 SELECT / EXPLAIN",
                color: fullPermission ? .red : .green)

            Spacer()

            if let summary = lastRunSummary {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("清空") {
                sqlText = ""
                rows = []
                lastError = nil
                lastRunSummary = nil
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var fullPermissionConfirm: some View {
        VStack(spacing: 16) {
            Label("切换到全权限模式", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(.red)
            Text("全权限模式下可执行任意 SQL，包括 UPDATE / DELETE / DROP 等不可逆操作。请确认你了解即将执行的语句的影响范围。")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { confirmFullPermission = false }
                    .keyboardShortcut(.cancelAction)
                Button("启用全权限", role: .destructive) {
                    fullPermission = true
                    confirmFullPermission = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    // MARK: Editor pane

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlyTextEditor(placeholder: "SQL", text: $sqlText)
                .font(.body.monospaced())
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottomLeading) {
                    if hasHighlightedRisk {
                        Label("该语句包含写操作 / 高危关键字", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(8)
                    }
                }

            HStack {
                Button {
                    Task { await run() }
                } label: {
                    Label(isRunning ? "执行中…" : "执行", systemImage: "play.fill")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isRunning || sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Menu("模板") {
                    ForEach(Templates.all) { template in
                        Button(template.name) { sqlText = template.sql }
                    }
                }

                Spacer()

                if !history.isEmpty {
                    Menu("历史（最近 \(min(history.count, 10))）") {
                        ForEach(history.prefix(10)) { entry in
                            Button(entry.summary) { sqlText = entry.sql }
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    // MARK: Result pane

    private var resultPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = lastError {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error.title, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .font(.headline)
                        Text(error.detail)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                JSONRowsTable(rows: rows)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Logic

    private var hasHighlightedRisk: Bool {
        Self.findWriteKeyword(in: sqlText) != nil
    }

    /// Strips line/block comments and string literals, then returns the first
    /// write-statement keyword found (or nil for pure reads).
    private static func findWriteKeyword(in text: String) -> String? {
        var cleaned = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var inLineComment = false
        var inBlockComment = false

        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)

            if inLineComment {
                if character == "\n" { inLineComment = false; cleaned.append("\n") }
            } else if inBlockComment {
                if character == "*" && next < text.endIndex && text[next] == "/" {
                    inBlockComment = false
                    index = text.index(after: next)
                    continue
                }
            } else if !inSingleQuote && character == "-" && next < text.endIndex && text[next] == "-" {
                inLineComment = true
            } else if !inBlockComment && character == "/" && next < text.endIndex && text[next] == "*" {
                inBlockComment = true
            } else if !inSingleQuote && !inDoubleQuote && character == "'" {
                inSingleQuote = true
            } else if !inSingleQuote && !inDoubleQuote && character == "\"" {
                inDoubleQuote = true
            } else if inSingleQuote && character == "'" {
                inSingleQuote = false
            } else if inDoubleQuote && character == "\"" {
                inDoubleQuote = false
            } else if !inSingleQuote && !inDoubleQuote {
                cleaned.append(character)
            }
            index = next
        }

        guard let regex = try? NSRegularExpression(
            pattern: "\\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|copy|vacuum|reindex|refresh|call|do|lock)\\b",
            options: [.caseInsensitive])
        else { return nil }

        let range = NSRange(cleaned.startIndex..., in: cleaned)
        let matches = regex.matches(in: cleaned, range: range)
        guard let first = matches.first, let matchRange = Range(first.range, in: cleaned) else { return nil }
        return String(cleaned[matchRange]).lowercased()
    }

    private func run() async {
        guard let management = model.management else { return }
        let statement = sqlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !statement.isEmpty else { return }

        let hasWrite = Self.findWriteKeyword(in: statement) != nil
        if hasWrite && !fullPermission {
            lastError = OpError(
                "只读模式已拦截",
                "该语句包含写操作关键字。请切换到全权限模式后重试（工具栏右侧）。")
            return
        }

        isRunning = true
        lastError = nil
        defer { isRunning = false }
        do {
            let result = try await management.executeSQL(statement)
            rows = result
            let summary = result.isEmpty ? "执行成功，无结果集" : "返回 \(result.count) 行"
            lastRunSummary = summary
            history.insert(HistoryEntry(sql: statement, summary: summary, failed: false, at: Date()), at: 0)
            if history.count > 50 { history.removeLast(history.count - 50) }
        } catch {
            lastError = error as? OpError ?? OpError("执行失败", error.localizedDescription)
            lastRunSummary = "执行失败"
            history.insert(HistoryEntry(sql: statement, summary: "执行失败", failed: true, at: Date()), at: 0)
        }
    }

    // MARK: Templates

    enum Templates {
        struct Template: Identifiable {
            let name: String
            let sql: String
            var id: String { name }
        }

        static let all: [Template] = [
            Template(
                name: "用户总数",
                sql: "select count(*) as total_users from auth.users;"),
            Template(
                name: "最近注册的用户",
                sql: "select id, email, created_at, last_sign_in_at from auth.users order by created_at desc limit 20;"),
            Template(
                name: "订阅分布",
                sql: """
                select p.display_name, count(*) as users
                from everly_private.user_subscriptions s
                join everly_private.subscription_plans p on p.id = s.plan_id
                group by p.display_name order by users desc;
                """),
            Template(
                name: "30 天积分消耗",
                sql: """
                select date_trunc('day', created_at) as day, sum(-amount) as consumed
                from everly_private.credit_ledger
                where entry_type = 'deduct' and created_at > now() - interval '30 days'
                group by 1 order by 1;
                """),
            Template(
                name: "AI 请求按状态统计（7 天）",
                sql: """
                select status, count(*) as requests, sum(charged_credits) as charged
                from everly_private.ai_requests
                where started_at > now() - interval '7 days'
                group by status;
                """),
            Template(
                name: "用户订阅状态（模板，改 uid 后执行）",
                sql: """
                update everly_private.user_subscriptions
                set status = 'active', updated_at = now()
                where user_id = '<UUID>';
                """),
            Template(
                name: "延长订阅周期（模板）",
                sql: """
                update everly_private.user_subscriptions
                set current_period_end = current_period_end + interval '30 days',
                    next_credit_grant_at = now() + interval '30 days',
                    updated_at = now()
                where user_id = '<UUID>';
                """),
            Template(
                name: "修改 AI 定价（模板）",
                sql: """
                update everly_private.ai_pricing
                set credits_per_call = 2
                where capability = 'chat';
                """),
        ]
    }
}
