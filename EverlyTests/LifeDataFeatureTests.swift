import CoreLocation
import EventKit
import Foundation
import MapKit
import XCTest
@testable import Everly

@MainActor
final class LifeDataCoordinatorTests: XCTestCase {
    @available(iOS 26.0, *)
    func testSystemReverseGeocodersResolveAPublicCityFixture() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SYSTEM_LOCATION"] == "1" else {
            throw XCTSkip("Opt in to system reverse geocoding using a synthetic location.")
        }
        let sample = CLLocation(latitude: 37.7749, longitude: -122.4194)
        let modern = try XCTUnwrap(MKReverseGeocodingRequest(location: sample))
        modern.preferredLocale = Locale(identifier: "en_US")
        do {
            let city = try await modern.mapItems.first?.addressRepresentations?.cityName
            XCTAssertEqual(city, "San Francisco")
        } catch {
            let failure = error as NSError
            XCTFail("MapKit reverse geocoding failed with domain \(failure.domain), code \(failure.code).")
        }
        do {
            let city = try await CLGeocoder().reverseGeocodeLocation(sample, preferredLocale: Locale(identifier: "en_US"))
                .first?.locality
            XCTAssertEqual(city, "San Francisco")
        } catch {
            let failure = error as NSError
            XCTFail("Core Location reverse geocoding failed with domain \(failure.domain), code \(failure.code).")
        }
    }

    func testSystemLocationProducesCitySummaryWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SYSTEM_LOCATION"] == "1" else {
            throw XCTSkip("Enable on a disposable simulator with a synthetic location and permission granted.")
        }
        let location = SystemCityLocationService(logger: SafeLogger(category: "LifeData"))
        XCTAssertEqual(location.authorizationStatus, .authorized)
        let coordinator = LifeDataCoordinator(
            profileRepository: LifeDataProfileRepository(),
            locationService: location,
            weatherService: OpenMeteoWeatherService(),
            calendarService: SystemCalendarService(),
            healthService: SystemHealthSummaryService()
        )
        let disabled = await coordinator.currentSummary()
        XCTAssertNil(disabled)
        _ = try await coordinator.setEnabled(true, capability: .location)
        let preview = try await coordinator.preview(for: .location)
        let summary = try XCTUnwrap(preview)
        XCTAssertTrue(summary.contains("San Francisco") || summary.contains("旧金山") || summary.contains("舊金山"))
        _ = try await coordinator.setEnabled(false, capability: .location)
        let disabledAgain = await coordinator.currentSummary()
        XCTAssertNil(disabledAgain)
    }

    func testSystemCalendarSummarizesOnlyUpcomingEventsWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_SYSTEM_CALENDAR"] == "1" else {
            throw XCTSkip("Enable on a disposable simulator with calendar permission granted.")
        }
        let store = EKEventStore()
        let calendarService = SystemCalendarService(eventStore: store)
        XCTAssertEqual(calendarService.authorizationStatus, .authorized)
        let calendar = try XCTUnwrap(store.defaultCalendarForNewEvents)
        let now = Date.now
        let title = "Everly test event \(UUID().uuidString)"
        let notes = "Everly test notes \(UUID().uuidString)"
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.notes = notes
        event.startDate = now.addingTimeInterval(3_600)
        event.endDate = now.addingTimeInterval(7_200)
        try store.save(event, span: .thisEvent)
        addTeardownBlock {
            try await MainActor.run { try store.remove(event, span: .thisEvent) }
        }

        let coordinator = LifeDataCoordinator(
            profileRepository: LifeDataProfileRepository(),
            locationService: SystemCityLocationService(),
            weatherService: OpenMeteoWeatherService(),
            calendarService: calendarService,
            healthService: SystemHealthSummaryService(),
            now: { now }
        )
        let disabled = await coordinator.currentSummary()
        XCTAssertNil(disabled)
        _ = try await coordinator.setEnabled(true, capability: .calendar)
        let enabled = await coordinator.currentSummary()
        let summary = try XCTUnwrap(enabled)
        XCTAssertTrue(summary.contains(title))
        XCTAssertFalse(summary.contains(notes))
        let futureEvents = try await calendarService.upcomingEvents(referenceDate: now.addingTimeInterval(86_400))
        XCTAssertFalse(futureEvents.contains { $0.title == title })
        _ = try await coordinator.setEnabled(false, capability: .calendar)
        let disabledAgain = await coordinator.currentSummary()
        XCTAssertNil(disabledAgain)
    }

    func testCapabilitySwitchesPersistIndependentlyAndDisablingLocationAlsoDisablesWeather() async throws {
        let repository = LifeDataProfileRepository()
        let services = LifeDataServiceFixture()
        let coordinator = services.makeCoordinator(repository: repository)

        _ = try await coordinator.setEnabled(true, capability: .calendar)
        _ = try await coordinator.setEnabled(true, capability: .health)
        _ = try await coordinator.setEnabled(true, capability: .location)
        var settings = try await coordinator.setEnabled(true, capability: .weather)

        XCTAssertTrue(settings.locationEnabled)
        XCTAssertTrue(settings.weatherEnabled)
        XCTAssertTrue(settings.calendarEnabled)
        XCTAssertTrue(settings.healthEnabled)

        settings = try await coordinator.setEnabled(false, capability: .calendar)
        XCTAssertTrue(settings.locationEnabled)
        XCTAssertTrue(settings.weatherEnabled)
        XCTAssertFalse(settings.calendarEnabled)
        XCTAssertTrue(settings.healthEnabled)

        settings = try await coordinator.setEnabled(false, capability: .location)
        XCTAssertFalse(settings.locationEnabled)
        XCTAssertFalse(settings.weatherEnabled)
        XCTAssertTrue(settings.healthEnabled)
        XCTAssertEqual(try repository.fetchSettings(), settings)
    }

    func testWeatherRequiresEnabledLocationAndDeniedPermissionDoesNotPersistSwitch() async throws {
        let repository = LifeDataProfileRepository()
        let services = LifeDataServiceFixture()
        let coordinator = services.makeCoordinator(repository: repository)

        do {
            _ = try await coordinator.setEnabled(true, capability: .weather)
            XCTFail("Expected weather without location to fail")
        } catch let EverlyError.invalidInput(message) {
            XCTAssertEqual(message, AppLocalization.string("请先启用位置，再启用天气。"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        services.location.authorizationStatus = .denied
        do {
            _ = try await coordinator.setEnabled(true, capability: .location)
            XCTFail("Expected denied location to fail")
        } catch {
            XCTAssertEqual(error as? LifeDataError, .permissionDenied)
        }
        XCTAssertFalse(try repository.fetchSettings().locationEnabled)
    }

    func testDisabledCapabilitiesNeverReadServices() async throws {
        let repository = LifeDataProfileRepository()
        let services = LifeDataServiceFixture()
        let coordinator = services.makeCoordinator(repository: repository)

        let summary = await coordinator.currentSummary()
        let weatherCallCount = await services.weather.callCount
        XCTAssertNil(summary)
        XCTAssertEqual(services.location.currentCityCallCount, 0)
        XCTAssertEqual(services.calendar.eventsCallCount, 0)
        XCTAssertEqual(services.health.summaryCallCount, 0)
        XCTAssertEqual(weatherCallCount, 0)
    }

    func testRevokedAndUnavailableServicesAreNotReadEvenWithPersistedSwitches() async throws {
        let repository = LifeDataProfileRepository()
        var settings = EverlyAppSettings.defaults
        settings.locationEnabled = true
        settings.weatherEnabled = true
        settings.calendarEnabled = true
        settings.healthEnabled = true
        try repository.save(settings)
        let services = LifeDataServiceFixture()
        services.location.authorizationStatus = .denied
        services.calendar.authorizationStatus = .restricted
        services.health.authorizationStatus = .unavailable
        let coordinator = services.makeCoordinator(repository: repository)
        let summary = await coordinator.currentSummary()
        XCTAssertNil(summary)
        XCTAssertEqual(services.location.currentCityCallCount, 0)
        XCTAssertEqual(services.calendar.eventsCallCount, 0)
        XCTAssertEqual(services.health.summaryCallCount, 0)
        let weatherCalls = await services.weather.callCount
        XCTAssertEqual(weatherCalls, 0)
    }

    func testOneServiceFailureDoesNotBlockOtherEnabledSummaries() async throws {
        let repository = LifeDataProfileRepository()
        var settings = EverlyAppSettings.defaults
        settings.locationEnabled = true
        settings.weatherEnabled = true
        settings.calendarEnabled = true
        settings.healthEnabled = true
        try repository.save(settings)

        let services = LifeDataServiceFixture()
        services.location.city = CityLocation(city: "Hangzhou", latitude: 30.27, longitude: 120.15)
        services.calendar.events = [CalendarEventSummary(
            title: "Dentist",
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            endDate: Date(timeIntervalSince1970: 1_800_003_600)
        )]
        services.health.summary = HealthDaySummary(
            stepCount: 1_234,
            sleepMinutes: 420,
            workoutCount: 1,
            workoutMinutes: 30
        )
        await services.weather.setResult(.failure(LifeDataError.networkUnavailable))
        let coordinator = services.makeCoordinator(repository: repository)

        let currentSummary = await coordinator.currentSummary()
        let summary = try XCTUnwrap(currentSummary)

        XCTAssertTrue(summary.contains("Hangzhou"))
        XCTAssertTrue(summary.contains("Dentist"))
        XCTAssertTrue(summary.contains(AppLocalization.format(
            "life_health_format",
            1_234,
            7.0,
            1,
            30
        )))
        XCTAssertFalse(summary.contains("°C"))
        XCTAssertEqual(services.calendar.eventsCallCount, 1)
        XCTAssertEqual(services.health.summaryCallCount, 1)
    }

    func testEmptyDataIsOmittedAndFormattedDataEntersDirectAndGroupPrompts() async throws {
        let repository = LifeDataProfileRepository()
        var settings = EverlyAppSettings.defaults
        settings.locationEnabled = true
        settings.calendarEnabled = true
        settings.healthEnabled = true
        try repository.save(settings)
        let services = LifeDataServiceFixture()
        services.location.city = CityLocation(city: nil, latitude: 0, longitude: 0)
        let coordinator = services.makeCoordinator(repository: repository)

        let emptySummary = await coordinator.currentSummary()
        XCTAssertNil(emptySummary)

        services.calendar.events = [CalendarEventSummary(
            title: "Project review",
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            endDate: Date(timeIntervalSince1970: 1_800_003_600)
        )]
        services.health.summary = HealthDaySummary(
            stepCount: 6_000,
            sleepMinutes: 450,
            workoutCount: 2,
            workoutMinutes: 55
        )
        let currentSummary = await coordinator.currentSummary()
        let summary = try XCTUnwrap(currentSummary)
        XCTAssertTrue(summary.contains("Project review"))
        XCTAssertTrue(summary.contains(AppLocalization.format(
            "life_health_format",
            6_000,
            7.5,
            2,
            55
        )))

        let character = lifeDataCharacter()
        let directSystem = try XCTUnwrap(DirectChatPromptBuilder().messages(context: DirectChatContext(
            character: character,
            conversationMessages: [],
            digests: [],
            memories: [],
            userProfile: .empty,
            lifeDataSummary: summary
        )).first?.content)
        let groupSystem = try XCTUnwrap(GroupChatPromptBuilder().messages(context: GroupChatContext(
            conversationID: "group",
            character: character,
            participants: [character],
            conversationMessages: [],
            userProfile: .empty,
            lifeDataSummary: summary
        )).first?.content)

        XCTAssertTrue(directSystem.contains("Authorized life context: \(summary)"))
        XCTAssertTrue(groupSystem.contains("Authorized life context: \(summary)"))
    }

    func testSettingsViewModelRestoresSwitchesAndAllowsUnavailableCapabilityToBeDisabled() async throws {
        let repository = LifeDataProfileRepository()
        var settings = EverlyAppSettings.defaults
        settings.healthEnabled = true
        try repository.save(settings)
        let services = LifeDataServiceFixture()
        services.health.authorizationStatus = .unavailable
        let coordinator = services.makeCoordinator(repository: repository)
        let viewModel = LifeDataSettingsViewModel(repository: repository, coordinator: coordinator)

        viewModel.load()

        XCTAssertTrue(viewModel.isEnabled(.health))
        XCTAssertTrue(viewModel.canChange(.health))
        XCTAssertEqual(viewModel.statusTitle(for: .health), AppLocalization.string("不可用"))
        let didDisable = await viewModel.setEnabled(false, capability: .health)
        XCTAssertTrue(didDisable)
        XCTAssertFalse(try repository.fetchSettings().healthEnabled)
    }

    func testHealthKitIsExplicitlyUnavailableInSimulator() {
#if targetEnvironment(simulator)
        let service = SystemHealthSummaryService()
        XCTAssertEqual(service.authorizationStatus, .unavailable)
#endif
    }
}

final class OpenMeteoWeatherServiceTests: XCTestCase {
    func testPublicWeatherEndpointWithSyntheticLocation() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_PUBLIC_WEATHER"] == "1" else {
            throw XCTSkip("Enable to check the public weather endpoint from the simulator.")
        }
        let snapshot = try await OpenMeteoWeatherService().currentWeather(at: CityLocation(
            city: "San Francisco", latitude: 37.77, longitude: -122.42
        ))
        XCTAssertTrue(snapshot.temperatureCelsius.isFinite)
        XCTAssertFalse(snapshot.isCachedFallback)
    }

    func testRequestUsesHTTPSBoundedCoordinatesAndParsesCurrentConditions() async throws {
        let transport = WeatherQueueTransport([
            .success(weatherResponse(temperature: 23.6, code: 2))
        ])
        let clock = TestWeatherClock(Date(timeIntervalSince1970: 1_800_000_000))
        let service = OpenMeteoWeatherService(transport: transport, clock: clock)

        let snapshot = try await service.currentWeather(at: CityLocation(
            city: "Hangzhou",
            latitude: 30.27415,
            longitude: 120.15515
        ))

        XCTAssertEqual(snapshot.temperatureCelsius, 23.6)
        XCTAssertEqual(snapshot.weatherCode, 2)
        XCTAssertFalse(snapshot.isCachedFallback)
        let firstRequest = await transport.requests.first
        let request = try XCTUnwrap(firstRequest)
        let components = try XCTUnwrap(URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "api.open-meteo.com")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["latitude"], "30.3")
        XCTAssertEqual(query["longitude"], "120.2")
        XCTAssertEqual(query["current"], "temperature_2m,weather_code")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testFreshCacheAvoidsNetworkAndNetworkFailureUsesOnlySixHourFallback() async throws {
        let transport = WeatherQueueTransport([
            .success(weatherResponse(temperature: 18, code: 1)),
            .failure(WeatherTestError.offline),
            .failure(WeatherTestError.offline)
        ])
        let clock = TestWeatherClock(Date(timeIntervalSince1970: 1_800_000_000))
        let service = OpenMeteoWeatherService(transport: transport, clock: clock)
        let location = CityLocation(city: nil, latitude: 31.23, longitude: 121.47)

        _ = try await service.currentWeather(at: location)
        clock.advance(by: 29 * 60)
        let fresh = try await service.currentWeather(at: location)
        XCTAssertFalse(fresh.isCachedFallback)
        let freshCallCount = await transport.callCount
        XCTAssertEqual(freshCallCount, 1)

        clock.advance(by: 2 * 60)
        let fallback = try await service.currentWeather(at: location)
        XCTAssertTrue(fallback.isCachedFallback)
        let fallbackCallCount = await transport.callCount
        XCTAssertEqual(fallbackCallCount, 2)

        clock.advance(by: (6 * 60 * 60) - (31 * 60) + 1)
        do {
            _ = try await service.currentWeather(at: location)
            XCTFail("Expected fallback older than six hours to fail")
        } catch {
            XCTAssertEqual(error as? LifeDataError, .networkUnavailable)
        }
        let expiredCallCount = await transport.callCount
        XCTAssertEqual(expiredCallCount, 3)
    }

    func testHTTPJSONSizeAndCoordinateFailuresMapToSafeErrors() async throws {
        let invalidPayloads: [HTTPTransportResponse] = [
            HTTPTransportResponse(data: Data(), statusCode: 503),
            HTTPTransportResponse(data: Data("not-json".utf8), statusCode: 200),
            HTTPTransportResponse(data: Data(repeating: 0x41, count: (64 * 1_024) + 1), statusCode: 200)
        ]
        let expected: [LifeDataError] = [.networkUnavailable, .invalidResponse, .invalidResponse]

        for (response, expectedError) in zip(invalidPayloads, expected) {
            let service = OpenMeteoWeatherService(
                transport: WeatherQueueTransport([.success(response)]),
                clock: TestWeatherClock(.now)
            )
            do {
                _ = try await service.currentWeather(at: CityLocation(city: nil, latitude: 1, longitude: 1))
                XCTFail("Expected invalid weather response to fail")
            } catch {
                XCTAssertEqual(error as? LifeDataError, expectedError)
            }
        }

        let transport = WeatherQueueTransport([])
        let service = OpenMeteoWeatherService(transport: transport, clock: TestWeatherClock(.now))
        for latitude in [91, .nan, .infinity] {
            do {
                _ = try await service.currentWeather(at: CityLocation(city: nil, latitude: latitude, longitude: 1))
                XCTFail("Expected invalid coordinates to fail")
            } catch {
                XCTAssertEqual(error as? LifeDataError, .invalidResponse)
            }
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }
}

@MainActor
private final class LifeDataProfileRepository: ProfileRepository {
    private var profile = EverlyUserProfile.empty
    private var settings = EverlyAppSettings.defaults

    func fetchProfile() throws -> EverlyUserProfile { profile }
    func save(_ profile: EverlyUserProfile) throws { self.profile = profile }
    func fetchSettings() throws -> EverlyAppSettings { settings }
    func save(_ settings: EverlyAppSettings) throws { self.settings = settings }
}

@MainActor
private final class StubCityLocationService: CityLocationServicing {
    var authorizationStatus: LifeDataAuthorizationStatus = .authorized
    var city: CityLocation? = CityLocation(city: "Hangzhou", latitude: 30.27, longitude: 120.15)
    var currentCityCallCount = 0

    func requestAuthorization() async -> LifeDataAuthorizationStatus { authorizationStatus }

    func currentCity() async throws -> CityLocation? {
        currentCityCallCount += 1
        switch authorizationStatus {
        case .authorized:
            return city
        case .denied:
            throw LifeDataError.permissionDenied
        case .restricted:
            throw LifeDataError.permissionRestricted
        case .notDetermined, .unavailable:
            throw LifeDataError.unavailable
        }
    }
}

private actor StubWeatherService: WeatherServicing {
    private(set) var callCount = 0
    private var result: Result<WeatherSnapshot, Error> = .success(WeatherSnapshot(
        temperatureCelsius: 22,
        weatherCode: 1,
        observedAt: .now,
        isCachedFallback: false
    ))

    func setResult(_ result: Result<WeatherSnapshot, Error>) {
        self.result = result
    }

    func currentWeather(at location: CityLocation) async throws -> WeatherSnapshot {
        callCount += 1
        return try result.get()
    }
}

@MainActor
private final class StubCalendarService: CalendarServicing {
    var authorizationStatus: LifeDataAuthorizationStatus = .authorized
    var events: [CalendarEventSummary] = []
    var eventsCallCount = 0

    func requestAuthorization() async -> LifeDataAuthorizationStatus { authorizationStatus }

    func upcomingEvents(referenceDate: Date) async throws -> [CalendarEventSummary] {
        eventsCallCount += 1
        guard authorizationStatus == .authorized else { throw LifeDataError.permissionDenied }
        return events
    }
}

@MainActor
private final class StubHealthSummaryService: HealthSummaryServicing {
    var authorizationStatus: LifeDataAuthorizationStatus = .authorized
    var summary = HealthDaySummary(stepCount: 0, sleepMinutes: 0, workoutCount: 0, workoutMinutes: 0)
    var summaryCallCount = 0

    func requestAuthorization() async -> LifeDataAuthorizationStatus { authorizationStatus }

    func todaySummary(referenceDate: Date) async throws -> HealthDaySummary {
        summaryCallCount += 1
        guard authorizationStatus == .authorized else { throw LifeDataError.unavailable }
        return summary
    }
}

@MainActor
private final class LifeDataServiceFixture {
    let location = StubCityLocationService()
    let weather = StubWeatherService()
    let calendar = StubCalendarService()
    let health = StubHealthSummaryService()

    func makeCoordinator(repository: any ProfileRepository) -> LifeDataCoordinator {
        LifeDataCoordinator(
            profileRepository: repository,
            locationService: location,
            weatherService: weather,
            calendarService: calendar,
            healthService: health,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }
}

private enum WeatherTestError: Error {
    case offline
}

private actor WeatherQueueTransport: HTTPTransporting {
    private var results: [Result<HTTPTransportResponse, Error>]
    private(set) var requests: [URLRequest] = []

    init(_ results: [Result<HTTPTransportResponse, Error>]) {
        self.results = results
    }

    var callCount: Int { requests.count }

    func send(_ request: URLRequest) async throws -> HTTPTransportResponse {
        requests.append(request)
        guard !results.isEmpty else { throw WeatherTestError.offline }
        return try results.removeFirst().get()
    }
}

private final class TestWeatherClock: WeatherClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(interval)
        lock.unlock()
    }
}

private func weatherResponse(temperature: Double, code: Int) -> HTTPTransportResponse {
    let data = Data(#"{"current":{"temperature_2m":\#(temperature),"weather_code":\#(code)}}"#.utf8)
    return HTTPTransportResponse(data: data, statusCode: 200)
}

private func lifeDataCharacter() -> EverlyCharacter {
    EverlyCharacter(
        id: "life-character",
        name: "Companion",
        avatarPath: nil,
        status: "",
        persona: "Supportive",
        scenario: "",
        firstMessage: "",
        exampleDialogue: "",
        systemPrompt: "",
        lorebookJSON: nil,
        alternateGreetings: [],
        extensionsJSON: nil,
        avatarStyle: AvatarStyle.blue.rawValue,
        isArchived: false,
        chatModelOverride: nil,
        ttsVoice: nil,
        proactiveMessagesEnabled: false,
        proactiveMinimumHours: 8,
        proactiveMaximumHours: 24,
        nextProactiveMessageAt: nil,
        momentsEnabled: false,
        momentMinimumHours: 8,
        momentMaximumHours: 24,
        nextMomentAt: nil,
        createdAt: .now,
        updatedAt: .now
    )
}
