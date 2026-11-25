import EverlyKit
import SwiftUI

// MARK: - Onboarding (first-run credential setup)

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var credentials = Credentials()
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                EverlySilkHeart().frame(width: 65, height: 35)
                Text("Everly 运维台")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                Text("首次使用需要配置 Supabase 凭证。凭证保存在本机\n~/Library/Application Support/EverlyOps/config.json（权限 0600），不会上传。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Form {
                Section("项目") {
                    EverlyTextField("项目 Ref", text: $credentials.projectRef)
                    EverlyTextField("项目 URL（https://xxx.supabase.co）", text: $credentials.projectURL)
                }
                Section("凭证") {
                    EverlyTextField("service_role key（Settings → API → service_role）", text: $credentials.serviceRoleKey, isSecure: true)
                    EverlyTextField("Management API 个人访问令牌（Account → Access Tokens）", text: $credentials.managementToken, isSecure: true)
                    Text("service_role key 用于 Auth 管理 / 存储 / 调用函数；PAT 用于执行 SQL、查日志、改 Auth 配置。两者均可在 Supabase 网页端生成。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                HStack {
                    EverlyButton(role: .prominent, action: save) { Text("保存并进入") }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!credentials.isValid)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 520)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func save() {
        do {
            try model.save(credentials)
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft = Credentials()
    @State private var errorMessage: String?
    @State private var saved = false

    var body: some View {
        Form {
            Section("连接信息") {
                EverlyTextField("项目 Ref", text: $draft.projectRef)
                EverlyTextField("项目 URL", text: $draft.projectURL)
            }
            Section("凭证") {
                EverlyTextField("service_role key", text: $draft.serviceRoleKey, isSecure: true)
                EverlyTextField("Management API Token (PAT)", text: $draft.managementToken, isSecure: true)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            if saved {
                Label("已保存", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            HStack {
                Button("保存") { save() }
                    .disabled(!draft.isValid)
                if model.credentials != nil {
                    Button("清除本机凭证") {
                        model.signOut()
                    }
                }
                Spacer()
            }
        }
        .formStyle(.grouped)
        .padding()
        .navigationTitle("设置")
        .onAppear { reload() }
    }

    private func reload() {
        if let current = model.credentials {
            draft = current
        }
    }

    private func save() {
        do {
            try model.save(draft)
            saved = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            saved = false
        }
    }
}
