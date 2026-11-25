import Foundation

struct OperationsMessageDraft {
    enum Audience: String, CaseIterable, Identifiable {
        case all, users, filtered
        var id: Self { self }
        var title: String {
            switch self {
            case .all: "全体用户"
            case .users: "指定用户"
            case .filtered: "符合条件的用户"
            }
        }
    }

    enum Membership: String, CaseIterable, Identifiable {
        case any, free, paid, base, pro, ultra
        var id: Self { self }
        var title: String {
            switch self {
            case .any: "不限"
            case .free: "非会员"
            case .paid: "有效会员（所有档位）"
            case .base, .pro, .ultra: rawValue.capitalized
            }
        }
    }

    let id = UUID()
    var title = ""
    var body = ""
    var startsAt = Date.now
    var endsAt = Date.now.addingTimeInterval(86400)
    var credits = ""
    var peachCoins = ""
    var audience: Audience = .all
    var userIDs = ""
    var membership: Membership = .any
    var usesRegisteredFrom = false
    var usesRegisteredThrough = false
    var registeredFrom = Date.now
    var registeredThrough = Date.now
    var levelMin = ""
    var levelMax = ""

    private var ids: [String] { userIDs.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init) }
    private var startOfRegistration: Date? { usesRegisteredFrom ? Calendar.current.startOfDay(for: registeredFrom) : nil }
    private var endOfRegistration: Date? {
        guard usesRegisteredThrough else { return nil }
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: registeredThrough))
    }
    private var minimumLevel: Int? { Int(clean(levelMin)) }
    private var maximumLevel: Int? { Int(clean(levelMax)) }

    func isValid(_ kind: AnnouncementsAdminView.Kind) -> Bool {
        guard (1...150).contains(clean(title).count), (1...12000).contains(clean(body).count) else { return false }
        switch kind {
        case .notice: return true
        case .activity: return startsAt < endsAt && endsAt > .now
        case .mail: break
        }
        guard validAmount(credits), validAmount(peachCoins) else { return false }
        switch audience {
        case .all: return true
        case .users: return !ids.isEmpty && ids.allSatisfy { UUID(uuidString: $0) != nil }
        case .filtered:
            if let startOfRegistration, let endOfRegistration, startOfRegistration >= endOfRegistration { return false }
            if let minimumLevel, let maximumLevel, minimumLevel > maximumLevel { return false }
            return validLevel(levelMin) && validLevel(levelMax)
                && (usesRegisteredFrom || usesRegisteredThrough || membership != .any || minimumLevel != nil || maximumLevel != nil)
        }
    }

    func noticePayload(_ kind: AnnouncementsAdminView.Kind) -> [String: JSONValue] {
        var values: [String: JSONValue] = ["title": .string(clean(title)), "body": .string(clean(body)), "kind": .string(kind.rawValue)]
        if kind == .activity {
            values["starts_at"] = .string(startsAt.ISO8601Format(.iso8601(timeZone: .gmt).dateSeparator(.dash).timeSeparator(.colon).time(includingFractionalSeconds: true)))
            values["ends_at"] = .string(endsAt.ISO8601Format(.iso8601(timeZone: .gmt).dateSeparator(.dash).timeSeparator(.colon).time(includingFractionalSeconds: true)))
        }
        return values
    }

    var mailPayload: [String: JSONValue] {
        ["p_id": .string(id.uuidString), "p_title": .string(clean(title)), "p_body": .string(clean(body)),
         "p_credits": .int(Int(clean(credits)) ?? 0), "p_peach_coins": .int(Int(clean(peachCoins)) ?? 0),
         "p_audience": .string(audience.rawValue), "p_user_ids": audience == .users ? .array(ids.map(JSONValue.string)) : .null,
         "p_registered_from": audience == .filtered ? dateValue(startOfRegistration) : .null,
         "p_registered_before": audience == .filtered ? dateValue(endOfRegistration) : .null,
         "p_membership": audience == .filtered && membership != .any ? .string(membership.rawValue) : .null,
         "p_level_min": audience == .filtered ? minimumLevel.map(JSONValue.int) ?? .null : .null,
         "p_level_max": audience == .filtered ? maximumLevel.map(JSONValue.int) ?? .null : .null]
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: value) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: value)
    }

    static func publishError(_ response: ServiceRoleClient.Response) -> OpError {
        let message = (try? JSONDecoder().decode([String: JSONValue].self, from: response.data))?["message"]?.stringValue
        switch message {
        case "no_mail_recipients": return OpError("未发送邮件", "没有符合收件条件的用户。")
        case "invalid_mail_recipients": return OpError("未发送邮件", "至少一个用户 UUID 不存在或已删除。")
        case "invalid_mail_filters": return OpError("未发送邮件", "请检查注册日期、会员状态和等级范围。")
        default: return OpError("保存失败", "HTTP \(response.status)")
        }
    }

    private func dateValue(_ date: Date?) -> JSONValue { date.map { .string($0.ISO8601Format()) } ?? .null }
    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func validAmount(_ text: String) -> Bool { clean(text).isEmpty || Int(clean(text)).map { (0...1_000_000).contains($0) } == true }
    private func validLevel(_ text: String) -> Bool { clean(text).isEmpty || Int32(clean(text)).map { $0 > 0 } == true }
}
