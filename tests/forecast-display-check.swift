import Foundation

@main
struct ForecastDisplayCheck {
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

func utcDate(hour: Int, minute: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var parts = DateComponents()
    parts.calendar = calendar
    parts.timeZone = calendar.timeZone
    parts.year = 2026
    parts.month = 10
    parts.day = 17
    parts.hour = hour
    parts.minute = minute
    return calendar.date(from: parts)!
}

func run() {
    check(ForecastDisplay.compactClock("1:00 AM") == "1 AM", "on-the-hour morning drops :00")
    check(ForecastDisplay.compactClock("12:00 PM") == "12 PM", "noon drops :00")
    check(ForecastDisplay.compactClock("12:00 AM") == "12 AM", "midnight drops :00")
    check(ForecastDisplay.compactClock("3:30 PM") == "3:30 PM", "a half hour keeps minutes")
    check(ForecastDisplay.compactClock("  11:00 pm ") == "11 PM", "suffix is uppercase")

    let saturday = "2026-10-17T01:00"
    check(ForecastDisplay.chipClock(clock: "1:00 AM", stamp: saturday, markDay: true) == "Sat 1 AM", "first hour of a day names the weekday")
    check(ForecastDisplay.chipClock(clock: "2:00 AM", stamp: "2026-10-17T02:00", markDay: false) == "2 AM", "later hours stay a clock")
    check(ForecastDisplay.marksNewDay(stamp: saturday, previous: nil), "the first hour marks the day")
    check(!ForecastDisplay.marksNewDay(stamp: "2026-10-17T02:00", previous: saturday), "the same civil day does not mark again")
    check(ForecastDisplay.marksNewDay(stamp: "2026-10-18T00:00", previous: "2026-10-17T23:00"), "midnight starts the next day")

    check(ForecastDisplay.axisLabel(date: utcDate(hour: 0, minute: 0), hourly: true) == "12 AM\nSat", "midnight axis is 12 AM plus the weekday")
    check(ForecastDisplay.axisLabel(date: utcDate(hour: 15, minute: 0), hourly: true) == "3 PM", "15:00 axis is 3 PM")
    check(ForecastDisplay.axisLabel(date: utcDate(hour: 12, minute: 0), hourly: true) == "12 PM", "noon axis is 12 PM")
    check(!ForecastDisplay.axisLabel(date: utcDate(hour: 15, minute: 0), hourly: true).contains("15"), "axis hour is not 24-hour")
    check(ForecastDisplay.axisLabel(date: utcDate(hour: 0, minute: 0), hourly: false) == "Sat\n17", "daily axis is weekday and day of month")

    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0)!
    let tide = ForecastDisplay.tideReadout(date: utcDate(hour: 15, minute: 5), feet: 2.5, calendar: utc)
    check(tide == "Sat 3:05 PM  2.5 ft", "tide readout is 12-hour, got \(tide)")
    check(!tide.contains("15:"), "tide readout is not 24-hour")
    check(ForecastDisplay.clock(hour: 0, minute: 0, dropZeroMinutes: false) == "12:00 AM", "tide midnight keeps minutes")

    check(ForecastDisplay.compactInches(0) == "0\"", "compact zero is 0\"")
    check(ForecastDisplay.compactInches(0.004) == "0\"", "compact trace under 0.005 is 0\"")
    check(ForecastDisplay.compactInches(0.07) == "0.07\"", "compact rain uses quote mark")
    check(ForecastDisplay.compactInches(0.1, places: 1) == "0.1\"", "compact snow uses one decimal and quote mark")
    check(ForecastDisplay.compactInches(2.0, places: 1) == "2.0\"", "compact whole snow keeps one decimal")
    check(ForecastDisplay.compactInches(nil) == "—", "compact nil stays dash")

    check(ForecastDisplay.precipCue(chance: 0, amount: 0, snow: 0) == nil, "a dry day stays off the collapsed row")
    check(ForecastDisplay.precipCue(chance: 2, amount: 0.004, snow: 0) == nil, "a trace under 0.01 in stays off the row")
    for trace in [0.0, 0.004, 0.01, 0.02, 0.04] {
        for chance in [2, 14, 47, 80] {
            check(
                ForecastDisplay.precipCue(chance: chance, amount: trace, snow: 0) == nil,
                "negligible rain \(trace) at \(chance)% stays off the collapsed row"
            )
        }
    }
    check(
        ForecastDisplay.precipCue(chance: 48, amount: 0.05, snow: 0)
            == ForecastDisplay.PrecipCue(kind: .rain, chanceText: "48%", amountText: "0.05\"", spoken: "48%, 0.05 inches rain"),
        "threshold 0.05 in rain shows droplet cue with percent and inches"
    )
    check(
        ForecastDisplay.precipCue(chance: 48, amount: 0.07, snow: 0)
            == ForecastDisplay.PrecipCue(kind: .rain, chanceText: "48%", amountText: "0.07\"", spoken: "48%, 0.07 inches rain"),
        "rain shows both percentage and amount"
    )
    check(
        ForecastDisplay.precipCue(chance: 18, amount: nil, snow: 0) == nil,
        "omitted rain total with low chance stays off the row"
    )
    check(
        ForecastDisplay.precipCue(chance: 35, amount: nil, snow: 0)
            == ForecastDisplay.PrecipCue(kind: .rain, chanceText: "35%", amountText: nil, spoken: "35% chance of rain"),
        "omitted rain total with >=30% chance shows chance-only cue"
    )
    check(
        ForecastDisplay.precipCue(chance: nil, amount: 0.07, snow: 0)
            == ForecastDisplay.PrecipCue(kind: .rain, chanceText: nil, amountText: "0.07\"", spoken: "0.07 inches rain"),
        "measurable rain with nil chance omits percentage"
    )
    check(
        ForecastDisplay.precipCue(chance: 80, amount: 0.2, snow: 0.4)
            == ForecastDisplay.PrecipCue(kind: .snow, chanceText: "80%", amountText: "0.4\"", spoken: "80%, 0.4 inches snow"),
        "snow shows snowflake kind, percentage, and snow amount"
    )
    check(
        ForecastDisplay.precipCue(chance: nil, amount: 0, snow: 0.1)
            == ForecastDisplay.PrecipCue(kind: .snow, chanceText: nil, amountText: "0.1\"", spoken: "0.1 inches snow"),
        "snow with nil chance omits percentage"
    )
    for rainCode in [51, 61, 80, 95] {
        check(
            ForecastDisplay.resolvedDailyWeatherCode(rainCode, precipProbability: 60, rainAmount: 0.01, snowAmount: 0) == 2,
            "rain code \(rainCode) downgrades to partly cloudy on 0.01 in even at 60%"
        )
        check(
            ForecastDisplay.resolvedDailyWeatherCode(rainCode, precipProbability: 60, rainAmount: 0.05, snowAmount: 0) == rainCode,
            "rain code \(rainCode) is preserved on >= 0.05 in and > 30%"
        )
        check(
            ForecastDisplay.resolvedDailyWeatherCode(rainCode, precipProbability: 25, rainAmount: 0.12, snowAmount: 0) == 2,
            "rain code \(rainCode) downgrades when precip probability <= 30%"
        )
    }
    check(
        ForecastDisplay.resolvedDailyWeatherCode(73, precipProbability: 60, rainAmount: 0.0, snowAmount: 0.4) == 73,
        "snow code is preserved when snowAmount > 0"
    )
    check(
        ForecastDisplay.isNegligibleRain(amount: 0.01, snow: 0.2) == false,
        "snow overrides negligible rain check"
    )

    check(ForecastDisplay.inches(0) == "0 in", "zero is 0 in")
    check(ForecastDisplay.inches(0.07) == "0.07 in", "rain uses inches, not a quote mark")
    check(!ForecastDisplay.inches(0.07).contains("\""), "inch text has no quote mark")
    check(ForecastDisplay.inches(nil) == "—", "missing inches stay blank")
    check(ForecastDisplay.pressure(hPa: 1013) == "29.91 inHg", "pressure is inches of mercury")
    check(ForecastDisplay.pressure(inHg: 0) == "—", "missing pressure stays blank")
    check(ForecastDisplay.moonPercent(0.42) == "42%", "moon phase is a percent")
    check(ForecastDisplay.nicePoints(6.4) == "6", "nice weather chip is the whole score")
    check(ForecastDisplay.niceScore(6.4) == "6 out of 10", "nice weather keeps the scale")
    check(ForecastDisplay.rainDetail(chance: 0, amount: 0) == "0 in", "a dry detail omits a zero chance")
    check(ForecastDisplay.rainDetail(chance: 48, amount: 0.07) == "0.07 in · 48%", "rain detail keeps amount and chance")
    check(ForecastDisplay.windDetail(speed: 13, gust: 0) == "13 mph", "a zero gust stays off the wind line")
    check(ForecastDisplay.windDetail(speed: 13, gust: nil) == "13 mph", "a missing gust stays off the wind line")
    check(ForecastDisplay.windDetail(speed: 13, gust: 18) == "13 mph · gust 18", "a real gust stays reachable")
    check(ForecastDisplay.temperaturePair(59, 47) == "59° / 47°", "feels-like pair")

    check(ForecastDisplay.axisValue(72) == "72", "axis integers stay whole")
    check(ForecastDisplay.axisValue(30.16) == "30.2", "axis values above 1 use one decimal")
    check(ForecastDisplay.axisValue(0.07) == "0.07", "small axis values keep two decimals")
    check(ForecastDisplay.axisValue(nil) == "", "a missing axis tick is blank")

    check(ForecastScrub.nearestIndex(x: 0, plotMinX: 0, plotWidth: 100, count: 5) == 0, "scrub at the leading edge")
    check(ForecastScrub.nearestIndex(x: 100, plotMinX: 10, plotWidth: 100, count: 5) == 4, "scrub at the trailing edge")
    check(ForecastScrub.nearestIndex(x: 60, plotMinX: 10, plotWidth: 100, count: 5) == 2, "scrub in the middle")
    check(ForecastScrub.nearestIndex(x: -20, plotMinX: 0, plotWidth: 80, count: 4) == 0, "scrub clamps before the plot")

    check(ForecastStripSync.sideInset(viewport: 320, chip: 80) == 120, "inset centers the first chip")
    check(ForecastStripSync.sideInset(viewport: 60, chip: 80) == 0, "a chip wider than the strip has no inset")
    let hours = [utcDate(hour: 1, minute: 0), utcDate(hour: 2, minute: 0), utcDate(hour: 5, minute: 0)]
    check(ForecastStripSync.nearestIndex(to: utcDate(hour: 3, minute: 0), dates: hours) == 1, "strip picks the nearest hour")
    check(ForecastStripSync.nearestIndex(to: utcDate(hour: 9, minute: 0), dates: hours) == 2, "strip picks the last hour when it is nearest")
    check(ForecastStripSync.nearestIndex(to: utcDate(hour: 1, minute: 0), dates: []) == nil, "an empty strip has no index")
}
