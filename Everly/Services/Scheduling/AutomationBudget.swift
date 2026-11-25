import Foundation

/// Shared across scheduled posts, proactive messages, and automatic moment interactions.
/// An admitted workflow consumes its allowance before starting and retains the
/// concurrency slot until it returns, even if its caller has requested cancellation.
@MainActor
final class AutomationBudget {
    private enum Limits {
        static let proactiveStartsPerPass = 2
    }

    enum Work {
        case proactiveMessage, momentPost, momentInteraction, lifeEvent, socialIntroduction, socialActivity
    }

    private struct ForegroundPass {
        let id: UUID
        let maximumStarts: Int
        var starts = 0
        var proactiveStarts = 0
    }

    private let repository: any ResourceUsageRepository
    private let logger: any AppLogging
    private let now: @MainActor () -> Date
    private let preferences: any AutomationPreferencesStoring
    private let calendar: @MainActor () -> Calendar
    private var pass: ForegroundPass?
    private var activePermit: UUID?
    var hasSubscriptionAccess: @MainActor (Work) -> Bool = { _ in true }
    var hasInteractiveWork: @MainActor () -> Bool = { false }

    init(
        repository: any ResourceUsageRepository,
        logger: any AppLogging = SafeLogger(category: "AutomationBudget"),
        now: @escaping @MainActor () -> Date = { .now },
        preferences: (any AutomationPreferencesStoring)? = nil,
        calendar: @escaping @MainActor () -> Calendar = { .autoupdatingCurrent }
    ) {
        self.repository = repository
        self.logger = logger
        self.now = now
        self.preferences = preferences ?? TransientAutomationPreferencesStore()
        self.calendar = calendar
    }

    func beginForegroundPass(maximumStarts: Int = AutomationPreferences.foregroundLimits.upperBound) -> UUID {
        let id = UUID()
        pass = ForegroundPass(id: id, maximumStarts: min(maximumStarts, AutomationPreferences.foregroundLimits.upperBound))
        return id
    }

    func endForegroundPass(_ id: UUID) {
        guard pass?.id == id else { return }
        pass = nil
    }

    func acquire(for work: Work, passID: UUID?) -> UUID? {
        let date = now()
        let policy = preferences.read()
        guard activePermit == nil, !Task.isCancelled, allows(work, at: date, policy: policy) else { return nil }
        if let passID {
            guard let pass, pass.id == passID,
                  pass.starts < min(pass.maximumStarts, policy.maximumForegroundStarts),
                  work != .proactiveMessage || pass.proactiveStarts < Limits.proactiveStartsPerPass else { return nil }
        }
        // An earlier workflow may have kept the same foreground pass open past midnight.
        let dayFormat = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash)
        let dayKey = date.formatted(dayFormat)
        let id = "\(dayKey):automation-starts"
        do {
            let used = try repository.usage(dayKey: dayKey).first { $0.id == id }?.requestCount ?? 0
            guard used < min(policy.maximumDailyStarts, AutomationPreferences.dailyLimits.upperBound) else { return nil }
            try repository.record(ResourceUsageRecord(
                id: id, characterID: nil, kind: .automaticTask, requestCount: 1,
                inputTokenCount: 0, outputTokenCount: 0, mediaCount: 0,
                dayKey: dayKey, createdAt: date, updatedAt: date
            ))
        } catch {
            logger.error("Unable to reserve automatic work usage")
            return nil
        }

        let permit = UUID()
        activePermit = permit
        if passID != nil {
            pass?.starts += 1
            if work == .proactiveMessage { pass?.proactiveStarts += 1 }
        }
        return permit
    }

    func allows(_ work: Work) -> Bool {
        allows(work, at: now(), policy: preferences.read())
    }

    private func allows(_ work: Work, at date: Date, policy: AutomationPreferences) -> Bool {
        guard hasSubscriptionAccess(work), !hasInteractiveWork(), policy.allowsWork(at: date, calendar: calendar()) else { return false }
        switch work {
        case .proactiveMessage: return policy.proactiveMessagesEnabled
        case .momentPost, .momentInteraction: return policy.automaticMomentsEnabled
        case .lifeEvent: return policy.lifeEventsEnabled
        case .socialIntroduction: return policy.autonomousSocialEnabled
        case .socialActivity: return policy.autonomousSocialActivitiesEnabled
        }
    }

    func release(_ permit: UUID) {
        guard activePermit == permit else { return }
        activePermit = nil
    }
}
