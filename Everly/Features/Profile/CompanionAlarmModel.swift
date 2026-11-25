import ActivityKit
import AlarmKit
import AppIntents
import AVFoundation
import Observation
import SwiftUI

struct CompanionAlarm: Codable, Identifiable {
    var id = UUID()
    var label = ""
    var hour = 7
    var minute = 0
    var weekdays: Set<Int> = []
    var companionID: String?
    var sound: Sound = .system
    var voiceDate: Date?

    enum Sound: String, Codable, CaseIterable, Identifiable {
        case system, chime
        var id: Self { self }
        var title: LocalizedStringKey { self == .chime ? "柔和铃声" : "系统铃声" }
    }

    static let days: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]

    func next(after now: Date) -> Date? {
        let calendar = Calendar.autoupdatingCurrent
        let matches = weekdays.isEmpty ? [0] : weekdays.sorted()
        return matches.compactMap { weekday in
            calendar.nextDate(after: now, matching: DateComponents(
                hour: hour, minute: minute, weekday: weekday == 0 ? nil : weekday
            ), matchingPolicy: .nextTime)
        }.min()
    }

    var title: String { label.isEmpty ? AppLocalization.string("闹钟") : label }
    var soundName: String { "everly-alarm-\(id.uuidString).caf" }
}

struct EverlyAlarmMetadata: AlarmMetadata {}

@MainActor
private enum CompanionAlarmScheduler {
    static let manager = AlarmManager.shared

    static func install(_ alarm: CompanionAlarm, fixedDate: Date? = nil, voice: Bool = false, stopIntent: (any LiveActivityIntent)? = nil) async throws {
        let schedule: Alarm.Schedule
        if let fixedDate {
            schedule = .fixed(fixedDate)
        } else {
            let repeats = alarm.weekdays.sorted().compactMap {
                CompanionAlarm.days.indices.contains($0 - 1) ? CompanionAlarm.days[$0 - 1] : nil
            }
            schedule = .relative(.init(
                time: .init(hour: alarm.hour, minute: alarm.minute),
                repeats: repeats.isEmpty ? .never : .weekly(repeats)
            ))
        }
        let presentation = AlarmPresentation(alert: .init(
            title: LocalizedStringResource(stringLiteral: alarm.title),
            stopButton: .init(text: "停止", textColor: .white, systemImageName: "stop.fill")
        ))
        let attributes = AlarmAttributes(
            presentation: presentation, metadata: EverlyAlarmMetadata(), tintColor: EverlyTheme.rose
        )
        let sound: AlertConfiguration.AlertSound = voice ? .named(alarm.soundName)
            : (alarm.sound == .chime ? .named("EverlyAlarmChime.caf") : .default)
        _ = try await manager.schedule(id: alarm.id, configuration: .alarm(
            schedule: schedule, attributes: attributes, stopIntent: stopIntent, sound: sound
        ))
    }

    static func cancelIfPresent(_ id: UUID) throws {
        if try manager.alarms.contains(where: { $0.id == id }) { try manager.cancel(id: id) }
    }
}

/// After a prepared one-off voice alert, restore the native recurring fallback.
struct RestoreCompanionAlarmIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "恢复重复闹钟"
    static let openAppWhenRun = false

    @Parameter(title: "账户") var account: String
    @Parameter(title: "闹钟编号") var identifier: String

    init() {}
    init(account: String, id: UUID) { self.account = account; identifier = id.uuidString }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = CompanionAlarmStorage(account: account)
        var alarms = store.load()
        guard let index = alarms.firstIndex(where: { $0.id.uuidString == identifier }),
              !alarms[index].weekdays.isEmpty else { return .result() }
        var alarm = alarms[index]
        alarm.voiceDate = nil
        try CompanionAlarmScheduler.cancelIfPresent(alarm.id)
        try await CompanionAlarmScheduler.install(alarm)
        alarms[index] = alarm
        store.save(alarms)
        return .result()
    }
}

private struct CompanionAlarmStorage {
    let account: String
    private var key: String { "everly.companionAlarms." + account }
    func load() -> [CompanionAlarm] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        do { return try JSONDecoder().decode([CompanionAlarm].self, from: data) }
        catch {
            SafeLogger(category: "CompanionAlarm").error("Could not read saved alarms.")
            return []
        }
    }
    func save(_ alarms: [CompanionAlarm]) {
        do { UserDefaults.standard.set(try JSONEncoder().encode(alarms), forKey: key) }
        catch { SafeLogger(category: "CompanionAlarm").error("Could not save alarms.") }
    }
}

@MainActor @Observable
final class CompanionAlarmModel {
    private let store: CompanionAlarmStorage
    private let configuration: AppDependencies
    private let isSignedIn: Bool
    private var isActive = true
    private var preparation: Task<Void, Never>?
    private var editing = false
    private(set) var alarms: [CompanionAlarm]
    private(set) var error: String?
    private(set) var preparing = false

    init(dependencies: AppDependencies) {
        configuration = dependencies
        isSignedIn = dependencies.accountSession.session != nil
        store = CompanionAlarmStorage(account: dependencies.accountSession.session?.user.id.uuidString ?? "fixture")
        alarms = store.load()
    }

    func resume() {
        isActive = true
        guard isSignedIn, !editing, preparation == nil else { return }
        alarms = store.load()
        preparation = Task { [weak self] in
            guard let self else { return }
            defer { preparation = nil; preparing = false }
            await prepare()
        }
    }

    func suspend() {
        isActive = false
        preparation?.cancel()
    }

    func save(_ draft: CompanionAlarm) async -> Bool {
        guard !editing else { return false }
        editing = true
        defer { editing = false; if isActive { Task { self.resume() } } }
        preparation?.cancel()
        await preparation?.value
        error = nil
        let previous = alarms.first { $0.id == draft.id }
        var next = draft
        next.voiceDate = nil
        do {
            guard try await CompanionAlarmScheduler.manager.requestAuthorization() == .authorized else {
                error = AppLocalization.string("请在系统设置中允许 Everly 使用闹钟。")
                return false
            }
            try CompanionAlarmScheduler.cancelIfPresent(draft.id)
            do { try await CompanionAlarmScheduler.install(next) }
            catch {
                if var previous {
                    previous.voiceDate = nil
                    try await CompanionAlarmScheduler.install(previous)
                    update(previous)
                }
                throw error
            }
            update(next)
            return true
        } catch {
            self.error = AppLocalization.string("闹钟保存失败，请重试。")
            return false
        }
    }

    func delete(_ alarm: CompanionAlarm) async {
        guard !editing else { return }
        editing = true
        defer { editing = false; if isActive { Task { self.resume() } } }
        preparation?.cancel()
        await preparation?.value
        error = nil
        do {
            try CompanionAlarmScheduler.cancelIfPresent(alarm.id)
            alarms.removeAll { $0.id == alarm.id }
            store.save(alarms)
            removeSound(for: alarm)
        } catch { self.error = AppLocalization.string("闹钟删除失败，请重试。") }
    }

    private func update(_ alarm: CompanionAlarm) {
        if let index = alarms.firstIndex(where: { $0.id == alarm.id }) { alarms[index] = alarm }
        else { alarms.append(alarm) }
        store.save(alarms)
    }

    private func prepare() async {
        guard CompanionAlarmScheduler.manager.authorizationState == .authorized else { return }
        for var alarm in alarms {
            guard isActive, !Task.isCancelled else { return }
            do {
                if let voiceDate = alarm.voiceDate, voiceDate <= .now {
                    if alarm.weekdays.isEmpty {
                        if try CompanionAlarmScheduler.manager.alarms.contains(where: { $0.id == alarm.id }) { continue }
                        alarms.removeAll { $0.id == alarm.id }
                        store.save(alarms)
                        removeSound(for: alarm)
                        continue
                    }
                    if try CompanionAlarmScheduler.manager.alarms.contains(where: { $0.id == alarm.id }) { continue }
                    alarm.voiceDate = nil
                    try await CompanionAlarmScheduler.install(alarm)
                    update(alarm)
                }
                guard try CompanionAlarmScheduler.manager.alarms.contains(where: { $0.id == alarm.id }) else {
                    if alarm.weekdays.isEmpty {
                        alarms.removeAll { $0.id == alarm.id }
                        store.save(alarms)
                    }
                    continue
                }
                guard let companionID = alarm.companionID, alarm.voiceDate == nil,
                      let next = alarm.next(after: .now), next.timeIntervalSinceNow > 30 else { continue }
                preparing = true
                try await prepareSound(for: alarm, companionID: companionID, next: next)
                try Task.checkCancellation()
                guard next.timeIntervalSinceNow > 10 else { continue }

                let intent = alarm.weekdays.isEmpty ? nil : RestoreCompanionAlarmIntent(account: store.account, id: alarm.id)
                try CompanionAlarmScheduler.cancelIfPresent(alarm.id)
                do {
                    try await CompanionAlarmScheduler.install(alarm, fixedDate: next, voice: true, stopIntent: intent)
                    alarm.voiceDate = next
                    update(alarm)
                } catch {
                    try await CompanionAlarmScheduler.install(alarm)
                    throw error
                }
            } catch is CancellationError {
                return
            } catch {
                SafeLogger(category: "CompanionAlarm").error("Could not prepare companion alarm voice.")
            }
            preparing = false
        }
    }

    private func prepareSound(for alarm: CompanionAlarm, companionID: String, next: Date) async throws {
        guard let character = try configuration.characterRepository.character(id: companionID),
              let voice = character.ttsVoice, !voice.isEmpty else { throw EverlyError.ttsVoiceRequired }
        let resolver = ModelConfigurationResolver(configurations: try configuration.modelConfigurationRepository.fetchConfigurations())
        let chat = try resolver.configuration(for: .chat, characterChatModelOverride: character.chatModelOverride)
        let tts = try resolver.configuration(for: .speechSynthesis)
        let prompt = "Write one fresh, short wake-up sentence in the companion's style for \(next.formatted()). Use the companion's language. Return only the sentence."
        let messages: [ChatCompletionMessage] = [
            .init(role: .system, content: String(character.systemPrompt.prefix(1500)) + "\n" + String(character.persona.prefix(1000))),
            .init(role: .user, content: prompt)
        ]
        var text = ""
        for try await delta in configuration.chatCompletion.streamCompletion(configuration: chat, messages: messages) {
            try Task.checkCancellation()
            text += delta
            guard text.count <= 220 else { throw ModelServiceError.invalidResponse }
        }
        let speech = try await configuration.speechSynthesizer.synthesize(configuration: tts, text: text, voice: voice)
        try Task.checkCancellation()
        try await Task.detached(priority: .utility) {
            try Self.writeSound(speech, for: alarm)
        }.value
    }

    nonisolated private static func soundsDirectory() throws -> URL {
        let url = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    nonisolated private static func writeSound(_ speech: SynthesizedSpeech, for alarm: CompanionAlarm) throws {
        let extensions = ["audio/mpeg": "mp3", "audio/wav": "wav", "audio/mp4": "m4a"]
        guard let ext = extensions[speech.mimeType], speech.data.count <= 4_000_000 else {
            throw ModelServiceError.invalidResponse
        }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        defer { try? FileManager.default.removeItem(at: input) }
        try speech.data.write(to: input)
        let file = try AVAudioFile(forReading: input)
        let frames = AVAudioFrameCount(min(file.length, Int64(file.processingFormat.sampleRate * 25)))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw ModelServiceError.invalidResponse
        }
        try file.read(into: buffer)
        let output = try AVAudioFile(forWriting: soundsDirectory().appendingPathComponent(alarm.soundName),
                                     settings: file.processingFormat.settings)
        try output.write(from: buffer)
    }

    private func removeSound(for alarm: CompanionAlarm) {
        if let directory = try? Self.soundsDirectory() {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(alarm.soundName))
        }
    }
}
