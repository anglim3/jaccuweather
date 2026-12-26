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

        // New marketing version 0.5.1, last-seen already 0.5.0.
        d = fresh()
        d.set("0.5.0", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.1")
        check(store.shouldPresentOnLaunch(), "0.5.0 users should see 0.5.1 once")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.0", "0.5.1 check must not record")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "second 0.5.1 launch should not present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.1", "record should write 0.5.1")

        // New marketing version 0.5.3, last-seen already 0.5.1.
        d = fresh()
        d.set("0.5.1", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.3")
        check(store.shouldPresentOnLaunch(), "0.5.1 users should see 0.5.3 once")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.1", "0.5.3 check must not record")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "second 0.5.3 launch should not present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.3", "record should write 0.5.3")

        // New marketing version 0.6, last-seen already 0.5.3.
        d = fresh()
        d.set("0.5.3", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.6")
        check(store.shouldPresentOnLaunch(), "0.5.3 users should see 0.6 once")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.5.3", "0.6 check must not record")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "second 0.6 launch should not present")
        check(d.string(forKey: WhatsNewStore.lastSeenKey) == "0.6", "record should write 0.6")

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
        check(notes.count == 5, "0.5.0 should have five notes")
        check(!notes.contains { $0.text.contains("blue gradient") }, "0.5.0 must not mention a blue gradient")
        let notes051 = WhatsNewCatalog.notes(for: "0.5.1")
        check(notes051.count == 1, "0.5.1 should have one note")
        check(notes051[0].text == "Cards now use one flat color", "0.5.1 should mention the flat color")
        check(!notes051.contains { $0.text.contains("blue gradient") }, "0.5.1 must not mention a blue gradient")
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.1")
        check(store.notes == notes051, "0.5.1 store notes should match the 0.5.1 catalog")
        let notes053 = WhatsNewCatalog.notes(for: "0.5.3")
        check(notes053.count == 3, "0.5.3 should have three notes")
        check(notes053[0].text == "Widgets match the app and stay up to date with Apple Weather", "0.5.3 should mention widgets and Apple Weather")
        check(notes053[1].text == "Large Home Screen widget", "0.5.3 should mention the large widget")
        check(notes053[2].text == "Weather still loads if the ensemble forecast is slow or unavailable", "0.5.3 should mention loading without the ensemble")
        store = WhatsNewStore(defaults: d, currentVersion: "0.5.3")
        check(store.notes == notes053, "0.5.3 store notes should match the 0.5.3 catalog")
        let notes06 = WhatsNewCatalog.notes(for: "0.6")
        check(notes06.count == 8, "0.6 should have eight notes")
        check(notes06[0].text == "14-day forecast includes wind gusts", "0.6 should mention 14-day wind gusts")
        check(notes06[1].text == "Moon phase matches the place's local date", "0.6 should mention moon phase")
        check(notes06[2].text == "Swipe from the screen edge to change pages", "0.6 should mention edge swipe")
        check(notes06[3].text == "Forecast graphs stay the same size, with a centered scrub chip", "0.6 should mention graph layout")
        check(notes06[4].text == "Nice Weather score is a number out of 10", "0.6 should mention the Nice Weather score")
        check(notes06[5].text == "Humidity drop is easier to read", "0.6 should mention the humidity drop")
        check(notes06[6].text == "Health hides an empty pollen card", "0.6 should mention the empty pollen card")
        check(notes06[7].text == "Toolbar icon shows the current Dark or Light mode", "0.6 should mention the toolbar appearance icon")
        store = WhatsNewStore(defaults: d, currentVersion: "0.6")
        check(store.notes == notes06, "store notes should match the 0.6 catalog")
        let notes061 = WhatsNewCatalog.notes(for: "0.6.1")
        check(notes061.count == 1, "0.6.1 should have one note")
        check(notes061[0].text == "48-hour and 14-day forecasts scroll more smoothly", "0.6.1 should mention smoother forecast scrolling")
        d = fresh()
        d.set("0.6", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.6.1")
        check(store.shouldPresentOnLaunch(), "0.6 users should see 0.6.1 once")
        check(store.notes == notes061, "store notes should match the 0.6.1 catalog")
        let notes062 = WhatsNewCatalog.notes(for: "0.6.2")
        check(notes062.count == 2, "0.6.2 should have two notes")
        check(notes062[0].text == "Faster launch and forecast updates", "0.6.2 should mention faster launch and forecast updates")
        check(notes062[1].text == "Smoother chart scrubbing and tab switching", "0.6.2 should mention smoother chart scrubbing and tab switching")
        d = fresh()
        d.set("0.6.1", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.6.2")
        check(store.shouldPresentOnLaunch(), "0.6.1 users should see 0.6.2 once")
        check(store.notes == notes062, "store notes should match the 0.6.2 catalog")
        let notes063 = WhatsNewCatalog.notes(for: "0.6.3")
        check(notes063.count == 3, "0.6.3 should have three notes")
        check(notes063[0].text == "Multi-layer NOAA radar with reflectivity, precip type, and echo tops", "0.6.3 should mention multi-layer NOAA radar")
        check(notes063[1].text == "Live NWS alerts, GOES satellite clouds, and NHC hurricane tracks", "0.6.3 should mention alerts, satellite clouds, and hurricane tracks")
        check(notes063[2].text == "Animated wind streamlines, full-screen controls, and storm distance", "0.6.3 should mention wind streamlines, controls, and storm distance")
        d = fresh()
        d.set("0.6.2", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.6.3")
        check(store.shouldPresentOnLaunch(), "0.6.2 users should see 0.6.3 once")
        check(store.notes == notes063, "store notes should match the 0.6.3 catalog")
        let notes064 = WhatsNewCatalog.notes(for: "0.6.4")
        check(notes064.count == 4, "0.6.4 should have four notes")
        check(notes064[0].text == "Larger icons, unified metric styling, and higher contrast on Now", "0.6.4 should mention Now icons and contrast")
        check(notes064[1].text == "Weekly Snow Totals bar chart on Now", "0.6.4 should mention Weekly Snow Totals bar chart")
        check(notes064[2].text == "Flush-left 48-hour strip and aligned forecast chart axes", "0.6.4 should mention 48-hour strip and chart axes")
        check(notes064[3].text == "Volumetric GOES True-Color clouds, 3D radar tilt, and sharper radar", "0.6.4 should mention volumetric clouds and 3D radar")
        d = fresh()
        d.set("0.6.3", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.6.4")
        check(store.shouldPresentOnLaunch(), "0.6.3 users should see 0.6.4 once")
        check(store.notes == notes064, "store notes should match the 0.6.4 catalog")
        let notes07 = WhatsNewCatalog.notes(for: "0.7")
        check(notes07.count == 4, "0.7 should have four notes")
        check(notes07[0].text == "Background notifications for NWS alerts, rain, freeze, and high wind", "0.7 should mention background notifications")
        check(notes07[1].text == "Sticking snow accumulation and a cleaner Weekly Snow Totals chart", "0.7 should mention sticking snow accumulation and chart")
        check(notes07[2].text == "Widgets follow your location with matched corners and cleaner headers", "0.7 should mention widget location and design updates")
        check(notes07[3].text == "Removed page-bottom footers and unused API key settings", "0.7 should mention removed footers and API keys")
        d = fresh()
        d.set("0.6.5", forKey: WhatsNewStore.lastSeenKey)
        store = WhatsNewStore(defaults: d, currentVersion: "0.7")
        check(store.shouldPresentOnLaunch(), "0.6.5 users should see 0.7 once")
        check(store.notes == notes07, "store notes should match the current version catalog")
        store.recordCurrentVersion()
        check(!store.shouldPresentOnLaunch(), "second 0.7 launch should not present")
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
