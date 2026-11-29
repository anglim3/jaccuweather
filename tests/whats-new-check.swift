import Foundation

@main
struct WhatsNewCheck {
    static func main() {
        let suite = "whats-new-check-\(UUID().uuidString)"
        func fresh() -> UserDefaults {
            let d = UserDefaults(suiteName: suite)!
            d.removePersistentDomain(forName: suite)
            return d
        }
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        // Fresh install: no last-seen key and no prior-use data. No show, version recorded.
        var d = fresh()
        var store = WhatsNewStore(defaults: d, currentVersion: "0.5.0")
        check(!store.hasPriorUseData, "empty defaults are not prior use")
        check(!store.shouldPresentOnLaunch(), "fresh install should not present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.0", "fresh install should record version")
        check(!store.shouldPresentOnLaunch(), "second launch should not present")

        // Same version.
        d = fresh()
        d.set("0.5.0", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.0")
        check(!store.shouldPresentOnLaunch(), "same version should not present")

        // New version (last-seen already stored).
        d = fresh()
        d.set("0.4.0", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.0")
        check(store.shouldPresentOnLaunch(), "new version should present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.4.0", "check must not record")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "after record should not present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.0", "record should write current")

        // No last-seen key, but prior-use data from 0.4: treat as an upgrade and show.
        d = fresh()
        d.set(Data([1, 2, 3]), forKey: "jaccuweather.placePreference.v1")
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.0")
        check(store.hasPriorUseData, "saved place is prior use")
        check(store.shouldPresentOnLaunch(), "no key + prior data should present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == nil, "upgrade check must not record")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "after upgrade record should not present")

        // Another 0.4 key (favorites) should also count as prior use.
        d = fresh()
        d.set(Data([1]), forKey: "weatherFavorites")
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.0")
        check(store.shouldPresentOnLaunch(), "no key + favorites should present")

        // Catalog.
        let notes = WhatsNewCatalog.notes(for: "0.5.0")
        check(notes.count == 6, "0.5.0 should have six notes")
        check(store.notes == notes, "store notes should match catalog")
        check(WhatsNewCatalog.notes(for: "9.9.9").isEmpty, "unknown version should be empty")

        print("ok")
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL \(message)\n", stderr)
            exit(1)
        }
    }
}
