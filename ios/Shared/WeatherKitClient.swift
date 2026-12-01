import CoreLocation
import Foundation
import os
import WeatherKit

struct WeatherKitResult {
    var current: WeatherKitCurrentReading
    /// nil when the minute forecast was not requested or is not offered for the place.
    var minutes: [PrecipTimingMinute]?
    /// nil unless the hourly forecast was requested.
    var hourly: [WeatherKitHourReading]? = nil
    /// nil unless the daily forecast was requested.
    var daily: [WeatherKitDayReading]? = nil
}

struct WeatherKitAttribution {
    var serviceName: String
    var combinedMarkLightURL: URL
    var combinedMarkDarkURL: URL
    var legalPageURL: URL
    var legalAttributionText: String?
}

/// Apple WeatherKit for current conditions, the next-hour precipitation line, and
/// (widgets) the hourly and daily forecast.
/// Every failure returns nil so callers fall back to Open-Meteo.
enum WeatherKitClient {
    private static let log = Logger(subsystem: "cloud.janglim.jaccuweather", category: "weatherkit")

    static func load(
        latitude: Double,
        longitude: Double,
        includeMinute: Bool,
        includeHourly: Bool = false,
        timeout: TimeInterval = 8
    ) async -> WeatherKitResult? {
        // Race the request against a timer without waiting for the slower side,
        // so a stalled request never holds up the Open-Meteo values.
        let gate = FirstResult()
        let result: WeatherKitResult? = await withCheckedContinuation { continuation in
            let request = Task {
                let value = await fetch(
                    latitude: latitude,
                    longitude: longitude,
                    includeMinute: includeMinute,
                    includeHourly: includeHourly
                )
                if gate.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0.1) * 1_000_000_000))
                if gate.claim() {
                    request.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
        if result == nil {
            log.info("WeatherKit unavailable, using fallback")
        }
        return result
    }

    /// Lets exactly one of the request or the timer resume the caller.
    private final class FirstResult: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    private static func fetch(
        latitude: Double,
        longitude: Double,
        includeMinute: Bool,
        includeHourly: Bool
    ) async -> WeatherKitResult? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        do {
            if includeHourly && !includeMinute {
                // One request for the widget: current, the hourly forecast, and the daily high and low.
                let (current, hourly, daily) = try await WeatherKit.WeatherService.shared.weather(
                    for: location,
                    including: .current,
                    .hourly,
                    .daily
                )
                return WeatherKitResult(
                    current: reading(current),
                    minutes: nil,
                    hourly: hourly.forecast.map(hourReading),
                    daily: daily.forecast.map(dayReading)
                )
            }
            if includeMinute {
                let (current, minute) = try await WeatherKit.WeatherService.shared.weather(
                    for: location,
                    including: .current,
                    .minute
                )
                return WeatherKitResult(
                    current: reading(current),
                    minutes: minute.map { forecast in forecast.forecast.map(minuteSample) }
                )
            }
            let current = try await WeatherKit.WeatherService.shared.weather(for: location, including: .current)
            return WeatherKitResult(current: reading(current), minutes: nil)
        } catch {
            log.info("WeatherKit request failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    private static func reading(_ c: CurrentWeather) -> WeatherKitCurrentReading {
        WeatherKitCurrentReading(
            temperatureC: c.temperature.converted(to: .celsius).value,
            apparentTemperatureC: c.apparentTemperature.converted(to: .celsius).value,
            dewPointC: c.dewPoint.converted(to: .celsius).value,
            humidityFraction: c.humidity,
            windSpeedKph: c.wind.speed.converted(to: .kilometersPerHour).value,
            windGustKph: c.wind.gust?.converted(to: .kilometersPerHour).value,
            windDirectionDegrees: c.wind.direction.converted(to: .degrees).value,
            pressureHPa: c.pressure.converted(to: .hectopascals).value,
            pressureTrend: c.pressureTrend.rawValue,
            uvIndex: c.uvIndex.value,
            isDaylight: c.isDaylight,
            conditionRaw: c.condition.rawValue,
            cloudCoverFraction: c.cloudCover,
            asOf: c.date
        )
    }

    private static func hourReading(_ h: HourWeather) -> WeatherKitHourReading {
        WeatherKitHourReading(
            date: h.date,
            temperatureC: h.temperature.converted(to: .celsius).value,
            conditionRaw: h.condition.rawValue,
            isDaylight: h.isDaylight,
            precipitationChance: h.precipitationChance
        )
    }

    private static func dayReading(_ d: DayWeather) -> WeatherKitDayReading {
        WeatherKitDayReading(
            date: d.date,
            highC: d.highTemperature.converted(to: .celsius).value,
            lowC: d.lowTemperature.converted(to: .celsius).value
        )
    }

    private static func minuteSample(_ m: MinuteWeather) -> PrecipTimingMinute {
        // m/s to mm/h: x 1000 mm/m x 3600 s/h.
        let metersPerSecond = m.precipitationIntensity.converted(to: .metersPerSecond).value
        return PrecipTimingMinute(
            date: m.date,
            kindRaw: m.precipitation.rawValue,
            chance: m.precipitationChance,
            intensityMmPerHour: metersPerSecond * 3_600_000
        )
    }

    // MARK: Attribution

    private actor AttributionCache {
        var value: WeatherKitAttribution?
        func store(_ next: WeatherKitAttribution) { value = next }
    }

    private static let attributionCache = AttributionCache()

    static func attribution() async -> WeatherKitAttribution? {
        if let cached = await attributionCache.value { return cached }
        do {
            let a = try await WeatherKit.WeatherService.shared.attribution
            let value = WeatherKitAttribution(
                serviceName: a.serviceName,
                combinedMarkLightURL: a.combinedMarkLightURL,
                combinedMarkDarkURL: a.combinedMarkDarkURL,
                legalPageURL: a.legalPageURL,
                legalAttributionText: a.legalAttributionText
            )
            await attributionCache.store(value)
            return value
        } catch {
            log.info("WeatherKit attribution unavailable")
            return nil
        }
    }
}
