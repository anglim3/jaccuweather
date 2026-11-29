import Foundation

@main
struct PrecipTimingCopyCheck {
    static func main() {
        run()
        print("ok")
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

// 2025-03-01 20:00:00 UTC
let now = Date(timeIntervalSince1970: 1_740_859_200)
let pacific = -8 * 3600
let tokyo = 9 * 3600

func minutes(wetFrom: Int?, kind: String = "rain", chance: Double = 0.8, intensity: Double = 1, count: Int = 60) -> [PrecipTimingMinute] {
    (0..<count).map { offset in
        let wet = wetFrom.map { offset >= $0 } ?? false
        return PrecipTimingMinute(
            date: now.addingTimeInterval(Double(offset) * 60),
            kindRaw: wet ? kind : "none",
            chance: wet ? chance : 0,
            intensityMmPerHour: wet ? intensity : 0
        )
    }
}

func hour(_ stamp: String, _ clock: String, precip: Double?, snow: Double? = 0) -> PrecipTimingHour {
    PrecipTimingHour(time: stamp, clock: clock, precip: precip, snow: snow)
}

func isClock(_ text: String) -> Bool {
    text.range(of: "^\\d{1,2}:\\d{2} (AM|PM)$", options: .regularExpression) != nil
}

func clockPart(_ line: String) -> String {
    guard let range = line.range(of: "around ") else { return "" }
    return String(line[range.upperBound...])
}

func run() {
    // 20:00 UTC is 12:00 PM at UTC-8 and 5:00 AM (next day) at UTC+9.
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 15), now: now, utcOffsetSeconds: pacific) == "Rain expected around 12:15 PM", "place-local clock at UTC-8")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 15), now: now, utcOffsetSeconds: tokyo) == "Rain expected around 5:15 AM", "place-local clock at UTC+9")
    let evening = Date(timeIntervalSince1970: 1_740_859_200 + 4 * 3600 + 15 * 60)
    let late = [PrecipTimingMinute(date: evening, kindRaw: "rain", chance: 0.9, intensityMmPerHour: 0.4)]
    check(PrecipTimingCopy.minuteLine(minutes: late, now: evening.addingTimeInterval(-600), utcOffsetSeconds: pacific) == "Rain expected around 4:15 PM", "rain expected around 4:15 PM")

    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 0), now: now, utcOffsetSeconds: pacific) == "Rain is currently falling", "currently falling")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 5), now: now, utcOffsetSeconds: pacific) == "Rain is currently falling", "within five minutes is current")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 6), now: now, utcOffsetSeconds: pacific) == "Rain expected around 12:06 PM", "six minutes out is expected")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 20, kind: "snow"), now: now, utcOffsetSeconds: pacific) == "Snow expected around 12:20 PM", "snow")
    for kind in ["sleet", "hail", "mixed"] {
        check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 20, kind: kind), now: now, utcOffsetSeconds: pacific) == "Precipitation expected around 12:20 PM", "\(kind) is Precipitation")
    }
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 10, chance: 0.3, intensity: 0), now: now, utcOffsetSeconds: pacific) == nil, "low chance and zero intensity ignored")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 10, chance: 0.5, intensity: 0), now: now, utcOffsetSeconds: pacific) != nil, "chance of one half counts")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 10, chance: 0.1, intensity: 0.2), now: now, utcOffsetSeconds: pacific) != nil, "any intensity counts")
    check(PrecipTimingCopy.minuteLine(minutes: [], now: now, utcOffsetSeconds: pacific) == nil, "no minutes")
    check(PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: nil), now: now, utcOffsetSeconds: pacific) == nil, "dry minutes")

    // Hourly rows are place-local wall clocks at UTC-8: now is 12:00 PM.
    let wetFirst = [
        hour("2025-03-01T12:00", "12:00 PM", precip: 0.3),
        hour("2025-03-01T13:00", "1:00 PM", precip: 0.2),
        hour("2025-03-01T14:00", "2:00 PM", precip: 0)
    ]
    check(PrecipTimingCopy.hourlyLine(hours: wetFirst) == "Rain is currently falling", "hourly: current")
    let later = [
        hour("2025-03-01T12:00", "12:00 PM", precip: 0),
        hour("2025-03-01T19:00", "7:00 PM", precip: 0.1)
    ]
    check(PrecipTimingCopy.hourlyLine(hours: later) == "Rain expected around 7:00 PM", "hourly: expected")
    let snowNow = [hour("2025-03-01T12:00", "12:00 PM", precip: 0.1, snow: 0.2)]
    check(PrecipTimingCopy.hourlyLine(hours: snowNow) == "Snow is currently falling", "hourly: snow")
    check(PrecipTimingCopy.hourlyLine(hours: [hour("2025-03-01T12:00", "12:00 PM", precip: 0)]) == "No precipitation expected in the next 48 hours", "hourly: none")
    check(PrecipTimingCopy.hourlyLine(hours: []) == "No precipitation expected in the next 48 hours", "hourly: empty")

    // Unavailable minutes: identical to the hourly strings.
    for rows in [wetFirst, later, snowNow] {
        check(PrecipTimingCopy.combinedLine(minutes: nil, hours: rows, now: now, utcOffsetSeconds: pacific) == PrecipTimingCopy.hourlyLine(hours: rows), "nil minutes use the hourly line")
    }
    check(PrecipTimingCopy.combinedLine(minutes: [], hours: wetFirst, now: now, utcOffsetSeconds: pacific) == "Rain is currently falling", "empty minutes use the hourly line")

    // Minute data wins when it has something to say.
    check(PrecipTimingCopy.combinedLine(minutes: minutes(wetFrom: 25), hours: later, now: now, utcOffsetSeconds: pacific) == "Rain expected around 12:25 PM", "minute line wins")

    // Dry next hour while the hourly model says the current hour is wet.
    let dry = minutes(wetFrom: nil)
    let dryLine = PrecipTimingCopy.combinedLine(minutes: dry, hours: wetFirst, now: now, utcOffsetSeconds: pacific)
    check(!dryLine.contains("currently"), "dry next hour never says currently falling")
    check(dryLine == "Rain expected around 1:00 PM", "hourly rows an hour or more out still count")
    let onlyNow = [hour("2025-03-01T12:00", "12:00 PM", precip: 0.3), hour("2025-03-01T14:00", "2:00 PM", precip: 0)]
    check(PrecipTimingCopy.combinedLine(minutes: dry, hours: onlyNow, now: now, utcOffsetSeconds: pacific) == "No precipitation expected in the next 48 hours", "dry next hour and dry later hours gives the none line")
    let wetLater = [hour("2025-03-01T12:00", "12:00 PM", precip: 0.3), hour("2025-03-01T13:00", "1:00 PM", precip: 0), hour("2025-03-01T14:00", "2:00 PM", precip: 0), hour("2025-03-01T15:00", "3:00 PM", precip: 0.4), hour("2025-03-01T16:00", "4:00 PM", precip: 0.4)]
    check(PrecipTimingCopy.combinedLine(minutes: dry, hours: wetLater, now: now, utcOffsetSeconds: pacific) == "Rain expected around 3:00 PM", "next wet hour at least an hour out")
    // An hour starting exactly 60 minutes out counts; 59 minutes does not.
    let edge = [hour("2025-03-01T13:00", "1:00 PM", precip: 0.4)]
    check(PrecipTimingCopy.combinedLine(minutes: dry, hours: edge, now: now, utcOffsetSeconds: pacific) == "Rain expected around 1:00 PM", "exactly 60 minutes out counts")
    check(PrecipTimingCopy.combinedLine(minutes: dry, hours: edge, now: now.addingTimeInterval(60), utcOffsetSeconds: pacific) == "No precipitation expected in the next 48 hours", "59 minutes out does not count")
    // Same wall clock rows read at another offset are in the past, not future.
    check(PrecipTimingCopy.combinedLine(minutes: dry, hours: wetLater, now: now, utcOffsetSeconds: tokyo) == "No precipitation expected in the next 48 hours", "offset decides which hours are ahead")

    // Every printed clock is 12-hour.
    let lines = [
        PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 30), now: now, utcOffsetSeconds: pacific),
        PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 30), now: now, utcOffsetSeconds: tokyo),
        PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 30), now: now, utcOffsetSeconds: 19_800),
        PrecipTimingCopy.minuteLine(minutes: minutes(wetFrom: 30), now: now, utcOffsetSeconds: 0)
    ]
    for line in lines {
        check(line != nil && isClock(clockPart(line!)), "12-hour clock in \(line ?? "nil")")
    }
}
