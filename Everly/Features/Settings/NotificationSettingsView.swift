import SwiftUI

struct NotificationSettingsView: View {
    @Bindable var viewModel: AutomationSettingsViewModel
    let onBack: () -> Void

    var body: some View {
        SettingsPage(title: "自主活动与免打扰", onBack: onBack) {
            SettingsSection(title: "自主活动", detail: "这些限制只影响角色自动发起的活动。") {
                SettingsToggleRow(
                    title: "暂停自主活动", detail: "暂停所有角色的自动活动",
                    icon: "pause.circle", tint: EverlyTheme.violet, accessibilityIdentifier: "automation.paused",
                    isOn: $viewModel.preferences.isPaused
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "主动联系", detail: "允许已启用主动联系的角色给你发消息",
                    icon: "bubble.left", tint: EverlyTheme.blue, accessibilityIdentifier: "automation.proactive",
                    isOn: $viewModel.preferences.proactiveMessagesEnabled
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "动态自动活动", detail: "允许角色自动发布和互动",
                    icon: "sparkles", tint: EverlyTheme.mint, accessibilityIdentifier: "automation.moments",
                    isOn: $viewModel.preferences.automaticMomentsEnabled
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "补充生活事件", detail: "离开一小时后，为已开启动态的角色补充一件生活小事",
                    icon: "sun.max", tint: EverlyTheme.amber, accessibilityIdentifier: "automation.lifeEvents",
                    isOn: $viewModel.preferences.lifeEventsEnabled
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "角色自主结识", detail: "仅在双方角色均已获得你的授权时安排认识",
                    icon: "person.2", tint: EverlyTheme.blue, accessibilityIdentifier: "automation.social",
                    isOn: $viewModel.preferences.autonomousSocialEnabled
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "角色自主社交活动", detail: "仅为双方已授权的现有关系补充活动",
                    icon: "person.2.wave.2", tint: EverlyTheme.blue, accessibilityIdentifier: "automation.socialActivities",
                    isOn: $viewModel.preferences.autonomousSocialActivitiesEnabled
                )
            }

            SettingsSection(title: "活动上限", detail: "离开越久，回到应用时可补充的活动越多，始终受所选上限约束。") {
                limitPicker(
                    "每次回到应用", limits: AutomationPreferences.foregroundLimits,
                    id: "automation.foregroundLimit", selection: $viewModel.preferences.maximumForegroundStarts
                )
                SettingsDivider()
                limitPicker(
                    "每日次数（UTC）", limits: AutomationPreferences.dailyLimits,
                    id: "automation.dailyLimit", selection: $viewModel.preferences.maximumDailyStarts
                )
            }

            SettingsSection(title: "时段", detail: "按设备当地时间计算。开始与结束相同表示全天。") {
                windowRow(
                    title: "限制允许时段", detail: "只在选定时段允许角色自主活动",
                    icon: "clock", id: "automation.allowed", window: $viewModel.preferences.allowedHours
                )
                SettingsDivider()
                windowRow(
                    title: "免打扰时段", detail: "选定时段内暂停自主活动，优先于允许时段",
                    icon: "moon", id: "automation.quiet", window: $viewModel.preferences.quietHours
                )
            }
        }
    }

    private func windowRow(
        title: String, detail: String, icon: String, id: String, window: Binding<AutomationPreferences.DailyWindow>
    ) -> some View {
        VStack(spacing: 0) {
            SettingsToggleRow(
                title: title, detail: detail, icon: icon, tint: EverlyTheme.violet,
                accessibilityIdentifier: id, isOn: window.isEnabled
            )
            if window.wrappedValue.isEnabled {
                hourPicker("开始时间", id: id + ".start", selection: window.startHour)
                hourPicker("结束时间", id: id + ".end", selection: window.endHour)
            }
        }
    }

    private func hourPicker(_ title: String, id: String, selection: Binding<Int>) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
            Spacer()
            Picker(LocalizedStringKey(title), selection: selection) {
                ForEach(AutomationPreferences.DailyWindow.hours, id: \.self) { hour in
                    Text(String(format: "%02d:00", hour)).tag(hour)
                }
            }
            .labelsHidden()
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func limitPicker(
        _ title: String, limits: ClosedRange<Int>, id: String, selection: Binding<Int>
    ) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
            Spacer()
            Picker(LocalizedStringKey(title), selection: selection) {
                ForEach(limits, id: \.self) { limit in
                    Text(limit, format: .number).tag(limit)
                }
            }
            .labelsHidden()
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}
