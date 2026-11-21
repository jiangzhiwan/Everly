import Foundation

protocol WeatherClock: Sendable {
    var now: Date { get }
}

struct SystemWeatherClock: WeatherClock {
    var now: Date { .now }
}

/// Fetches Open-Meteo current conditions and keeps only a short-lived in-memory cache.
actor OpenMeteoWeatherService: WeatherServicing {
    private enum Limits {
        static let freshCacheAge: TimeInterval = 30 * 60
        static let staleFallbackAge: TimeInterval = 6 * 60 * 60
        static let maximumResponseBytes = 64 * 1_024
    }

    private let transport: any HTTPTransporting
    private let clock: any WeatherClock
    private var cache: [CacheKey: CacheEntry] = [:]

    init(
        transport: any HTTPTransporting = URLSessionHTTPTransport(timeout: 15),
        clock: any WeatherClock = SystemWeatherClock()
    ) {
        self.transport = transport
        self.clock = clock
    }

    func currentWeather(at location: CityLocation) async throws -> WeatherSnapshot {
        guard (-90...90).contains(location.latitude), (-180...180).contains(location.longitude) else {
            throw LifeDataError.invalidResponse
        }
        let key = CacheKey(location: location)
        if let cached = cache[key], clock.now.timeIntervalSince(cached.storedAt) <= Limits.freshCacheAge {
            return cached.snapshot
        }

        do {
            let snapshot = try await fetchWeather(at: key)
            cache[key] = CacheEntry(snapshot: snapshot, storedAt: clock.now)
            return snapshot
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let cached = cache[key],
               clock.now.timeIntervalSince(cached.storedAt) <= Limits.staleFallbackAge {
                return cached.snapshot.usingCachedFallback(true)
            }
            if let lifeError = error as? LifeDataError { throw lifeError }
            throw LifeDataError.networkUnavailable
        }
    }

    private func fetchWeather(at location: CacheKey) async throws -> WeatherSnapshot {
        guard var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast") else {
            throw LifeDataError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.1f", location.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.1f", location.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1")
        ]
        guard let url = components.url, url.scheme == "https" else {
            throw LifeDataError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = HTTPMethod.get.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let response: HTTPTransportResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LifeDataError.networkUnavailable
        }
        guard (200...299).contains(response.statusCode) else {
            throw LifeDataError.networkUnavailable
        }
        guard response.data.count <= Limits.maximumResponseBytes else {
            throw LifeDataError.invalidResponse
        }
        do {
            let payload = try JSONDecoder().decode(OpenMeteoResponse.self, from: response.data)
            guard payload.current.temperature2m.isFinite,
                  (-100...70).contains(payload.current.temperature2m),
                  (0...99).contains(payload.current.weatherCode) else {
                throw LifeDataError.invalidResponse
            }
            return WeatherSnapshot(
                temperatureCelsius: payload.current.temperature2m,
                weatherCode: payload.current.weatherCode,
                observedAt: clock.now,
                isCachedFallback: false
            )
        } catch let error as LifeDataError {
            throw error
        } catch {
            throw LifeDataError.invalidResponse
        }
    }

    private struct CacheKey: Hashable {
        // Use the same approximate city grid for the request and cache.
        private static let cellsPerDegree = 10.0
        let latitudeBucket: Int
        let longitudeBucket: Int

        var latitude: Double { Double(latitudeBucket) / Self.cellsPerDegree }
        var longitude: Double { Double(longitudeBucket) / Self.cellsPerDegree }

        init(location: CityLocation) {
            latitudeBucket = Int((location.latitude * Self.cellsPerDegree).rounded())
            longitudeBucket = Int((location.longitude * Self.cellsPerDegree).rounded())
        }
    }

    private struct CacheEntry {
        let snapshot: WeatherSnapshot
        let storedAt: Date
    }
}

private struct OpenMeteoResponse: Decodable {
    let current: Current

    struct Current: Decodable {
        let temperature2m: Double
        let weatherCode: Int

        enum CodingKeys: String, CodingKey {
            case temperature2m = "temperature_2m"
            case weatherCode = "weather_code"
        }
    }
}
