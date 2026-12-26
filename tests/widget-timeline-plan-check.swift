import Foundation

@main
struct WidgetTimelinePlanCheck {
    static func main() {
        run()
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

func run() {
    let seattleLat = 47.60621
    let seattleLon = -122.33207
    let seattleSnapshotId = "47.6062,-122.3321"
    let seattleWidgetId = "47.60621,-122.33207|U2VhdHRsZQ=="
    let miamiLat = 25.76168
    let miamiLon = -80.19179

    check(
        WidgetTimelinePlan.samePlace(
            snapshotLatitude: seattleLat,
            snapshotLongitude: seattleLon,
            snapshotLocationId: seattleSnapshotId,
            placeLatitude: seattleLat,
            placeLongitude: seattleLon,
            placeId: seattleWidgetId
        ),
        "four-decimal snapshot id matches a five-decimal widget id for the same place"
    )
    check(
        WidgetTimelinePlan.placeKey(latitude: seattleLat, longitude: seattleLon) == seattleSnapshotId,
        "place key uses the snapshot's four-decimal form"
    )
    check(
        !WidgetTimelinePlan.samePlace(
            snapshotLatitude: seattleLat,
            snapshotLongitude: seattleLon,
            snapshotLocationId: seattleSnapshotId,
            placeLatitude: miamiLat,
            placeLongitude: miamiLon,
            placeId: "25.76168,-80.19179|TWlhbWk="
        ),
        "Seattle snapshot is not Miami"
    )
    check(
        WidgetTimelinePlan.samePlace(
            snapshotLatitude: miamiLat,
            snapshotLongitude: miamiLon,
            snapshotLocationId: seattleWidgetId,
            placeLatitude: seattleLat,
            placeLongitude: seattleLon,
            placeId: seattleWidgetId
        ),
        "identical configuration ids match even when the stored coordinates differ"
    )

    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: true,
            snapshotFresh: true,
            hasConfiguredPlace: false,
            snapshotMatchesPlace: false
        ) == .useSnapshot,
        "a widget with no chosen place follows a fresh app snapshot"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: true,
            snapshotFresh: true,
            hasConfiguredPlace: true,
            snapshotMatchesPlace: true
        ) == .useSnapshot,
        "a fresh snapshot is used when it is the chosen place"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: true,
            snapshotFresh: true,
            hasConfiguredPlace: true,
            snapshotMatchesPlace: false
        ) == .fetchConfiguredPlace,
        "a fresh snapshot for another place does not replace the chosen place"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: true,
            snapshotFresh: false,
            hasConfiguredPlace: true,
            snapshotMatchesPlace: true
        ) == .fetchConfiguredPlace,
        "a stale snapshot of the chosen place is refreshed from Open-Meteo"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: false,
            snapshotFresh: false,
            hasConfiguredPlace: true,
            snapshotMatchesPlace: false
        ) == .fetchConfiguredPlace,
        "Personal Team with no snapshot loads the chosen place"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: true,
            snapshotFresh: false,
            hasConfiguredPlace: false,
            snapshotMatchesPlace: false
        ) == .refreshSnapshot,
        "a stale app snapshot is refreshed when the widget has no chosen place"
    )
    check(
        WidgetTimelinePlan.decide(
            hasSnapshot: false,
            snapshotFresh: false,
            hasConfiguredPlace: false,
            snapshotMatchesPlace: false
        ) == .empty,
        "no snapshot and no chosen place stays empty"
    )

    check(
        WidgetTimelinePlan.afterFailedFetch(
            hasSnapshot: true,
            snapshotMatchesPlace: false,
            hasConfiguredPlace: true
        ) == .unavailable,
        "a failed fetch does not fall back to another place's snapshot"
    )
    check(
        WidgetTimelinePlan.afterFailedFetch(
            hasSnapshot: true,
            snapshotMatchesPlace: true,
            hasConfiguredPlace: true
        ) == .refreshSnapshot,
        "a failed fetch can still refresh the matching snapshot"
    )
    check(
        WidgetTimelinePlan.afterFailedFetch(
            hasSnapshot: false,
            snapshotMatchesPlace: false,
            hasConfiguredPlace: true
        ) == .unavailable,
        "Personal Team fetch failure is unavailable"
    )
    check(
        WidgetTimelinePlan.afterFailedRefresh(
            hasConfiguredPlace: true,
            withinStaleWindow: true
        ) == .keepStaleSnapshot,
        "the matching snapshot stays up for the stale window"
    )
    check(
        WidgetTimelinePlan.afterFailedRefresh(
            hasConfiguredPlace: true,
            withinStaleWindow: false
        ) == .unavailable,
        "an expired matching snapshot becomes unavailable"
    )
    check(
        WidgetTimelinePlan.afterFailedRefresh(
            hasConfiguredPlace: false,
            withinStaleWindow: false
        ) == .empty,
        "an expired snapshot with no chosen place is empty"
    )

    runTimeline()
    runDeviceLocation()
    runClock()
    print("ok")
}

// MARK: Device location helpers

func runDeviceLocation() {
    let branchburgLat = 40.5789
    let branchburgLon = -74.6962
    let nearbyLat = 40.5805
    let nearbyLon = -74.6950
    let southBrunswickLat = 40.3834
    let southBrunswickLon = -74.5457

    check(
        WidgetTimelinePlan.shouldReusePlaceName(
            latitude: nearbyLat,
            longitude: nearbyLon,
            cachedLatitude: branchburgLat,
            cachedLongitude: branchburgLon,
            cachedName: "Branchburg Township, New Jersey"
        ),
        "reuses cached city name within 500 m"
    )
    check(
        !WidgetTimelinePlan.shouldReusePlaceName(
            latitude: southBrunswickLat,
            longitude: southBrunswickLon,
            cachedLatitude: branchburgLat,
            cachedLongitude: branchburgLon,
            cachedName: "Branchburg Township, New Jersey"
        ),
        "does not reuse cached city name after moving to another town"
    )
    check(
        !WidgetTimelinePlan.shouldReusePlaceName(
            latitude: branchburgLat,
            longitude: branchburgLon,
            cachedLatitude: branchburgLat,
            cachedLongitude: branchburgLon,
            cachedName: "Current location"
        ),
        "does not treat generic placeholder as a reusable city name"
    )

    let cached = snapshot(
        id: "40.5789,-74.6962",
        lat: branchburgLat,
        lon: branchburgLon,
        fetchedAt: Date()
    )
    var namedCached = cached
    namedCached.locationName = "Branchburg Township, New Jersey"

    let moved = WidgetTimelinePlan.deviceLocationBase(
        latitude: southBrunswickLat,
        longitude: southBrunswickLon,
        resolvedName: "South Brunswick, New Jersey",
        cached: namedCached
    )
    check(moved.base.locationName == "South Brunswick, New Jersey", "moved GPS fix uses reverse-geocoded town")
    check(moved.base.locationId == WidgetTimelinePlan.placeKey(latitude: southBrunswickLat, longitude: southBrunswickLon), "moved GPS fix uses new coordinate key")
    check(moved.fallback?.locationName == "Branchburg Township, New Jersey", "keeps cached snapshot as offline fallback")

    let movedNoGeo = WidgetTimelinePlan.deviceLocationBase(
        latitude: southBrunswickLat,
        longitude: southBrunswickLon,
        resolvedName: nil,
        cached: namedCached
    )
    check(movedNoGeo.base.locationName == "Current location", "never carries an old town name to a far-away fix when reverse geocode fails")

    let sameSpotNoGeo = WidgetTimelinePlan.deviceLocationBase(
        latitude: nearbyLat,
        longitude: nearbyLon,
        resolvedName: nil,
        cached: namedCached
    )
    check(sameSpotNoGeo.base.locationName == "Branchburg Township, New Jersey", "reuses cached town name when GPS stays within 500 m")
}

// MARK: Timeline policy

func slot(_ date: Date, _ temp: Double, _ code: Int, isDay: Bool = true, chance: Int? = nil) -> WidgetHourSlot {
    WidgetHourSlot(
        date: date,
        label: WidgetClock.hourLabel(date, utcOffsetSeconds: 0),
        temperatureF: temp,
        weatherCode: code,
        isDay: isDay,
        precipChance: chance
    )
}

func snapshot(
    id: String = "47.6062,-122.3321",
    lat: Double = 47.6062,
    lon: Double = -122.3321,
    fetchedAt: Date,
    hourly: [WidgetHourSlot]? = nil
) -> WidgetConditionsSnapshot {
    WidgetConditionsSnapshot(
        locationId: id,
        locationName: "Seattle",
        latitude: lat,
        longitude: lon,
        temperatureF: 60,
        feelsLikeF: 58,
        weatherCode: 2,
        isDay: true,
        conditionText: "Partly cloudy",
        symbolName: "cloud.sun.fill",
        precipChance: 10,
        highF: 66,
        lowF: 50,
        nextHoursHint: "",
        fetchedAt: fetchedAt,
        hourly: hourly
    )
}

func runTimeline() {
    // A fresh snapshot (younger than the 40-minute window) no longer short-circuits the timeline.
    let fresh = snapshot(fetchedAt: Date().addingTimeInterval(-60))
    check(fresh.isFresh, "the sample snapshot is inside the old 40-minute window")
    for configured in [true, false] {
        for snapshotExists in [true, false] {
            check(
                WidgetTimelinePlan.decideTimeline(hasSnapshot: snapshotExists, hasConfiguredPlace: configured) != .useSnapshot,
                "decideTimeline never returns useSnapshot (configured \(configured), snapshot \(snapshotExists))"
            )
        }
    }
    check(
        WidgetTimelinePlan.decideTimeline(hasSnapshot: true, hasConfiguredPlace: true) == .fetchConfiguredPlace,
        "a chosen place is fetched live even with a fresh snapshot"
    )
    check(
        WidgetTimelinePlan.decideTimeline(hasSnapshot: true, hasConfiguredPlace: false) == .refreshSnapshot,
        "a widget that follows the app refreshes the snapshot's place live even when it is fresh"
    )
    check(
        WidgetTimelinePlan.decideTimeline(hasSnapshot: false, hasConfiguredPlace: true) == .fetchConfiguredPlace,
        "a chosen place with no snapshot is fetched live"
    )
    check(
        WidgetTimelinePlan.decideTimeline(hasSnapshot: false, hasConfiguredPlace: false) == .empty,
        "no place and no snapshot is empty"
    )
    // The old decision is unchanged for the Watch-style callers and still says useSnapshot.
    check(
        WidgetTimelinePlan.decide(hasSnapshot: true, snapshotFresh: true, hasConfiguredPlace: false, snapshotMatchesPlace: false) == .useSnapshot,
        "decide still exists, but the timeline no longer calls it"
    )

    // Place isolation: another place's snapshot is not this widget's, so it is never the fallback.
    let miamiPlace = (lat: 25.76168, lon: -80.19179, id: "25.76168,-80.19179|TWlhbWk=")
    check(
        !WidgetTimelinePlan.samePlace(
            snapshotLatitude: fresh.latitude,
            snapshotLongitude: fresh.longitude,
            snapshotLocationId: fresh.locationId,
            placeLatitude: miamiPlace.lat,
            placeLongitude: miamiPlace.lon,
            placeId: miamiPlace.id
        ),
        "a Seattle snapshot is not shown for a Miami widget"
    )
    check(
        WidgetTimelinePlan.afterFailedFetch(hasSnapshot: true, snapshotMatchesPlace: false, hasConfiguredPlace: true) == .unavailable,
        "a failed live fetch for Miami does not fall back to the Seattle snapshot"
    )

    // Hourly slots become several timeline entries, each with its own temperature and condition.
    let now = Date(timeIntervalSince1970: 1_800_000_000 + 20 * 60)
    let hour = Date(timeIntervalSince1970: 1_800_000_000)
    var slots: [WidgetHourSlot] = []
    let temps: [Double] = [60, 61, 63, 62, 58, 55, 54, 53, 52, 51, 50, 49]
    let codes = [2, 2, 61, 63, 3, 3, 2, 1, 0, 0, 0, 0]
    for index in 0..<12 {
        slots.append(slot(hour.addingTimeInterval(Double(index) * 3600), temps[index], codes[index]))
    }
    let planned = snapshot(fetchedAt: now, hourly: slots)
    let steps = WidgetTimelinePlan.steps(from: planned, now: now)
    check(steps.count > 1, "hourly slots produce more than one timeline entry")
    check(steps.count == WidgetTimelinePlan.maxFutureEntries + 1, "entries are capped at the planned count")
    check(steps[0].date == now, "the first entry is now")
    check(steps[0].snapshot.temperatureF == 60, "the first entry keeps the live reading")
    check(Set(steps.map(\.date)).count == steps.count, "every entry has its own date")
    check(steps.map(\.date) == steps.map(\.date).sorted(), "entry dates ascend")
    check(steps[1].date == hour.addingTimeInterval(3600), "the next entry is the next hour boundary")
    check(steps[1].snapshot.temperatureF == 61, "the 1 hour entry shows that hour's temperature")
    check(steps[2].snapshot.temperatureF == 63 && steps[2].snapshot.weatherCode == 61, "the 2 hour entry shows that hour's rain")
    check(steps[2].snapshot.conditionText == "Light rain", "the condition text follows the entry's code")
    check(steps[2].snapshot.feelsLikeF == nil, "feels-like is not carried to a future hour")
    check(steps[2].snapshot.highF == 66 && steps[2].snapshot.lowF == 50, "high and low stay on later entries")
    let shown = Set(steps.compactMap(\.snapshot.temperatureF))
    check(shown.count > 3, "the shown temperature changes across entries without a new fetch")
    check(
        steps.allSatisfy { $0.date <= now.addingTimeInterval(WidgetTimelinePlan.entryHorizon) },
        "entries stay inside the horizon"
    )
    // Strip: only hours after the entry's own date.
    let upcoming = steps[1].snapshot.upcomingSlots(after: steps[1].date, limit: 5)
    check(upcoming.count == 5 && upcoming[0].date == hour.addingTimeInterval(2 * 3600), "the strip starts after the entry's hour")
    check(WidgetTimelinePlan.steps(from: snapshot(fetchedAt: now), now: now).count == 1, "no hourly slots means one entry")

    // Reload policy.
    check(WidgetTimelinePlan.reloadDate(now: now, outcome: .live) == now.addingTimeInterval(30 * 60), "live reading reloads in 30 minutes")
    check(WidgetTimelinePlan.reloadDate(now: now, outcome: .fallback) < WidgetTimelinePlan.reloadDate(now: now, outcome: .live), "a fallback retries sooner")
    check(WidgetTimelinePlan.reloadDate(now: now, outcome: .none) == now.addingTimeInterval(5 * 60), "nothing to show retries in 5 minutes")

    // Optional fields have defaults: an older snapshot without them still decodes.
    let old = """
    {"locationId":"1,2","locationName":"A","latitude":1,"longitude":2,"isDay":true,"conditionText":"","symbolName":"cloud.fill","nextHoursHint":"","fetchedAt":"2025-01-01T00:00:00Z"}
    """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try? decoder.decode(WidgetConditionsSnapshot.self, from: Data(old.utf8))
    check(decoded != nil, "a snapshot without the new fields still decodes")
    check(decoded?.hourly == nil && decoded?.usesAppleWeather == nil && decoded?.utcOffsetSeconds == nil, "new fields default to nil")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(planned), let back = try? decoder.decode(WidgetConditionsSnapshot.self, from: data) {
        check(back.hourly?.count == 12, "hourly slots survive the App Group round trip")
    } else {
        check(false, "a snapshot with hourly slots encodes and decodes")
    }
}

// MARK: Clock

func runClock() {
    let epoch = 1_800_000_000
    let midnight = Date(timeIntervalSince1970: Double(epoch - epoch % 86_400))
    func label(_ hour: Int, _ minute: Int = 0, offset: Int = 0) -> String {
        WidgetClock.hourLabel(midnight.addingTimeInterval(Double(hour * 3600 + minute * 60)), utcOffsetSeconds: offset)
    }
    check(label(0) == "12 AM", "midnight is 12 AM")
    check(label(1) == "1 AM", "1 AM")
    check(label(11) == "11 AM", "11 AM")
    check(label(12) == "12 PM", "noon is 12 PM")
    check(label(13) == "1 PM", "13:00 is 1 PM")
    check(label(16) == "4 PM", "16:00 is 4 PM")
    check(label(23) == "11 PM", "23:00 is 11 PM")
    check(label(16, offset: -8 * 3600) == "8 AM", "the place offset is applied, not the device zone")
    check(label(1, offset: -3 * 3600) == "10 PM", "a negative offset crosses midnight")
    check(label(12, 0, offset: 5 * 3600 + 1800) == "5:30 PM", "a half-hour zone keeps its minutes")
    for hour in 0..<24 {
        let text = label(hour)
        check(text.hasSuffix(" AM") || text.hasSuffix(" PM"), "label \(text) has a meridiem")
        check(!text.contains(":") || text.contains(" "), "label \(text) is not a 24-hour stamp")
        if let first = text.split(separator: " ").first, let value = Int(first) {
            check((1...12).contains(value), "label \(text) hour is 1 to 12")
        } else {
            check(false, "label \(text) starts with a number")
        }
    }
    check(WidgetClock.compact("4:00 PM") == "4p", "compact labels stay short and 12-hour")
    check(WidgetClock.compact("4 PM") == "4p", "compact handles the tile label form")
    check(WidgetClock.compact("12:30 AM") == "12:30a", "compact keeps minutes")
}
