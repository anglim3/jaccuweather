import Foundation

/// One Open-Meteo hourly row, reduced to what the timing line needs.
struct PrecipTimingHour: Equatable {
    /// Naive place-local stamp, for example "2025-03-01T16:00".
    var time: String
    /// Already formatted 12-hour clock, for example "4:00 PM".
    var clock: String
    var precip: Double?
    var snow: Double?
}

/// One minute of a minute-by-minute precipitation forecast.
struct PrecipTimingMinute: Equatable {
    var date: Date
    /// Precipitation kind: none, rain, snow, sleet, hail, mixed.
    var kindRaw: String
    /// 0...1
    var chance: Double
    var intensityMmPerHour: Double
}

enum PrecipTimingCopy {
    static let noneLine = "No precipitation expected in the next 48 hours"

    /// The Open-Meteo 48-hour line. `firstIsCurrent` is true when the first row is the current hour.
    static func hourlyLine(hours: [PrecipTimingHour], firstIsCurrent: Bool = true) -> String {
        guard let index = hours.firstIndex(where: { ($0.precip ?? 0) > 0 }) else { return noneLine }
        let first = hours[index]
        let kind = (first.snow ?? 0) > 0 ? "Snow" : "Rain"
        if index == 0 && firstIsCurrent {
            return "\(kind) is currently falling"
        }
        return "\(kind) expected around \(first.clock)"
    }

    static func minuteLine(minutes: [PrecipTimingMinute], now: Date, utcOffsetSeconds: Int) -> String? {
        guard let first = minutes.first(where: isWet) else { return nil }
        let kind = label(first.kindRaw)
        if first.date.timeIntervalSince(now) <= 5 * 60 {
            return "\(kind) is currently falling"
        }
        return "\(kind) expected around \(clock(first.date, utcOffsetSeconds: utcOffsetSeconds))"
    }

    static func combinedLine(
        minutes: [PrecipTimingMinute]?,
        hours: [PrecipTimingHour],
        now: Date,
        utcOffsetSeconds: Int
    ) -> String {
        guard let minutes else { return hourlyLine(hours: hours) }
        if let line = minuteLine(minutes: minutes, now: now, utcOffsetSeconds: utcOffsetSeconds) {
            return line
        }
        if minutes.isEmpty { return hourlyLine(hours: hours) }
        // The next hour is dry by minute data. Only look at hours that start an hour or more from now.
        let cutoff = now.addingTimeInterval(60 * 60)
        let later = hours.filter { hour in
            guard let start = startDate(hour.time, utcOffsetSeconds: utcOffsetSeconds) else { return false }
            return start >= cutoff
        }
        return hourlyLine(hours: later, firstIsCurrent: false)
    }

    static func isWet(_ minute: PrecipTimingMinute) -> Bool {
        minute.kindRaw != "none" && (minute.intensityMmPerHour > 0 || minute.chance >= 0.5)
    }

    static func label(_ kindRaw: String) -> String {
        switch kindRaw {
        case "rain": return "Rain"
        case "snow": return "Snow"
        default: return "Precipitation"
        }
    }

    static func clock(_ date: Date, utcOffsetSeconds: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: utcOffsetSeconds) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    /// Naive Open-Meteo stamp read as a wall clock at the place's UTC offset.
    static func startDate(_ stamp: String, utcOffsetSeconds: Int) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: utcOffsetSeconds) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.date(from: String(stamp.prefix(16)))
    }
}
