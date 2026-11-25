import EverlyKit
import SwiftUI

struct CompanionAlarmView: View {
    @Bindable var model: CompanionAlarmModel
    let people: [PersonSummary]
    let onBack: () -> Void

    @State private var editingAlarm: CompanionAlarm?

    var body: some View {
        SettingsPage(title: "闹钟", onBack: onBack, trailing: {
            EverlyIconButton(icon: "plus", accessibilityLabel: AppLocalization.string("添加闹钟")) {
                editingAlarm = CompanionAlarm()
            }
        }) {
            if let error = model.error { Text(error).foregroundStyle(EverlyTheme.destructive) }
            if model.alarms.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "moon.stars")
                        .font(.largeTitle)
                        .foregroundStyle(EverlyKitTheme.goldThread)
                        .accessibilityHidden(true)
                    Text("暂无闹钟").foregroundStyle(EverlyTheme.textSecondary)
                    EverlyButton(role: .prominent) { editingAlarm = CompanionAlarm() } label: { Text("添加闹钟") }
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .everlySurface(tint: EverlyTheme.roseSoft, radius: 20)
            }
            ForEach(model.alarms) { alarm in
                HStack {
                    Button { editingAlarm = alarm } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(alarm.displayTime, style: .time).font(.title2.monospacedDigit())
                            Text(alarm.title)
                            if alarm.companionID != nil {
                                Text(alarm.voiceDate == nil ? "备用铃声" : "伴侣语音已就绪")
                                    .font(.caption).foregroundStyle(EverlyTheme.textSecondary)
                            }
                        }
                        .foregroundStyle(EverlyTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    EverlyIconButton(icon: "trash", accessibilityLabel: AppLocalization.string("删除闹钟"),
                                     tint: EverlyTheme.destructive) {
                        Task { await model.delete(alarm) }
                    }
                }
                .padding(14)
                .everlySurface(tint: EverlyTheme.roseSoft, radius: 18)
            }
            if model.preparing { EverlyProgressView(AppLocalization.string("正在准备伴侣语音")) }
        }
        .everlySecondaryPage(item: $editingAlarm) { value in
            CompanionAlarmEditor(model: model, people: people, alarm: value)
        }
    }
}

private struct CompanionAlarmEditor: View {
    @Bindable var model: CompanionAlarmModel
    let people: [PersonSummary]
    @State var alarm: CompanionAlarm
    @Environment(\.everlyClosePage) private var close
    @State private var isSaving = false

    var body: some View {
        SettingsPage(title: "闹钟", onBack: { if !isSaving { close() } }, trailing: {
            EverlyButton(role: .quiet, action: save) { Text("保存") }.disabled(isSaving)
        }) {
            if let error = model.error { Text(error).foregroundStyle(EverlyTheme.destructive) }
            SettingsSection(title: "时间") {
                DatePicker("时间", selection: Binding(get: { alarm.displayTime }, set: { value in
                    let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: value)
                    alarm.hour = parts.hour ?? 7
                    alarm.minute = parts.minute ?? 0
                }), displayedComponents: [.hourAndMinute])
                EverlyTextField("标签", text: $alarm.label)
                    .accessibilityIdentifier("alarm.label")
            }
            SettingsSection(title: "铃声") {
                Picker("铃声", selection: $alarm.sound) {
                    ForEach(CompanionAlarm.Sound.allCases) { Text($0.title).tag($0) }
                }
                Picker("伴侣语音", selection: $alarm.companionID) {
                    Text("普通铃声").tag(nil as String?)
                    ForEach(people) { Text($0.name).tag(Optional($0.id)) }
                }
                if alarm.companionID != nil {
                    Text("若下一次伴侣语音尚未就绪，闹钟会播放所选铃声。")
                        .font(.footnote).foregroundStyle(EverlyTheme.textSecondary)
                }
            }
            SettingsSection(title: "重复日期") {
                let days = Calendar.autoupdatingCurrent.weekdaySymbols
                ForEach(days.indices, id: \.self) { index in
                    Toggle(days[index], isOn: Binding(get: { alarm.weekdays.contains(index + 1) }, set: { enabled in
                        if enabled { alarm.weekdays.insert(index + 1) }
                        else { alarm.weekdays.remove(index + 1) }
                    }))
                }
            }
        }
        .tint(EverlyTheme.rose)
        .everlyPageBackDisabled(isSaving)
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let saved = await model.save(alarm)
            isSaving = false
            if saved { close() }
        }
    }
}

private extension CompanionAlarm {
    var displayTime: Date {
        let calendar = Calendar.autoupdatingCurrent
        let day = calendar.startOfDay(for: .now)
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }
}
