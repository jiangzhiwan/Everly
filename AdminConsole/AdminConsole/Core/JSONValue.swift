import Foundation

// MARK: - JSON value

/// Arbitrary JSON value used everywhere the console talks to Supabase:
/// table rows, auth payloads, log entries and raw config blobs.
indirect enum JSONValue: Codable, Hashable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: Decodable

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.typeMismatch(
                JSONValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported JSON payload"))
        }
    }

    // MARK: Encodable

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    // MARK: Accessors

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var isEmptyArray: Bool {
        if case .array(let items) = self { return items.isEmpty }
        return false
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let items) = self { return items.indices.contains(index) ? items[index] : nil }
        return nil
    }

    /// Compact single-line rendering for table cells.
    var cellText: String {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            let data = (try? JSONEncoder().encode(self)) ?? Data()
            return String(data: data, encoding: .utf8) ?? "?"
        }
    }

    /// Pretty-printed multi-line rendering for editors.
    var prettyJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return "?" }
        return String(data: data, encoding: .utf8) ?? "?"
    }

    /// Parse arbitrary text back into a JSONValue (used by editors).
    static func parse(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return value
    }
}

// MARK: - Errors

/// Error surfaced by any remote call. Keeps HTTP status + response body so
/// operators always see what Supabase actually answered.
struct OpError: LocalizedError, Equatable {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String = "") {
        self.title = title
        self.detail = detail
    }

    static func http(status: Int, body: String, context: String) -> OpError {
        OpError("\(context) 失败 (HTTP \(status))", body.isEmpty ? "无响应内容" : body)
    }

    var errorDescription: String? {
        if detail.isEmpty { return title }
        return "\(title)：\(detail)"
    }
}

// MARK: - SQL helpers

enum SQL {
    /// Quote a string literal for embedding in SQL (doubles single quotes).
    static func literal(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Quote an identifier with double quotes.
    static func identifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Render an edited table cell back to a SQL expression, choosing the
    /// literal shape from the value's original JSON type.
    static func expression(from value: JSONValue) -> String {
        switch value {
        case .null:
            return "NULL"
        case .bool(let flag):
            return flag ? "TRUE" : "FALSE"
        case .int(let number):
            return String(number)
        case .double(let number):
            return String(number)
        case .string(let text):
            return literal(text)
        case .array, .object:
            return "\(literal(value.cellText))::jsonb"
        }
    }

    /// Fully-qualified table reference, e.g. "everly_private"."credit_ledger".
    static func qualifiedTable(schema: String, table: String) -> String {
        identifier(schema) + "." + identifier(table)
    }
}

// MARK: - Formatting

enum Format {
    static func timestamp(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "—" }
        // Supabase timestamps are ISO-8601; trim to a readable local form.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: raw) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return raw
    }

    static func bytes(_ count: Int?) -> String {
        guard let count else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(count))
    }
}
