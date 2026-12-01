import Foundation

/// Plain values for one current-conditions reading, in the units the source reports.
/// Foundation only, so it compiles in the app, the widget extension, and the macOS test runner.
struct WeatherKitCurrentReading: Equatable {
    var temperatureC: Double
    var apparentTemperatureC: Double
    var dewPointC: Double
    /// 0...1
    var humidityFraction: Double
    var windSpeedKph: Double
    var windGustKph: Double?
    /// Meteorological: the direction the wind comes FROM.
    var windDirectionDegrees: Double?
    var pressureHPa: Double
    /// "rising", "falling", or "steady".
    var pressureTrend: String
    var uvIndex: Int
    var isDaylight: Bool
    /// `WeatherCondition.rawValue`, for example "partlyCloudy".
    var conditionRaw: String
    /// 0...1
    var cloudCoverFraction: Double?
    var asOf: Date
}

/// One hour of the WeatherKit hourly forecast, in the units WeatherKit reports.
struct WeatherKitHourReading: Equatable {
    var date: Date
    var temperatureC: Double
    var conditionRaw: String
    var isDaylight: Bool
    /// 0...1
    var precipitationChance: Double
}

/// One day of the WeatherKit daily forecast. `date` is the start of the place's day.
struct WeatherKitDayReading: Equatable {
    var date: Date
    var highC: Double
    var lowC: Double
}

enum WeatherKitMapping {
    /// Every `WeatherCondition` raw value. Tests walk this list.
    static let allConditionRaws: [String] = [
        "blowingDust", "clear", "cloudy", "foggy", "haze", "mostlyClear", "mostlyCloudy",
        "partlyCloudy", "smoky", "breezy", "windy", "drizzle", "heavyRain", "isolatedThunderstorms",
        "rain", "sunShowers", "scatteredThunderstorms", "strongStorms", "thunderstorms",
        "frigid", "hail", "hot", "flurries", "sleet", "snow", "sunFlurries", "wintryMix",
        "blizzard", "blowingSnow", "freezingDrizzle", "freezingRain", "heavySnow",
        "hurricane", "tropicalStorm"
    ]

    /// WMO weather interpretation code used by the existing Meteocons table.
    static func wmoCode(conditionRaw: String) -> Int {
        switch conditionRaw {
        case "clear": return 0
        case "mostlyClear": return 1
        case "partlyCloudy": return 2
        case "mostlyCloudy", "cloudy": return 3
        case "foggy", "haze", "smoky", "blowingDust": return 45
        case "drizzle": return 51
        case "freezingDrizzle": return 56
        case "rain", "sunShowers": return 61
        case "heavyRain": return 65
        case "freezingRain", "sleet", "wintryMix": return 66
        case "flurries", "sunFlurries": return 71
        case "snow": return 73
        case "heavySnow", "blizzard", "blowingSnow": return 75
        case "isolatedThunderstorms", "scatteredThunderstorms", "thunderstorms",
             "strongStorms", "tropicalStorm", "hurricane": return 95
        case "hail": return 96
        case "breezy", "windy", "hot", "frigid": return 1
        default: return 3
        }
    }

    static func fahrenheit(fromCelsius c: Double) -> Double { c * 9 / 5 + 32 }

    static func mph(fromKph kph: Double) -> Double { kph / 1.609344 }

    static func percent(fromFraction f: Double) -> Int {
        Int((min(max(f, 0), 1) * 100).rounded())
    }

    /// The app converts surface pressure with this factor. Keep one copy for tests.
    static func inHg(fromHPa hpa: Double) -> Double { hpa * 0.02953 }

    static func pressureTrendLabel(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "rising": return "Rising"
        case "falling": return "Falling"
        case "steady": return "Steady"
        default: return nil
        }
    }

    /// Returns an Open-Meteo shaped `current` dictionary (°F, mph, hPa) with the
    /// reading laid over it. Keys the reading does not cover stay as they were.
    static func overlay(current: [String: Any], with r: WeatherKitCurrentReading) -> [String: Any] {
        var out = current
        out["temperature_2m"] = fahrenheit(fromCelsius: r.temperatureC)
        out["apparent_temperature"] = fahrenheit(fromCelsius: r.apparentTemperatureC)
        out["relative_humidity_2m"] = percent(fromFraction: r.humidityFraction)
        let dew = fahrenheit(fromCelsius: r.dewPointC)
        out["dewpoint_2m"] = dew
        out["dew_point_2m"] = dew
        out["wind_speed_10m"] = mph(fromKph: r.windSpeedKph)
        if let gust = r.windGustKph {
            out["wind_gusts_10m"] = mph(fromKph: gust)
        }
        if let direction = r.windDirectionDegrees {
            out["wind_direction_10m"] = direction
        }
        // Stays in hPa. DerivedForecast converts to inHg.
        out["surface_pressure"] = r.pressureHPa
        out["uv_index"] = r.uvIndex
        out["is_day"] = r.isDaylight ? 1 : 0
        out["weather_code"] = wmoCode(conditionRaw: r.conditionRaw)
        if let cloud = r.cloudCoverFraction {
            out["cloud_cover"] = percent(fromFraction: cloud)
        }
        return out
    }

    /// The day that holds `now`: the last day that starts at or before it, else the first.
    static func today(in days: [WeatherKitDayReading], now: Date) -> WeatherKitDayReading? {
        let sorted = days.sorted { $0.date < $1.date }
        return sorted.last { $0.date <= now } ?? sorted.first
    }
}
