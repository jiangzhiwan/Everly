import EverlyKit
import SwiftUI

// MARK: - Auth global config module

struct AuthConfigView: View {
    @EnvironmentObject private var model: AppModel

    @State private var config: JSONValue?
    @State private var isLoading = false

    // Friendly fields
    @State private var disableSignup: Bool = false
    @State private var mailerAutoconfirm: Bool = false
    @State private var smtpMaxFrequency: Int = 60
    @State private var otpExpiry: Int = 600
    @State private var maxEmailLimit: Int = 30

    // Raw JSON patch editor
    @State private var rawPatch = ""
    @State private var errorMessage: String?
    @State private var successMessage: String?

    var body: some View {
        Form {
            if isLoading {
                LoadingIndicator(text: "读取 Auth 配置…")
            } else if let config {
                friendlySection(config)
                Divider()
                rawPatchSection(config)
            } else {
                VStack(spacing: 10) {
                    EmptyStateView(text: "尚未读取配置")
                    Button("读取配置") { Task { await load() } }
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            if let successMessage {
                Label(successMessage, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .formStyle(.grouped)
        .padding()
        .navigationTitle("Auth 全局配置")
        .task { await load() }
    }

    // MARK: Friendly section

    @ViewBuilder
    private func friendlySection(_ config: JSONValue) -> some View {
        SectionCard(title: "常用设置", systemImage: "gearshape.2") {
            HStack(spacing: 12) {
                Button("读取最新") { Task { await load() } }
                Spacer()
            }
            HStack(spacing: 24) {
                Toggle("禁止新注册（disable_signup）", isOn: $disableSignup)
                Toggle("邮件自动确认（mailer_autoconfirm）", isOn: $mailerAutoconfirm)
            }
            HStack(spacing: 24) {
                Stepper("SMTP 发送最小间隔：\(smtpMaxFrequency) 秒", value: $smtpMaxFrequency, in: 1...3600, step: 10)
                Stepper("OTP 有效期：\(otpExpiry) 秒", value: $otpExpiry, in: 60...86400, step: 60)
                Stepper("邮件速率上限：\(maxEmailLimit) / 小时", value: $maxEmailLimit, in: 1...10000, step: 5)
            }
            Button("应用以上修改（PATCH）") { Task { await applyFriendlyPatch() } }
                .disabled(isLoading)
            Text("未列出的字段保持原值。完整字段请使用下方原始 JSON 补丁。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { hydrateFields(from: config) }
    }

    private func hydrateFields(from config: JSONValue) {
        disableSignup = config["disable_signup"]?.boolValue ?? false
        mailerAutoconfirm = config["mailer_autoconfirm"]?.boolValue ?? false
        smtpMaxFrequency = config["smtp_max_frequency"]?.intValue ?? 60
        otpExpiry = config["mails"]?["otp_exp"]?.intValue
            ?? config["otp_expiry"]?.intValue ?? 600
        if case .object(let rateLimits) = config["rate_limits"] ?? .object([:]) {
            maxEmailLimit = rateLimits["email"]?["per_hour"]?.intValue ?? 30
        }
    }

    private func applyFriendlyPatch() async {
        var fields: [String: JSONValue] = [
            "disable_signup": .bool(disableSignup),
            "mailer_autoconfirm": .bool(mailerAutoconfirm),
            "smtp_max_frequency": .int(smtpMaxFrequency),
        ]
        fields["rate_limits"] = .object([
            "email": .object(["per_hour": .int(maxEmailLimit)]),
        ])
        await patch(.object(fields))
    }

    // MARK: Raw patch

    @ViewBuilder
    private func rawPatchSection(_ config: JSONValue) -> some View {
        SectionCard(title: "原始 JSON 补丁（高级）", systemImage: "curlybraces.square") {
            Text("只提交要修改的字段，例如：\n{\"disable_signup\": true}。完整当前配置见下方只读快照。")
                .font(.caption)
                .foregroundStyle(.secondary)
            EverlyTextEditor(placeholder: "JSON 补丁", text: $rawPatch)
                .font(.body.monospaced())
                .frame(height: 90)
            Button("提交补丁") { Task { await patchRaw() } }
                .disabled(isLoading || rawPatch.isEmpty)

            Text("当前完整配置（只读快照）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                Text(config.prettyJSON)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func patchRaw() async {
        guard let patchValue = JSONValue.parse(rawPatch) else {
            errorMessage = "补丁不是合法 JSON"
            return
        }
        await patch(patchValue)
    }

    // MARK: Data

    private func load() async {
        guard let management = model.management else { return }
        isLoading = true
        errorMessage = nil
        successMessage = nil
        defer { isLoading = false }
        do {
            config = try await management.fetchAuthConfig()
        } catch {
            errorMessage = (error as? OpError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func patch(_ patchValue: JSONValue) async {
        guard let management = model.management else { return }
        isLoading = true
        errorMessage = nil
        successMessage = nil
        defer { isLoading = false }
        do {
            try await management.updateAuthConfig(patch: patchValue)
            successMessage = "配置已更新"
            await load()
        } catch {
            errorMessage = (error as? OpError)?.errorDescription ?? error.localizedDescription
        }
    }
}
