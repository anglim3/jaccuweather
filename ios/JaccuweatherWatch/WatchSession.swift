import Foundation
import Observation
import WatchConnectivity
import WidgetKit

@MainActor
@Observable
final class WatchWeatherModel {
    var snapshot: WidgetConditionsSnapshot
    var hours: [WatchHourSlot] = []
    var days: [WatchDaySlot] = []
    var sun: WatchSunTimes?
    var alert: WatchAlertSummary?
    var favorites: [WatchFavoritePlace] = []
    private let hub = WatchSessionHub()
    private var generation = 0
    private var pinned: WatchPlace?

    init() {
        snapshot = WatchMirrorStore.load() ?? WatchMirror.defaultPlace
        if let launch = WatchLaunchPlace.pinned() {
            pinned = launch
            snapshot = launch.shell()
        }
        favorites = WatchFavoritesSample.places(in: [:])
    }

    /// Current place, then phone favorites that are not that same coordinate.
    var places: [WatchFavoritePlace] {
        WatchFavoritesPlan.switcher(
            current: WatchFavoritePlace(
                name: placeName,
                latitude: snapshot.latitude,
                longitude: snapshot.longitude
            ),
            favorites: favorites
        )
    }

    func isSelected(_ place: WatchFavoritePlace) -> Bool {
        WatchFavoritesPlan.sameCoordinates(
            latitude: snapshot.latitude,
            longitude: snapshot.longitude,
            otherLatitude: place.latitude,
            otherLongitude: place.longitude
        )
    }

    var placeName: String {
        snapshot.locationName.isEmpty ? "Jaccuweather" : snapshot.locationName
    }

    var symbolName: String {
        snapshot.symbolName.isEmpty ? "cloud.fill" : snapshot.symbolName
    }

    var temperatureText: String {
        Self.degrees(snapshot.temperatureF)
    }

    /// Feels-like when it is far enough from the displayed temperature to show.
    var feelsChip: WatchFeelsLike.Chip? {
        WatchFeelsLike.chip(temperatureF: snapshot.temperatureF, feelsLikeF: snapshot.feelsLikeF)
    }

    /// Feels-like when the chip is visible, otherwise the condition.
    var detailText: String {
        if snapshot.temperatureF == nil { return "Updating" }
        if let chip = feelsChip { return chip.text }
        if !snapshot.conditionText.isEmpty { return snapshot.conditionText }
        return ""
    }

    var conditionText: String {
        if snapshot.temperatureF == nil { return "" }
        if feelsChip != nil { return snapshot.conditionText }
        return ""
    }

    var accessibilityLabel: String {
        let atmosphere = snapshot.atmosphereMetrics
        var atmosphereSpoken: [String] = []
        if let uv = WatchAtmosphere.uvChip(atmosphere) { atmosphereSpoken.append(uv.spoken) }
        if let wind = WatchAtmosphere.windChip(atmosphere) { atmosphereSpoken.append(wind.spoken) }
        if let humidity = WatchAtmosphere.humidityLine(atmosphere) { atmosphereSpoken.append(humidity.spoken) }
        let condition = snapshot.temperatureF == nil ? "" : snapshot.conditionText
        let alertSpoken: String? = {
            guard let alert else { return nil }
            return alert.spokenLabel
        }()
        return WatchSpoken.glance(
            place: placeName,
            temperatureText: temperatureText,
            condition: condition,
            feelsSpoken: feelsChip?.spoken,
            dewSpoken: WatchDewPoint.chip(fahrenheit: snapshot.dewPointF)?.spoken,
            aqiSpoken: WatchAQI.chip(usAqi: snapshot.usAqi, category: snapshot.usAqiCategory)?.spoken,
            atmosphere: atmosphereSpoken,
            sunSpoken: (sun?.hasAny == true) ? sun?.spoken : nil,
            freshnessSpoken: WatchFreshness.line(fetchedAt: snapshot.fetchedAt)?.spoken,
            alertSpoken: alertSpoken
        )
    }

    func start() async {
        hub.onContext = { [weak self] in
            Task { @MainActor in
                await self?.refresh()
            }
        }
        hub.activate()
        await refresh()
    }

    /// Complication tap, or `jaccuweather://place?...` from the simulator.
    func open(_ url: URL) {
        guard var place = WatchPlaceLink.place(from: url) else { return }
        place.explicit = true
        show(place)
    }

    /// Favorites row. Writes `watch-place.json` before the forecast returns
    /// so the complication can move with the pick.
    func select(_ favorite: WatchFavoritePlace) {
        show(WatchPlace(
            locationId: String(format: "%.4f,%.4f", favorite.latitude, favorite.longitude),
            locationName: favorite.name,
            latitude: favorite.latitude,
            longitude: favorite.longitude,
            explicit: true
        ))
    }

    private func show(_ place: WatchPlace) {
        let changed = !WatchFavoritesPlan.sameCoordinates(
            latitude: snapshot.latitude,
            longitude: snapshot.longitude,
            otherLatitude: place.latitude,
            otherLongitude: place.longitude
        )
        pinned = place
        if changed {
            snapshot = place.shell()
            hours = []
            days = []
            sun = nil
            alert = nil
        } else if snapshot.locationName != place.locationName {
            snapshot.locationName = place.locationName
        }
        WatchPlaceStore.save(place)
        WidgetCenter.shared.reloadTimelines(ofKind: WatchMirror.complicationKind)
        Task { await refresh() }
    }

    func refresh() async {
        generation += 1
        let token = generation
        let context = WatchAlertSample.context(hub.context)
        favorites = WatchFavoritesSample.places(in: context)
        let reading = await WatchConditionsLoader.load(phoneContext: context, pinned: pinned, publishPlace: true)
        guard token == generation else { return }
        var shown = reading.snapshot
        WatchFreshnessSample.apply(&shown)
        snapshot = shown
        hours = reading.hours
        days = reading.days
        sun = reading.sun
        alert = Self.alert(from: context, displayed: reading.snapshot)
        #if DEBUG
        WatchPlaceStore.writeProbe(role: "app")
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: WatchMirror.complicationKind)
    }

    /// The badge follows the phone payload for the place on screen.
    /// A payload for a different city, or one missing title, severity, or count, stays quiet.
    private static func alert(from context: [String: Any], displayed: WidgetConditionsSnapshot) -> WatchAlertSummary? {
        guard let summary = WatchAlertPayload.summary(from: context) else { return nil }
        if let phone = WatchMirrorPayload.snapshot(from: context), !WatchMirror.samePlace(phone, displayed) {
            return nil
        }
        return summary
    }

    private static func degrees(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int(value.rounded()))°"
    }
}

enum WatchFreshnessSample {
    /// Debug launches can age the shown reading with `-watchAgeMinutes 180`.
    /// The forecast still loads. Only a real `fetchedAt` moves back, so the
    /// distantPast placeholder stays blank.
    static func apply(_ snapshot: inout WidgetConditionsSnapshot) {
        #if DEBUG
        guard snapshot.fetchedAt != .distantPast, let minutes = minutesArgument else { return }
        snapshot.fetchedAt = Date().addingTimeInterval(-minutes * 60)
        #endif
    }

    #if DEBUG
    private static var minutesArgument: Double? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-watchAgeMinutes"), index + 1 < args.count else { return nil }
        guard let minutes = Double(args[index + 1]), minutes.isFinite, minutes >= 0 else { return nil }
        return minutes
    }
    #endif
}

enum WatchFavoritesSample {
    /// Debug launches can seed a phone favorites list with `-watchFavoritesSample 1`
    /// when the context has no `favorites` field. `-watchPlaces 1` opens the list.
    static var presentsList: Bool {
        #if DEBUG
        return flag("watchPlaces")
        #else
        return false
        #endif
    }

    static func places(in context: [String: Any]) -> [WatchFavoritePlace] {
        let decoded = WatchFavoritesPlan.places(from: context)
        #if DEBUG
        if !decoded.isEmpty || !flag("watchFavoritesSample") { return decoded }
        return WatchFavoritesPlan.compact([
            WatchFavoritesPlan.Input(name: "Portland", latitude: 45.5152, longitude: -122.6784),
            WatchFavoritesPlan.Input(name: "Denver", latitude: 39.7392, longitude: -104.9903),
            WatchFavoritesPlan.Input(name: "Juneau", latitude: 58.3019, longitude: -134.4197)
        ])
        #else
        return decoded
        #endif
    }

    #if DEBUG
    private static func flag(_ name: String) -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-\(name)"), index + 1 < args.count else { return false }
        return args[index + 1] == "1"
    }
    #endif
}

enum WatchDayDetailLaunch {
    /// Debug launches can open the first day sheet with `-watchDayDetail 1`.
    static var opensFirst: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-watchDayDetail"), index + 1 < args.count else { return false }
        return args[index + 1] == "1"
        #else
        return false
        #endif
    }
}

enum WatchHourDetailLaunch {
    /// Debug launches can open the first hour sheet with `-watchHourDetail 1`.
    static var opensFirst: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-watchHourDetail"), index + 1 < args.count else { return false }
        return args[index + 1] == "1"
        #else
        return false
        #endif
    }
}

enum WatchAlertSample {
    /// Debug launches can seed a phone payload with `-watchAlertSample 1`.
    /// A context that already has title, severity, and count is left as the phone sent it.
    /// Pair with `-name Juneau -lat 58.3019 -lon -134.4197` to pin that city.
    /// `-watchAlertDetail 1` opens the sheet once an alert is on screen.
    static var presentsDetail: Bool {
        #if DEBUG
        return flag("watchAlertDetail")
        #else
        return false
        #endif
    }

    static func context(_ base: [String: Any]) -> [String: Any] {
        #if DEBUG
        guard flag("watchAlertSample") else { return base }
        if WatchAlertPayload.summary(from: base) != nil { return base }
        var merged = base
        // A leftover phone snapshot for another city would hide this sample.
        merged.removeValue(forKey: "snapshot")
        merged[WatchAlertPayload.titleKey] = "Wind Advisory"
        merged[WatchAlertPayload.severityKey] = "Moderate"
        merged[WatchAlertPayload.countKey] = 2
        merged[WatchAlertPayload.eventKey] = "Wind Advisory"
        merged[WatchAlertPayload.headlineKey] = "Wind Advisory for Juneau until Saturday evening"
        merged[WatchAlertPayload.endsKey] = "Ends Oct 3, 6:00 PM"
        merged[WatchAlertPayload.instructionKey] = "Secure loose outdoor objects."
        return merged
        #else
        return base
        #endif
    }

    #if DEBUG
    private static func flag(_ name: String) -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-\(name)"), index + 1 < args.count else { return false }
        return args[index + 1] == "1"
    }
    #endif
}

final class WatchSessionHub: NSObject, WCSessionDelegate {
    var onContext: (() -> Void)?
    private var started = false

    var context: [String: Any] {
        guard WCSession.isSupported() else { return [:] }
        return WCSession.default.receivedApplicationContext
    }

    func activate() {
        guard WCSession.isSupported(), !started else { return }
        started = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        if activationState == .activated { onContext?() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        onContext?()
    }
}
