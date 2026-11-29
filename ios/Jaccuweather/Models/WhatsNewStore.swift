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
            WhatsNewItem(icon: "clear-day", folder: "weather", text: "Refreshed main card with a blue gradient"),
            WhatsNewItem(icon: "sunrise", folder: "cards", text: "Search moved into the location bubble"),
            WhatsNewItem(icon: "thermometer", folder: "cards", text: "Now details as equal-size tiles with bigger icons"),
            WhatsNewItem(icon: "smoke", folder: "cards", text: "Air Quality tile under Pressure"),
            WhatsNewItem(icon: "starry-night", folder: "cards", text: "Liquid Glass tab bar and toolbar on iOS 26"),
            WhatsNewItem(icon: "wind", folder: "cards", text: "Share button removed")
        ]
    ]

    static func notes(for version: String) -> [WhatsNewItem] {
        releases[version] ?? []
    }
}

/// Decides when the What's New sheet appears and remembers the last version seen.
struct WhatsNewStore {
    static let lastSeenKey = "whatsNewLastSeenVersion"

    let defaults: UserDefaults
    let currentVersion: String

    init(defaults: UserDefaults = .standard, currentVersion: String) {
        self.defaults = defaults
        self.currentVersion = currentVersion
    }

    /// Version string the app reports at runtime.
    static var bundleVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
    }

    var lastSeenVersion: String? {
        defaults.string(forKey: Self.lastSeenKey)
    }

    /// Launch-only check. A fresh install records the version and stays quiet.
    /// Only a stored version that differs from the current one presents.
    func shouldPresentOnLaunch() -> Bool {
        guard let seen = lastSeenVersion else {
            recordCurrentVersion()
            return false
        }
        return seen != currentVersion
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
