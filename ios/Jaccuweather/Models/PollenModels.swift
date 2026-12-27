import Foundation

/// Normalized pollen/AQI payload, aligned with Worker `/api/pollen`.
/// Open-Meteo fills AQI + species fields it actually reports. Google/Tomorrow
/// must not invent alder/birch/olive from category TREE.
struct PollenSnapshot: Equatable {
    var source: String
    var usAqi: Double?
    var treePollen: Double?
    var grassPollen: Double?
    var weedPollen: Double?
    var alderPollen: Double?
    var birchPollen: Double?
    var olivePollen: Double?
    var mugwortPollen: Double?
    var ragweedPollen: Double?
    var daily: [PollenDay]

    var hasAnyPollen: Bool {
        [treePollen, grassPollen, weedPollen, alderPollen, birchPollen, olivePollen, mugwortPollen, ragweedPollen]
            .contains { value in
                if let value { return !value.isNaN } else { return false }
            }
    }

    var maxPollen: Double? {
        let values = [treePollen, grassPollen, weedPollen, alderPollen, birchPollen, olivePollen, mugwortPollen, ragweedPollen]
            .compactMap { $0 }
        return values.max()
    }
}

/// US AQI bands from the website `displayAirQuality` path.
/// The integer on screen is the rounded reading, and the band uses that same integer.
struct USAQIDisplay: Equatable {
    let value: Int
    let category: String
    let colorToken: String

    static func from(current: JSONMap?) -> USAQIDisplay? {
        from(value: current?.number("us_aqi"))
    }

    static func from(value raw: Double?) -> USAQIDisplay? {
        guard let raw, raw.isFinite, raw >= 0 else { return nil }
        let value = Int(raw.rounded())
        switch value {
        case ...50: return USAQIDisplay(value: value, category: "Good", colorToken: "green")
        case ...100: return USAQIDisplay(value: value, category: "Moderate", colorToken: "yellow")
        case ...150: return USAQIDisplay(value: value, category: "Unhealthy for Sensitive Groups", colorToken: "orange")
        case ...200: return USAQIDisplay(value: value, category: "Unhealthy", colorToken: "red")
        case ...300: return USAQIDisplay(value: value, category: "Very Unhealthy", colorToken: "purple")
        default: return USAQIDisplay(value: value, category: "Hazardous", colorToken: "maroon")
        }
    }
}

/// Copies Open-Meteo `us_aqi` onto a Google or Tomorrow payload that omitted it.
/// An existing finite reading stays put, and pollen fields plus the source label stay put.
enum PollenUsAqi {
    static func merge(primary: JSONMap, openMeteo: JSONMap) -> JSONMap {
        if let existing = primary.map("current").number("us_aqi"), existing.isFinite {
            return primary
        }
        guard let aqi = openMeteo.map("current").number("us_aqi"), aqi.isFinite else {
            return primary
        }
        var root = primary.raw
        var current = JSONMap(root["current"]).raw
        current["us_aqi"] = aqi
        root["current"] = current
        return JSONMap(root)
    }

    static func stripping(_ pollen: JSONMap) -> JSONMap {
        var root = pollen.raw
        if root["current"] != nil {
            var current = JSONMap(root["current"]).raw
            current.removeValue(forKey: "us_aqi")
            root["current"] = current
        }
        if root["hourly"] != nil {
            var hourly = JSONMap(root["hourly"]).raw
            hourly.removeValue(forKey: "us_aqi")
            root["hourly"] = hourly
        }
        return JSONMap(root)
    }
}

/// Null pollen is not a measured zero. A provider that reported the plant with
/// no index can still be shown as None.
enum PollenReading {
    static func countText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(Int(value.rounded()))
    }

    static func levelText(_ value: Double?, nullAsNone: Bool) -> String {
        guard let value, value.isFinite else { return nullAsNone ? "None" : "n/a" }
        if value <= 0 { return "None" }
        if value <= 20 { return "Low" }
        if value <= 80 { return "Moderate" }
        if value <= 200 { return "High" }
        return "Very High"
    }

    /// Strongest measured label. Unreported text ("n/a", blanks) does not compete.
    /// "None" is a measured zero and can be the result.
    static func worstLabel(_ labels: [String]) -> String? {
        let rank = ["none": 0, "low": 1, "moderate": 2, "high": 3, "very high": 4]
        var bestRank = -1
        var best: String?
        for label in labels {
            let shown = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = rank[shown.lowercased()], value > bestRank else { continue }
            bestRank = value
            best = shown
        }
        return best
    }
}

struct PollenDay: Identifiable, Equatable {
    var id: String { time }
    let time: String
    let grass: Double?
    let weed: Double?
    let tree: Double?
}

struct OpenMeteoAirQuality: Decodable {
    let current: CurrentAir?
    let hourly: HourlyPollen?

    struct CurrentAir: Decodable {
        let usAqi: Double?
        let alderPollen: Double?
        let birchPollen: Double?
        let grassPollen: Double?
        let mugwortPollen: Double?
        let olivePollen: Double?
        let ragweedPollen: Double?

        enum CodingKeys: String, CodingKey {
            case usAqi = "us_aqi"
            case alderPollen = "alder_pollen"
            case birchPollen = "birch_pollen"
            case grassPollen = "grass_pollen"
            case mugwortPollen = "mugwort_pollen"
            case olivePollen = "olive_pollen"
            case ragweedPollen = "ragweed_pollen"
        }
    }

    struct HourlyPollen: Decodable {
        let time: [String]
        let grassPollen: [Double?]?
        let alderPollen: [Double?]?
        let birchPollen: [Double?]?
        let mugwortPollen: [Double?]?
        let olivePollen: [Double?]?
        let ragweedPollen: [Double?]?

        enum CodingKeys: String, CodingKey {
            case time
            case grassPollen = "grass_pollen"
            case alderPollen = "alder_pollen"
            case birchPollen = "birch_pollen"
            case mugwortPollen = "mugwort_pollen"
            case olivePollen = "olive_pollen"
            case ragweedPollen = "ragweed_pollen"
        }
    }

    func snapshot(source: String = "open-meteo") -> PollenSnapshot {
        let current = current
        let days: [PollenDay] = (hourly?.time ?? []).prefix(5).enumerated().map { index, time in
            PollenDay(
                time: time,
                grass: hourly?.grassPollen?[safe: index] ?? nil,
                weed: hourly?.mugwortPollen?[safe: index] ?? hourly?.ragweedPollen?[safe: index] ?? nil,
                tree: hourly?.alderPollen?[safe: index] ?? hourly?.birchPollen?[safe: index] ?? hourly?.olivePollen?[safe: index] ?? nil
            )
        }
        return PollenSnapshot(
            source: source,
            usAqi: current?.usAqi,
            treePollen: nil,
            grassPollen: current?.grassPollen,
            weedPollen: current?.mugwortPollen ?? current?.ragweedPollen,
            alderPollen: current?.alderPollen,
            birchPollen: current?.birchPollen,
            olivePollen: current?.olivePollen,
            mugwortPollen: current?.mugwortPollen,
            ragweedPollen: current?.ragweedPollen,
            daily: days
        )
    }
}


struct PollutantReading: Equatable, Identifiable {
    var id: String { label }
    let label: String
    let value: Double
    let valueText: String
    let unit: String
}

struct DailyAQIItem: Equatable, Identifiable {
    var id: String { date }
    let date: String
    let value: Int
    let category: String
    let colorToken: String

    var shortCategory: String {
        switch category {
        case "Unhealthy for Sensitive Groups": return "Sensitive"
        case "Very Unhealthy": return "Very Unhealthy"
        default: return category
        }
    }
}

struct AirQualityBreakdown: Equatable {
    let current: USAQIDisplay?
    let pollutants: [PollutantReading]
    let daily: [DailyAQIItem]

    var pm25Text: String? {
        pollutants.first(where: { $0.label == "PM2.5" }).map { "\($0.valueText) \($0.unit)" }
    }

    var rowDetail: String {
        guard let current else { return "" }
        if let pm25Text {
            return "\(current.category) · PM2.5 \(pm25Text)"
        }
        return current.category
    }

    static func formatValue(_ raw: Double, allowDecimal: Bool) -> String {
        if allowDecimal, raw < 10 {
            let rounded = (raw * 10).rounded() / 10
            if rounded.truncatingRemainder(dividingBy: 1) == 0 {
                return String(Int(rounded))
            }
            return String(format: "%.1f", rounded)
        }
        return String(Int(raw.rounded()))
    }

    static func from(pollen: JSONMap?) -> AirQualityBreakdown {
        guard let pollen else {
            return AirQualityBreakdown(current: nil, pollutants: [], daily: [])
        }
        let currentMap = pollen.map("current")
        let currentAQI = USAQIDisplay.from(current: currentMap)

        let specs: [(label: String, key: String, unit: String, allowDecimal: Bool, requirePositive: Bool)] = [
            ("PM2.5", "pm2_5", "µg/m³", true, false),
            ("PM10", "pm10", "µg/m³", false, false),
            ("Ozone", "ozone", "µg/m³", false, false),
            ("NO2", "nitrogen_dioxide", "µg/m³", false, false),
            ("SO2", "sulphur_dioxide", "µg/m³", false, false),
            ("CO", "carbon_monoxide", "µg/m³", false, false),
            ("Dust", "dust", "µg/m³", false, true)
        ]

        var readings: [PollutantReading] = []
        for spec in specs {
            guard let raw = currentMap.number(spec.key), raw.isFinite, raw >= 0 else { continue }
            if spec.requirePositive && raw <= 0 { continue }
            readings.append(PollutantReading(
                label: spec.label,
                value: raw,
                valueText: formatValue(raw, allowDecimal: spec.allowDecimal),
                unit: spec.unit
            ))
        }

        let hourly = pollen.map("hourly")
        let times = hourly.strings("time")
        let values = hourly.numbers("us_aqi")
        var dayOrder: [String] = []
        var dayMax: [String: Double] = [:]

        for idx in 0..<min(times.count, values.count) {
            let stamp = times[idx]
            guard stamp.count >= 10, let value = values[idx], value.isFinite, value >= 0 else { continue }
            let dayKey = String(stamp.prefix(10))
            if dayMax[dayKey] == nil {
                dayOrder.append(dayKey)
                dayMax[dayKey] = value
            } else if value > (dayMax[dayKey] ?? -1) {
                dayMax[dayKey] = value
            }
        }

        var dailyItems: [DailyAQIItem] = []
        for dayKey in dayOrder.prefix(5) {
            guard let rawMax = dayMax[dayKey], let display = USAQIDisplay.from(value: rawMax) else { continue }
            dailyItems.append(DailyAQIItem(
                date: dayKey,
                value: display.value,
                category: display.category,
                colorToken: display.colorToken
            ))
        }

        return AirQualityBreakdown(current: currentAQI, pollutants: readings, daily: dailyItems)
    }
}

struct DailyUVItem: Equatable, Identifiable {
    var id: String { date }
    let date: String
    let peak: Double
    let label: String
    let colorToken: String

    var peakRounded: Int { Int(peak.rounded()) }
}

struct UVHealthSummary: Equatable {
    let peak: Double?
    let peakRounded: Int?
    let label: String
    let colorToken: String
    let windowText: String?
    let detail: String
    let daily: [DailyUVItem]

    static func band(for uv: Double) -> (label: String, colorToken: String) {
        if uv < 3 { return ("Low", "green") }
        if uv < 6 { return ("Moderate", "yellow") }
        if uv < 8 { return ("High", "orange") }
        if uv < 11 { return ("Very High", "red") }
        return ("Extreme", "red")
    }

    static func formatHour12(_ hour: Int) -> String {
        let clamped = ((hour % 24) + 24) % 24
        if clamped == 0 { return "12 AM" }
        if clamped < 12 { return "\(clamped) AM" }
        if clamped == 12 { return "12 PM" }
        return "\(clamped - 12) PM"
    }

    static func uvWindow(times: [String], values: [Double?], datePrefix: String, threshold: Double = 3.0) -> String? {
        var qualifyingHours: [Int] = []
        for idx in 0..<min(times.count, values.count) {
            let stamp = times[idx]
            guard stamp.hasPrefix(datePrefix), stamp.count >= 13,
                  let uv = values[idx], uv.isFinite, uv >= threshold else { continue }
            let hourStart = stamp.index(stamp.startIndex, offsetBy: 11)
            let hourEnd = stamp.index(stamp.startIndex, offsetBy: 13)
            if let hour = Int(stamp[hourStart..<hourEnd]), (0...23).contains(hour) {
                qualifyingHours.append(hour)
            }
        }
        guard let first = qualifyingHours.min(), let last = qualifyingHours.max() else { return nil }
        if first == last {
            return formatHour12(first)
        }
        return "\(formatHour12(first))–\(formatHour12(last))"
    }

    static func from(weather: WeatherBundle) -> UVHealthSummary {
        let dailyMap = weather.daily
        let hourlyMap = weather.hourly
        let dailyTimes = dailyMap.strings("time")
        let dailyUV = dailyMap.numbers("uv_index_max")
        let hourlyTimes = hourlyMap.strings("time")
        let hourlyUV = hourlyMap.numbers("uv_index")
        let today = weather.todayIndex

        func peakForDay(index: Int, date: String) -> Double? {
            if let raw = dailyUV[safe: index] ?? nil, raw.isFinite, raw >= 0 {
                return raw
            }
            var best: Double?
            for idx in 0..<min(hourlyTimes.count, hourlyUV.count) {
                guard hourlyTimes[idx].hasPrefix(date), let uv = hourlyUV[idx], uv.isFinite, uv >= 0 else { continue }
                if best == nil || uv > best! { best = uv }
            }
            return best
        }

        var items: [DailyUVItem] = []
        if today < dailyTimes.count {
            let end = min(dailyTimes.count, today + 5)
            for idx in today..<end {
                let date = dailyTimes[idx]
                guard let peak = peakForDay(index: idx, date: date) else { continue }
                let b = band(for: peak)
                items.append(DailyUVItem(date: date, peak: peak, label: b.label, colorToken: b.colorToken))
            }
        }

        let todayStr = dailyTimes[safe: today] ?? ""
        let todayPeak = todayStr.isEmpty ? nil : peakForDay(index: today, date: todayStr)
        let window = todayStr.isEmpty ? nil : uvWindow(times: hourlyTimes, values: hourlyUV, datePrefix: todayStr)

        guard let peak = todayPeak else {
            return UVHealthSummary(peak: nil, peakRounded: nil, label: "No data", colorToken: "muted", windowText: nil, detail: "", daily: items)
        }
        let b = band(for: peak)
        let rounded = Int(peak.rounded())
        let detail: String
        if let window {
            detail = "Peak \(rounded) · \(window)"
        } else if peak < 3 {
            detail = "Peak \(rounded) · Low all day"
        } else {
            detail = "Peak \(rounded)"
        }
        return UVHealthSummary(peak: peak, peakRounded: rounded, label: b.label, colorToken: b.colorToken, windowText: window, detail: detail, daily: items)
    }
}

struct AirComfortSummary: Equatable {
    let label: String
    let mode: String
    let colorToken: String
    let icon: String
    let feelsLike: Double?
    let dewPoint: Double?
    let humidity: Double?
    let windSpeed: Double?
    let feelsLikeMin: Double?
    let feelsLikeMax: Double?
    let dewPointMin: Double?
    let dewPointMax: Double?

    var detail: String {
        var parts: [String] = []
        if let feelsLike, feelsLike.isFinite {
            parts.append("Feels \(Int(feelsLike.rounded()))°")
        }
        if let dewPoint, dewPoint.isFinite {
            parts.append("Dew \(Int(dewPoint.rounded()))°")
        }
        return parts.joined(separator: " · ")
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    static func classify(feelsLike: Double?, dewPoint: Double?) -> (label: String, mode: String, colorToken: String, icon: String) {
        if let feels = finite(feelsLike) {
            if feels <= 0 { return ("Extreme Cold", "cold", "red", "thermometer") }
            if feels <= 20 { return ("Very Cold", "cold", "orange", "thermometer") }
            if feels <= 32 { return ("Freezing", "cold", "blue", "thermometer") }
            if feels <= 45 { return ("Chilly", "cold", "blue", "thermometer") }
            if feels >= 100 { return ("Dangerous Heat", "heat", "red", "thermometer") }
            if feels >= 90 { return ("Heat Stress", "heat", "orange", "thermometer") }
        }
        if let dew = finite(dewPoint) {
            if dew < 30 { return ("Dry", "dewPoint", "blue", "humidity") }
            if dew < 55 { return ("Comfortable", "dewPoint", "green", "humidity") }
            if dew < 65 { return ("Humid", "dewPoint", "yellow", "humidity") }
            if dew < 70 { return ("Muggy", "dewPoint", "orange", "humidity") }
            return ("Oppressive", "dewPoint", "red", "humidity")
        }
        if finite(feelsLike) != nil {
            return ("Comfortable", "unknown", "green", "thermometer")
        }
        return ("No data", "unknown", "muted", "thermometer")
    }

    static func from(weather: WeatherBundle) -> AirComfortSummary {
        let current = weather.current
        let daily = weather.daily
        let hourly = weather.hourly
        let today = weather.todayIndex

        let feelsLike = finite(current.number("apparent_temperature")) ?? finite(current.number("temperature_2m"))
        let dewPoint = finite(current.number("dewpoint_2m")) ?? finite(current.number("dew_point_2m"))
        let humidity = finite(current.number("relative_humidity_2m"))
        let windSpeed = finite(current.number("wind_speed_10m"))

        let feelsMin = finite(daily.numbers("apparent_temperature_min")[safe: today] ?? nil)
        let feelsMax = finite(daily.numbers("apparent_temperature_max")[safe: today] ?? nil)

        var dewMin: Double?
        var dewMax: Double?
        if let todayStr = daily.strings("time")[safe: today], !todayStr.isEmpty {
            let times = hourly.strings("time")
            let dewNorm = hourly.numbers("dewpoint_2m")
            let dewRaw = hourly.numbers("dew_point_2m")
            let dewSeries = !dewNorm.isEmpty ? dewNorm : dewRaw
            for idx in 0..<min(times.count, dewSeries.count) {
                guard times[idx].hasPrefix(todayStr), let val = finite(dewSeries[idx]) else { continue }
                dewMin = dewMin.map { min($0, val) } ?? val
                dewMax = dewMax.map { max($0, val) } ?? val
            }
        }

        let cls = classify(feelsLike: feelsLike, dewPoint: dewPoint)
        return AirComfortSummary(
            label: cls.label,
            mode: cls.mode,
            colorToken: cls.colorToken,
            icon: cls.icon,
            feelsLike: feelsLike,
            dewPoint: dewPoint,
            humidity: humidity,
            windSpeed: windSpeed,
            feelsLikeMin: feelsMin,
            feelsLikeMax: feelsMax,
            dewPointMin: dewMin,
            dewPointMax: dewMax
        )
    }
}

struct MosquitoSummary: Equatable {
    let label: String
    let score: Int?
    let colorToken: String
    let drivers: [String]
    let detail: String
    let highTemp: Double?
    let avgHumidity: Double?
    let dewPoint: Double?
    let maxWind: Double?
    let rain48h: Double

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    static func evaluate(
        highTemp: Double?,
        currentTemp: Double?,
        avgHumidity: Double?,
        dewPoint: Double?,
        maxWind: Double?,
        rain48h: Double
    ) -> MosquitoSummary {
        let high = finite(highTemp)
        let current = finite(currentTemp)
        let humidity = finite(avgHumidity)
        let dew = finite(dewPoint)
        let wind = finite(maxWind)
        let rain = rain48h.isFinite && rain48h >= 0 ? rain48h : 0

        guard let effectiveHigh = high ?? current else {
            return MosquitoSummary(
                label: "No data",
                score: nil,
                colorToken: "muted",
                drivers: [],
                detail: "",
                highTemp: high,
                avgHumidity: humidity,
                dewPoint: dew,
                maxWind: wind,
                rain48h: rain
            )
        }

        if effectiveHigh < 50 || ((current ?? 999) < 45 && effectiveHigh < 55) {
            let coldDriver = "Cold · \(Int(effectiveHigh.rounded()))°"
            return MosquitoSummary(
                label: "None",
                score: 0,
                colorToken: "muted",
                drivers: [coldDriver],
                detail: coldDriver,
                highTemp: high,
                avgHumidity: humidity,
                dewPoint: dew,
                maxWind: wind,
                rain48h: rain
            )
        }

        var score = 0
        var drivers: [String] = []

        if effectiveHigh >= 70 {
            score += 2
            drivers.append("Warm")
        } else if effectiveHigh >= 60 {
            score += 1
            drivers.append("Mild")
        }

        if (dew ?? -999) >= 60 || (humidity ?? -1) >= 70 {
            score += 2
            drivers.append("Humid")
        } else if (dew ?? -999) >= 50 || (humidity ?? -1) >= 55 {
            score += 1
        }

        if rain >= 0.25 {
            score += 2
            drivers.append("Recent rain")
        } else if rain >= 0.05 {
            score += 1
            drivers.append("Damp ground")
        }

        if let wind {
            if wind <= 10 {
                score += 1
                drivers.append("Calm wind")
            } else if wind >= 18 {
                score -= 2
                drivers.append("Windy")
            } else if wind >= 13 {
                score -= 1
                drivers.append("Breezy")
            }
        }

        let clamped = max(0, min(8, score))
        let label: String
        let colorToken: String
        switch clamped {
        case ...1:
            label = "Low"
            colorToken = "green"
        case 2...3:
            label = "Moderate"
            colorToken = "yellow"
        case 4...5:
            label = "High"
            colorToken = "orange"
        default:
            label = "Very High"
            colorToken = "red"
        }

        let topDrivers = Array(drivers.prefix(2))
        return MosquitoSummary(
            label: label,
            score: clamped,
            colorToken: colorToken,
            drivers: topDrivers,
            detail: topDrivers.joined(separator: " · "),
            highTemp: high,
            avgHumidity: humidity,
            dewPoint: dew,
            maxWind: wind,
            rain48h: rain
        )
    }

    static func from(weather: WeatherBundle, avgHumidity: Double? = nil, maxWind: Double? = nil) -> MosquitoSummary {
        let daily = weather.daily
        let current = weather.current
        let today = weather.todayIndex

        let high = finite(daily.numbers("temperature_2m_max")[safe: today] ?? nil)
        let currentTemp = finite(current.number("temperature_2m"))
        let dew = finite(current.number("dewpoint_2m")) ?? finite(current.number("dew_point_2m"))
        let humidity = finite(avgHumidity) ?? finite(current.number("relative_humidity_2m"))
        let wind = finite(maxWind)
            ?? finite(daily.numbers("wind_speed_10m_max")[safe: today] ?? nil)
            ?? finite(current.number("wind_speed_10m"))

        let precipArr = daily.numbers("precipitation_sum")
        var rain48h = 0.0
        if !precipArr.isEmpty {
            let start = max(0, today - 2)
            let end = min(precipArr.count - 1, today)
            if start <= end {
                for idx in start...end {
                    if let val = finite(precipArr[idx]), val > 0 {
                        rain48h += val
                    }
                }
            }
        }

        return evaluate(
            highTemp: high,
            currentTemp: currentTemp,
            avgHumidity: humidity,
            dewPoint: dew,
            maxWind: wind,
            rain48h: rain48h
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
