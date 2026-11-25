import EverlyKit
import SwiftUI

struct AnnouncementsAdminView: View {
    @EnvironmentObject private var model: AppModel
    @State private var records: [Record] = []
    @State private var selected: UUID?
    @State private var kind: Kind = .notice
    @State private var draft = OperationsMessageDraft()
    @State private var busy = false
    @State private var confirmsPublish = false
    @State private var feedback: String?

    enum Kind: String, CaseIterable, Identifiable {
        case notice, mail, activity
        var id: Self { self }
        var title: String {
            switch self {
            case .notice: "普通公告"
            case .mail: "站内邮件"
            case .activity: "活动公告"
            }
        }
        var icon: String {
            switch self {
            case .notice: "megaphone"
            case .mail: "envelope"
            case .activity: "sparkles"
            }
        }
    }

    private struct Record: Decodable, Identifiable {
        let id: UUID
        let title: String
        let body: String
        let kind: String
        let publishedAt: String?
        let startsAt: String?
        let endsAt: String?
        let credits: Int
        let peachCoins: Int

        enum CodingKeys: String, CodingKey {
            case id, title, body, kind
            case publishedAt = "published_at", startsAt = "starts_at", endsAt = "ends_at"
            case credits = "reward_credits", peachCoins = "reward_peach_coins"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AdminPageHeading("邮件与公告", symbol: "envelope.badge")
            HStack {
                Picker("发布类型", selection: $kind) {
                    ForEach(Kind.allCases) { item in Text(item.title).tag(item) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 430)
                Spacer()
                EverlyButton(role: .quiet, action: { Task { await refresh() } }) {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            HSplitView {
                history.frame(minWidth: 210, idealWidth: 250)
                ScrollView { editor }
                    .frame(minWidth: 470)
            }
        }
        .padding(20)
        .disabled(busy)
        .overlay(alignment: .bottomTrailing) {
            if busy { ProgressView().controlSize(.small).padding(24) }
        }
        .onChange(of: kind) { _, _ in edit(nil) }
        .onChange(of: selected) { _, id in
            if let id, let record = records.first(where: { $0.id == id }) { edit(record) }
        }
        .task { await refresh() }
        .confirmationDialog("发布\(kind.title)？", isPresented: $confirmsPublish, titleVisibility: .visible) {
            Button("确认发布") { Task { await save(publish: true) } }
            Button("取消", role: .cancel) {}
        } message: {
            if kind == .mail {
                Text("发送给\(draft.audience.title)。名单在发送时确定，奖励由收件人手动领取。")
            } else if kind == .activity {
                Text("公告会在有效期内于 App 冷启动时展示。")
            }
        }
    }

    private var current: Record? { records.first { $0.id == selected } }
    private var isSentMail: Bool { kind == .mail && current != nil }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            EverlyButton(role: .normal, action: { edit(nil) }) {
                Label("新建\(kind.title)", systemImage: "plus")
            }
            List(records.filter { $0.kind == kind.rawValue }, selection: $selected) { record in
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title).font(.callout.weight(.medium)).lineLimit(2)
                    StatusBadge(text: status(record), color: EverlyKitTheme.thread)
                }
                .padding(.vertical, 4)
                .tag(record.id)
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if !records.contains(where: { $0.kind == kind.rawValue }) {
                    Text("暂无记录").foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
        }
        .padding(12)
        .adminPaper(radius: 15)
        .padding(.trailing, 8)
    }

    private var editor: some View {
        SectionCard(title: current == nil ? "撰写\(kind.title)" : kind.title, systemImage: kind.icon) {
            EverlyTextField("标题", placeholder: "输入标题", text: $draft.title)
                .disabled(isSentMail)
            EverlyTextEditor(placeholder: "输入正文", text: $draft.body, minHeight: 175)
                .disabled(isSentMail)
            if kind == .activity {
                DatePicker("开始时间", selection: $draft.startsAt)
                DatePicker("结束时间", selection: $draft.endsAt)
                Text("时间使用此 Mac 的时区").font(.caption).foregroundStyle(.secondary)
            } else if kind == .mail {
                HStack {
                    EverlyTextField("附带积分", placeholder: "0", text: $draft.credits)
                    EverlyTextField("附带桃心币", placeholder: "0", text: $draft.peachCoins)
                }
                .disabled(isSentMail)
                if !isSentMail { audienceFields }
            }
            EverlyStitchedRule(ornament: true)
            HStack {
                if kind != .mail {
                    EverlyButton(action: { Task { await save(publish: nil) } }) { Text("保存") }
                        .disabled(!draft.isValid(kind))
                }
                if !isSentMail {
                    EverlyButton(role: .prominent, action: { confirmsPublish = true }) { Text("发布") }
                        .disabled(!draft.isValid(kind) || current?.publishedAt != nil)
                }
                if kind != .mail, current?.publishedAt != nil {
                    EverlyButton(role: .quiet, action: { Task { await save(publish: false) } }) { Text("撤下") }
                }
                Spacer()
                if let feedback { StatusBadge(text: feedback, color: EverlyKitTheme.thread) }
            }
        }
        .padding(.leading, 8)
    }

    private var audienceFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("收件范围", selection: $draft.audience) {
                ForEach(OperationsMessageDraft.Audience.allCases) { item in Text(item.title).tag(item) }
            }
            if draft.audience == .users {
                EverlyTextEditor(placeholder: "输入用户 UUID，用逗号或换行分隔", text: $draft.userIDs)
                Text("用户 UUID 可从「用户管理」复制。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if draft.audience == .filtered {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("限定注册起始日期", isOn: $draft.usesRegisteredFrom)
                    if draft.usesRegisteredFrom {
                        DatePicker("最早注册日期（含当天）", selection: $draft.registeredFrom, displayedComponents: .date)
                    }
                    Toggle("限定注册截止日期", isOn: $draft.usesRegisteredThrough)
                    if draft.usesRegisteredThrough {
                        DatePicker("最晚注册日期（含当天）", selection: $draft.registeredThrough, displayedComponents: .date)
                    }
                    Picker("会员状态", selection: $draft.membership) {
                        ForEach(OperationsMessageDraft.Membership.allCases) { item in Text(item.title).tag(item) }
                    }
                    HStack {
                        EverlyTextField("最低等级", placeholder: "不限", text: $draft.levelMin)
                        EverlyTextField("最高等级", placeholder: "不限", text: $draft.levelMax)
                    }
                    Text("选择至少一项条件。多项条件需同时满足，注册日期使用此 Mac 的时区。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func status(_ record: Record) -> String {
        guard record.publishedAt != nil else { return "未发布" }
        if kind == .mail { return "已发送" }
        if let end = OperationsMessageDraft.date(record.endsAt), end <= .now { return "已结束" }
        if let start = OperationsMessageDraft.date(record.startsAt), start > .now { return "待开始" }
        return "已发布"
    }

    private func edit(_ record: Record?) {
        if selected != record?.id { selected = record?.id }
        draft = OperationsMessageDraft()
        draft.title = record?.title ?? ""
        draft.body = record?.body ?? ""
        draft.credits = record.map { String($0.credits) } ?? ""
        draft.peachCoins = record.map { String($0.peachCoins) } ?? ""
        if let start = OperationsMessageDraft.date(record?.startsAt) { draft.startsAt = start }
        if let end = OperationsMessageDraft.date(record?.endsAt) { draft.endsAt = end }
        feedback = nil
    }

    private func refresh() async {
        guard !busy, let service = model.service else { return }
        busy = true
        defer { busy = false }
        do { records = try await list(service) }
        catch { model.report(error, context: "读取邮件与公告失败") }
    }

    private func list(_ service: ServiceRoleClient) async throws -> [Record] {
        let response = try await service.request("GET", path: "rest/v1/everly_announcements", query: [
            .init(name: "select", value: "id,title,body,published_at,kind,starts_at,ends_at,reward_credits,reward_peach_coins"),
            .init(name: "order", value: "created_at.desc,id.asc")
        ])
        guard response.ok else { throw OpError("读取邮件与公告失败", "HTTP \(response.status)") }
        return try JSONDecoder().decode([Record].self, from: response.data)
    }

    private func save(publish: Bool?) async {
        guard !busy, let service = model.service else { return }
        guard publish == false || draft.isValid(kind) else { return }
        busy = true
        defer { busy = false }
        let id = selected ?? draft.id
        do {
            let result: ServiceRoleClient.Response
            var deliveryCount: Int?
            if kind == .mail {
                guard publish == true, !isSentMail else { return }
                result = try await service.request("POST", path: "rest/v1/rpc/admin_publish_operations_mail",
                    body: try JSONEncoder().encode(draft.mailPayload))
                if result.ok { deliveryCount = try JSONDecoder().decode(Int.self, from: result.data) }
            } else {
                var payload = publish == false ? [:] : draft.noticePayload(kind)
                if selected == nil { payload["id"] = .string(id.uuidString) }
                if let publish { payload["published_at"] = publish ? .string(Date.now.ISO8601Format()) : .null }
                result = try await service.request(
                    selected == nil ? "POST" : "PATCH", path: "rest/v1/everly_announcements",
                    query: selected == nil ? [] : [.init(name: "id", value: "eq.\(id.uuidString)")],
                    body: try JSONEncoder().encode(payload))
            }
            guard result.ok else { throw OperationsMessageDraft.publishError(result) }
            do {
                records = try await list(service)
                edit(records.first { $0.id == id })
            } catch {
                model.report(error, context: "已保存，但列表刷新失败")
            }
            feedback = deliveryCount.map { "已发送给 \($0) 位用户" } ?? (publish == false ? "已撤下" : "已保存")
        } catch { model.report(error, context: "保存邮件与公告失败") }
    }
}
