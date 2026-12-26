import Foundation

/// Decides which reading a widget timeline may show.
/// The app writes one App Group snapshot for the place it has open.
/// A widget configured for a different place must not display that snapshot.
enum WidgetTimelinePlan: Equatable {
    /// The snapshot is fresh and it belongs to this widget.
    case useSnapshot
    /// Load the configured place from Open-Meteo.
    case fetchConfiguredPlace
    /// Refresh the snapshot's own coordinates. Only when that snapshot is this widget's place.
    case refreshSnapshot
    /// The refresh failed. Keep the last reading while it is still inside the stale window.
    case keepStaleSnapshot
    /// A place was chosen and neither a matching snapshot nor Open-Meteo produced a reading.
    case unavailable
    /// No chosen place and no snapshot.
    case empty

    /// App snapshots store `locationId` as four-decimal coordinates (`47.6062,-122.3321`).
    /// Widget configuration ids are five-decimal coordinates plus a name (`47.60620,-122.33210|…`).
    /// Compare the coordinates, not the raw id strings.
    static func samePlace(
        snapshotLatitude: Double,
        snapshotLongitude: Double,
        snapshotLocationId: String,
        placeLatitude: Double,
        placeLongitude: Double,
        placeId: String
    ) -> Bool {
        if !snapshotLocationId.isEmpty, snapshotLocationId == placeId { return true }
        let snapshotKey = placeKey(latitude: snapshotLatitude, longitude: snapshotLongitude)
        let placeKey = placeKey(latitude: placeLatitude, longitude: placeLongitude)
        if snapshotKey == placeKey { return true }
        return snapshotLocationId == placeKey
    }

    static func placeKey(latitude: Double, longitude: Double) -> String {
        String(format: "%.4f,%.4f", latitude, longitude)
    }

    /// Distance in meters between two WGS-84 coordinates (spherical haversine).
    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let toRad = Double.pi / 180
        let dLat = (lat2 - lat1) * toRad
        let dLon = (lon2 - lon1) * toRad
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * toRad) * cos(lat2 * toRad) * sin(dLon / 2) * sin(dLon / 2)
        return 6_371_000 * 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }

    /// Reuses the cached place name when the phone is still within 500 m of the last fix.
    static func shouldReusePlaceName(
        latitude: Double,
        longitude: Double,
        cachedLatitude: Double,
        cachedLongitude: Double,
        cachedName: String
    ) -> Bool {
        let trimmed = cachedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix(","),
              trimmed.caseInsensitiveCompare("Current location") != .orderedSame else {
            return false
        }
        return distanceMeters(lat1: latitude, lon1: longitude, lat2: cachedLatitude, lon2: cachedLongitude) <= 500
    }

    /// Builds the base snapshot for a live phone GPS fix, preserving a matching cached
    /// snapshot as the offline fallback.
    static func deviceLocationBase(
        latitude: Double,
        longitude: Double,
        resolvedName: String?,
        cached: WidgetConditionsSnapshot?
    ) -> (base: WidgetConditionsSnapshot, fallback: WidgetConditionsSnapshot?) {
        let locationId = placeKey(latitude: latitude, longitude: longitude)
        let cleaned = resolvedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String
        if let cleaned, !cleaned.isEmpty, !cleaned.hasPrefix(",") {
            name = cleaned
        } else if let cached, shouldReusePlaceName(
            latitude: latitude,
            longitude: longitude,
            cachedLatitude: cached.latitude,
            cachedLongitude: cached.longitude,
            cachedName: cached.locationName
        ) {
            name = cached.locationName
        } else {
            name = "Current location"
        }
        let base = WidgetConditionsSnapshot.shell(
            locationId: locationId,
            locationName: name,
            latitude: latitude,
            longitude: longitude
        )
        return (base, cached)
    }

    /// First choice before any network call.
    /// `snapshotMatchesPlace` is ignored when the widget has no chosen place: it follows the app.
    static func decide(
        hasSnapshot: Bool,
        snapshotFresh: Bool,
        hasConfiguredPlace: Bool,
        snapshotMatchesPlace: Bool
    ) -> WidgetTimelinePlan {
        let aligned = hasSnapshot && (!hasConfiguredPlace || snapshotMatchesPlace)
        if aligned && snapshotFresh { return .useSnapshot }
        if hasConfiguredPlace { return .fetchConfiguredPlace }
        if hasSnapshot { return .refreshSnapshot }
        return .empty
    }

    /// What to do after the configured-place fetch fails.
    /// A snapshot for a different place is not a fallback.
    static func afterFailedFetch(
        hasSnapshot: Bool,
        snapshotMatchesPlace: Bool,
        hasConfiguredPlace: Bool
    ) -> WidgetTimelinePlan {
        if hasSnapshot && (!hasConfiguredPlace || snapshotMatchesPlace) {
            return .refreshSnapshot
        }
        if hasConfiguredPlace { return .unavailable }
        return .empty
    }

    /// What to do after refreshing the matching snapshot fails.
    static func afterFailedRefresh(
        hasConfiguredPlace: Bool,
        withinStaleWindow: Bool
    ) -> WidgetTimelinePlan {
        if withinStaleWindow { return .keepStaleSnapshot }
        if hasConfiguredPlace { return .unavailable }
        return .empty
    }
}

// MARK: Timeline policy

/// How a timeline reload ended, which sets the next reload.
enum WidgetReloadOutcome: Equatable {
    /// A fresh WeatherKit or Open-Meteo reading was fetched this reload.
    case live
    /// The fetch failed and the last matching snapshot is shown.
    case fallback
    /// Nothing to show: no place and no snapshot, or the fetch failed with no fallback.
    case none
}

extension WidgetTimelinePlan {
    /// How long a live reading waits before the next reload. WidgetKit's own budget
    /// still decides when `timeline()` actually runs.
    static let liveReloadInterval: TimeInterval = 30 * 60
    static let fallbackReloadInterval: TimeInterval = 15 * 60
    static let emptyReloadInterval: TimeInterval = 5 * 60
    /// Hourly entries stop this far ahead. A reload replaces them long before.
    static let entryHorizon: TimeInterval = 8 * 60 * 60
    static let maxFutureEntries = 7

    /// Timeline policy. A fresh App Group snapshot does not short-circuit it: a chosen
    /// place always loads live, and a widget that follows the app loads the snapshot's
    /// own coordinates live. The snapshot is the fallback when that fetch fails,
    /// and a different place's snapshot is never the fallback.
    static func decideTimeline(hasSnapshot: Bool, hasConfiguredPlace: Bool) -> WidgetTimelinePlan {
        if hasConfiguredPlace { return .fetchConfiguredPlace }
        if hasSnapshot { return .refreshSnapshot }
        return .empty
    }

    static func reloadDate(now: Date, outcome: WidgetReloadOutcome) -> Date {
        switch outcome {
        case .live: return now.addingTimeInterval(liveReloadInterval)
        case .fallback: return now.addingTimeInterval(fallbackReloadInterval)
        case .none: return now.addingTimeInterval(emptyReloadInterval)
        }
    }

    struct Step {
        var date: Date
        var snapshot: WidgetConditionsSnapshot
    }

    /// One step now, then one at each upcoming hour slot (up to `maxFutureEntries`
    /// within `entryHorizon`), so the shown hour, temperature, and condition advance
    /// without another network call. Without hourly slots there is only the first step.
    static func steps(from snapshot: WidgetConditionsSnapshot, now: Date) -> [Step] {
        var result = [Step(date: now, snapshot: snapshot)]
        let limit = now.addingTimeInterval(entryHorizon)
        var last = now
        for slot in (snapshot.hourly ?? []).sorted(by: { $0.date < $1.date }) {
            if result.count > maxFutureEntries { break }
            guard slot.date > now.addingTimeInterval(60), slot.date <= limit, slot.date > last else { continue }
            result.append(Step(date: slot.date, snapshot: snapshot.applying(slot)))
            last = slot.date
        }
        return result
    }
}

// MARK: Meteocons

/// WMO weather code and day/night to the bundled Meteocon PNG, without the extension.
/// Same table as `getWeatherIconFile` in `jaccuweather-logic.js`; a test compares them.
enum WidgetMeteocon {
    static func fileName(code: Int?, isDay: Bool) -> String {
        guard let code else { return isDay ? "clear-day" : "clear-night" }
        return (isDay ? day[code] : night[code]) ?? (isDay ? "clear-day" : "clear-night")
    }

    private static let night: [Int: String] = [
        0: "clear-night", 1: "mostly-clear-night", 2: "partly-cloudy-night", 3: "overcast-night",
        45: "fog-night", 48: "fog-night",
        51: "partly-cloudy-night-drizzle", 53: "partly-cloudy-night-drizzle", 55: "partly-cloudy-night-drizzle",
        56: "partly-cloudy-night-sleet", 57: "partly-cloudy-night-sleet",
        61: "partly-cloudy-night-rain", 63: "overcast-night-rain", 65: "extreme-night-rain",
        66: "partly-cloudy-night-sleet", 67: "overcast-night-sleet",
        71: "partly-cloudy-night-snow", 73: "overcast-night-snow", 75: "extreme-night-snow",
        77: "overcast-night-snow",
        80: "partly-cloudy-night-rain", 81: "overcast-night-rain", 82: "extreme-night-rain",
        85: "partly-cloudy-night-snow", 86: "overcast-night-snow",
        95: "thunderstorms-night-rain", 96: "thunderstorms-night-hail", 99: "thunderstorms-night-hail"
    ]

    private static let day: [Int: String] = [
        0: "clear-day", 1: "mostly-clear-day", 2: "partly-cloudy-day", 3: "overcast-day",
        45: "fog-day", 48: "fog-day",
        51: "partly-cloudy-day-drizzle", 53: "partly-cloudy-day-drizzle", 55: "partly-cloudy-day-drizzle",
        56: "partly-cloudy-day-sleet", 57: "partly-cloudy-day-sleet",
        61: "partly-cloudy-day-rain", 63: "overcast-day-rain", 65: "extreme-day-rain",
        66: "partly-cloudy-day-sleet", 67: "overcast-day-sleet",
        71: "partly-cloudy-day-snow", 73: "overcast-day-snow", 75: "extreme-day-snow",
        77: "overcast-day-snow",
        80: "partly-cloudy-day-rain", 81: "overcast-day-rain", 82: "extreme-day-rain",
        85: "partly-cloudy-day-snow", 86: "overcast-day-snow",
        95: "thunderstorms-day-rain", 96: "thunderstorms-day-hail", 99: "thunderstorms-day-hail"
    ]
}
