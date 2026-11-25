import EverlyKit
import SwiftUI

// MARK: - Section card

/// Paper-backed container shared by the operations pages.
struct SectionCard<Content: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage ?? "square.grid.2x2")
                .font(.system(.headline, design: .serif).weight(.semibold))
                .foregroundStyle(EverlyKitTheme.thread)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .adminPaper()
    }
}

// MARK: - Stat card

struct StatCard: View {
    let title: String
    let value: String
    var detail: String = ""
    var symbol: String = "number"

    var body: some View {
        SectionCard(title: title, systemImage: symbol) {
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Badge

struct StatusBadge: View {
    let text: String
    var color: Color = EverlyKitTheme.thread

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

extension StatusBadge {
    init(user: ServiceRoleClient.AdminUser) {
        if user.isBanned {
            self.init(text: "已封禁", color: .red)
        } else if user.isAnonymous == true {
            self.init(text: "匿名", color: .orange)
        } else if user.isEmailConfirmed {
            self.init(text: "已确认", color: .green)
        } else {
            self.init(text: "未确认", color: .orange)
        }
    }
}

// MARK: - Copyable row

struct CopyableRow: View {
    let label: String
    let value: String

    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
            Button(copied ? "已复制" : "复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            }
            .buttonStyle(.link)
            .font(.caption)
        }
    }
}

// MARK: - Typed confirmation sheet

/// Require the operator to type an exact confirmation string before running
/// an irreversible operation (e.g. deleting an account).
struct TypedConfirmSheet: View {
    let title: String
    let message: String
    let requiredText: String
    let confirmLabel: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            EverlyTextField(placeholder: "输入 \(requiredText) 以确认", text: $input)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel, role: .destructive) { onConfirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(input != requiredText)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background { AdminCanvas() }
    }
}

// MARK: - Async state view

struct LoadingIndicator: View {
    var text: String = "加载中…"
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(24)
    }
}

struct EmptyStateView: View {
    let text: String
    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(24)
    }
}

// MARK: - JSON result table

/// Renders generic SQL result rows as a grid with dynamic columns.
struct JSONRowsTable: View {
    let rows: [JSONValue]
    @State private var selectedRowIndex: Int?

    private var columns: [String] {
        var ordered: [String] = []
        for row in rows {
            if case .object(let dict) = row {
                for key in dict.keys where !ordered.contains(key) {
                    ordered.append(key)
                }
            }
        }
        return ordered
    }

    var body: some View {
        if rows.isEmpty {
            EmptyStateView(text: "没有结果")
        } else {
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        ForEach(columns, id: \.self) { column in
                            Text(column)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary)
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
                                    .help(rows[index][column]?.cellText ?? "")
                            }
                        }
                        .background(
                            selectedRowIndex == index
                                ? Color.accentColor.opacity(0.15)
                                : Color.clear
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { selectedRowIndex = index }
                    }
                }
                .padding(12)
            }
            .frame(minHeight: 120)
        }
    }
}

// MARK: - Field values for editors

/// A single editable cell in the row editor, preserving how the value will be
/// written back to SQL.
struct EditableField: Identifiable {
    let id = UUID()
    let name: String
    let original: JSONValue
    var text: String
    var isPrimaryKey: Bool

    /// Rebuild a JSONValue from the edited text using the original type as hint.
    func currentValue() -> JSONValue {
        switch original {
        case .null:
            return text == "null" ? .null : .string(text)
        case .bool:
            if text == "true" { return .bool(true) }
            if text == "false" { return .bool(false) }
            return .string(text)
        case .int, .double:
            if let number = Int(text) { return .int(number) }
            if let number = Double(text) { return .double(number) }
            return .string(text)
        case .array, .object:
            return JSONValue.parse(text) ?? .string(text)
        case .string:
            return .string(text)
        }
    }
}
