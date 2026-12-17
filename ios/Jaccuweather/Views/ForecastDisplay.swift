import Foundation

/// Copy for the Forecast tab. Clocks stay 12-hour, including where the
/// device prefers a 24-hour clock. Chart dates are location wall clocks
/// parsed as UTC, so axis labels use that same calendar.
enum ForecastDisplay {
    static let hPaToInHg = 0.02953

    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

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

    /// Chance, amount, or snow worth a glance on a collapsed day row.
    /// Dry hours stay off the row; the expanded detail still lists them.
    static func precipCue(chance: Int?, amount: Double?, snow: Double) -> String? {
        if snow > 0 {
            return "\(inches(snow, places: snow >= 0.1 ? 1 : 2)) snow"
        }
        if let chance, chance >= 10 {
            return "\(chance)%"
        }
        if let amount, amount >= 0.01 {
            return inches(amount)
        }
        return nil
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

    private static let weekdayLock = NSLock()
    private static var weekdayMemo: [String: String] = [:]

    /// Memoized per "yyyy-MM-dd": hour chips ask for the same few days on every body pass.
    private static func weekday(fromStamp stamp: String) -> String? {
        let day = String(stamp.prefix(10))
        weekdayLock.lock()
        let cached = weekdayMemo[day]
        weekdayLock.unlock()
        if let cached { return cached }
        guard let date = dayParser.date(from: day) else { return nil }
        let name = weekdayName(date, calendar: utcCalendar)
        weekdayLock.lock()
        if weekdayMemo.count > 512 { weekdayMemo.removeAll(keepingCapacity: true) }
        weekdayMemo[day] = name
        weekdayLock.unlock()
        return name
    }

    private static func weekdayName(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        formatter.calendar = calendar
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    /// "3:05 PM", "3 pm", "12:00 AM" → 24-hour parts.
    private static func twelveHourParts(_ text: String) -> (hour: Int, minute: Int)? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = twelveHourClock.firstMatch(in: text, range: range),
              let hourRange = Range(match.range(at: 1), in: text),
              let suffixRange = Range(match.range(at: 3), in: text),
              let hour12 = Int(text[hourRange]), (1...12).contains(hour12) else { return nil }
        var minute = 0
        if let minuteRange = Range(match.range(at: 2), in: text) {
            guard let value = Int(text[minuteRange]), (0..<60).contains(value) else { return nil }
            minute = value
        }
        let isPM = text[suffixRange].lowercased().hasPrefix("p")
        return (hour: hour12 % 12 + (isPM ? 12 : 0), minute: minute)
    }

    /// "15:00" or "2026-10-17T15:00" → parts.
    private static func twentyFourHourParts(_ text: String) -> (hour: Int, minute: Int)? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = twentyFourHourClock.firstMatch(in: text, range: range),
              let hourRange = Range(match.range(at: 1), in: text),
              let minuteRange = Range(match.range(at: 2), in: text),
              let hour = Int(text[hourRange]), (0..<24).contains(hour),
              let minute = Int(text[minuteRange]), (0..<60).contains(minute) else { return nil }
        return (hour: hour, minute: minute)
    }

    private static let twelveHourClock = try! NSRegularExpression(pattern: #"^(\d{1,2})(?::(\d{2}))?\s*([AaPp][Mm])$"#)
    private static let twentyFourHourClock = try! NSRegularExpression(pattern: #"(?:^|T)(\d{1,2}):(\d{2})(?::\d{2})?(?:$|[^\d])"#)

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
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
