import EverlyKit
import SwiftUI

// MARK: - Edge Functions module

struct FunctionsView: View {
    @EnvironmentObject private var model: AppModel

    @State private var functions: [ManagementClient.EdgeFunctionInfo] = []
    @State private var isLoading = false
    @State private var selectedFunction: ManagementClient.EdgeFunctionInfo?

    // Invocation
    @State private var requestBody = "{}"
    @State private var invocationResult: String?
    @State private var invocationStatus: Int?
    @State private var isInvoking = false

    // Logs
    @State private var logSource = "edge_logs"
    @State private var logHours = 24
    @State private var logLimit = 100
    @State private var logs: [ManagementClient.LogRow] = []
    @State private var isLoadingLogs = false
    @State private var logsError: String?
    @State private var selectedLog: ManagementClient.LogRow?

    private static let logSources = ["edge_logs", "api_logs", "db_logs", "auth_logs", "storage_logs"]

    var body: some View {
        HSplitView {
            functionList
                .frame(minWidth: 280, maxWidth: 380, maxHeight: .infinity)
            rightPane
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Edge Functions")
        .task { await loadFunctions() }
    }

    // MARK: Function list

    private var functionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("函数（\(functions.count)）")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await loadFunctions() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
            }
            .padding(12)

            if isLoading {
                LoadingIndicator()
            } else if functions.isEmpty {
                EmptyStateView(text: "没有部署的函数")
            } else {
                List(functions, selection: $selectedFunction) { function in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(function.slug)
                            .font(.callout.weight(.semibold))
                        HStack(spacing: 8) {
                            StatusBadge(
                                text: function.status ?? "unknown",
                                color: function.status == "ACTIVE" ? .green : .secondary)
                            if function.verifyJWT == false {
                                StatusBadge(text: "verify_jwt=off", color: .orange)
                            }
                        }
                        if let updated = function.updatedAt {
                            Text("更新于 \(Format.timestamp(updated))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .tag(function)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Right pane

    @ViewBuilder
    private var rightPane: some View {
        VStack(spacing: 16) {
            if let function = selectedFunction {
                invokeCard(function)
                logsCard
            } else {
                EmptyStateView(text: "在左侧选择一个函数")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func invokeCard(_ function: ManagementClient.EdgeFunctionInfo) -> some View {
        SectionCard(title: "调用 \(function.slug)", systemImage: "paperplane") {
            Text("以 service_role 身份调用。若函数需要用户级 JWT（如 delete-account），请在只读调用处使用对应构造的请求。")
                .font(.caption)
                .foregroundStyle(.secondary)
            EverlyTextEditor(placeholder: "请求 JSON", text: $requestBody)
                .font(.body.monospaced())
                .frame(height: 90)
            HStack {
                Button("调用") { Task { await invoke(function.slug) } }
                    .disabled(isInvoking)
                if isInvoking { ProgressView().controlSize(.small) }
                if let status = invocationStatus {
                    StatusBadge(
                        text: "HTTP \(status)",
                        color: (200..<300).contains(status) ? .green : .red)
                }
            }
            if let result = invocationResult {
                ScrollView {
                    Text(result)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 110)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var logsCard: some View {
        SectionCard(title: "平台日志", systemImage: "doc.text.magnifyingglass") {
            HStack(spacing: 10) {
                Picker("来源", selection: $logSource) {
                    ForEach(Self.logSources, id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 160)
                Picker("时间范围", selection: $logHours) {
                    Text("1 小时").tag(1)
                    Text("6 小时").tag(6)
                    Text("24 小时").tag(24)
                    Text("3 天").tag(72)
                }
                .frame(width: 110)
                Picker("条数", selection: $logLimit) {
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text("300").tag(300)
                }
                .frame(width: 80)
                Button("查询") { Task { await loadLogs() } }
                    .disabled(isLoadingLogs)
                if isLoadingLogs { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let logsError {
                Text(logsError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let log = selectedLog {
                VStack(alignment: .leading, spacing: 4) {
                    Text("选中日志详情")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(log.detail.isEmpty ? log.message : log.detail)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 100)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if isLoadingLogs {
                LoadingIndicator()
            } else if logs.isEmpty {
                EmptyStateView(text: "没有日志（点击查询刷新）")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(logs) { log in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(log.timestampText)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                Text(log.message)
                                    .font(.caption.monospaced())
                                    .lineLimit(2)
                                    .truncationMode(.tail)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                            .onTapGesture { selectedLog = log }
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 160)
            }
        }
    }

    // MARK: Actions

    private func loadFunctions() async {
        guard let management = model.management else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            functions = try await management.listFunctions()
            if selectedFunction == nil {
                selectedFunction = functions.first
            }
        } catch {
            model.report(error, context: "获取函数列表")
        }
    }

    private func invoke(_ slug: String) async {
        guard let service = model.service else { return }
        isInvoking = true
        invocationResult = nil
        invocationStatus = nil
        defer { isInvoking = false }
        do {
            guard let payload = JSONValue.parse(requestBody) else {
                throw OpError("请求体不是合法 JSON", "请检查后重试")
            }
            let result = try await service.invokeFunction(slug: slug, body: payload)
            invocationStatus = result.status
            invocationResult = result.text.isEmpty
                ? "(空响应)" : result.text
        } catch {
            invocationResult = error.localizedDescription
            invocationStatus = nil
        }
    }

    private func loadLogs() async {
        guard let management = model.management else { return }
        isLoadingLogs = true
        logsError = nil
        defer { isLoadingLogs = false }
        do {
            logs = try await management.fetchLogs(
                source: logSource, hours: logHours, limit: logLimit)
        } catch {
            logs = []
            logsError = (error as? OpError)?.errorDescription ?? error.localizedDescription
        }
    }
}
