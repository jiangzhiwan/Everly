import SwiftUI
import Charts

// MARK: - Dashboard

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel

    @State private var totalUsers: Int?
    @State private var newUsers7d: Int?
    @State private var activeSubscriptions: Int?
    @State private var creditsConsumed30d: Int?
    @State private var planDistribution: [(plan: String, count: Int)] = []
    @State private var dailySignups: [(day: String, count: Int)] = []
    @State private var dailyAIRequests: [(day: String, count: Int)] = []
    @State private var aiStatusBreakdown: [(status: String, count: Int, charged: Int)] = []
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isLoading {
                    LoadingIndicator(text: "加载运营数据…")
                } else {
                    statRow
                    HStack(alignment: .top, spacing: 16) {
                        signupChart
                        aiChart
                    }
                    HStack(alignment: .top, spacing: 16) {
                        planCard
                        aiStatusCard
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle("统计看板")
        .task { await load() }
        .refreshable { await load() }
    }

    private var statRow: some View {
        HStack(spacing: 16) {
            StatCard(
                title: "用户总数", value: totalUsers.map(String.init) ?? "—",
                detail: "7 日新增 \(newUsers7d ?? 0)", symbol: "person.2")
            StatCard(
                title: "活跃订阅", value: activeSubscriptions.map(String.init) ?? "—",
                detail: "status = active / trialing", symbol: "checkmark.seal")
            StatCard(
                title: "30 天积分消耗", value: creditsConsumed30d.map(String.init) ?? "—",
                detail: "credit_ledger deduct 合计", symbol: "creditcard")
            Spacer()
        }
    }

    private var signupChart: some View {
        SectionCard(title: "近 14 天每日新增用户", systemImage: "chart.bar") {
            if dailySignups.isEmpty {
                EmptyStateView(text: "暂无数据")
            } else {
                Chart(dailySignups, id: \.day) { item in
                    BarMark(
                        x: .value("日期", item.day),
                        y: .value("人数", item.count)
                    )
                    .foregroundStyle(.tint)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic) { _ in
                        AxisValueLabel(format: Date.FormatStyle().month(.defaultDigits).day())
                    }
                }
                .frame(height: 180)
            }
        }
    }

    private var aiChart: some View {
        SectionCard(title: "近 14 天每日 AI 请求数", systemImage: "waveform.path") {
            if dailyAIRequests.isEmpty {
                EmptyStateView(text: "暂无数据")
            } else {
                Chart(dailyAIRequests, id: \.day) { item in
                    BarMark(
                        x: .value("日期", item.day),
                        y: .value("请求", item.count)
                    )
                    .foregroundStyle(Color.orange)
                }
                .frame(height: 180)
            }
        }
    }

    private var planCard: some View {
        SectionCard(title: "订阅计划分布", systemImage: "square.stack.3d.up") {
            if planDistribution.isEmpty {
                EmptyStateView(text: "暂无订阅")
            } else {
                ForEach(planDistribution, id: \.plan) { item in
                    HStack {
                        Text(item.plan)
                        Spacer()
                        Text("\(item.count)")
                            .monospacedDigit()
                            .font(.callout.weight(.semibold))
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var aiStatusCard: some View {
        SectionCard(title: "AI 请求状态（7 天）", systemImage: "tray.full") {
            if aiStatusBreakdown.isEmpty {
                EmptyStateView(text: "暂无请求")
            } else {
                ForEach(aiStatusBreakdown, id: \.status) { item in
                    HStack {
                        StatusBadge(
                            text: item.status,
                            color: item.status == "succeeded" ? .green
                                : (item.status == "failed" ? .red : .secondary))
                        Spacer()
                        Text("\(item.count) 次 / \(item.charged) 积分")
                            .font(.callout.monospacedDigit())
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: Data

    private func load() async {
        guard let management = model.management else {
            isLoading = false
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            async let totalTask = management.executeScalarSQL(
                "select count(*)::bigint from auth.users")
            async let newTask = management.executeScalarSQL(
                "select count(*)::bigint from auth.users where created_at > now() - interval '7 days'")
            async let activeSubTask = management.executeScalarSQL(
                "select count(*)::bigint from everly_private.user_subscriptions where status in ('active', 'trialing')")
            async let consumedTask = management.executeScalarSQL(
                "select coalesce(sum(-amount), 0)::bigint from everly_private.credit_ledger where entry_type = 'deduct' and created_at > now() - interval '30 days'")
            async let planTask = management.executeSQL(
                """
                select coalesce(p.code, '(无订阅)') as plan, count(*)::bigint as users
                from auth.users u
                left join everly_private.user_subscriptions s on s.user_id = u.id
                left join everly_private.subscription_plans p on p.id = s.plan_id
                group by 1 order by 2 desc
                """)
            async let signupsTask = management.executeSQL(
                """
                select to_char(date_trunc('day', created_at), 'YYYY-MM-DD') as day, count(*)::bigint as count
                from auth.users
                where created_at > now() - interval '14 days'
                group by 1 order by 1
                """)
            async let aiDailyTask = management.executeSQL(
                """
                select to_char(date_trunc('day', started_at), 'YYYY-MM-DD') as day, count(*)::bigint as count
                from everly_private.ai_requests
                where started_at > now() - interval '14 days'
                group by 1 order by 1
                """)
            async let aiStatusTask = management.executeSQL(
                """
                select status, count(*)::bigint as requests, coalesce(sum(charged_credits), 0)::bigint as charged
                from everly_private.ai_requests
                where started_at > now() - interval '7 days'
                group by status
                """)

            totalUsers = (try await totalTask)?.intValue ?? 0
            newUsers7d = (try await newTask)?.intValue ?? 0
            activeSubscriptions = (try await activeSubTask)?.intValue ?? 0
            creditsConsumed30d = (try await consumedTask)?.intValue ?? 0

            planDistribution = try await planTask.map { row in
                (plan: row["plan"]?.stringValue ?? "?", count: row["users"]?.intValue ?? 0)
            }
            dailySignups = try await signupsTask.map { row in
                (day: row["day"]?.stringValue ?? "", count: row["count"]?.intValue ?? 0)
            }
            dailyAIRequests = try await aiDailyTask.map { row in
                (day: row["day"]?.stringValue ?? "", count: row["count"]?.intValue ?? 0)
            }
            aiStatusBreakdown = try await aiStatusTask.map { row in
                (
                    status: row["status"]?.stringValue ?? "?",
                    count: row["requests"]?.intValue ?? 0,
                    charged: row["charged"]?.intValue ?? 0
                )
            }
        } catch {
            model.report(error, context: "加载运营数据")
        }
        isLoading = false
    }
}
