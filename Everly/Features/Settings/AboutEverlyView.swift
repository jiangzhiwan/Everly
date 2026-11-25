import SwiftUI

struct AboutEverlyView: View {
    let issues: LocalIssuesViewModel
    let onBack: () -> Void
    @State private var showCategories = false
    @State private var confirmClear = false

    var body: some View {
        SettingsPage(title: "帮助与反馈", onBack: onBack) {
            VStack(spacing: 12) {
                EverlyBrandMark(size: 82)
                Text("久伴")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text("EverlyAI · 版本 1.0")
                    .font(.subheadline)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)

            SettingsSection(title: "产品边界") {
                aboutRow(title: "原创虚拟 AI", detail: "角色不会冒充现实中的真人", icon: "sparkles", tint: EverlyTheme.rose)
                SettingsDivider()
                aboutRow(title: "线上陪伴", detail: "关系与共同活动只发生在线上", icon: "network", tint: EverlyTheme.blue)
                SettingsDivider()
                aboutRow(title: "仅限成年人", detail: "产品仅面向已满 18 岁的用户", icon: "18.circle.fill", tint: EverlyTheme.amber)
                SettingsDivider()
                aboutRow(title: "互动边界", detail: "支持成年、自愿和非露骨的互动。可在关系详情暂停、降级或结束关系。", icon: "hand.raised", tint: EverlyTheme.mint)
            }

            SettingsSection(title: "本机问题记录") {
                Text("记录类别和时间，仅保存在此设备。")
                    .font(.footnote)
                    .foregroundStyle(EverlyTheme.textSecondary)
                Button("记录问题") { showCategories = true }
                    .accessibilityIdentifier("issues.record")
                ForEach(issues.entries) { entry in
                    EverlyLabeledRow(
                        title: entry.category.title,
                        value: entry.date.formatted(date: .abbreviated, time: .shortened)
                    )
                    .accessibilityIdentifier("issues.entry.\(entry.category.rawValue)")
                }
                if !issues.entries.isEmpty {
                    Button("清除问题记录", role: .destructive) { confirmClear = true }
                        .accessibilityIdentifier("issues.clear")
                }
            }
            .disabled(issues.isWorking)

            SettingsSection(title: "常见问题") {
                aboutRow(title: "模型无法连接", detail: "在模型服务中检查地址、模型名称和启用状态，再运行连接检测。", icon: "cpu", tint: EverlyTheme.blue)
                SettingsDivider()
                aboutRow(title: "隐私说明", detail: "资料保存在本机。调用模型时，仅向你配置的服务发送完成请求所需的内容。", icon: "hand.raised.fill", tint: EverlyTheme.mint)
                SettingsDivider()
                aboutRow(title: "反馈渠道", detail: "当前测试版不提供应用内提交反馈。", icon: "bubble.left", tint: EverlyTheme.violet)
            }
        }
        .task { await issues.load() }
        .everlyDialog("选择问题类别", isPresented: $showCategories) {
            ForEach(LocalIssueRecorder.Category.allCases) { category in
                EverlyDialogAction(category.title) { Task { await issues.save(category) } }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        }
        .everlyDialog("清除问题记录？", isPresented: $confirmClear) {
            EverlyDialogAction("删除", role: .destructive) { Task { await issues.clear() } }
            EverlyDialogAction("取消", role: .cancel) {}
        }
        .everlyDialog("无法完成操作", isPresented: Binding(
            get: { issues.errorMessage != nil },
            set: { if !$0 { issues.dismissError() } }
        )) {
            EverlyDialogAction("好", action: issues.dismissError)
        } message: {
            Text(issues.errorMessage ?? "")
        }
    }

    private func aboutRow(title: String, detail: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: EverlyMetrics.controlRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EverlyTheme.textPrimary)
                Text(LocalizedStringKey(detail))
                    .font(.caption)
                    .foregroundStyle(EverlyTheme.textSecondary)
            }
            Spacer()
        }
        .padding(12)
    }
}
