import CoreLocation
import Foundation
import MapKit

/// Requests one coarse location on demand and returns only a transient city-level value.
@MainActor
final class SystemCityLocationService: NSObject, CityLocationServicing {
    private let manager: CLLocationManager
    private let logger: any AppLogging
    private var authorizationWaiters: [CheckedContinuation<LifeDataAuthorizationStatus, Never>] = []
    private var locationWaiters: [CheckedContinuation<CLLocation, Error>] = []

    init(manager: CLLocationManager = CLLocationManager(), logger: any AppLogging = NullLogger()) {
        self.manager = manager
        self.logger = logger
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
    }

    var authorizationStatus: LifeDataAuthorizationStatus {
        map(manager.authorizationStatus)
    }

    func requestAuthorization() async -> LifeDataAuthorizationStatus {
        guard authorizationStatus == .notDetermined else { return authorizationStatus }
        return await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            if authorizationWaiters.count == 1 {
                manager.requestWhenInUseAuthorization()
            }
        }
    }

    func currentCity() async throws -> CityLocation? {
        switch authorizationStatus {
        case .authorized:
            break
        case .notDetermined:
            let status = await requestAuthorization()
            guard status == .authorized else { throw error(for: status) }
        case .denied, .restricted, .unavailable:
            throw error(for: authorizationStatus)
        }

        let location = try await requestOneLocation()
        try Task.checkCancellation()
        guard authorizationStatus == .authorized else { throw error(for: authorizationStatus) }
        let city: String?
        do {
            city = try await reverseGeocodeCity(location)
            if city == nil { logger.info("The reverse geocoder returned no city name.") }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Weather can still use the coarse fix if the city lookup fails.
            let code = (error as NSError).code
            logger.info("The reverse geocoder failed with code \(code).")
            city = nil
        }
        try Task.checkCancellation()
        guard authorizationStatus == .authorized else { throw error(for: authorizationStatus) }
        return CityLocation(
            city: city,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
    }

    private func requestOneLocation() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            locationWaiters.append(continuation)
            if locationWaiters.count == 1 {
                manager.requestLocation()
            }
        }
    }

    private func reverseGeocodeCity(_ location: CLLocation) async throws -> String? {
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = .autoupdatingCurrent
            let items = try await request.mapItems
            return items.lazy.compactMap { self.normalizedCity($0.addressRepresentations?.cityName) }.first
        }

        let placemarks = try await CLGeocoder().reverseGeocodeLocation(
            location,
            preferredLocale: .autoupdatingCurrent
        )
        return normalizedCity(placemarks.first?.locality ?? placemarks.first?.administrativeArea)
    }

    private func normalizedCity(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(120))
    }

    private func map(_ status: CLAuthorizationStatus) -> LifeDataAuthorizationStatus {
        switch status {
        case .notDetermined:
            .notDetermined
        case .restricted:
            .restricted
        case .denied:
            .denied
        case .authorizedAlways, .authorizedWhenInUse:
            .authorized
        @unknown default:
            .unavailable
        }
    }

    private func error(for status: LifeDataAuthorizationStatus) -> LifeDataError {
        switch status {
        case .denied:
            .permissionDenied
        case .restricted:
            .permissionRestricted
        case .notDetermined, .authorized, .unavailable:
            .unavailable
        }
    }
}

extension SystemCityLocationService: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = authorizationStatus
        guard status != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        waiters.forEach { $0.resume(returning: status) }

        if status != .authorized {
            finishLocationWaiters(throwing: error(for: status))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last,
              location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else {
            finishLocationWaiters(throwing: LifeDataError.noData)
            return
        }
        let waiters = locationWaiters
        locationWaiters.removeAll()
        waiters.forEach { $0.resume(returning: location) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finishLocationWaiters(throwing: LifeDataError.noData)
    }

    private func finishLocationWaiters(throwing error: Error) {
        let waiters = locationWaiters
        locationWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
    }
}
