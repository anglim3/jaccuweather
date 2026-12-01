import Foundation
import CoreLocation
import Observation
import SwiftUI
import UIKit

final class LocationProvider: NSObject, CLLocationManagerDelegate {
    var onUpdate: ((CLLocationCoordinate2D) -> Void)?
    var onDenied: (() -> Void)?
    var onFail: ((Error) -> Void)?
    private let manager = CLLocationManager()
    private var delegateReady = false

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var isAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    var isDenied: Bool {
        switch manager.authorizationStatus {
        case .denied, .restricted: return true
        default: return !CLLocationManager.locationServicesEnabled()
        }
    }

    func request() {
        if !delegateReady {
            delegateReady = true
            manager.delegate = self
        }
        guard CLLocationManager.locationServicesEnabled() else {
            onDenied?()
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        case .denied, .restricted:
            onDenied?()
        @unknown default:
            onDenied?()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        case .denied, .restricted:
            onDenied?()
        case .notDetermined:
            break
        @unknown default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        onUpdate?(coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onFail?(error)
    }
}

struct HourRow: Identifiable, Equatable {
    let id: Int
    let time: String
    let clock: String
    let code: Int?
    let isDay: Bool
    let temp: Double?
    let feels: Double?
    let precip: Double?
    let snow: Double?
    let precipChance: Int?
    let wind: Double?
    let windDir: Double?
    let windGust: Double?
    let uv: Double?
    let uvLabel: String
    let cloudLow: Double?
    let cloudMid: Double?
    let cloudHigh: Double?
    let pressure: Double?
    let cloud: Double?
    let humidity: Double?
    let radiation: Double?
    let brightness: Double
    let niceScore: Double
    let moonPhase: Double
    let iconFile: String
}

struct DayRow: Identifiable, Equatable {
    let id: Int
    let date: String
    let label: String
    let fullLabel: String
    let summary: String
    let code: Int?
    let high: Double?
    let low: Double?
    let precip: Double?
    let precipChance: Int?
    let uv: Double?
    let wind: Double?
    let feelsHigh: Double?
    let feelsLow: Double?
    let sunrise: String?
    let sunset: String?
    let sunriseClock: String
    let sunsetClock: String
    let iconFile: String
    let snowSum: Double
    let gust: Double
    let humidityAvg: Double
    let cloudLowAvg: Double
    let cloudMidAvg: Double
    let cloudHighAvg: Double
    let brightness: Double
    let pressureInHg: Double
    let niceScore: Double
    let moonPhase: Double
}

struct SunSnapshot: Equatable {
    var high: Double?
    var low: Double?
    var sunriseLabel: String
    var sunsetLabel: String
    var sunriseMs: Double
    var sunsetMs: Double
}

struct MoonSnapshot: Equatable {
    var emoji: String = "🌑"
    var name: String = "—"
    var rise: String = "—"
    var set: String = "—"
    var illumination: String = "—"
    var nextFull: String = "—"
    var nextNew: String = "—"
}

private struct PlacePreference: Codable {
    var followsDeviceLocation: Bool
    var explicit: GeoResult?
    var lastKnown: GeoResult?
}

private enum PlaceStore {
    static let key = "jaccuweather.placePreference.v1"

    static func load() -> PlacePreference {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode(PlacePreference.self, from: data) else {
            return PlacePreference(followsDeviceLocation: true, explicit: nil, lastKnown: nil)
        }
        return stored
    }

    static func save(_ preference: PlacePreference) {
        guard let data = try? JSONEncoder().encode(preference) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

enum SavedPlace {
    /// The city last chosen in the app, or the last device fix it stored.
    static func current() -> GeoResult? {
        let preference = PlaceStore.load()
        if preference.followsDeviceLocation == false, let explicit = preference.explicit {
            return explicit
        }
        return preference.lastKnown ?? preference.explicit
    }
}

@Observable
@MainActor
final class WeatherViewModel {
    var locationName = ""
    var coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    var weather: WeatherBundle?
    var pollen: JSONMap?
    /// True after a place change until that place's pollen request finishes.
    var pollenPending = false
    var alerts: [NWSAlertFeature] = []
    var alertsFailed = false
    var alertIconFiles: [String: String] = [:]
    var tides: TideSnapshot?
    var health: CachedHealth?
    var isLoading = false
    var isLocating = false
    var showsPlacePrompt = false
    var hasResolvedPlace = false
    var errorMessage: String?
    var statusNote: String?
    /// False when the optional ensemble did not load and the core forecast is showing.
    var ensembleAvailable = false
    var searchQuery = ""
    var searchResults: [GeoResult] = []
    var searchError: String?
    var isSearching = false
    var lastFetchMs: Double = 0
    var lastUpdatedLabel = ""
    var hourlyMode = "conditions"
    var hourlyRows: [HourRow] = []
    var dailyRows: [DayRow] = []
    var sun: SunSnapshot?
    var precipTiming = ""
    /// True when the current conditions and next-hour line came from Apple Weather.
    var currentFromAppleWeather = false
    var weeklySnow: WeeklySnowSummary?
    var pressureText = "—"
    var pressureTrend = "Steady"
    var moon = MoonSnapshot()
    var conditionDescription = ""
    var conditionIcon = "clear-day.svg"
    var currentUVDetail = ""
    var appearance: JWAppearance = .stored
    var alertNotificationsOn = false
    var precipNotificationsOn = false
    var alertNotificationNote = ""
    var freezeNotificationsOn = false
    var freezeNotificationNote = ""
    var windGustNotificationsOn = false
    var windGustNotificationNote = ""
    /// Changes when a freeze notice, a high-wind notice, or `jaccuweather://forecast` asks for the Forecast tab.
    var forecastRouteToken = 0
    var routedAlert: NWSAlertFeature?
    /// Changes when Shortcuts asks the app to show Now.
    var intentNowToken: String?
    /// Changes when a precipitation notification asks the app to show Forecast.
    var forecastTabToken: String?

    let favorites = FavoritesStore()
    let staleAfterMs: Double = 15 * 60 * 1000

    private let weatherService = WeatherService()
    private let geocoding = GeocodingService()
    private let pollenService = PollenService()
    private let alertsService = AlertsService()
    private let tideService = TideService()
    private let locator = LocationProvider()
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var tickTask: Task<Void, Never>?
    private var preference = PlacePreference(followsDeviceLocation: true, explicit: nil, lastKnown: nil)
    private var followsDeviceLocation = true
    private var sessionPinsLocation = false
    private var holdingLastKnown = false
    private var locationTries = 0
    private var lastFix: CLLocationCoordinate2D?
    private var refreshSerial = 0
    private var snowTask: Task<Void, Never>?
    private var openObserver: NSObjectProtocol?

    var currentPlace: GeoResult {
        GeoResult(name: locationName, latitude: coordinate.latitude, longitude: coordinate.longitude, admin1: nil, country: nil)
    }

    var pressureDisplay: (value: String, trend: String) { (pressureText, pressureTrend) }

    /// True while a newly chosen place is still showing the previous place's readings.
    var hidingStalePlace = false

    /// True while Now, Forecast, and Health show skeleton placeholders.
    var showsWeatherSkeleton: Bool {
        SkeletonPolicy.showsWeather(
            forced: LaunchArgs.showSkeleton,
            isLoading: isLoading,
            isLocating: isLocating,
            hasWeather: weather != nil,
            showsPlacePrompt: showsPlacePrompt,
            hidingStalePlace: hidingStalePlace,
            hasBlockingError: !(errorMessage ?? "").isEmpty
        )
    }

    var blockingMessage: String? {
        if hidingStalePlace {
            if let errorMessage, !isLoading { return errorMessage }
            return "Fetching forecast…"
        }
        guard weather == nil, !showsPlacePrompt else { return nil }
        if isLocating { return "Finding your location…" }
        if isLoading { return "Fetching forecast…" }
        return nil
    }

    /// Dark stays on the navy field. Light uses the current WMO code and `is_day`.
    var pageSky: JWSky {
        guard appearance == .light, let weather else { return .navy }
        let isDay = weather.current.int("is_day") != 0
        return JWSky.matching(weatherCode: weather.current.int("weather_code"), isDay: isDay)
    }

    func setAppearance(_ value: JWAppearance) {
        guard appearance != value else { return }
        appearance = value
        UserDefaults.standard.set(value.rawValue, forKey: JWAppearance.storageKey)
    }

    func toggleAppearance() {
        setAppearance(appearance == .light ? .dark : .light)
    }

    func reloadAlertNotificationPreference() {
        alertNotificationsOn = AlertNotificationStore.preference == .on
    }

    func reloadPrecipNotificationPreference() {
        precipNotificationsOn = PrecipNotificationStore.preference == .on
    }

    func refreshAlertNotificationStatus() async {
        reloadAlertNotificationPreference()
        reloadPrecipNotificationPreference()
        guard alertNotificationsOn || precipNotificationsOn else { return }
        if await AlertNotificationCoordinator.shared.authorizationStatus() == .denied {
            alertNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func setAlertNotificationsEnabled(_ enabled: Bool) async {
        let result = await AlertNotificationCoordinator.shared.setEnabled(enabled)
        reloadAlertNotificationPreference()
        switch result {
        case .on:
            alertNotificationNote = ""
            await AlertNotificationCoordinator.shared.handleFreshAlerts(alerts, placeName: locationName)
        case .off:
            alertNotificationNote = ""
        case .denied:
            alertNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func setPrecipNotificationsEnabled(_ enabled: Bool) async {
        let result = await AlertNotificationCoordinator.shared.setPrecipEnabled(enabled)
        reloadPrecipNotificationPreference()
        switch result {
        case .on:
            alertNotificationNote = ""
            await syncPrecipNotification()
        case .off:
            alertNotificationNote = ""
            await AlertNotificationCoordinator.shared.handleFreshPrecip(
                nil,
                placeName: locationName,
                placeKey: precipPlaceKey,
                currentTime: hourlyRows.first?.time ?? ""
            )
        case .denied:
            alertNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func openForecastTab() {
        forecastTabToken = UUID().uuidString
        forecastRouteToken += 1
    }

    func openRoutedAlert(userInfo: [AnyHashable: Any]) {
        guard let id = userInfo[NWSAlertFeature.notificationIDKey] as? String else { return }
        if let match = NWSAlertFeature.routedMatch(
            id: id,
            headline: userInfo["headline"] as? String,
            event: userInfo["event"] as? String,
            alerts: alerts
        ) {
            routedAlert = match
            return
        }
        routedAlert = NWSAlertFeature(notificationUserInfo: userInfo)
    }

    func clearRoutedAlert() {
        routedAlert = nil
    }

    func postSampleAlertNotification() async {
        #if DEBUG
        if await AlertNotificationCoordinator.shared.authorizationStatus() == .notDetermined {
            _ = await setAlertNotificationsEnabled(true)
        }
        guard await AlertNotificationCoordinator.shared.authorizationStatus() != .denied else {
            alertNotificationNote = "Notifications are off for this app in iOS Settings."
            return
        }
        _ = await AlertNotificationCoordinator.shared.postSample(placeName: locationName.isEmpty ? "This place" : locationName)
        #endif
    }

    func postSamplePrecipNotification() async {
        #if DEBUG
        if await AlertNotificationCoordinator.shared.authorizationStatus() == .notDetermined {
            _ = await setPrecipNotificationsEnabled(true)
        }
        guard await AlertNotificationCoordinator.shared.authorizationStatus() != .denied else {
            alertNotificationNote = "Notifications are off for this app in iOS Settings."
            return
        }
        _ = await AlertNotificationCoordinator.shared.postSamplePrecip(placeName: locationName.isEmpty ? "This place" : locationName)
        #endif
    }

    private func postSampleAlertIfRequested() async {
        #if DEBUG
        guard LaunchArgs.alertSample else { return }
        await postSampleAlertNotification()
        #endif
    }

    private func postSamplePrecipIfRequested() async {
        #if DEBUG
        guard LaunchArgs.precipSample else { return }
        await postSamplePrecipNotification()
        #endif
    }

    private func postSampleFreezeIfRequested() async {
        #if DEBUG
        guard LaunchArgs.freezeSample else { return }
        await postSampleFreezeNotification()
        #endif
    }

    private func postSampleWindIfRequested() async {
        #if DEBUG
        guard LaunchArgs.windSample else { return }
        await postSampleWindGustNotification()
        #endif
    }

    private func postDebugSamplesIfRequested() async {
        await postSampleAlertIfRequested()
        await postSamplePrecipIfRequested()
        await postSampleFreezeIfRequested()
        await postSampleWindIfRequested()
    }

    func reloadFreezeNotificationPreference() {
        freezeNotificationsOn = FreezeNotificationStore.isOn()
    }

    func refreshFreezeNotificationStatus() async {
        reloadFreezeNotificationPreference()
        guard freezeNotificationsOn else { return }
        if await FreezeNotificationCoordinator.shared.authorizationStatus() == .denied {
            freezeNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func setFreezeNotificationsEnabled(_ enabled: Bool) async {
        let result = await FreezeNotificationCoordinator.shared.setEnabled(enabled)
        reloadFreezeNotificationPreference()
        switch result {
        case .on:
            freezeNotificationNote = ""
            await notifyFreezeIfNeeded()
        case .off:
            freezeNotificationNote = ""
        case .denied:
            freezeNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func postSampleFreezeNotification() async {
        #if DEBUG
        if await FreezeNotificationCoordinator.shared.authorizationStatus() == .notDetermined {
            _ = await setFreezeNotificationsEnabled(true)
        }
        guard await FreezeNotificationCoordinator.shared.authorizationStatus() != .denied else {
            freezeNotificationNote = "Notifications are off for this app in iOS Settings."
            return
        }
        _ = await FreezeNotificationCoordinator.shared.postSample(placeName: locationName.isEmpty ? "This place" : locationName)
        #endif
    }

    private func notifyFreezeIfNeeded() async {
        guard let weather else { return }
        await FreezeNotificationCoordinator.shared.handleForecast(
            days: dailyRows.map(\.date),
            lows: dailyRows.map(\.low),
            placeName: locationName,
            utcOffsetSeconds: weather.utcOffset
        )
    }

    func reloadWindGustNotificationPreference() {
        windGustNotificationsOn = WindGustNotificationStore.isOn()
    }

    func refreshWindGustNotificationStatus() async {
        reloadWindGustNotificationPreference()
        guard windGustNotificationsOn else { return }
        if await WindGustNotificationCoordinator.shared.authorizationStatus() == .denied {
            windGustNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func setWindGustNotificationsEnabled(_ enabled: Bool) async {
        let result = await WindGustNotificationCoordinator.shared.setEnabled(enabled)
        reloadWindGustNotificationPreference()
        switch result {
        case .on:
            windGustNotificationNote = ""
            await notifyWindGustIfNeeded()
        case .off:
            windGustNotificationNote = ""
        case .denied:
            windGustNotificationNote = "Notifications are off for this app in iOS Settings."
        }
    }

    func postSampleWindGustNotification() async {
        #if DEBUG
        if await WindGustNotificationCoordinator.shared.authorizationStatus() == .notDetermined {
            _ = await setWindGustNotificationsEnabled(true)
        }
        guard await WindGustNotificationCoordinator.shared.authorizationStatus() != .denied else {
            windGustNotificationNote = "Notifications are off for this app in iOS Settings."
            return
        }
        _ = await WindGustNotificationCoordinator.shared.postSample(placeName: locationName.isEmpty ? "This place" : locationName)
        #endif
    }

    private func notifyWindGustIfNeeded() async {
        guard let weather else { return }
        let hours = hourlyRows.map {
            WindHourSample(time: $0.time, clock: $0.clock, speed: $0.wind, gust: $0.windGust)
        }
        await WindGustNotificationCoordinator.shared.handleForecast(
            hours: hours,
            placeName: locationName,
            utcOffsetSeconds: weather.utcOffset
        )
    }

    init() {
        favorites.onChange = {
            WatchSessionBridge.shared.favoritesChanged()
        }
        _ = LogicEngine.shared
        preference = PlaceStore.load()
        followsDeviceLocation = preference.followsDeviceLocation
        if let lat = LaunchArgs.latitude, let lon = LaunchArgs.longitude {
            sessionPinsLocation = true
            coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            locationName = LaunchArgs.placeName ?? "Pinned location"
            hasResolvedPlace = true
        } else if !preference.followsDeviceLocation, let place = preference.explicit {
            followsDeviceLocation = false
            coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
            locationName = Self.shownName(place.displayName)
            hasResolvedPlace = true
            lastFix = coordinate
        } else {
            followsDeviceLocation = true
            if let last = preference.lastKnown {
                coordinate = CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude)
                locationName = Self.shownName(last.displayName)
                hasResolvedPlace = true
                lastFix = coordinate
            } else {
                isLocating = true
                locationName = ""
                hasResolvedPlace = false
            }
        }
        locator.onUpdate = { [weak self] coordinate in
            Task { @MainActor in
                self?.handleLocation(coordinate)
            }
        }
        locator.onDenied = { [weak self] in
            Task { @MainActor in
                self?.applyLocationUnavailable()
            }
        }
        locator.onFail = { [weak self] error in
            Task { @MainActor in
                self?.noteLocationFailure(error)
            }
        }
        startTicker()
        alertNotificationsOn = AlertNotificationStore.preference == .on
        precipNotificationsOn = PrecipNotificationStore.preference == .on
        AlertNotificationCoordinator.shared.model = self
        freezeNotificationsOn = FreezeNotificationStore.isOn()
        FreezeNotificationCoordinator.shared.model = self
        windGustNotificationsOn = WindGustNotificationStore.isOn()
        WindGustNotificationCoordinator.shared.model = self
        openObserver = NotificationCenter.default.addObserver(
            forName: IntentOpenRequest.notification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.consumeIntentOpen()
            }
        }
    }

    func bootstrap() async {
        AlertNotificationCoordinator.shared.model = self
        FreezeNotificationCoordinator.shared.model = self
        WindGustNotificationCoordinator.shared.model = self
        if let pending = AlertNotificationCoordinator.shared.takePendingUserInfo() {
            AlertNotificationCoordinator.shared.open(pending)
        }
        if FreezeNotificationCoordinator.shared.takePendingForecast() {
            openForecastTab()
        }
        if WindGustNotificationCoordinator.shared.takePendingForecast() {
            openForecastTab()
        }
        if await consumeIntentOpen() {
            await postDebugSamplesIfRequested()
            return
        }
        if hasResolvedPlace {
            if followsDeviceLocation && !sessionPinsLocation {
                locator.request()
            }
            await refresh()
            await postDebugSamplesIfRequested()
            return
        }
        locator.request()
        await postDebugSamplesIfRequested()
    }

    func refresh() async {
        guard hasResolvedPlace else { return }
        refreshSerial += 1
        let serial = refreshSerial
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        let geocode = shouldReverseGeocode
        if weather == nil { isLoading = true }
        errorMessage = nil
        defer {
            if serial == refreshSerial { isLoading = false }
        }

        let nameTask: Task<String?, Never>? = geocode ? Task { [geocoding] in
            await geocoding.reverse(latitude: lat, longitude: lon)
        } : nil
        let weatherTask = Task.detached(priority: .userInitiated) {
            try await ForecastWork.load(latitude: lat, longitude: lon)
        }
        if pollen == nil { pollenPending = true }
        let pollenTask = Task.detached(priority: .userInitiated) {
            await PollenService().load(latitude: lat, longitude: lon)
        }
        let alertsTask = Task.detached(priority: .userInitiated) {
            await AlertsService().load(latitude: lat, longitude: lon)
        }

        do {
            let loaded = try await weatherTask.value
            guard serial == refreshSerial else { return }
            let bundle = loaded.bundle
            ensembleAvailable = loaded.ensembleStatus == .available
            apply(loaded.derived, bundle: bundle, source: loaded.source)
            publishSnow(from: loaded.derived.daily, latitude: lat, longitude: lon, serial: serial)
            if followsDeviceLocation && !sessionPinsLocation {
                rememberDevicePlace()
            }
            isLoading = false
            if let lateEnsemble = loaded.lateEnsemble {
                // The ensemble missed the grace window. Upgrade later without holding up
                // the rest of this refresh. A late failure keeps the core values.
                Task { @MainActor [weak self] in
                    guard let upgraded = await lateEnsemble.value else { return }
                    guard let self, serial == self.refreshSerial else { return }
                    self.ensembleAvailable = true
                    self.apply(upgraded.1, bundle: upgraded.0, source: upgraded.2)
                    self.publishSnow(from: upgraded.1.daily, latitude: lat, longitude: lon, serial: serial)
                }
            }

            let pollen = await pollenTask.value
            let alertsLoad = await alertsTask.value
            let resolvedName = await nameTask?.value ?? nil
            guard serial == refreshSerial else { return }

            let shownPollen = LaunchArgs.omitAqi ? pollen.map(Self.strippingUsAqi) : pollen
            self.pollen = shownPollen
            pollenPending = false
            switch alertsLoad {
            case .none:
                alerts = []
                alertsFailed = false
            case .list(let rows):
                alerts = rows
                alertsFailed = false
            case .failed:
                alerts = []
                alertsFailed = true
            }
            var icons: [String: String] = [:]
            for alert in alerts {
                let key = alert.properties.event ?? ""
                if icons[key] == nil {
                    icons[key] = LogicEngine.shared.alertIconFile(alert.properties.event)
                }
            }
            alertIconFiles = icons
            publishWidgetSnapshot()
            await AlertNotificationCoordinator.shared.handleFreshAlerts(alerts, placeName: locationName)
            guard serial == refreshSerial else { return }
            if let resolvedName, Self.shownName(resolvedName) == resolvedName {
                let nameChanged = resolvedName != locationName
                locationName = resolvedName
                if followsDeviceLocation && !sessionPinsLocation {
                    rememberDevicePlace()
                }
                if nameChanged { publishWidgetSnapshot() }
            }
            guard serial == refreshSerial else { return }
            await syncPrecipNotification()
            guard serial == refreshSerial else { return }
            await notifyFreezeIfNeeded()
            guard serial == refreshSerial else { return }
            await notifyWindGustIfNeeded()
            let scored = await Self.healthOffMain(weather: bundle, pollen: shownPollen)
            guard serial == refreshSerial else { return }
            health = scored
            let tides = await tideService.load(latitude: lat, longitude: lon, elevation: bundle.elevation)
            guard serial == refreshSerial else { return }
            self.tides = tides
            if holdingLastKnown {
                statusNote = "Location access is off. Showing the last place used on this phone."
            } else {
                statusNote = pollen == nil ? "Pollen request failed. Blank keys still use Open-Meteo when that call succeeds." : nil
            }
        } catch {
            // Only the required core forecast throws out of ForecastWork.load.
            guard serial == refreshSerial else { return }
            pollenPending = false
            errorMessage = error.localizedDescription
        }
    }

    func select(_ place: GeoResult) async {
        let next = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        let placeChanged = hasResolvedPlace && !Self.close(coordinate, next)
        if placeChanged {
            dropPreviousHealthAndAlerts(for: next)
        }
        followsDeviceLocation = false
        holdingLastKnown = false
        sessionPinsLocation = false
        showsPlacePrompt = false
        preference.followsDeviceLocation = false
        preference.explicit = place
        preference.lastKnown = place
        PlaceStore.save(preference)
        coordinate = next
        locationName = Self.shownName(place.displayName)
        lastFix = coordinate
        hasResolvedPlace = true
        searchGeneration += 1
        searchTask?.cancel()
        searchQuery = ""
        searchResults = []
        searchError = nil
        isSearching = false
        statusNote = nil
        weeklySnow = nil
        if placeChanged {
            hideStalePlaceReadings()
        }
        await refresh()
    }

    func requestDeviceLocation() {
        sessionPinsLocation = false
        followsDeviceLocation = true
        holdingLastKnown = false
        preference.followsDeviceLocation = true
        preference.explicit = nil
        PlaceStore.save(preference)
        showsPlacePrompt = false
        locationTries = 0
        if locator.isDenied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            applyLocationUnavailable()
            return
        }
        if weather == nil { isLocating = true }
        locator.request()
    }

    func updateSearch(_ query: String) {
        let previous = CitySearch.normalizedQuery(searchQuery)
        searchQuery = query
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let trimmed = CitySearch.normalizedQuery(query)
        guard CitySearch.shouldSearch(trimmed) else {
            searchResults = []
            searchError = nil
            isSearching = false
            return
        }
        if trimmed != previous {
            searchResults = []
            searchError = nil
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, CitySearch.matchesRequest(generation: generation, currentGeneration: searchGeneration) else { return }
            await runSearch(trimmed, generation: generation)
        }
    }

    func handleBecameActive() async {
        tickLastUpdated()
        if await consumeIntentOpen() { return }
        if followsDeviceLocation && !sessionPinsLocation && showsPlacePrompt {
            locator.request()
            return
        }
        let now = Date().timeIntervalSince1970 * 1000
        let should = LogicEngine.shared.bool("shouldRefetchStaleForecast", [now, lastFetchMs, staleAfterMs])
        if should { await refresh() }
    }

    func tickLastUpdated() {
        guard lastFetchMs > 0 else {
            lastUpdatedLabel = ""
            return
        }
        let now = Date().timeIntervalSince1970 * 1000
        lastUpdatedLabel = LogicEngine.shared.string("formatLastUpdatedBetween", [now, lastFetchMs]) ?? ""
    }

    private var shouldReverseGeocode: Bool {
        if holdingLastKnown { return false }
        if sessionPinsLocation && LaunchArgs.placeName != nil { return false }
        if !followsDeviceLocation && !sessionPinsLocation { return false }
        return true
    }

    private func handleLocation(_ coordinate: CLLocationCoordinate2D) {
        guard followsDeviceLocation || isLocating else { return }
        if let applied = lastFix,
           Self.close(applied, coordinate),
           weather != nil || isLoading {
            isLocating = false
            return
        }
        let placeChanged = hasResolvedPlace && !Self.close(self.coordinate, coordinate)
        lastFix = coordinate
        isLocating = false
        showsPlacePrompt = false
        holdingLastKnown = false
        hasResolvedPlace = true
        if placeChanged { dropPreviousHealthAndAlerts(for: coordinate) }
        self.coordinate = coordinate
        if let last = preference.lastKnown, Self.near(last, coordinate) {
            locationName = Self.shownName(last.displayName)
        } else {
            locationName = "Current location"
        }
        statusNote = nil
        weeklySnow = nil
        if placeChanged {
            hideStalePlaceReadings()
        }
        Task { await refresh() }
    }

    private func noteLocationFailure(_ error: Error) {
        if let code = (error as? CLError)?.code, code == .denied {
            applyLocationUnavailable()
            return
        }
        locationTries += 1
        if locationTries < 3, locator.isAuthorized {
            locator.request()
            return
        }
        applyLocationUnavailable()
    }

    private func applyLocationUnavailable() {
        isLocating = false
        isLoading = false
        if let last = preference.lastKnown {
            let already = hasResolvedPlace
                && Self.close(coordinate, CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude))
                && weather != nil
            showsPlacePrompt = false
            holdingLastKnown = true
            statusNote = "Location access is off. Showing the last place used on this phone."
            if !already {
                let next = CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude)
                dropPreviousHealthAndAlerts(for: next)
                hasResolvedPlace = true
                coordinate = next
                locationName = Self.shownName(last.displayName)
                lastFix = coordinate
                Task { await refresh() }
            }
            return
        }
        if weather == nil {
            showsPlacePrompt = true
            errorMessage = nil
        }
    }

    /// Drop the previous place's forecast, tides, and moon times before the new fetch lands.
    /// Health, pollen, and alerts are cleared here too so a place change cannot leave
    /// the previous reading, a failed-alert banner, or an open alert sheet behind.
    private func hideStalePlaceReadings() {
        refreshSerial += 1
        snowTask?.cancel()
        snowTask = nil
        hidingStalePlace = true
        isLoading = true
        hourlyRows = []
        dailyRows = []
        sun = nil
        tides = nil
        alerts = []
        alertIconFiles = [:]
        alertsFailed = false
        routedAlert = nil
        pollen = nil
        pollenPending = true
        health = nil
        weeklySnow = nil
        precipTiming = ""
        currentFromAppleWeather = false
        moon = MoonSnapshot()
        pressureText = "—"
        pressureTrend = "Steady"
        conditionDescription = ""
        currentUVDetail = ""
        errorMessage = nil
    }

    /// Health scores, pollen, and NWS alerts belong to one place. Used when the
    /// forecast clear does not run, and before the new coordinate is assigned.
    private func dropPreviousHealthAndAlerts(for next: CLLocationCoordinate2D) {
        guard hasResolvedPlace, !Self.close(coordinate, next) else { return }
        refreshSerial += 1
        pollen = nil
        pollenPending = true
        health = nil
        alerts = []
        alertIconFiles = [:]
        alertsFailed = false
        routedAlert = nil
    }

    private func rememberDevicePlace() {
        let name = Self.shownName(locationName)
        preference.followsDeviceLocation = true
        preference.lastKnown = GeoResult(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude, admin1: nil, country: nil)
        PlaceStore.save(preference)
    }

    private func publishSnow(from days: [DayRow], latitude: Double, longitude: Double, serial: Int) {
        snowTask?.cancel()
        snowTask = nil
        let periods = WeeklySnowTotals.periods(days: days.prefix(14).map { (date: $0.date, snowfall: $0.snowSum) })
        guard !periods.isEmpty else {
            weeklySnow = nil
            return
        }
        weeklySnow = WeeklySnowSummary(periods: periods, nwsInches: nil)
        snowTask = Task {
            let inches = await Task.detached(priority: .userInitiated) {
                await NWSSnowService.inchesNext48Hours(latitude: latitude, longitude: longitude)
            }.value
            guard !Task.isCancelled, serial == refreshSerial else { return }
            weeklySnow?.nwsInches = inches
        }
    }

    private func apply(_ derived: DerivedForecast, bundle: WeatherBundle, source: CurrentSource) {
        hidingStalePlace = false
        currentFromAppleWeather = source == .appleWeather
        weather = bundle
        hourlyRows = derived.hourly
        dailyRows = derived.daily
        sun = derived.sun
        precipTiming = derived.precipTiming
        pressureText = derived.pressureText
        pressureTrend = derived.pressureTrend
        moon = derived.moon
        conditionDescription = derived.conditionDescription
        conditionIcon = derived.conditionIcon
        currentUVDetail = derived.currentUVDetail
        lastFetchMs = Date().timeIntervalSince1970 * 1000
        tickLastUpdated()
        publishWidgetSnapshot()
        CurrentWeatherDonation.donate()
    }

    /// Switches to a favorite when Shortcuts asked for one. Returns true when that refresh already ran.
    @discardableResult
    func consumeIntentOpen() async -> Bool {
        guard let request = IntentOpenRequest.take() else { return false }
        intentNowToken = request.token
        guard let latitude = request.latitude, let longitude = request.longitude else { return false }
        let trimmed = request.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed.isEmpty ? "Favorite" : trimmed
        await select(GeoResult(name: name, latitude: latitude, longitude: longitude, admin1: nil, country: nil))
        return true
    }

    private var precipPlaceKey: String {
        PrecipNotificationCopy.placeKey(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private func syncPrecipNotification() async {
        let samples = hourlyRows.prefix(PrecipNotificationCopy.lookaheadHours).map { row in
            PrecipHourSample(
                time: row.time,
                clock: row.clock,
                precipChance: row.precipChance,
                precip: row.precip,
                snow: row.snow
            )
        }
        let notice = PrecipNotificationCopy.upcoming(hours: samples, placeKey: precipPlaceKey)
        await AlertNotificationCoordinator.shared.handleFreshPrecip(
            notice,
            placeName: locationName,
            placeKey: precipPlaceKey,
            currentTime: hourlyRows.first?.time ?? ""
        )
    }

    private func publishWidgetSnapshot() {
        guard hasResolvedPlace, weather != nil || !hourlyRows.isEmpty else {
            return
        }
        let current = weather?.current
        let hour = hourlyRows.first
        let today = dailyRows.first
        let isDay: Bool = {
            if let flag = current?.int("is_day") { return flag != 0 }
            return hour?.isDay ?? true
        }()
        let code = current?.int("weather_code") ?? hour?.code
        let upcoming = hourlyRows.dropFirst().prefix(4).map { row in
            (label: row.clock, temp: row.temp, chance: row.precipChance)
        }
        var hint = WidgetClock.hint(times: Array(upcoming))
        if hint.isEmpty { hint = precipTiming }
        let name = locationName.isEmpty ? "Current location" : locationName
        let fetchedAt = lastFetchMs > 0 ? Date(timeIntervalSince1970: lastFetchMs / 1000) : Date()
        let atmosphere = WatchAtmosphere.metrics(
            uvIndex: current?.number("uv_index"),
            windSpeedMph: current?.number("wind_speed_10m"),
            windDirectionDegrees: current?.number("wind_direction_10m"),
            windGustMph: current?.number("wind_gusts_10m"),
            humidityPercent: current?.number("relative_humidity_2m") ?? hour?.humidity
        )
        let air = USAQIDisplay.from(current: pollen?.map("current"))
        let usAqi = air.map { Double($0.value) }
        let dewPointF = WatchDewPoint.usable(current?.number("dewpoint_2m") ?? current?.number("dew_point_2m"))
        let temperatureF = current?.number("temperature_2m") ?? hour?.temp
        let feelsLikeF = current?.number("apparent_temperature") ?? hour?.feels
        let snapshot = WidgetConditionsSnapshot(
            locationId: String(format: "%.4f,%.4f", coordinate.latitude, coordinate.longitude),
            locationName: name,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            temperatureF: temperatureF,
            feelsLikeF: feelsLikeF,
            weatherCode: code,
            isDay: isDay,
            conditionText: WidgetWeatherCode.shortText(code),
            symbolName: WidgetWeatherCode.symbol(code: code, isDay: isDay),
            precipChance: hour?.precipChance,
            highF: sun?.high ?? today?.high,
            lowF: sun?.low ?? today?.low,
            nextHoursHint: hint,
            sunriseISO: Self.sunISO(today?.sunrise),
            sunsetISO: Self.sunISO(today?.sunset),
            fetchedAt: fetchedAt,
            uvIndex: atmosphere.uvIndex,
            windSpeedMph: atmosphere.windSpeedMph,
            windDirectionDegrees: atmosphere.windDirectionDegrees,
            windGustMph: atmosphere.windGustMph,
            dewPointF: dewPointF,
            usAqi: usAqi,
            usAqiCategory: air?.category,
            humidityPercent: atmosphere.humidityPercent,
            hourly: widgetHourSlots(),
            usesAppleWeather: currentFromAppleWeather ? true : nil,
            utcOffsetSeconds: weather?.utcOffset
        )
        WidgetSnapshotStore.save(snapshot)
        // The Watch payload stays as it was: no hourly slots.
        var watchSnapshot = snapshot
        watchSnapshot.hourly = nil
        WatchSessionBridge.shared.push(watchSnapshot, alerts: alerts)
        if let temperature = snapshot.temperatureF {
            let condition = conditionDescription.isEmpty ? snapshot.conditionText : conditionDescription
            IntentForecastStore.save(IntentForecastReading(
                placeName: snapshot.locationName,
                latitude: snapshot.latitude,
                longitude: snapshot.longitude,
                temperatureF: temperature,
                feelsLikeF: snapshot.feelsLikeF,
                conditionText: condition,
                symbolName: snapshot.symbolName,
                fetchedAt: snapshot.fetchedAt
            ), makeCurrent: true)
        }
    }

    /// Hours from the current one on, for the iPhone widget's hourly tiles and timeline.
    private func widgetHourSlots() -> [WidgetHourSlot]? {
        let offset = weather?.utcOffset ?? 0
        let slots = hourlyRows.prefix(18).compactMap { row -> WidgetHourSlot? in
            guard let seconds = LocationHour.absoluteSeconds(localISO: row.time, utcOffsetSeconds: offset) else { return nil }
            let date = Date(timeIntervalSince1970: seconds)
            return WidgetHourSlot(
                date: date,
                label: WidgetClock.hourLabel(date, utcOffsetSeconds: offset),
                temperatureF: row.temp,
                weatherCode: row.code,
                isDay: row.isDay,
                precipChance: row.precipChance
            )
        }
        return slots.isEmpty ? nil : slots
    }

    /// Naive Open-Meteo sunrise or sunset. Blank values stay off the Watch payload.
    private static func sunISO(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func runSearch(_ query: String, generation: Int) async {
        let outcome: CitySearch.Outcome
        do {
            let results = try await geocoding.search(query: query)
            outcome = CitySearch.Outcome.resolve(
                generation: generation,
                currentGeneration: searchGeneration,
                query: query,
                results: results,
                failed: false
            )
        } catch {
            outcome = CitySearch.Outcome.resolve(
                generation: generation,
                currentGeneration: searchGeneration,
                query: query,
                results: nil,
                failed: true
            )
        }
        switch outcome {
        case .ignore:
            return
        case .empty:
            searchResults = []
            searchError = nil
            isSearching = false
        case .failed:
            searchResults = []
            searchError = "Couldn't search. Check the connection and try again."
            isSearching = false
        case .results(let places):
            searchResults = places
            searchError = nil
            isSearching = false
        }
    }

    /// Blank or comma-led labels stay off the screen. "Current location" is the stand-in.
    private static func shownName(_ name: String) -> String {
        PlaceName.isUsable(name) ? name : "Current location"
    }

    private func startTicker() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await MainActor.run { self?.tickLastUpdated() }
            }
        }
    }

    private static func strippingUsAqi(_ pollen: JSONMap) -> JSONMap {
        var root = pollen.raw
        var current = JSONMap(root["current"]).raw
        current.removeValue(forKey: "us_aqi")
        root["current"] = current
        return JSONMap(root)
    }

    private static func healthOffMain(weather: WeatherBundle, pollen: JSONMap?) async -> CachedHealth {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: CachedHealth.make(weather: weather, pollen: pollen))
            }
        }
    }

    private static func close(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        abs(a.latitude - b.latitude) < 0.0008 && abs(a.longitude - b.longitude) < 0.0008
    }

    private static func near(_ place: GeoResult, _ coordinate: CLLocationCoordinate2D) -> Bool {
        let dLat = (place.latitude - coordinate.latitude) * 111
        let dLon = (place.longitude - coordinate.longitude) * 111 * cos(place.latitude * .pi / 180)
        return (dLat * dLat + dLon * dLon) < 30 * 30
    }
}

extension HourRow {
    var timingHour: PrecipTimingHour {
        PrecipTimingHour(time: time, clock: clock, precip: precip, snow: snow)
    }
}

/// Where the current conditions and next-hour precipitation line came from.
enum CurrentSource {
    case appleWeather
    case openMeteo
}

/// A forecast ready to show, with the current-conditions source and ensemble status.
private typealias ForecastBundle = (WeatherBundle, DerivedForecast, CurrentSource)

private enum ForecastWork {
    /// Shown right away: core (or ensemble, when it made the grace window) plus the overlay.
    /// `lateEnsemble` is set when the ensemble was still running at first paint. It resolves
    /// to the upgraded forecast, or nil when the ensemble failed.
    struct Loaded {
        let bundle: WeatherBundle
        let derived: DerivedForecast
        let source: CurrentSource
        let ensembleStatus: EnsembleStatus
        let lateEnsemble: Task<ForecastBundle?, Never>?
    }

    /// Prefers the ensemble when it loads within the grace window. Otherwise returns the core
    /// forecast and leaves the ensemble running. Throws only when the core forecast fails and
    /// no ensemble result is in hand.
    static func load(
        latitude: Double,
        longitude: Double,
        ensembleGrace: TimeInterval = ForecastRace.defaultGrace
    ) async throws -> Loaded {
        async let appleWeather = Self.appleWeather(latitude: latitude, longitude: longitude)
        async let coreResult = Self.coreForecast(latitude: latitude, longitude: longitude)
        // Unstructured on purpose: it must outlive this call when it is slow.
        let ensembleTask = Task.detached(priority: .userInitiated) {
            await Self.optionalEnsemble(latitude: latitude, longitude: longitude)
        }
        let core = await coreResult
        let first = try await ForecastRace.firstPaint(core: core, ensemble: ensembleTask, grace: ensembleGrace)
        // WeatherKit has been running alongside the core request and the grace window.
        let kit = await appleWeather
        let shown = Self.assemble(first.bundle, kit: kit, latitude: latitude, longitude: longitude)

        var late: Task<ForecastBundle?, Never>?
        if first.ensemblePending {
            late = Task.detached(priority: .userInitiated) {
                guard case .success(let averaged) = await ensembleTask.value else { return nil }
                return Self.assemble(averaged, kit: kit, latitude: latitude, longitude: longitude)
            }
        }
        return Loaded(bundle: shown.0, derived: shown.1, source: shown.2, ensembleStatus: first.status, lateEnsemble: late)
    }

    /// Any WeatherKit failure arrives as nil and keeps the Open-Meteo values.
    /// The overlay applies to whichever bundle was chosen.
    private static func assemble(_ chosen: WeatherBundle, kit: WeatherKitResult?, latitude: Double, longitude: Double) -> ForecastBundle {
        let aligned = chosen.alignedToLocationHour()
        guard let kit else {
            let derived = DerivedForecast.build(aligned, latitude: latitude, longitude: longitude)
            return (aligned, derived, .openMeteo)
        }
        var payload = aligned.root.raw
        payload["current"] = WeatherKitMapping.overlay(current: aligned.current.raw, with: kit.current)
        let merged = WeatherBundle(root: JSONMap(payload))
        var derived = DerivedForecast.build(merged, latitude: latitude, longitude: longitude)
        derived.precipTiming = PrecipTimingCopy.combinedLine(
            minutes: kit.minutes,
            hours: derived.hourly.map(\.timingHour),
            now: Date(),
            utcOffsetSeconds: merged.utcOffset
        )
        if let label = WeatherKitMapping.pressureTrendLabel(kit.current.pressureTrend) {
            derived.pressureTrend = label
        }
        return (merged, derived, .appleWeather)
    }

    private static func coreForecast(latitude: Double, longitude: Double) async -> Result<WeatherBundle, Error> {
        do {
            return .success(try await WeatherService().forecast(latitude: latitude, longitude: longitude))
        } catch {
            return .failure(error)
        }
    }

    private static func optionalEnsemble(latitude: Double, longitude: Double) async -> Result<WeatherBundle, Error> {
        #if DEBUG
        if LaunchArgs.ensembleFail { return .failure(EnsembleSkipReason.debugFailure) }
        if LaunchArgs.ensembleHang {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            return .failure(EnsembleSkipReason.debugHang)
        }
        #endif
        let backoff = EnsembleBackoff()
        if backoff.shouldSkip() { return .failure(EnsembleSkipReason.backoff) }
        do {
            let bundle = try await WeatherService().ensemble(latitude: latitude, longitude: longitude)
            backoff.clear()
            return .success(bundle)
        } catch {
            // A 429 already stored its own deadline in HTTPClient. Other failures get a short one.
            if !(error is CancellationError) { backoff.recordFailure() }
            return .failure(error)
        }
    }

    private static func appleWeather(latitude: Double, longitude: Double) async -> WeatherKitResult? {
        #if DEBUG
        if LaunchArgs.weatherKitFixture { return fixture(now: Date()) }
        #endif
        return await WeatherKitClient.load(latitude: latitude, longitude: longitude, includeMinute: true)
    }

    #if DEBUG
    /// Fixed reading for screenshots: 47°F, partly cloudy, rain about 20 minutes out.
    private static func fixture(now: Date) -> WeatherKitResult {
        let reading = WeatherKitCurrentReading(
            temperatureC: (47 - 32) * 5 / 9,
            apparentTemperatureC: (44 - 32) * 5 / 9,
            dewPointC: (40 - 32) * 5 / 9,
            humidityFraction: 0.72,
            windSpeedKph: 14,
            windGustKph: 26,
            windDirectionDegrees: 220,
            pressureHPa: 1012,
            pressureTrend: "falling",
            uvIndex: 2,
            isDaylight: true,
            conditionRaw: "partlyCloudy",
            cloudCoverFraction: 0.55,
            asOf: now
        )
        let minutes = (0..<60).map { offset in
            PrecipTimingMinute(
                date: now.addingTimeInterval(Double(offset) * 60),
                kindRaw: offset >= 20 ? "rain" : "none",
                chance: offset >= 20 ? 0.8 : 0.1,
                intensityMmPerHour: offset >= 20 ? 1.2 : 0
            )
        }
        return WeatherKitResult(current: reading, minutes: minutes)
    }
    #endif
}

struct DerivedForecast {
    var hourly: [HourRow]
    var daily: [DayRow]
    var sun: SunSnapshot?
    var precipTiming: String
    var pressureText: String
    var pressureTrend: String
    var moon: MoonSnapshot
    var conditionDescription: String
    var conditionIcon: String
    var currentUVDetail: String

    static func build(_ weather: WeatherBundle, latitude: Double, longitude: Double) -> DerivedForecast {
        let logic = LogicEngine.shared
        let hourlyMap = weather.hourly
        let dailyMap = weather.daily
        let times = hourlyMap.strings("time")
        let codes = hourlyMap.numbers("weather_code")
        let isDayValues = hourlyMap.numbers("is_day")
        let temps = hourlyMap.numbers("temperature_2m")
        let feels = hourlyMap.numbers("apparent_temperature")
        let precips = hourlyMap.numbers("precipitation")
        let snows = hourlyMap.numbers("snowfall")
        let chances = hourlyMap.numbers("precipitation_probability")
        let winds = hourlyMap.numbers("wind_speed_10m")
        let windDirs = hourlyMap.numbers("wind_direction_10m")
        let gusts = hourlyMap.numbers("wind_gusts_10m")
        let uvs = hourlyMap.numbers("uv_index")
        let cloudLows = hourlyMap.numbers("cloud_cover_low")
        let cloudMids = hourlyMap.numbers("cloud_cover_mid")
        let cloudHighs = hourlyMap.numbers("cloud_cover_high")
        let pressures = hourlyMap.numbers("surface_pressure")
        let clouds = hourlyMap.numbers("cloud_cover")
        let humidities = hourlyMap.numbers("relative_humidity_2m")
        let radiation = hourlyMap.numbers("shortwave_radiation")

        let dayTimes = dailyMap.strings("time")
        let dayCodes = dailyMap.numbers("weather_code")
        let dayHighs = dailyMap.numbers("temperature_2m_max")
        let dayLows = dailyMap.numbers("temperature_2m_min")
        let dayPrecips = dailyMap.numbers("precipitation_sum")
        let dayChances = dailyMap.numbers("precipitation_probability_max")
        let dayUVs = dailyMap.numbers("uv_index_max")
        let dayWinds = dailyMap.numbers("wind_speed_10m_max")
        let dayFeelsHigh = dailyMap.numbers("apparent_temperature_max")
        let dayFeelsLow = dailyMap.numbers("apparent_temperature_min")
        let daySunrise = dailyMap.strings("sunrise")
        let daySunset = dailyMap.strings("sunset")
        let daySnow = dailyMap.numbers("snowfall_sum")
        let dayGust = dailyMap.numbers("wind_gusts_10m_max")
        let startDay = weather.todayIndex

        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        let shortOut = DateFormatter()
        shortOut.locale = Locale(identifier: "en_US")
        shortOut.dateFormat = "EEE MMM d"
        let fullOut = DateFormatter()
        fullOut.locale = Locale(identifier: "en_US")
        fullOut.dateFormat = "EEEE MMM d"

        func clock(_ iso: String?) -> String {
            guard let iso, !iso.isEmpty else { return "" }
            return logic.string("formatIsoLocalClock", [iso]) ?? ""
        }
        func labels(_ date: String) -> (short: String, full: String) {
            guard let parsed = parser.date(from: date) else { return (date, date) }
            return (shortOut.string(from: parsed), fullOut.string(from: parsed))
        }
        func average(_ field: String, _ date: String) -> Double {
            logic.number("getAverageHourlyValueForDate", [hourlyMap.raw, field, date]) ?? 0
        }
        func noonPressure(_ date: String) -> Double {
            let noon = times.firstIndex { $0.hasPrefix(date) && $0.contains("T12:") } ?? times.firstIndex { $0.hasPrefix(date) }
            guard let noon, noon < pressures.count, let hpa = pressures[noon] else { return 0 }
            return hpa * 0.02953
        }
        func moonPhase(on date: String) -> Double {
            logic.number("moonPhaseOnLocalDate", [date, weather.utcOffset]) ?? 0
        }
        func moonPhase(at iso: String) -> Double {
            let ms = logic.number("parseLocationLocalIso", [iso, weather.utcOffset]) ?? 0
            return logic.number("calculateMoonPhase", [ms]) ?? 0
        }
        func niceScore(_ date: String, index: Int) -> Double {
            let avg = logic.object("calculateDailyAveragesForDateString", [hourlyMap.raw, date]) as Any
            let breakdown = logic.object("getNiceWeatherBreakdown", [weather.root.raw, avg, index])
            return JSONMap(breakdown).number("score") ?? 0
        }

        var radiationAvgs: [Double] = []
        var dailyDraft: [(index: Int, date: String, chance: Double?, radiation: Double)] = []
        for (index, date) in dayTimes.enumerated() where index >= startDay {
            let chance = dayChances.indices.contains(index) ? dayChances[index] : nil
            let rad = average("shortwave_radiation", date)
            radiationAvgs.append(rad)
            dailyDraft.append((index, date, chance, rad))
        }
        let maxDailyRad = max(radiationAvgs.max() ?? 0, 1)
        var niceByDate: [String: Double] = [:]
        let daily: [DayRow] = dailyDraft.map { draft in
            let index = draft.index
            let date = draft.date
            let text = labels(date)
            let code = dayCodes.indices.contains(index) ? dayCodes[index] : nil
            let chance = draft.chance
            let sunrise = daySunrise.indices.contains(index) ? daySunrise[index] : nil
            let sunset = daySunset.indices.contains(index) ? daySunset[index] : nil
            let score = niceScore(date, index: index)
            niceByDate[date] = score
            return DayRow(
                id: index,
                date: date,
                label: text.short,
                fullLabel: text.full,
                summary: logic.weatherDescription(code.map { Int($0) }),
                code: code.map { Int($0) },
                high: dayHighs.indices.contains(index) ? dayHighs[index] : nil,
                low: dayLows.indices.contains(index) ? dayLows[index] : nil,
                precip: dayPrecips.indices.contains(index) ? dayPrecips[index] : nil,
                precipChance: chance.map { Int($0) },
                uv: dayUVs.indices.contains(index) ? dayUVs[index] : nil,
                wind: dayWinds.indices.contains(index) ? dayWinds[index] : nil,
                feelsHigh: dayFeelsHigh.indices.contains(index) ? dayFeelsHigh[index] : nil,
                feelsLow: dayFeelsLow.indices.contains(index) ? dayFeelsLow[index] : nil,
                sunrise: sunrise,
                sunset: sunset,
                sunriseClock: clock(sunrise),
                sunsetClock: clock(sunset),
                iconFile: logic.weatherIconFile(code: code.map { Int($0) }, isDay: true, precipProbability: chance),
                snowSum: (daySnow.indices.contains(index) ? daySnow[index] : nil) ?? 0,
                gust: (dayGust.indices.contains(index) ? dayGust[index] : nil) ?? 0,
                humidityAvg: average("relative_humidity_2m", date),
                cloudLowAvg: average("cloud_cover_low", date),
                cloudMidAvg: average("cloud_cover_mid", date),
                cloudHighAvg: average("cloud_cover_high", date),
                brightness: draft.radiation / maxDailyRad * 100,
                pressureInHg: noonPressure(date),
                niceScore: score,
                moonPhase: moonPhase(on: date)
            )
        }

        let startHour = hourlyStartIndex(times: times, utcOffset: weather.utcOffset)
        var hourRadiation: [Double] = []
        for offset in 0..<48 {
            let index = startHour + offset
            guard index < times.count else { break }
            hourRadiation.append((radiation.indices.contains(index) ? radiation[index] : nil) ?? 0)
        }
        let maxHourRad = max(hourRadiation.max() ?? 0, 1)
        var hourly: [HourRow] = []
        hourly.reserveCapacity(hourRadiation.count)
        for offset in 0..<hourRadiation.count {
            let index = startHour + offset
            let code = codes.indices.contains(index) ? codes[index] : nil
            let isDay = ((isDayValues.indices.contains(index) ? isDayValues[index] : nil) ?? 1) != 0
            let chance = chances.indices.contains(index) ? chances[index] : nil
            let uv = uvs.indices.contains(index) ? uvs[index] : nil
            let stamp = times[index]
            let date = String(stamp.prefix(10))
            hourly.append(HourRow(
                id: index,
                time: stamp,
                clock: logic.string("formatIsoLocalClock", [stamp]) ?? stamp,
                code: code.map { Int($0) },
                isDay: isDay,
                temp: temps.indices.contains(index) ? temps[index] : nil,
                feels: feels.indices.contains(index) ? feels[index] : nil,
                precip: precips.indices.contains(index) ? precips[index] : nil,
                snow: snows.indices.contains(index) ? snows[index] : nil,
                precipChance: chance.map { Int($0) },
                wind: winds.indices.contains(index) ? winds[index] : nil,
                windDir: windDirs.indices.contains(index) ? windDirs[index] : nil,
                windGust: gusts.indices.contains(index) ? gusts[index] : nil,
                uv: uv,
                uvLabel: uv.map { logic.uvLabel($0) } ?? "",
                cloudLow: cloudLows.indices.contains(index) ? cloudLows[index] : nil,
                cloudMid: cloudMids.indices.contains(index) ? cloudMids[index] : nil,
                cloudHigh: cloudHighs.indices.contains(index) ? cloudHighs[index] : nil,
                pressure: pressures.indices.contains(index) ? pressures[index] : nil,
                cloud: clouds.indices.contains(index) ? clouds[index] : nil,
                humidity: humidities.indices.contains(index) ? humidities[index] : nil,
                radiation: radiation.indices.contains(index) ? radiation[index] : nil,
                brightness: hourRadiation[offset] / maxHourRad * 100,
                niceScore: niceByDate[date] ?? 0,
                moonPhase: moonPhase(at: stamp),
                iconFile: logic.weatherIconFile(code: code.map { Int($0) }, isDay: isDay)
            ))
        }

        let current = weather.current
        let isDay = current.int("is_day") != 0
        let description = logic.weatherDescription(current.int("weather_code"))
        let icon = logic.weatherIconFile(code: current.int("weather_code"), isDay: isDay)
        let uvDetail = current.number("uv_index").map { logic.uvLabel($0) } ?? ""
        let sun: SunSnapshot? = daily.first.map { today in
            let riseMs = logic.number("parseLocationLocalIso", [today.sunrise ?? "", weather.utcOffset]) ?? 0
            let setMs = logic.number("parseLocationLocalIso", [today.sunset ?? "", weather.utcOffset]) ?? 0
            return SunSnapshot(
                high: today.high,
                low: today.low,
                sunriseLabel: today.sunriseClock.isEmpty ? "—" : today.sunriseClock,
                sunsetLabel: today.sunsetClock.isEmpty ? "—" : today.sunsetClock,
                sunriseMs: riseMs,
                sunsetMs: setMs
            )
        }

        let precip = PrecipTimingCopy.hourlyLine(hours: hourly.map(\.timingHour))

        var pressureText = "—"
        var pressureTrend = "Steady"
        if let hpa = current.number("surface_pressure") {
            pressureText = String(format: "%.2f\"", hpa * 0.02953)
            if let idx = hourly.first?.id, idx >= 3,
               pressures.indices.contains(idx), let cur = pressures[idx],
               pressures.indices.contains(idx - 3), let past = pressures[idx - 3] {
                let diff = cur - past
                if diff > 1 { pressureTrend = "Rising" }
                else if diff < -1 { pressureTrend = "Falling" }
            }
        }

        let nowMs = Date().timeIntervalSince1970 * 1000
        let phase = logic.number("calculateMoonPhase", [nowMs]) ?? 0
        let info = JSONMap(logic.object("getMoonPhase", [phase]))
        let moonTimes = JSONMap(logic.object("moonTimesMs", [nowMs, latitude, longitude]))
        let offset = weather.utcOffset
        let moon = MoonSnapshot(
            emoji: info.string("emoji") ?? "🌑",
            name: info.string("name") ?? "Unknown",
            rise: moonTimes.number("rise").flatMap { logic.string("formatInstantInLocation", [$0, offset]) } ?? "n/a",
            set: moonTimes.number("set").flatMap { logic.string("formatInstantInLocation", [$0, offset]) } ?? "n/a",
            illumination: logic.number("getMoonIllumination", [nowMs]).map { "\(Int($0))%" } ?? "—",
            nextFull: JSONMap(logic.object("getNextFullMoon", [nowMs])).int("days").map { "in \($0)d" } ?? "—",
            nextNew: JSONMap(logic.object("getNextNewMoon", [nowMs])).int("days").map { "in \($0)d" } ?? "—"
        )

        return DerivedForecast(
            hourly: hourly,
            daily: daily,
            sun: sun,
            precipTiming: precip,
            pressureText: pressureText,
            pressureTrend: pressureTrend,
            moon: moon,
            conditionDescription: description,
            conditionIcon: icon,
            currentUVDetail: uvDetail
        )
    }

    private static func hourlyStartIndex(times: [String], utcOffset: Int) -> Int {
        LocationHour.nearestIndex(times: times, utcOffsetSeconds: utcOffset, now: Date())
    }
}

enum WindCompass {
    private static let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]

    static func label(_ degrees: Double) -> String {
        let wrapped = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let index = Int((wrapped / 22.5).rounded()) % 16
        return names[index]
    }

    /// Open-Meteo direction is meteorological (degrees the wind comes FROM).
    /// The arrow points the way the wind is going, opposite of FROM.
    static func arrowDegrees(_ fromDegrees: Double) -> Double { fromDegrees + 180 }
}
