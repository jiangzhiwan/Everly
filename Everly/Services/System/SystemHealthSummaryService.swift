import Foundation
import HealthKit

/// Reads only today's aggregate steps, sleep duration, and workout count/duration.
@MainActor
final class SystemHealthSummaryService: HealthSummaryServicing {
    private let healthStore: HKHealthStore
    private let calendar: Calendar
    private var authorizationRequestedThisSession = false

    init(healthStore: HKHealthStore = HKHealthStore(), calendar: Calendar = .autoupdatingCurrent) {
        self.healthStore = healthStore
        self.calendar = calendar
    }

    var authorizationStatus: LifeDataAuthorizationStatus {
        guard isAvailable else { return .unavailable }
        // HealthKit intentionally does not reveal read authorization per type.
        return authorizationRequestedThisSession ? .authorized : .notDetermined
    }

    func requestAuthorization() async -> LifeDataAuthorizationStatus {
        guard isAvailable, let types = readTypes else { return .unavailable }
        do {
            try await healthStore.requestAuthorization(toShare: [], read: types)
            authorizationRequestedThisSession = true
            return .authorized
        } catch {
            return .unavailable
        }
    }

    func todaySummary(referenceDate: Date) async throws -> HealthDaySummary {
        guard isAvailable,
              let stepType = HKObjectType.quantityType(forIdentifier: .stepCount),
              let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            throw LifeDataError.unavailable
        }
        let startDate = calendar.startOfDay(for: referenceDate)
        guard let endDate = calendar.date(byAdding: .day, value: 1, to: startDate) else {
            throw LifeDataError.unavailable
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: startDate,
            end: endDate,
            options: [.strictStartDate]
        )

        async let stepCount = readStepCount(type: stepType, predicate: predicate)
        async let sleepMinutes = readSleepMinutes(
            type: sleepType,
            predicate: predicate,
            startDate: startDate,
            endDate: endDate
        )
        async let workouts = readWorkouts(
            predicate: predicate,
            startDate: startDate,
            endDate: endDate
        )
        let values = try await (stepCount, sleepMinutes, workouts)
        return HealthDaySummary(
            stepCount: values.0,
            sleepMinutes: values.1,
            workoutCount: values.2.count,
            workoutMinutes: values.2.minutes
        )
    }

    private var isAvailable: Bool {
#if targetEnvironment(simulator)
        false
#else
        HKHealthStore.isHealthDataAvailable()
#endif
    }

    private var readTypes: Set<HKObjectType>? {
        guard let stepType = HKObjectType.quantityType(forIdentifier: .stepCount),
              let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return nil
        }
        return [stepType, sleepType, HKObjectType.workoutType()]
    }

    private func readStepCount(
        type: HKQuantityType,
        predicate: NSPredicate
    ) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let count = statistics?.sumQuantity()?.doubleValue(for: .count()) ?? 0
                continuation.resume(returning: max(0, Int(count.rounded())))
            }
            healthStore.execute(query)
        }
    }

    private func readSleepMinutes(
        type: HKCategoryType,
        predicate: NSPredicate,
        startDate: Date,
        endDate: Date
    ) async throws -> Int {
        let samples: [HKCategorySample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples?.compactMap { $0 as? HKCategorySample } ?? [])
            }
            healthStore.execute(query)
        }
        let asleepValues = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        let intervals = samples.compactMap { sample -> DateInterval? in
            guard asleepValues.contains(sample.value) else { return nil }
            let start = max(sample.startDate, startDate)
            let end = min(sample.endDate, endDate)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        return Int(mergedDuration(intervals).rounded() / 60)
    }

    private func readWorkouts(
        predicate: NSPredicate,
        startDate: Date,
        endDate: Date
    ) async throws -> (count: Int, minutes: Int) {
        let samples: [HKWorkout] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples?.compactMap { $0 as? HKWorkout } ?? [])
            }
            healthStore.execute(query)
        }
        let duration = samples.reduce(0.0) { result, workout in
            let start = max(workout.startDate, startDate)
            let end = min(workout.endDate, endDate)
            return result + max(0, end.timeIntervalSince(start))
        }
        return (samples.count, Int(duration.rounded() / 60))
    }

    private func mergedDuration(_ intervals: [DateInterval]) -> TimeInterval {
        let sorted = intervals.sorted { $0.start < $1.start }
        guard var current = sorted.first else { return 0 }
        var total: TimeInterval = 0
        for interval in sorted.dropFirst() {
            if interval.start <= current.end {
                current = DateInterval(start: current.start, end: max(current.end, interval.end))
            } else {
                total += current.duration
                current = interval
            }
        }
        return total + current.duration
    }
}
