import EverlyKit
import SwiftUI

// MARK: - Table browser (Table Editor)

/// Known tables exposed by the Everly backend. Every read goes through the
/// Management API SQL endpoint so private-schema tables work exactly like
/// public ones.
struct TableDef: Identifiable, Hashable {
    let schema: String
    let table: String
    let primaryKey: [String]
    /// Columns ordered first when rendering (others appended, discovery-safe).
    let preferredColumns: [String]

    var id: String { "\(schema).\(table)" }
    var displayName: String { "\(schema).\(table)" }
}

enum TableRegistry {
    static let all: [TableDef] = [
        TableDef(
            schema: "public", table: "profiles", primaryKey: ["id"],
            preferredColumns: ["id", "nickname", "preferred_address", "interaction_pace", "interests", "created_at", "updated_at"]),
        TableDef(
            schema: "everly_private", table: "account_uids", primaryKey: ["user_id"],
            preferredColumns: ["user_id", "uid"]),
        TableDef(
            schema: "everly_private", table: "credit_grants", primaryKey: ["id"],
            preferredColumns: ["id", "user_id", "grant_type", "original_amount", "remaining_amount", "reserved_amount", "expires_at", "source_reference", "created_at"]),
        TableDef(
            schema: "everly_private", table: "credit_reservations", primaryKey: ["id"],
            preferredColumns: ["id", "request_id", "grant_id", "reserved_amount", "created_at"]),
        TableDef(
            schema: "everly_private", table: "credit_ledger", primaryKey: ["id"],
            preferredColumns: ["id", "user_id", "grant_id", "request_id", "entry_type", "amount", "reference", "created_at"]),
        TableDef(
            schema: "everly_private", table: "ai_requests", primaryKey: ["id"],
            preferredColumns: ["id", "request_key", "user_id", "capability", "model_id", "status", "charged_credits", "error_code", "started_at", "completed_at"]),
        TableDef(
            schema: "everly_private", table: "ai_pricing", primaryKey: ["capability"],
            preferredColumns: ["capability", "credits_per_call"]),
        TableDef(
            schema: "everly_private", table: "feature_usage_daily", primaryKey: ["user_id", "usage_date", "feature"],
            preferredColumns: ["user_id", "usage_date", "feature", "use_count"]),
        TableDef(
            schema: "everly_private", table: "subscription_plans", primaryKey: ["id"],
            preferredColumns: ["id", "code", "display_name", "sort_order", "monthly_grant_credits", "active"]),
        TableDef(
            schema: "everly_private", table: "user_subscriptions", primaryKey: ["id"],
            preferredColumns: ["id", "user_id", "plan_id", "status", "current_period_start", "current_period_end", "cancel_at_period_end", "scheduled_plan_id", "next_credit_grant_at", "source"]),
        TableDef(
            schema: "everly_private", table: "subscription_events", primaryKey: ["id"],
            preferredColumns: ["id", "user_id", "event_key", "action", "created_at"]),
        TableDef(
            schema: "everly_private", table: "store_catalog", primaryKey: ["product_code", "unit"],
            preferredColumns: ["product_code", "item_kind", "unit", "price_cny", "credits", "display_order", "enabled"]),
        TableDef(
            schema: "everly_private", table: "tier_limits", primaryKey: ["plan_code"],
            preferredColumns: ["plan_code", "max_characters", "max_conversations_per_character", "large_document_parsing", "daily_autonomous_interactions"]),
    ]
}

struct TableBrowserView: View {
    @EnvironmentObject private var model: AppModel

    @State private var selectedTable: TableDef = TableRegistry.all[0]
    @State private var rows: [JSONValue] = []
    @State private var columns: [String] = []
    @State private var totalRows: Int?
    @State private var pageSize = 100
    @State private var offset = 0
    @State private var isLoading = false
    @State private var searchColumn = "user_id"
    @State private var searchText = ""
    @State private var selectedRow: JSONValue?
    @State private var editingRow: RowRef?
    @State private var deletingRow: RowRef?
    @State private var showInsert = false

    /// Identifiable wrapper so JSONValue rows can drive sheets.
    private struct RowRef: Identifiable {
        let row: JSONValue
        var id: String { "\(row.prettyJSON.hashValue)" }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if isLoading {
                LoadingIndicator()
            } else {
                rowsTable
            }
            pager
        }
        .frame(minWidth: 900)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("数据浏览")
        .sheet(item: $editingRow) { ref in
            RowEditorSheet(table: selectedTable, row: ref.row) {
                Task { await load() }
            }
        }
        .sheet(isPresented: $showInsert) {
            RowInsertSheet(table: selectedTable) {
                Task { await load() }
            }
        }
        .sheet(item: $deletingRow) { ref in
            deleteConfirm(for: ref.row)
        }
        .task(id: selectedTable.id) {
            offset = 0
            searchColumn = defaultSearchColumn
            await load()
        }
    }

    // MARK: Sub views

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("表", selection: $selectedTable) {
                ForEach(TableRegistry.all) { table in
                    Text(table.displayName).tag(table)
                }
            }
            .frame(maxWidth: 340)

            Picker("搜索列", selection: $searchColumn) {
                ForEach(columns.isEmpty ? [defaultSearchColumn] : columns, id: \.self) { column in
                    Text(column).tag(column)
                }
            }
            .frame(maxWidth: 200)
            .disabled(columns.isEmpty)

            EverlyTextField(placeholder: "模糊搜索（ilike）", text: $searchText)
                .frame(maxWidth: 220)
                .onSubmit { Task { await load() } }

            Button("搜索") { Task { await load() } }
                .disabled(searchText.isEmpty)
            Button("清除") {
                searchText = ""
                Task { await load() }
            }
            Spacer()
            Button("新增行…") { showInsert = true }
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

    private var rowsTable: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    ForEach(displayColumns, id: \.self) { column in
                        Text(column)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text("")
                }
                Divider().gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(rows.indices, id: \.self) { index in
                    GridRow {
                        ForEach(displayColumns, id: \.self) { column in
                            Text(rows[index][column]?.cellText ?? "")
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 320, alignment: .leading)
                                .help(rows[index][column]?.prettyJSON ?? "")
                        }
                        HStack(spacing: 8) {
                            Button("编辑") { editingRow = RowRef(row: rows[index]) }
                                .buttonStyle(.link)
                                .font(.caption)
                            Button("删除", role: .destructive) { deletingRow = RowRef(row: rows[index]) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(minHeight: 200)
        .overlay {
            if rows.isEmpty {
                EmptyStateView(text: "没有数据行")
            }
        }
    }

    private var pager: some View {
        HStack {
            if let total = totalRows {
                Text("共 \(total) 行")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("上一页") {
                offset = max(0, offset - pageSize)
                Task { await load() }
            }
            .disabled(offset == 0 || isLoading)
            Text("\(offset + 1) – \(offset + rows.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("下一页") {
                offset += pageSize
                Task { await load() }
            }
            .disabled(rows.count < pageSize || isLoading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Logic

    private var defaultSearchColumn: String {
        selectedTable.primaryKey.first ?? selectedTable.preferredColumns.first ?? "id"
    }

    /// Preferred columns first, then any extra columns discovered in data.
    private var displayColumns: [String] {
        var ordered = selectedTable.preferredColumns.filter { columns.contains($0) }
        for column in columns where !ordered.contains(column) {
            ordered.append(column)
        }
        return ordered
    }

    private func load() async {
        guard let management = model.management else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let qualified = SQL.qualifiedTable(schema: selectedTable.schema, table: selectedTable.table)
            var whereClauses: [String] = []
            if !searchText.isEmpty {
                let needle = SQL.literal("%\(searchText)%")
                whereClauses.append("cast(\(SQL.identifier(searchColumn)) as text) ilike \(needle)")
            }
            let wherePart = whereClauses.isEmpty ? "" : "where " + whereClauses.joined(separator: " and ")
            let orderBy = selectedTable.primaryKey.map { SQL.identifier($0) }.joined(separator: ", ")

            async let countTask = management.executeScalarSQL(
                "select count(*)::bigint from \(qualified) \(wherePart)")
            async let rowsTask = management.executeSQL(
                """
                select * from \(qualified) \(wherePart)
                order by \(orderBy)
                limit \(pageSize) offset \(offset)
                """)

            if let count = try await countTask, let number = count.intValue { totalRows = number }
            let fetched = try await rowsTask
            rows = fetched
            if let first = fetched.first, case .object(let dict) = first {
                columns = dict.keys.sorted()
            } else {
                columns = []
            }
        } catch {
            model.report(error, context: "读取表数据")
        }
    }

    private func deleteConfirm(for row: JSONValue) -> some View {
        let key = primaryKeyDescription(for: row)
        return VStack(spacing: 16) {
            Label("删除数据行", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(.red)
            Text("将从 \(selectedTable.displayName) 删除主键为 \(key) 的行。相关联的级联删除可能影响其他表的数据。")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { deletingRow = nil }
                    .keyboardShortcut(.cancelAction)
                Button("删除", role: .destructive) {
                    deletingRow = nil
                    Task { await delete(row: row) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func primaryKeyDescription(for row: JSONValue) -> String {
        selectedTable.primaryKey
            .compactMap { key in row[key]?.cellText }
            .joined(separator: ", ")
    }

    private func delete(row: JSONValue) async {
        guard let management = model.management else { return }
        do {
            let conditions = try buildKeyConditions(table: selectedTable, row: row)
            let sql = "delete from \(SQL.qualifiedTable(schema: selectedTable.schema, table: selectedTable.table)) where \(conditions)"
            _ = try await management.executeSQL(sql)
            Task { await load() }
        } catch {
            model.report(error, context: "删除行")
        }
    }
}

// MARK: - Key conditions builder

func buildKeyConditions(table: TableDef, row: JSONValue) throws -> String {
    try table.primaryKey.map { key in
        guard let value = row[key] else {
            throw OpError("删除失败", "行数据缺少主键列 \(key)")
        }
        return "\(SQL.identifier(key)) = \(SQL.expression(from: value))"
    }.joined(separator: " and ")
}

// MARK: - Row editor

struct RowEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let table: TableDef
    let row: JSONValue
    var onSaved: () -> Void

    @State private var fields: [EditableField] = []
    @State private var errorMessage: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑行 · \(table.displayName)")
                .font(.title3.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach($fields) { $field in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(field.name)
                                    .font(.callout.weight(field.isPrimaryKey ? .bold : .regular))
                                    .foregroundStyle(field.isPrimaryKey ? .secondary : .primary)
                                if field.isPrimaryKey {
                                    StatusBadge(text: "主键", color: .gray)
                                }
                                Spacer()
                            }
                            if isLargeValue(field.original) {
                                TextEditor(text: $field.text)
                                    .font(.caption.monospaced())
                                    .frame(height: 110)
                                    .border(Color.secondary.opacity(0.3))
                            } else {
                                EverlyTextField(placeholder: "值", text: $field.text)
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
            .padding([.horizontal, .bottom])
        }
        .padding(.top, 20)
        .frame(width: 620, height: 620)
        .onAppear { buildFields() }
    }

    private func buildFields() {
        guard case .object(let dict) = row else { return }
        fields = dict.keys.sorted().map { key in
            let value = dict[key] ?? .null
            return EditableField(
                name: key,
                original: value,
                text: value.cellText,
                isPrimaryKey: table.primaryKey.contains(key))
        }
    }

    private func isLargeValue(_ value: JSONValue) -> Bool {
        switch value {
        case .array, .object: return true
        case .string(let text): return text.count > 60
        default: return false
        }
    }

    private func save() {
        guard let management = model.management else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let assignments = try fields
                    .filter { !$0.isPrimaryKey }
                    .map { field in
                        "\(SQL.identifier(field.name)) = \(SQL.expression(from: field.currentValue()))"
                    }
                guard !assignments.isEmpty else {
                    throw OpError("没有可更新的列", "该表只有主键列")
                }
                let conditions = try buildKeyConditions(table: table, row: row)
                let sql = """
                update \(SQL.qualifiedTable(schema: table.schema, table: table.table))
                set \(assignments.joined(separator: ", "))
                where \(conditions)
                """
                _ = try await management.executeSQL(sql)
                dismiss()
                onSaved()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

// MARK: - Row insert

struct RowInsertSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let table: TableDef
    var onSaved: () -> Void

    @State private var sql = ""
    @State private var errorMessage: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新增行 · \(table.displayName)")
                .font(.title3.bold())
            Text("按需编辑下面的 INSERT 语句（可移除使用默认值的列）：")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $sql)
                .font(.body.monospaced())
                .border(Color.secondary.opacity(0.3))
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("执行") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
        }
        .padding(20)
        .frame(width: 640, height: 460)
        .onAppear { buildDefaultSQL() }
    }

    private func buildDefaultSQL() {
        let qualified = SQL.qualifiedTable(schema: table.schema, table: table.table)
        let columns = table.preferredColumns.filter { !table.primaryKey.contains($0) }
        let values = columns.map { _ in "?" }.joined(separator: ", ")
        sql = "insert into \(qualified) (\(columns.map(SQL.identifier).joined(separator: ", ")))\nvalues (\(values));"
    }

    private func save() {
        guard let management = model.management else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                _ = try await management.executeSQL(sql)
                dismiss()
                onSaved()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}
