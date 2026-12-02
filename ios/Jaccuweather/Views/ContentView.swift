import SwiftUI

struct ContentView: View {
    @Environment(WeatherViewModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var showWhatsNew = false
    @State private var tab = LaunchArgs.tab
    @State private var loadedTabs: Set<Int> = [LaunchArgs.tab]

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        TabView(selection: $tab) {
            tabStack(0) { CurrentConditionsView() }
                .tabItem { Label("Now", systemImage: "sun.max") }
                .tag(0)

            tabStack(1) { ForecastView() }
                .tabItem { Label("Forecast", systemImage: "calendar") }
                .tag(1)

            tabStack(2) { HealthPollenView() }
                .tabItem { Label("Health", systemImage: "heart.fill") }
                .tag(2)

            tabStack(3) {
                if model.hasResolvedPlace {
                    RadarView(isActive: tab == 3)
                } else {
                    HorizonBackground()
                }
            }
            .tabItem { Label("Radar", systemImage: "map") }
            .tag(3)
        }
        .tint(theme.accent)
        .modifier(LegacyTabBarChrome())
        .tabEdgeSwipe(tab: $tab)
        .task { await model.bootstrap() }
        .onAppear {
            // A skeleton capture launch keeps sheets closed.
            if LaunchArgs.showSettings && !LaunchArgs.showSkeleton { showSettings = true }
            if LaunchArgs.showSearch { showSearch = true }
            let whatsNew = WhatsNewStore(currentVersion: WhatsNewStore.bundleVersion)
            // Always evaluate the store so a fresh install records its version.
            let due = whatsNew.shouldPresentOnLaunch() && !whatsNew.notes.isEmpty
            let skipWhatsNew = LaunchArgs.value("whatsNew") == "0"
            if !LaunchArgs.showSkeleton, !skipWhatsNew, LaunchArgs.showWhatsNew || due {
                showSettings = false
                showSearch = false
                showWhatsNew = true
            }
        }
        .onChange(of: tab) { _, new in
            loadedTabs.insert(new)
        }
        .onChange(of: model.routedAlert?.id) { _, id in
            guard id != nil else { return }
            tab = 0
            showSettings = false
            showSearch = false
        }
        .onChange(of: model.intentNowToken) { _, token in
            guard token != nil else { return }
            tab = 0
            showSettings = false
            showSearch = false
        }
        .onChange(of: model.forecastTabToken) { _, token in
            guard token != nil else { return }
            showForecast()
        }
        .onChange(of: model.forecastRouteToken) { _, token in
            guard token > 0 else { return }
            showForecast()
        }
        .onOpenURL { url in
            if NowLink.opensForecast(url) || FreezeWarningCopy.opensForecast(url) || WindGustNotificationCopy.opensForecast(url) {
                showForecast()
                return
            }
            guard NowLink.opensNow(url) else { return }
            showNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: NowLink.opened)) { _ in
            showNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: FreezeWarningCopy.openedForecast)) { _ in
            showForecast()
        }
        .onReceive(NotificationCenter.default.publisher(for: WindGustNotificationCopy.openedForecast)) { _ in
            showForecast()
        }
        .sheet(isPresented: $showSearch) {
            SearchSheet().environment(model)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environment(model)
        }
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewSheet(store: WhatsNewStore(currentVersion: WhatsNewStore.bundleVersion))
        }
    }

    private func showNow() {
        tab = 0
        showSettings = false
        showSearch = false
    }

    private func showForecast() {
        tab = 1
        showSettings = false
        showSearch = false
        loadedTabs.insert(1)
    }

    private func tabIsLoaded(_ tag: Int) -> Bool {
        tab == tag || loadedTabs.contains(tag)
    }

    private func tabStack<Content: View>(_ tag: Int, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            Group {
                if tabIsLoaded(tag) {
                    content()
                } else {
                    HorizonBackground()
                }
            }
            .toolbar { locationToolbar }
            .overlay { loadingOverlay }
        }
    }

    /// Two standard toolbar groups. On iOS 26 the system renders each group as
    /// its own Liquid Glass capsule (leading: location + search; trailing:
    /// appearance + settings). No custom glass is applied on top of it.
    @ToolbarContentBuilder
    private var locationToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            if tab == 0 {
                Button { model.requestDeviceLocation() } label: { Image(systemName: "location.fill") }
                    .accessibilityLabel("Use current location")
            }
            Button { showSearch = true } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("Search")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { model.toggleAppearance() } label: {
                Image(systemName: model.appearance == .light ? "sun.max.fill" : "moon.fill")
            }
            .accessibilityLabel("Toggle dark/light mode")
            .accessibilityIdentifier("appearance-toggle")
            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        if model.showsPlacePrompt && model.weather == nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("Location is off")
                    .font(.headline)
                Text("Allow location to see weather where you are, or search for a city.")
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
                Button("Allow Location") { model.requestDeviceLocation() }
                    .buttonStyle(.borderedProminent)
                Button("Search") { showSearch = true }
                    .buttonStyle(.bordered)
            }
            .padding(20)
            .frame(maxWidth: 360, alignment: .leading)
            .jwGlass(.panel)
            .foregroundStyle(theme.text)
        }
    }
}

/// Custom tab bar material only before iOS 26. On iOS 26 the standard TabView
/// supplies the Liquid Glass tab bar and a custom background would fight it.
private struct LegacyTabBarChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarColorScheme(.dark, for: .tabBar)
        }
    }
}
