import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, offsetSeconds: Int) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    var c = DateComponents()
    c.year = year; c.month = month; c.day = day; c.hour = hour; c.minute = minute
    return cal.date(from: c)!.addingTimeInterval(TimeInterval(-offsetSeconds))
}

@main
struct BackgroundNotificationsCheck {
    static func main() {
        let est = -5 * 3600
        let now = makeDate(2026, 12, 26, 10, 0, offsetSeconds: est)
        var baseCal = Calendar(identifier: .gregorian)
        baseCal.timeZone = TimeZone(secondsFromGMT: est)!

        // --- 1. PrecipNotificationCopy.scheduledNotices ---
        var precipHours: [PrecipHourSample] = []
        for i in 0..<48 {
            let dt = baseCal.date(byAdding: .hour, value: i, to: now)!
            let parts = baseCal.dateComponents([.year, .month, .day, .hour], from: dt)
            let stamp = String(format: "%04d-%02d-%02dT%02d:00", parts.year!, parts.month!, parts.day!, parts.hour!)
            var chance: Int? = 10
            var precip: Double? = 0.0
            var snow: Double? = 0.0
            if i >= 10 && i <= 12 {
                chance = 70
                precip = 0.1
            }
            if i >= 20 && i <= 22 {
                chance = 80
                snow = 0.4
            }
            if i >= 30 && i <= 32 {
                chance = 90
                precip = 0.2
            }
            precipHours.append(PrecipHourSample(time: stamp, precipChance: chance, precip: precip, snow: snow))
        }

        let scheduledPrecip = PrecipNotificationCopy.scheduledNotices(
            hours: precipHours,
            placeKey: "40.58_-74.70",
            utcOffsetSeconds: est,
            now: now
        )
        check(scheduledPrecip.count == 2, "Expected 2 scheduled precip notices, got \(scheduledPrecip.count)")
        check(scheduledPrecip[0].kind == .rain, "First scheduled precip should be rain")
        check(scheduledPrecip[0].identifier.hasPrefix(PrecipNotificationCopy.scheduledIdentifierPrefix), "First precip id prefix")
        check(abs(scheduledPrecip[0].fireDate.timeIntervalSince(now) - 9 * 3600) < 1, "First precip should fire 9h from now (1h before hour 10)")
        check(scheduledPrecip[1].kind == .snow, "Second scheduled precip should be snow")
        check(abs(scheduledPrecip[1].fireDate.timeIntervalSince(now) - 19 * 3600) < 1, "Second precip should fire 19h from now (1h before hour 20)")
        let precipInfo = PrecipNotificationCopy.userInfo(startTime: scheduledPrecip[0].startTime, dedupeKey: scheduledPrecip[0].dedupeKey)
        check(precipInfo[PrecipNotificationCopy.dedupeKeyName] == scheduledPrecip[0].dedupeKey, "Precip userInfo must carry dedupeKey")
        check(PrecipNotificationCopy.isForecastRoute(precipInfo), "Precip userInfo must route to forecast")
        check(!FreezeWarningCopy.ownsNotice(precipInfo), "Freeze must not own precip notice")
        check(!WindGustNotificationCopy.ownsNotice(precipInfo), "Wind must not own precip notice")

        var wetHours = precipHours.map { PrecipHourSample(time: $0.time, precipChance: 10, precip: 0, snow: 0) }
        wetHours[5].precipChance = 80; wetHours[5].precip = 0.2
        wetHours[6].precipChance = 80; wetHours[6].precip = 0.2
        let wetScheduled = PrecipNotificationCopy.scheduledNotices(hours: wetHours, placeKey: "40.58_-74.70", utcOffsetSeconds: est, now: now)
        check(wetScheduled.isEmpty, "Continuing precip across lookahead boundary must not schedule a new onset")

        // --- 2. FreezeWarningCopy.scheduledNights ---
        let freezeDays = ["2026-12-26", "2026-12-27", "2026-12-28", "2026-12-29", "2026-12-30"]
        let freezeLows: [Double?] = [35, 31, 40, 26, 20]
        let scheduledFreeze = FreezeWarningCopy.scheduledNights(
            days: freezeDays,
            lows: freezeLows,
            placeName: "Branchburg, NJ",
            utcOffsetSeconds: est,
            now: now
        )
        check(scheduledFreeze.count == 2, "Expected 2 scheduled freeze notices, got \(scheduledFreeze.count)")
        check(scheduledFreeze[0].day == "2026-12-29", "First scheduled freeze should be 2026-12-29, got \(scheduledFreeze[0].day)")
        check(scheduledFreeze[0].identifier.hasPrefix(FreezeWarningCopy.scheduledIdentifierPrefix), "Freeze id prefix")
        let expectedDec28Evening = makeDate(2026, 12, 28, 17, 0, offsetSeconds: est)
        check(abs(scheduledFreeze[0].fireDate.timeIntervalSince(expectedDec28Evening)) < 1, "Freeze should fire at 5 PM day before")
        check(scheduledFreeze[1].day == "2026-12-30", "Second scheduled freeze should be 2026-12-30")

        let eveningNow = makeDate(2026, 12, 26, 17, 0, offsetSeconds: est)
        let freezeSkipPast = FreezeWarningCopy.scheduledNights(
            days: ["2026-12-26", "2026-12-27", "2026-12-28"],
            lows: [35, 30, 29],
            placeName: "Branchburg, NJ",
            utcOffsetSeconds: est,
            now: eveningNow
        )
        check(freezeSkipPast.count == 1 && freezeSkipPast[0].day == "2026-12-28", "Should schedule 2026-12-28")

        let pst = -8 * 3600
        let pstFreeze = FreezeWarningCopy.scheduledNights(
            days: ["2026-12-26", "2026-12-27", "2026-12-28"],
            lows: [35, 40, 28],
            placeName: "Portland, OR",
            utcOffsetSeconds: pst,
            now: now
        )
        let expectedPstEvening = makeDate(2026, 12, 27, 17, 0, offsetSeconds: pst)
        check(pstFreeze.count == 1 && abs(pstFreeze[0].fireDate.timeIntervalSince(expectedPstEvening)) < 1, "Freeze fireDate must respect utcOffsetSeconds")

        // --- 3. WindGustNotificationCopy.scheduledNotice ---
        var windHours: [WindHourSample] = []
        for i in 0..<48 {
            let dt = baseCal.date(byAdding: .hour, value: i, to: now)!
            let parts = baseCal.dateComponents([.year, .month, .day, .hour], from: dt)
            let stamp = String(format: "%04d-%02d-%02dT%02d:00", parts.year!, parts.month!, parts.day!, parts.hour!)
            let gust: Double = (i == 30) ? 46.0 : 15.0
            windHours.append(WindHourSample(time: stamp, speed: 12.0, gust: gust))
        }
        let scheduledWind = WindGustNotificationCopy.scheduledNotice(
            hours: windHours,
            placeName: "Branchburg, NJ",
            utcOffsetSeconds: est,
            now: now
        )
        check(scheduledWind != nil, "Expected a scheduled wind notice at hour 30")
        check(scheduledWind!.identifier.hasPrefix(WindGustNotificationCopy.scheduledIdentifierPrefix), "Wind id prefix")
        check(scheduledWind!.usesGust == true && scheduledWind!.mph == 46.0, "Wind should report 46 mph gust")
        check(abs(scheduledWind!.fireDate.timeIntervalSince(now) - 24 * 3600) < 1, "Wind should fire 6h before hour 30 (24h from now)")

        windHours[12].gust = 44.0
        let suppressedWind = WindGustNotificationCopy.scheduledNotice(
            hours: windHours,
            placeName: "Branchburg, NJ",
            utcOffsetSeconds: est,
            now: now
        )
        check(suppressedWind == nil, "Scheduled wind must return nil when immediate 24h notice exists")

        print("ok")
    }
}
