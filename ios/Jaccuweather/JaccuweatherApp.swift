import SwiftUI

enum LaunchArgs {
    static var tab: Int { value("tab").flatMap(Int.init) ?? 0 }
    static var hourly: String { value("hourly") ?? "conditions" }
    static var daily: String { value("daily") ?? "temp" }
    static var anchor: String? { value("anchor") }
    static var latitude: Double? { value("lat").flatMap(Double.init) }
    static var longitude: Double? { value("lon").flatMap(Double.init) }
    static var placeName: String? { value("name") }
    static var showSettings: Bool { value("settings") == "1" }
    static var showSearch: Bool { value("search") == "1" }
    static var showWhatsNew: Bool { value("whatsNew") == "1" }
    /// Forces skeleton placeholders on Now, Forecast, and Health so a launch can capture them.
    static var showSkeleton: Bool { value("skeleton") == "1" }
    #if DEBUG
    static var alertSample: Bool { value("alertSample") == "1" }
    static var precipSample: Bool { value("precipSample") == "1" }
    static var freezeSample: Bool { value("freezeSample") == "1" }
    static var windSample: Bool { value("windSample") == "1" }
    static var demoSnow: Bool {
        ProcessInfo.processInfo.arguments.contains("-demoSnow") || value("demoSnow") == "1"
    }
    /// Uses a fixed Apple Weather reading instead of calling WeatherKit.
    static var weatherKitFixture: Bool { value("weatherKitFixture") == "1" }
    /// Drop `us_aqi` after fetch so the Air Quality card stays hidden.
    static var omitAqi: Bool { value("aqi") == "omit" }
    /// Skips the ensemble request and treats it as failed, to show the core-forecast path.
    static var ensembleFail: Bool { value("ensemble") == "fail" }
    /// Keeps the ensemble request pending for 30 seconds without calling the network, then fails it.
    static var ensembleHang: Bool { value("ensemble") == "hang" }
    /// Opens the first day row so a debug launch can show the tucked detail.
    static var expandsForecastDetail: Bool { value("forecastDetail") == "1" }
    /// Selects an hour on the forecast chart so a launch can show the scrubbed strip.
    static var scrubHour: Int? { value("scrubHour").flatMap(Int.init) }
    #else
    static var alertSample: Bool { false }
    static var precipSample: Bool { false }
    static var freezeSample: Bool { false }
    static var windSample: Bool { false }
    static var demoSnow: Bool { false }
    static var weatherKitFixture: Bool { false }
    static var omitAqi: Bool { false }
    static var ensembleFail: Bool { false }
    static var ensembleHang: Bool { false }
    static var expandsForecastDetail: Bool { false }
    static var scrubHour: Int? { nil }
    #endif

    static func value(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-\(name)"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
}

@main
struct JaccuweatherApp: App {
    @State private var model = WeatherViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        NowLink.startObserving()
        AlertNotificationCoordinator.shared.install()
        WatchSessionBridge.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                // The site toggle is separate from the system appearance.
                // Dark chrome keeps glass type white on the navy field and on weather skies.
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await model.handleBecameActive() }
                    } else if phase == .background {
                        WatchSessionBridge.shared.prepareForBackground()
                        BackgroundNotificationRefresh.syncSchedule()
                    }
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .backgroundTask(.appRefresh(BackgroundNotificationRefresh.taskIdentifier)) {
            await BackgroundNotificationRefresh.runBackgroundRefresh()
        }
    }
}
