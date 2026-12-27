import Foundation

/// Copy for the Forecast tab. Clocks stay 12-hour, including where the
/// device prefers a 24-hour clock. Chart dates are location wall clocks
/// parsed as UTC, so axis labels use that same calendar.
enum ForecastDisplay {
    enum PrecipKind: Equatable {
        case rain
        case snow
    }

    struct PrecipCue: Equatable {
        let kind: PrecipKind
        let chanceText: String?
        let amountText: String?
        let spoken: String
    }

    static let hPaToInHg = 0.02953
    static let minVisibleRainInches: Double = 0.05

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    private static let shortWeekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    static func temperature(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int(value.rounded()))°"
    }

    static func temperaturePair(_ high: Double?, _ low: Double?) -> String {
        "\(temperature(high)) / \(temperature(low))"
    }

    static func inches(_ value: Double?, places: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        if abs(value) < 0.005 { return "0 in" }
        if places == 1 { return String(format: "%.1f in", value) }
        return String(format: "%.2f in", value)
    }

    static func compactInches(_ value: Double?, places: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        if abs(value) < 0.005 { return "0\"" }
        if places == 1 { return String(format: "%.1f\"", value) }
        return String(format: "%.2f\"", value)
    }

    static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    static func moonPercent(_ phase: Double) -> String {
        guard phase.isFinite else { return "—" }
        return "\(Int((phase * 100).rounded()))%"
    }

    static func pressure(inHg: Double) -> String {
        guard inHg.isFinite, inHg > 0 else { return "—" }
        return String(format: "%.2f inHg", inHg)
    }

    static func pressure(hPa: Double?) -> String {
        guard let hPa, hPa.isFinite else { return "—" }
        return pressure(inHg: hPa * hPaToInHg)
    }

    static func milesPerHour(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int(value.rounded())) mph"
    }

    /// Whole points, for the big number on an hour chip.
    static func nicePoints(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return "\(Int(value.rounded()))"
    }

    /// "6 out of 10". The scale stays; the slash does not sit alone on the axis.
    static func niceScore(_ value: Double) -> String {
        let points = nicePoints(value)
        return points == "—" ? points : "\(points) out of 10"
    }

    /// "1:00 AM" becomes "1 AM". A non-zero minute stays.
    static func compactClock(_ clock: String) -> String {
        timeLabel(clock)
    }

    /// The one time format on the Forecast tab: "3 PM" on the hour, "7:12 AM"
    /// otherwise. Reads "3:00 PM", "3 pm", "15:00", or an ISO stamp
    /// ("2026-10-17T15:00"), so a 24-hour source never reaches the screen.
    /// When `text` cannot be read, `stamp` is tried before giving up.
    static func timeLabel(_ text: String, stamp: String? = nil) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parts = twelveHourParts(trimmed) {
            return ForecastDisplay.clock(hour: parts.hour, minute: parts.minute, dropZeroMinutes: true)
        }
        if let parts = twentyFourHourParts(trimmed) ?? stamp.flatMap({ twentyFourHourParts($0) }) {
            return ForecastDisplay.clock(hour: parts.hour, minute: parts.minute, dropZeroMinutes: true)
        }
        return trimmed
    }

    static func marksNewDay(stamp: String, previous: String?) -> Bool {
        guard let previous else { return true }
        return stamp.prefix(10) != previous.prefix(10)
    }

    static func chipClock(clock: String, stamp: String, markDay: Bool) -> String {
        let compact = timeLabel(clock, stamp: stamp)
        guard markDay, let day = weekday(fromStamp: stamp) else { return compact }
        return "\(day) \(compact)"
    }

    static func isNegligibleRain(amount: Double?, snow: Double = 0) -> Bool {
        if snow.isFinite && snow > 0 { return false }
        if let amount, amount.isFinite {
            return amount < minVisibleRainInches
        }
        return false
    }

    static func resolvedDailyWeatherCode(
        _ code: Int?,
        precipProbability: Double?,
        rainAmount: Double?,
        snowAmount: Double = 0
    ) -> Int? {
        guard let c = code else { return nil }
        let isRainLike: Bool
        switch c {
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99:
            isRainLike = true
        default:
            isRainLike = false
        }
        guard isRainLike else { return c }
        let lowChance = precipProbability != nil && precipProbability! <= 30
        if lowChance || isNegligibleRain(amount: rainAmount, snow: snowAmount) {
            return 2
        }
        return c
    }

    /// Chance and amount worth a glance on a collapsed day row, with rain/snow kind.
    /// Dry hours and negligible rain traces stay off the row; expanded detail still lists them.
    static func precipCue(chance: Int?, amount: Double?, snow: Double) -> PrecipCue? {
        let validChance = (chance ?? 0) > 0 ? chance : nil
        let chanceText = validChance.map { "\($0)%" }
        if snow.isFinite, snow > 0 {
            let places = snow >= 0.1 ? 1 : 2
            let amountText = compactInches(snow, places: places)
            let spokenAmount = "\(inches(snow, places: places).replacingOccurrences(of: " in", with: " inches")) snow"
            let spoken = chanceText.map { "\($0), \(spokenAmount)" } ?? spokenAmount
            return PrecipCue(kind: .snow, chanceText: chanceText, amountText: amountText, spoken: spoken)
        }
        if let rainAmount = amount, rainAmount.isFinite {
            guard rainAmount >= minVisibleRainInches else { return nil }
            let amountText = compactInches(rainAmount, places: 2)
            let spokenAmount = "\(inches(rainAmount, places: 2).replacingOccurrences(of: " in", with: " inches")) rain"
            let spoken = chanceText.map { "\($0), \(spokenAmount)" } ?? spokenAmount
            return PrecipCue(kind: .rain, chanceText: chanceText, amountText: amountText, spoken: spoken)
        }
        guard (validChance ?? 0) >= 30 else { return nil }
        return PrecipCue(kind: .rain, chanceText: chanceText, amountText: nil, spoken: "\(chanceText!) chance of rain")
    }

    static func rainDetail(chance: Int?, amount: Double?) -> String {
        let amountText = inches(amount ?? 0)
        if let chance, chance > 0 {
            return "\(amountText) · \(chance)%"
        }
        return amountText
    }

    static func windDetail(speed: Double?, gust: Double?) -> String {
        let speedText = milesPerHour(speed)
        guard let gust, gust.isFinite, gust >= 1 else { return speedText }
        return "\(speedText) · gust \(Int(gust.rounded()))"
    }

    static func cloudDetail(low: Double, mid: Double, high: Double) -> String {
        "L \(Int(low.rounded()))% · M \(Int(mid.rounded()))% · H \(Int(high.rounded()))%"
    }

    static func cloudPercent(total: Double?, low: Double?, mid: Double?, high: Double?) -> String {
        if let total, total.isFinite { return percent(total) }
        let parts = [low, mid, high].compactMap { value -> Double? in
            guard let value, value.isFinite else { return nil }
            return value
        }
        guard !parts.isEmpty else { return "—" }
        return percent(parts.reduce(0, +) / Double(parts.count))
    }

    /// Shared y-axis tick text. Width stays put because every chart draws this
    /// into the same fixed label frame.
    static func axisValue(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        let magnitude = abs(value)
        if magnitude >= 100 || abs(value - value.rounded()) < 0.001 {
            return String(Int(value.rounded()))
        }
        if magnitude >= 1 {
            return String(format: "%.1f", value)
        }
        return String(format: "%.2f", value)
    }

    static func axisLabel(date: Date, hourly: Bool) -> String {
        let calendar = utcCalendar
        if hourly {
            let hour = calendar.component(.hour, from: date)
            let clock = clock(hour: hour, minute: 0, dropZeroMinutes: true)
            if hour == 0 {
                return "\(clock)\n\(weekdayName(date, calendar: calendar))"
            }
            return clock
        }
        return "\(weekdayName(date, calendar: calendar))\n\(calendar.component(.day, from: date))"
    }

    static func tideReadout(date: Date, feet: Double, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let clock = clock(hour: hour, minute: minute, dropZeroMinutes: true)
        let day = weekdayName(date, calendar: calendar)
        return "\(day) \(clock)  \(String(format: "%.1f ft", feet))"
    }

    static func clock(hour: Int, minute: Int, dropZeroMinutes: Bool) -> String {
        let normalized = ((hour % 24) + 24) % 24
        let hour12 = normalized % 12 == 0 ? 12 : normalized % 12
        let suffix = normalized >= 12 ? "PM" : "AM"
        if dropZeroMinutes && minute == 0 {
            return "\(hour12) \(suffix)"
        }
        return String(format: "%d:%02d %@", hour12, minute, suffix)
    }

    /// Fast UTC date parser for `"yyyy-MM-dd'T'HH:mm"` or `"yyyy-MM-dd"` stamps without DateFormatter/locks.
    static func parseUTCHour(_ iso: String) -> Date? {
        let bytes = Array(iso.utf8)
        guard bytes.count >= 16,
              bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58,
              let year = parseDigits(bytes, 0, 4),
              let month = parseDigits(bytes, 5, 2), (1...12).contains(month),
              let day = parseDigits(bytes, 8, 2), (1...31).contains(day),
              let hour = parseDigits(bytes, 11, 2), (0...23).contains(hour),
              let minute = parseDigits(bytes, 14, 2), (0...59).contains(minute) else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Double(days) * 86400 + Double(hour) * 3600 + Double(minute) * 60
        return Date(timeIntervalSince1970: seconds)
    }

    static func parseUTCDay(_ ymd: String) -> Date? {
        let bytes = Array(ymd.utf8)
        guard bytes.count >= 10,
              bytes[4] == 45, bytes[7] == 45,
              let year = parseDigits(bytes, 0, 4),
              let month = parseDigits(bytes, 5, 2), (1...12).contains(month),
              let day = parseDigits(bytes, 8, 2), (1...31).contains(day) else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        return Date(timeIntervalSince1970: Double(days) * 86400)
    }

    private static func parseDigits(_ bytes: [UInt8], _ start: Int, _ count: Int) -> Int? {
        var acc = 0
        for i in start..<(start + count) {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return nil }
            acc = acc * 10 + Int(b - 48)
        }
        return acc
    }

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    private static func weekday(fromStamp stamp: String) -> String? {
        guard let date = parseUTCDay(stamp) else { return nil }
        return weekdayName(date, calendar: utcCalendar)
    }

    private static func weekdayName(_ date: Date, calendar: Calendar) -> String {
        if calendar.timeZone.secondsFromGMT() == 0 {
            let days = Int(floor(date.timeIntervalSince1970 / 86400))
            // 1970-01-01 was Thursday (index 4 in Sun=0..Sat=6).
            let idx = ((days + 4) % 7 + 7) % 7
            return shortWeekdays[idx]
        }
        let weekday = calendar.component(.weekday, from: date)
        if (1...7).contains(weekday) {
            return shortWeekdays[weekday - 1]
        }
        return ""
    }

    /// "3:05 PM", "3 pm", "12:00 AM" → 24-hour parts.
    private static func twelveHourParts(_ text: String) -> (hour: Int, minute: Int)? {
        let bytes = Array(text.utf8)
        let n = bytes.count
        guard n >= 4 else { return nil }
        let mByte = bytes[n - 1]
        let apByte = bytes[n - 2]
        guard mByte == 77 || mByte == 109 else { return nil } // 'M' or 'm'
        let isPM: Bool
        if apByte == 80 || apByte == 112 { isPM = true }       // 'P' or 'p'
        else if apByte == 65 || apByte == 97 { isPM = false } // 'A' or 'a'
        else { return nil }

        var idx = n - 2
        while idx > 0 && (bytes[idx - 1] == 32 || bytes[idx - 1] == 9) { idx -= 1 }
        guard idx > 0 else { return nil }

        var colonIndex: Int? = nil
        for i in 0..<idx {
            if bytes[i] == 58 { // ':'
                guard colonIndex == nil else { return nil }
                colonIndex = i
            } else if bytes[i] < 48 || bytes[i] > 57 {
                return nil
            }
        }
        let hourEnd = colonIndex ?? idx
        guard hourEnd >= 1 && hourEnd <= 2,
              let hour12 = parseDigits(bytes, 0, hourEnd),
              (1...12).contains(hour12) else { return nil }
        var minute = 0
        if let colonIndex {
            guard idx - (colonIndex + 1) == 2,
                  let parsedMin = parseDigits(bytes, colonIndex + 1, 2),
                  (0..<60).contains(parsedMin) else { return nil }
            minute = parsedMin
        }
        return (hour: hour12 % 12 + (isPM ? 12 : 0), minute: minute)
    }

    /// "15:00" or "2026-10-17T15:00" → parts.
    private static func twentyFourHourParts(_ text: String) -> (hour: Int, minute: Int)? {
        let bytes = Array(text.utf8)
        let n = bytes.count
        var start = 0
        if let tIndex = bytes.firstIndex(of: 84) { // 'T'
            start = tIndex + 1
        }
        guard start < n else { return nil }
        var colon = start
        while colon < n && bytes[colon] >= 48 && bytes[colon] <= 57 { colon += 1 }
        let hourLen = colon - start
        guard (1...2).contains(hourLen), colon < n, bytes[colon] == 58 else { return nil }
        let minStart = colon + 1
        guard minStart + 2 <= n,
              let hour = parseDigits(bytes, start, hourLen), (0..<24).contains(hour),
              let minute = parseDigits(bytes, minStart, 2), (0..<60).contains(minute) else { return nil }
        let afterMin = minStart + 2
        if afterMin < n {
            if bytes[afterMin] == 58 { // ":ss"
                guard afterMin + 3 <= n, parseDigits(bytes, afterMin + 1, 2) != nil else { return nil }
                let afterSec = afterMin + 3
                if afterSec < n && bytes[afterSec] >= 48 && bytes[afterSec] <= 57 { return nil }
            } else if bytes[afterMin] >= 48 && bytes[afterMin] <= 57 {
                return nil
            }
        }
        return (hour: hour, minute: minute)
    }
}

/// Plot-frame math shared by every forecast chart. A scrub x is mapped into
/// the sample list without depending on which series is on screen.
enum ForecastScrub {
    static func nearestIndex(x: CGFloat, plotMinX: CGFloat, plotWidth: CGFloat, count: Int) -> Int {
        guard count > 0, plotWidth > 0, x.isFinite, plotMinX.isFinite else { return 0 }
        let ratio = min(max((x - plotMinX) / plotWidth, 0), 1)
        if count == 1 { return 0 }
        let index = Int((ratio * CGFloat(count - 1)).rounded())
        return min(max(index, 0), count - 1)
    }
}

/// Hour-strip geometry. The side inset is what lets the first and last chip
/// sit in the middle of the strip, matching the chart's selected sample.
enum ForecastStripSync {
    static func sideInset(viewport: CGFloat, chip: CGFloat) -> CGFloat {
        guard viewport.isFinite, chip.isFinite, viewport > chip else { return 0 }
        return (viewport - chip) / 2
    }

    static func nearestIndex(to date: Date, dates: [Date]) -> Int? {
        guard !dates.isEmpty else { return nil }
        return dates.indices.min { lhs, rhs in
            abs(dates[lhs].timeIntervalSince(date)) < abs(dates[rhs].timeIntervalSince(date))
        }
    }
}
