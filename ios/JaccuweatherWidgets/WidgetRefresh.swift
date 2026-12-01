import Foundation

/// One WeatherKit call (iPhone only) plus one small Open-Meteo forecast call for a
/// chosen place or for the app's snapshot. WeatherKit supplies the current reading,
/// the hourly forecast, and today's high and low when it answers; Open-Meteo fills
/// anything it did not and is the whole answer when WeatherKit fails or times out.
/// Failures leave the caller on the last snapshot.
enum WidgetCurrentRefresh {
    /// Hour slots kept on the snapshot: the current hour, the entry window, and the tile grid.
    static let maxHourSlots = 18

    static func fetch(name: String, latitude: Double, longitude: Double, locationId: String) async -> WidgetConditionsSnapshot? {
        await refresh(.shell(
            locationId: locationId,
            locationName: name,
            latitude: latitude,
            longitude: longitude
        ))
    }

    static func refresh(_ snapshot: WidgetConditionsSnapshot) async -> WidgetConditionsSnapshot? {
        #if os(iOS)
        // This file is also compiled for the Watch targets, which never use WeatherKit.
        async let appleWeather = WeatherKitClient.load(
            latitude: snapshot.latitude,
            longitude: snapshot.longitude,
            includeMinute: false,
            includeHourly: true,
            timeout: 10
        )
        let openMeteo = await refreshFromOpenMeteo(snapshot)
        guard let kit = await appleWeather else { return openMeteo }
        return applying(kit, to: openMeteo ?? snapshot, hasOpenMeteo: openMeteo != nil)
        #else
        return await refreshFromOpenMeteo(snapshot)
        #endif
    }

    #if os(iOS)
    /// Current fields, today's high and low, and the hourly forecast come from Apple
    /// Weather when it returned them. Anything it left out stays as Open-Meteo had it.
    private static func applying(
        _ kit: WeatherKitResult,
        to base: WidgetConditionsSnapshot,
        hasOpenMeteo: Bool
    ) -> WidgetConditionsSnapshot {
        let reading = kit.current
        let now = Date()
        let code = WeatherKitMapping.wmoCode(conditionRaw: reading.conditionRaw)
        var next = base
        next.temperatureF = WeatherKitMapping.fahrenheit(fromCelsius: reading.temperatureC)
        next.feelsLikeF = WeatherKitMapping.fahrenheit(fromCelsius: reading.apparentTemperatureC)
        next.weatherCode = code
        next.isDay = reading.isDaylight
        next.conditionText = WidgetWeatherCode.shortText(code)
        next.symbolName = WidgetWeatherCode.symbol(code: code, isDay: reading.isDaylight)
        next.usesAppleWeather = true
        if let day = kit.daily.flatMap({ WeatherKitMapping.today(in: $0, now: now) }) {
            next.highF = WeatherKitMapping.fahrenheit(fromCelsius: day.highC)
            next.lowF = WeatherKitMapping.fahrenheit(fromCelsius: day.lowC)
        }
        let slots = (kit.hourly ?? [])
            .filter { $0.date > now.addingTimeInterval(-3600) }
            .sorted { $0.date < $1.date }
            .prefix(maxHourSlots)
            .map { hour -> WidgetHourSlot in
                let hourCode = WeatherKitMapping.wmoCode(conditionRaw: hour.conditionRaw)
                return WidgetHourSlot(
                    date: hour.date,
                    label: WidgetClock.hourLabel(hour.date, utcOffsetSeconds: next.utcOffsetSeconds),
                    temperatureF: WeatherKitMapping.fahrenheit(fromCelsius: hour.temperatureC),
                    weatherCode: hourCode,
                    isDay: hour.isDaylight,
                    precipChance: Int((min(max(hour.precipitationChance, 0), 1) * 100).rounded())
                )
            }
        if !slots.isEmpty {
            next.hourly = Array(slots)
            if next.precipChance == nil { next.precipChance = slots.first?.precipChance }
            if !hasOpenMeteo || next.nextHoursHint.isEmpty {
                let rows = slots.filter { $0.date > now }.prefix(4).map { (label: $0.label, temp: $0.temperatureF, chance: $0.precipChance) }
                next.nextHoursHint = WidgetClock.hint(times: Array(rows))
            }
        }
        if !hasOpenMeteo { next.fetchedAt = now }
        return next
    }
    #endif

    private static func refreshFromOpenMeteo(_ snapshot: WidgetConditionsSnapshot) async -> WidgetConditionsSnapshot? {
        guard let url = forecastURL(for: snapshot) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            return merged(snapshot, payload)
        } catch {
            return nil
        }
    }

    private static func forecastURL(for snapshot: WidgetConditionsSnapshot) -> URL? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(snapshot.latitude)),
            URLQueryItem(name: "longitude", value: String(snapshot.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,precipitation_probability"),
            URLQueryItem(name: "hourly", value: hourlyFields),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code"),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        return components?.url
    }

    #if os(iOS)
    private static let hourlyFields = "temperature_2m,precipitation_probability,weather_code,is_day"
    #else
    private static let hourlyFields = "temperature_2m,precipitation_probability"
    #endif

    private static func merged(_ snapshot: WidgetConditionsSnapshot, _ payload: Payload) -> WidgetConditionsSnapshot? {
        guard let current = payload.current, current.temperature2m != nil else { return nil }
        let offset = payload.utcOffsetSeconds ?? 0
        let isDay = (current.isDay ?? (snapshot.isDay ? 1 : 0)) != 0
        let code = current.weatherCode ?? snapshot.weatherCode
        var next = snapshot
        next.temperatureF = current.temperature2m
        next.feelsLikeF = current.apparentTemperature ?? snapshot.feelsLikeF
        next.weatherCode = code
        next.isDay = isDay
        next.conditionText = WidgetWeatherCode.shortText(code)
        next.symbolName = WidgetWeatherCode.symbol(code: code, isDay: isDay)
        if let chance = current.precipitationProbability {
            next.precipChance = Int(chance.rounded())
        }
        if let daily = payload.daily {
            let today = todayString(offset: offset)
            let index = daily.time.firstIndex(of: today) ?? 0
            if daily.temperature2mMax.indices.contains(index) {
                next.highF = daily.temperature2mMax[index] ?? snapshot.highF
            }
            if daily.temperature2mMin.indices.contains(index) {
                next.lowF = daily.temperature2mMin[index] ?? snapshot.lowF
            }
        }
        if let hint = nextHours(payload.hourly, offset: offset), !hint.isEmpty {
            next.nextHoursHint = hint
        }
        #if os(iOS)
        // The hourly tiles and timeline entries are iPhone widget only.
        next.utcOffsetSeconds = offset
        next.usesAppleWeather = nil
        let slots = hourSlots(payload.hourly, offset: offset, fallbackIsDay: isDay)
        if !slots.isEmpty { next.hourly = slots }
        #endif
        next.fetchedAt = Date()
        return next
    }

    #if os(iOS)
    /// Open-Meteo hours from the current hour on, with 12-hour place-local labels.
    private static func hourSlots(_ hourly: Hourly?, offset: Int, fallbackIsDay: Bool) -> [WidgetHourSlot] {
        guard let hourly else { return [] }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: offset) ?? .gmt
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let cutoff = Date().addingTimeInterval(-3600)
        var slots: [WidgetHourSlot] = []
        for (index, stamp) in hourly.time.enumerated() {
            guard let date = parser.date(from: String(stamp.prefix(16))), date > cutoff else { continue }
            let temp = hourly.temperature2m.indices.contains(index) ? hourly.temperature2m[index] : nil
            let chance = hourly.precipitationProbability.indices.contains(index)
                ? hourly.precipitationProbability[index].map { Int($0.rounded()) }
                : nil
            let code = hourly.weatherCode.flatMap { $0.indices.contains(index) ? $0[index] : nil }.flatMap { $0 }
            let day = hourly.isDay.flatMap { $0.indices.contains(index) ? $0[index] : nil }.flatMap { $0 }
            slots.append(WidgetHourSlot(
                date: date,
                label: WidgetClock.hourLabel(date, utcOffsetSeconds: offset),
                temperatureF: temp,
                weatherCode: code.map { Int($0.rounded()) },
                isDay: day.map { $0 != 0 } ?? fallbackIsDay,
                precipChance: chance
            ))
            if slots.count == maxHourSlots { break }
        }
        return slots
    }
    #endif

    private static func todayString(offset: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func nextHours(_ hourly: Hourly?, offset: Int) -> String? {
        guard let hourly else { return nil }
        let zone = TimeZone(secondsFromGMT: offset) ?? .gmt
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = zone
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = zone
        clock.dateFormat = "h:mm a"
        let now = Date().addingTimeInterval(-30 * 60)
        var rows: [(label: String, temp: Double?, chance: Int?)] = []
        for (index, stamp) in hourly.time.enumerated() {
            guard let date = parser.date(from: String(stamp.prefix(16))), date >= now else { continue }
            let temp = hourly.temperature2m.indices.contains(index) ? hourly.temperature2m[index] : nil
            let chance = hourly.precipitationProbability.indices.contains(index)
                ? hourly.precipitationProbability[index].map { Int($0.rounded()) }
                : nil
            rows.append((clock.string(from: date), temp, chance))
            if rows.count == 5 { break }
        }
        if rows.count > 1 { rows.removeFirst() }
        let hint = WidgetClock.hint(times: rows)
        return hint.isEmpty ? nil : hint
    }
}

private struct Payload: Decodable {
    let utcOffsetSeconds: Int?
    let current: Current?
    let hourly: Hourly?
    let daily: Daily?

    enum CodingKeys: String, CodingKey {
        case utcOffsetSeconds = "utc_offset_seconds"
        case current
        case hourly
        case daily
    }
}

private struct Current: Decodable {
    let temperature2m: Double?
    let apparentTemperature: Double?
    let weatherCode: Int?
    let isDay: Int?
    let precipitationProbability: Double?

    enum CodingKeys: String, CodingKey {
        case temperature2m = "temperature_2m"
        case apparentTemperature = "apparent_temperature"
        case weatherCode = "weather_code"
        case isDay = "is_day"
        case precipitationProbability = "precipitation_probability"
    }
}

private struct Hourly: Decodable {
    let time: [String]
    let temperature2m: [Double?]
    let precipitationProbability: [Double?]
    let weatherCode: [Double?]?
    let isDay: [Double?]?

    enum CodingKeys: String, CodingKey {
        case time
        case temperature2m = "temperature_2m"
        case precipitationProbability = "precipitation_probability"
        case weatherCode = "weather_code"
        case isDay = "is_day"
    }
}

private struct Daily: Decodable {
    let time: [String]
    let temperature2mMax: [Double?]
    let temperature2mMin: [Double?]

    enum CodingKeys: String, CodingKey {
        case time
        case temperature2mMax = "temperature_2m_max"
        case temperature2mMin = "temperature_2m_min"
    }
}
