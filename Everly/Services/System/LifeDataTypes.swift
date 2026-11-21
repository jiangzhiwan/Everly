import Foundation

/// Life-data capabilities are persisted as stable values and authorized independently.
enum LifeDataCapability: String, CaseIterable, Identifiable, Sendable {
    case location
    case weather
    case calendar
    case health

    var id: Self { self }
}

/// Provider-neutral permission state used by settings UI and protocol substitutes.
enum LifeDataAuthorizationStatus: String, Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unavailable
}

/// A transient city-level location. Coordinates are never persisted.
struct CityLocation: Equatable, Sendable {
    let city: String?
    let latitude: Double
    let longitude: Double
}

struct WeatherSnapshot: Equatable, Sendable {
    let temperatureCelsius: Double
    let weatherCode: Int
    let observedAt: Date
    let isCachedFallback: Bool

    func usingCachedFallback(_ value: Bool) -> WeatherSnapshot {
        WeatherSnapshot(
            temperatureCelsius: temperatureCelsius,
            weatherCode: weatherCode,
            observedAt: observedAt,
            isCachedFallback: value
        )
    }
}

struct CalendarEventSummary: Equatable, Sendable {
    let title: String
    let startDate: Date
    let endDate: Date
}

struct HealthDaySummary: Equatable, Sendable {
    let stepCount: Int
    let sleepMinutes: Int
    let workoutCount: Int
    let workoutMinutes: Int

    var hasData: Bool {
        stepCount > 0 || sleepMinutes > 0 || workoutCount > 0 || workoutMinutes > 0
    }
}

enum LifeDataError: Error, Equatable, LocalizedError {
    case permissionDenied
    case permissionRestricted
    case unavailable
    case noData
    case networkUnavailable
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            AppLocalization.string("权限未开启，请在系统设置中允许访问。")
        case .permissionRestricted:
            AppLocalization.string("此设备限制了该项权限。")
        case .unavailable:
            AppLocalization.string("此设备暂不支持该项能力。")
        case .noData:
            AppLocalization.string("暂时没有可用数据。")
        case .networkUnavailable:
            AppLocalization.string("暂时无法获取天气，请检查网络后重试。")
        case .invalidResponse:
            AppLocalization.string("天气服务返回了无法识别的数据。")
        }
    }
}

@MainActor
protocol CityLocationServicing: AnyObject {
    var authorizationStatus: LifeDataAuthorizationStatus { get }
    func requestAuthorization() async -> LifeDataAuthorizationStatus
    func currentCity() async throws -> CityLocation?
}

protocol WeatherServicing: Sendable {
    func currentWeather(at location: CityLocation) async throws -> WeatherSnapshot
}

@MainActor
protocol CalendarServicing: AnyObject {
    var authorizationStatus: LifeDataAuthorizationStatus { get }
    func requestAuthorization() async -> LifeDataAuthorizationStatus
    func upcomingEvents(referenceDate: Date) async throws -> [CalendarEventSummary]
}

@MainActor
protocol HealthSummaryServicing: AnyObject {
    var authorizationStatus: LifeDataAuthorizationStatus { get }
    func requestAuthorization() async -> LifeDataAuthorizationStatus
    func todaySummary(referenceDate: Date) async throws -> HealthDaySummary
}
