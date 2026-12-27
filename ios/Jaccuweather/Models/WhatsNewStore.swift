import Foundation

/// One line in a release's notes, with a bundled Meteocon icon.
struct WhatsNewItem: Equatable {
    let icon: String
    let folder: String
    let text: String
}

/// Release notes keyed by marketing version. Add a new entry per release.
enum WhatsNewCatalog {
    static let releases: [String: [WhatsNewItem]] = [
        "0.5.0": [
            WhatsNewItem(icon: "sunrise", folder: "cards", text: "Search moved into the location bubble"),
            WhatsNewItem(icon: "barometer", folder: "cards", text: "Now details as equal-size tiles with bigger icons"),
            WhatsNewItem(icon: "smoke", folder: "cards", text: "Air Quality tile under Pressure"),
            WhatsNewItem(icon: "clear-night", folder: "weather", text: "Liquid Glass tab bar and toolbar on iOS 26"),
            WhatsNewItem(icon: "wind", folder: "cards", text: "Share button removed")
        ],
        "0.5.1": [
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Cards now use one flat color")
        ],
        "0.5.3": [
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "Widgets match the app and stay up to date with Apple Weather"),
            WhatsNewItem(icon: "mostly-clear-day", folder: "weather", text: "Large Home Screen widget"),
            WhatsNewItem(icon: "overcast-day", folder: "weather", text: "Weather still loads if the ensemble forecast is slow or unavailable")
        ],
        "0.6": [
            WhatsNewItem(icon: "wind", folder: "cards", text: "14-day forecast includes wind gusts"),
            WhatsNewItem(icon: "clear-night", folder: "weather", text: "Moon phase matches the place's local date"),
            WhatsNewItem(icon: "sunrise", folder: "cards", text: "Swipe from the screen edge to change pages"),
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "Forecast graphs stay the same size, with a centered scrub chip"),
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Nice Weather score is a number out of 10"),
            WhatsNewItem(icon: "humidity", folder: "cards", text: "Humidity drop is easier to read"),
            WhatsNewItem(icon: "pollen", folder: "cards", text: "Health hides an empty pollen card"),
            WhatsNewItem(icon: "starry-night", folder: "cards", text: "Toolbar icon shows the current Dark or Light mode")
        ],
        "0.6.1": [
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "48-hour and 14-day forecasts scroll more smoothly")
        ],
        "0.6.2": [
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Faster launch and forecast updates"),
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "Smoother chart scrubbing and tab switching")
        ],
        "0.6.3": [
            WhatsNewItem(icon: "overcast-day-rain", folder: "weather", text: "Multi-layer NOAA radar with reflectivity, precip type, and echo tops"),
            WhatsNewItem(icon: "extreme-day-rain", folder: "weather", text: "Live NWS alerts, GOES satellite clouds, and NHC hurricane tracks"),
            WhatsNewItem(icon: "wind", folder: "cards", text: "Animated wind streamlines, full-screen controls, and storm distance")
        ],
        "0.6.4": [
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Larger icons, unified metric styling, and higher contrast on Now"),
            WhatsNewItem(icon: "overcast-day-snow", folder: "weather", text: "Weekly Snow Totals bar chart on Now"),
            WhatsNewItem(icon: "thermometer", folder: "cards", text: "Flush-left 48-hour strip and aligned forecast chart axes"),
            WhatsNewItem(icon: "overcast-day-rain", folder: "weather", text: "Volumetric GOES True-Color clouds, 3D radar tilt, and sharper radar")
        ],
        "0.7": [
            WhatsNewItem(icon: "extreme-day-rain", folder: "weather", text: "Background notifications for NWS alerts, rain, freeze, and high wind"),
            WhatsNewItem(icon: "overcast-day-snow", folder: "weather", text: "Sticking snow accumulation and a cleaner Weekly Snow Totals chart"),
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "Widgets follow your location with matched corners and cleaner headers"),
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Removed page-bottom footers and unused API key settings")
        ],
        "0.7.1": [
            WhatsNewItem(icon: "overcast-day-rain", folder: "weather", text: "14-day forecast shows rain and snow chance alongside inches"),
            WhatsNewItem(icon: "extreme-day-rain", folder: "weather", text: "Background notifications for NWS alerts, rain, freeze, and high wind"),
            WhatsNewItem(icon: "overcast-day-snow", folder: "weather", text: "Sticking snow accumulation and a cleaner Weekly Snow Totals chart"),
            WhatsNewItem(icon: "partly-cloudy-day", folder: "weather", text: "Widgets follow your location with matched corners and cleaner headers"),
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Removed page-bottom footers and unused API key settings")
        ],
        "0.7.2": [
            WhatsNewItem(icon: "partly-cloudy-day-rain", folder: "weather", text: "Native animated weather icons for faster loading and lower memory use"),
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Fixed missing forecast icons after switching apps")
        ]
    ]

    static func notes(for version: String) -> [WhatsNewItem] {
        releases[version] ?? []
    }
}

/// Decides when the What's New sheet appears and remembers the last version seen.
struct WhatsNewStore {
    static let lastSeenKey = "whatsNewLastSeenVersion"

    /// UserDefaults keys the 0.4 app already wrote after real use.
    /// Presence of any of these means this is an upgrade, not a fresh install.
    static let priorUseKeys = [
        "jaccuweather.placePreference.v1",
        "weatherFavorites",
        "jaccuweather-theme",
        "jaccuweather.alertNotifications.preference",
        "jaccuweather.precipNotifications.preference",
        "jaccuweather.freezeNotifications.preference",
        "jaccuweather.windGustNotifications.preference"
    ]

    let defaults: UserDefaults
    let currentVersion: String

    init(defaults: UserDefaults = .standard, currentVersion: String) {
        self.defaults = defaults
        self.currentVersion = currentVersion
    }

    /// Version string the app reports at runtime.
    static var bundleVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.7.2"
    }

    var lastSeenVersion: String? {
        defaults.string(forKey: Self.lastSeenKey)
    }

    /// True when this defaults suite already has state from a previous session.
    var hasPriorUseData: Bool {
        Self.priorUseKeys.contains { defaults.object(forKey: $0) != nil }
    }

    /// Launch-only check. A truly fresh install records the version and stays quiet.
    /// A missing last-seen key still presents when prior-use data is present, so
    /// an upgrade from a build that never stored last-seen is not skipped.
    func shouldPresentOnLaunch() -> Bool {
        if let seen = lastSeenVersion {
            return seen != currentVersion
        }
        if hasPriorUseData {
            return true
        }
        recordCurrentVersion()
        return false
    }

    /// Call when the sheet is dismissed, by button or swipe.
    func recordCurrentVersion() {
        defaults.set(currentVersion, forKey: Self.lastSeenKey)
    }

    /// Notes for the running version. Used by launch and by Settings reopen.
    var notes: [WhatsNewItem] {
        WhatsNewCatalog.notes(for: currentVersion)
    }
}
