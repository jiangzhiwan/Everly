import Foundation

/// Supplies only enabled, user-authorized life summaries to model context.
@MainActor
protocol LifeContextProviding: AnyObject {
    func currentSummary() async -> String?
}

@MainActor
protocol LifeDataCoordinating: LifeContextProviding {
    func authorizationStatus(for capability: LifeDataCapability) -> LifeDataAuthorizationStatus
    func setEnabled(_ isEnabled: Bool, capability: LifeDataCapability) async throws -> EverlyAppSettings
    func preview(for capability: LifeDataCapability) async throws -> String?
}

@MainActor
final class EmptyLifeContextProvider: LifeContextProviding {
    func currentSummary() async -> String? { nil }
}

/// Coordinates permission, settings, and bounded summaries without persisting source data.
@MainActor
final class LifeDataCoordinator: LifeDataCoordinating {
    private enum Limits {
        static let maximumCalendarEvents = 5
    }

    private let profileRepository: any ProfileRepository
    private let locationService: any CityLocationServicing
    private let weatherService: any WeatherServicing
    private let calendarService: any CalendarServicing
    private let healthService: any HealthSummaryServicing
    private let now: @Sendable () -> Date

    init(
        profileRepository: any ProfileRepository,
        locationService: any CityLocationServicing,
        weatherService: any WeatherServicing,
        calendarService: any CalendarServicing,
        healthService: any HealthSummaryServicing,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.profileRepository = profileRepository
        self.locationService = locationService
        self.weatherService = weatherService
        self.calendarService = calendarService
        self.healthService = healthService
        self.now = now
    }

    func authorizationStatus(for capability: LifeDataCapability) -> LifeDataAuthorizationStatus {
        switch capability {
        case .location, .weather:
            locationService.authorizationStatus
        case .calendar:
            calendarService.authorizationStatus
        case .health:
            healthService.authorizationStatus
        }
    }

    func setEnabled(
        _ isEnabled: Bool,
        capability: LifeDataCapability
    ) async throws -> EverlyAppSettings {
        var settings = try profileRepository.fetchSettings()
        if !isEnabled {
            set(false, capability: capability, settings: &settings)
            if capability == .location {
                settings.weatherEnabled = false
            }
            settings.updatedAt = now()
            try profileRepository.save(settings)
            return settings
        }

        switch capability {
        case .location:
            try await requireAuthorization(using: locationService.requestAuthorization)
        case .weather:
            guard settings.locationEnabled else {
                throw EverlyError.invalidInput(
                    AppLocalization.string("请先启用位置，再启用天气。")
                )
            }
            guard locationService.authorizationStatus == .authorized else {
                throw LifeDataError.permissionDenied
            }
        case .calendar:
            try await requireAuthorization(using: calendarService.requestAuthorization)
        case .health:
            try await requireAuthorization(using: healthService.requestAuthorization)
        }

        try Task.checkCancellation()
        // Another permission flow or a media preference edit can commit
        // while the system authorization dialog is open.
        settings = try profileRepository.fetchSettings()
        set(true, capability: capability, settings: &settings)
        settings.updatedAt = now()
        try profileRepository.save(settings)
        return settings
    }

    func preview(for capability: LifeDataCapability) async throws -> String? {
        guard try canRead(capability) else { return nil }
        let result: String?
        switch capability {
        case .location:
            result = try await locationService.currentCity().flatMap(locationText)
        case .weather:
            guard let location = try await locationService.currentCity(),
                  try canRead(.weather) else { return nil }
            result = weatherText(try await weatherService.currentWeather(at: location), city: location.city)
        case .calendar:
            result = calendarText(try await calendarService.upcomingEvents(referenceDate: now()))
        case .health:
            result = healthText(try await healthService.todaySummary(referenceDate: now()))
        }
        try Task.checkCancellation()
        return try canRead(capability) ? result : nil
    }

    func currentSummary() async -> String? {
        var sections: [(capability: LifeDataCapability, text: String)] = []
        for capability in LifeDataCapability.allCases {
            guard !Task.isCancelled else { return nil }
            do {
                if let text = try await preview(for: capability) {
                    sections.append((capability, text))
                }
            } catch {
                // Each capability fails independently. The settings preview
                // surfaces the same typed error without exposing source data.
                continue
            }
        }
        guard !Task.isCancelled else { return nil }
        let approved = sections.compactMap { section -> String? in
            do {
                return try canRead(section.capability) ? section.text : nil
            } catch {
                return nil
            }
        }
        return approved.isEmpty ? nil : approved.joined(separator: "\n")
    }

    private func canRead(_ capability: LifeDataCapability) throws -> Bool {
        let settings = try profileRepository.fetchSettings()
        let enabled: Bool
        switch capability {
        case .location: enabled = settings.locationEnabled
        case .weather: enabled = settings.locationEnabled && settings.weatherEnabled
        case .calendar: enabled = settings.calendarEnabled
        case .health: enabled = settings.healthEnabled
        }
        guard enabled else { return false }
        switch authorizationStatus(for: capability) {
        case .authorized: return true
        case .denied: throw LifeDataError.permissionDenied
        case .restricted: throw LifeDataError.permissionRestricted
        case .unavailable: throw LifeDataError.unavailable
        // HealthKit deliberately hides read authorization. Only the user's
        // local opt-in allows a query, and the system filters results.
        case .notDetermined: return capability == .health
        }
    }

    private func requireAuthorization(
        using request: () async -> LifeDataAuthorizationStatus
    ) async throws {
        let status = await request()
        switch status {
        case .authorized:
            return
        case .denied:
            throw LifeDataError.permissionDenied
        case .restricted:
            throw LifeDataError.permissionRestricted
        case .notDetermined, .unavailable:
            throw LifeDataError.unavailable
        }
    }

    private func set(
        _ value: Bool,
        capability: LifeDataCapability,
        settings: inout EverlyAppSettings
    ) {
        switch capability {
        case .location:
            settings.locationEnabled = value
        case .weather:
            settings.weatherEnabled = value
        case .calendar:
            settings.calendarEnabled = value
        case .health:
            settings.healthEnabled = value
        }
    }

    private func locationText(_ location: CityLocation) -> String? {
        guard let city = location.city, !city.isEmpty else { return nil }
        return AppLocalization.format("life_location_format", city)
    }

    private func weatherText(_ weather: WeatherSnapshot, city: String?) -> String {
        let temperature = Int(weather.temperatureCelsius.rounded())
        let condition = weatherCondition(code: weather.weatherCode)
        let cached = weather.isCachedFallback ? AppLocalization.string("（缓存）") : ""
        if let city, !city.isEmpty {
            return AppLocalization.format(
                "life_weather_city_format",
                city,
                temperature,
                condition,
                cached
            )
        }
        return AppLocalization.format("life_weather_format", temperature, condition, cached)
    }

    private func calendarText(_ events: [CalendarEventSummary]) -> String? {
        guard !events.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMdHm")
        let lines = events.prefix(Limits.maximumCalendarEvents).map {
            "- \(formatter.string(from: $0.startDate)) \($0.title)"
        }
        return AppLocalization.string("近期日程：") + "\n" + lines.joined(separator: "\n")
    }

    private func healthText(_ summary: HealthDaySummary) -> String? {
        guard summary.hasData else { return nil }
        let sleepHours = Double(summary.sleepMinutes) / 60
        return AppLocalization.format(
            "life_health_format",
            summary.stepCount,
            sleepHours,
            summary.workoutCount,
            summary.workoutMinutes
        )
    }

    private func weatherCondition(code: Int) -> String {
        switch code {
        case 0:
            AppLocalization.string("晴朗")
        case 1...3:
            AppLocalization.string("多云")
        case 45, 48:
            AppLocalization.string("有雾")
        case 51...67, 80...82:
            AppLocalization.string("有雨")
        case 71...77, 85, 86:
            AppLocalization.string("有雪")
        case 95...99:
            AppLocalization.string("雷暴")
        default:
            AppLocalization.string("天气状况未知")
        }
    }
}
