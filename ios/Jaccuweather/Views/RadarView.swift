import SwiftUI
import MapKit
import CoreLocation

struct RadarView: View {
    @Environment(WeatherViewModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    var isActive = true

    @State private var allNoaaFrames: [NOAARadarCatalog.Frame] = []
    @State private var noaaFrames: [NOAARadarCatalog.Frame] = []
    @State private var noaaIndex = 0
    @State private var playing = false
    @State private var tilesSettled = false
    @State private var noaaError: String?
    @State private var playTask: Task<Void, Never>?

    @State private var selectedProduct: NOAARadarProduct = .baseReflectivity
    @State private var radarEnabled = !NOAARadarCatalog.isDemoVentuskyLaunch
    @State private var loopWindow: RadarLoopWindow = .twoHours
    @State private var playbackSpeed: RadarPlaybackSpeed = .normal
    @State private var mapStyle: RadarMapStyle = NOAARadarCatalog.isDemoCloudsLaunch ? .hybrid : .dark
    @State private var radarOpacity: Double = 0.85
    @State private var is3DPitchEnabled = NOAARadarCatalog.isDemoCloudsLaunch

    @State private var weatherMapLayer: WeatherMapLayer = NOAARadarCatalog.isDemoVentuskyLaunch ? .temperature : .none
    @State private var weatherMapOpacity: Double = 0.50
    @State private var isobarsEnabled = NOAARadarCatalog.isDemoVentuskyLaunch
    @State private var weatherGrid: WeatherForecastGrid?
    @State private var forecastBaseHourIndex = 0
    @State private var forecastHourIndex = 0
    @State private var forecastPlaying = false
    @State private var forecastPlayTask: Task<Void, Never>?

    @State private var satelliteLayer: SatelliteCloudLayer = NOAARadarCatalog.isDemoCloudsLaunch ? .geoColor : .off
    @State private var satelliteOpacity: Double = 0.50
    @State private var goesFrames: [GIBSSatelliteCatalog.Frame] = []
    @State private var lastGOESFetch: Date?
    @State private var lastGOESSectorEast: Bool?

    @State private var windEnabled = NOAARadarCatalog.isDemoWindLaunch || NOAARadarCatalog.isDemoVentuskyLaunch
    @State private var windOpacity: Double = 0.85

    @State private var tropicalEnabled = true
    @State private var tropicalBundle: TropicalWeatherBundle = .empty
    @State private var tropicalRevision = 0
    @State private var lastTropicalFetch: Date?
    @State private var selectedTropicalPoint: TropicalForecastPoint?
    @State private var showTropicalSheet = false
    @State private var focusTarget: RadarMapFocus?
    @State private var focusToken = 0

    @State private var alertsEnabled = true
    @State private var activeAlerts: [NWSRadarAlert] = []
    @State private var alertsRevision = 0
    @State private var lastAlertsFetch: Date?
    @State private var visibleBounds: RadarBounds?

    @State private var showLayersSheet = false
    @State private var showAlertsSheet = false
    @State private var selectedAlert: NWSRadarAlert?
    @State private var recenterToken = 0
    @State private var distancePin: RadarDistancePin?
    @State private var inspectorFetchToken = 0

    @State private var santaInSeason = SantaSeason.isDemoLaunch || SantaSeason.isActive(at: SantaSeason.now)
    @State private var santaEnabled = SantaSeason.isDemoLaunch
    @State private var santaFlight: SantaFlight?
    @State private var santaFailed = false
    @State private var santaRetryToken = 0
    @State private var santaFocusToken = SantaSeason.isDemoLaunch ? 1 : 0

    private var coordinateKey: String {
        "\(model.coordinate.latitude),\(model.coordinate.longitude)"
    }

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    private var mosaic: NOAAMosaic? {
        NOAAMosaic.containing(latitude: model.coordinate.latitude, longitude: model.coordinate.longitude)
    }

    private var effectiveProduct: NOAARadarProduct {
        guard let mosaic, selectedProduct.isAvailable(for: mosaic) else {
            return .baseReflectivity
        }
        return selectedProduct
    }

    private var settleToken: String {
        guard let mosaic, noaaFrames.indices.contains(noaaIndex) else { return "" }
        return "noaa|\(mosaic.id)|\(effectiveProduct.rawValue)|\(noaaFrames[noaaIndex].stamp)"
    }

    private var mapLayer: RadarMapView.Layer {
        guard isActive, radarEnabled, let mosaic, noaaFrames.indices.contains(noaaIndex) else { return .empty }
        let frame = noaaFrames[noaaIndex]
        return .noaa(
            mosaicID: mosaic.id,
            product: effectiveProduct,
            stamp: frame.stamp,
            allStamps: noaaFrames.map(\.stamp),
            token: settleToken
        )
    }

    private var isForecastMode: Bool {
        weatherMapLayer != .none
    }

    private var needsForecastGrid: Bool {
        weatherMapLayer != .none || isobarsEnabled || distancePin != nil
    }

    private var forecastStartHour: Int {
        guard let weatherGrid, !weatherGrid.hours.isEmpty else { return 0 }
        return min(max(0, forecastBaseHourIndex), weatherGrid.hours.count - 1)
    }

    private var forecastEndHour: Int {
        guard let weatherGrid, !weatherGrid.hours.isEmpty else { return 0 }
        return max(forecastStartHour, weatherGrid.hours.count - 1)
    }

    private var effectiveForecastHour: Int {
        guard isForecastMode else { return forecastStartHour }
        return min(forecastEndHour, max(forecastStartHour, forecastHourIndex))
    }

    private var forecastHourOffset: Int {
        max(0, effectiveForecastHour - forecastStartHour)
    }

    private var forecastTimeLabel: String? {
        guard let weatherGrid,
              weatherGrid.hourTimestamps.indices.contains(effectiveForecastHour),
              let date = (weatherGrid.hourDates.indices.contains(effectiveForecastHour) ? weatherGrid.hourDates[effectiveForecastHour] : nil)
                ?? WeatherForecastGrid.parseOpenMeteoGMTDate(weatherGrid.hourTimestamps[effectiveForecastHour]) else {
            return nil
        }
        let formatter = Self.forecastTimeFormatter(utcOffset: model.weather?.utcOffset ?? 0)
        let local = formatter.string(from: date)
        if forecastHourOffset == 0 {
            return "\(local) · Now"
        }
        return "\(local) · +\(forecastHourOffset)h"
    }

    private var inspectedWeatherSample: PointWeatherSample? {
        guard let distancePin, let weatherGrid else { return nil }
        return weatherGrid.sampleWeather(
            at: distancePin.coordinate.latitude,
            lon: distancePin.coordinate.longitude,
            hourIndex: effectiveForecastHour
        )
    }

    private var visibleAlerts: [NWSRadarAlert] {
        guard alertsEnabled else { return [] }
        guard let visibleBounds else { return [] }
        return NWSRadarAlertsParser.visibleAlerts(in: activeAlerts, region: visibleBounds)
    }

    private var radarLoading: Bool {
        radarEnabled && noaaFrames.isEmpty && noaaError == nil
    }

    private var useMetricDistance: Bool {
        Locale.current.measurementSystem == .metric
    }

    private var hasExtraActiveLayer: Bool {
        satelliteLayer != .off
            || (tropicalEnabled && !tropicalBundle.isEmpty)
            || windEnabled
            || weatherMapLayer != .none
            || isobarsEnabled
            || santaEnabled
    }

    private var demoBounds: RadarBounds? {
        guard NOAARadarCatalog.isDemoTropicalLaunch else { return nil }
        return tropicalBundle.boundingRegion
    }

    private var activeGOESFrame: GIBSSatelliteCatalog.Frame? {
        guard satelliteLayer == .geoColor, !goesFrames.isEmpty else { return nil }
        if noaaFrames.indices.contains(noaaIndex),
           let matched = GIBSSatelliteCatalog.nearestFrame(to: noaaFrames[noaaIndex].time, in: goesFrames) {
            return matched
        }
        return goesFrames.last
    }

    private var creditTitle: String {
        var parts: [String] = []
        if radarEnabled && mosaic != nil {
            parts.append(satelliteLayer == .geoColor ? "NOAA MRMS" : "NOAA / NWS MRMS")
        }
        if satelliteLayer == .geoColor {
            parts.append("NASA GIBS")
        } else if satelliteLayer != .off {
            parts.append("GOES")
        }
        if tropicalEnabled && !tropicalBundle.isEmpty {
            parts.append((!radarEnabled || mosaic == nil) ? "NOAA / NHC" : "NHC")
        }
        if windEnabled || weatherMapLayer != .none || isobarsEnabled {
            parts.append("Open-Meteo")
        }
        if parts.isEmpty {
            return "NOAA / NWS MRMS"
        }
        if parts == ["GOES"] {
            return "GOES Satellite"
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        GeometryReader { proxy in
        ZStack {
            RadarMapView(
                coordinate: model.coordinate,
                title: model.locationName,
                layer: mapLayer,
                mapStyle: mapStyle,
                radarOpacity: radarOpacity,
                weatherMapLayer: weatherMapLayer,
                weatherMapOpacity: weatherMapOpacity,
                isobarsEnabled: isobarsEnabled,
                forecastHourIndex: effectiveForecastHour,
                needsForecastGrid: needsForecastGrid,
                inspectorFetchToken: inspectorFetchToken,
                inspectorCoordinate: distancePin?.coordinate,
                satelliteLayer: isActive ? satelliteLayer : .off,
                satelliteOpacity: satelliteOpacity,
                satelliteStamp: activeGOESFrame?.stamp ?? "default",
                satelliteDate: activeGOESFrame?.time,
                is3DPitchEnabled: is3DPitchEnabled,
                windEnabled: windEnabled,
                windOpacity: windOpacity,
                windTopSafeInset: proxy.safeAreaInsets.top,
                isActive: isActive,
                tropicalBundle: tropicalEnabled ? tropicalBundle : .empty,
                tropicalRevision: tropicalRevision,
                demoTargetBounds: demoBounds,
                focusTarget: focusTarget,
                alerts: alertsEnabled ? activeAlerts : [],
                alertsRevision: alertsRevision,
                recenterToken: recenterToken,
                distancePin: distancePin,
                santaFlight: santaEnabled ? santaFlight : nil,
                santaFocusToken: santaFocusToken,
                onTilesSettled: { token in
                    if token == settleToken { tilesSettled = true }
                },
                onWeatherGridUpdated: { newGrid in
                    let wasEmpty = weatherGrid == nil
                    weatherGrid = newGrid
                    if let newGrid {
                        let nowIdx = newGrid.nearestHourIndex(to: Date())
                        forecastBaseHourIndex = nowIdx
                        if wasEmpty || forecastHourIndex < nowIdx || forecastHourIndex >= newGrid.hours.count {
                            forecastHourIndex = nowIdx
                        }
                    }
                },
                onRegionChange: { bounds in
                    visibleBounds = bounds
                },
                onTapCoordinate: { tapped in
                    guard alertsEnabled else { return }
                    if let hit = NWSRadarAlertsParser.hitTest(alerts: activeAlerts, at: tapped) {
                        selectedAlert = hit
                    }
                },
                onLongPressCoordinate: { tapped in
                    let origin = GeoCoordinate(
                        latitude: model.coordinate.latitude,
                        longitude: model.coordinate.longitude
                    )
                    let text = RadarGeoMath.distanceCallout(
                        from: origin,
                        to: tapped,
                        placeName: model.locationName,
                        useMetric: useMetricDistance
                    )
                    distancePin = RadarDistancePin(coordinate: tapped, calloutText: text)
                    if weatherGrid == nil {
                        inspectorFetchToken += 1
                    }
                },
                onDismissDistancePin: {
                    distancePin = nil
                },
                onSelectTropicalPoint: { point in
                    selectedTropicalPoint = point
                },
                onSelectTropicalOutlook: {
                    showTropicalSheet = true
                }
            )
            .ignoresSafeArea()

            if (!radarEnabled || mosaic == nil) && !hasExtraActiveLayer {
                unavailableBanner
            }

            VStack(spacing: 0) {
                topControlsRow
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                Spacer(minLength: 8)

                if let distancePin {
                    PointInspectorCard(
                        calloutText: distancePin.calloutText,
                        timeText: isForecastMode ? (forecastTimeLabel ?? "Forecast") : "Current Point Weather",
                        sample: inspectedWeatherSample,
                        theme: theme,
                        onDismiss: {
                            self.distancePin = nil
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                } else if santaEnabled {
                    SantaCard(
                        flight: santaFlight,
                        failed: santaFailed,
                        place: GeoCoordinate(
                            latitude: model.coordinate.latitude,
                            longitude: model.coordinate.longitude
                        ),
                        placeName: model.locationName,
                        useMetric: useMetricDistance,
                        theme: theme,
                        timeText: Self.timeFormatter(utcOffset: model.weather?.utcOffset ?? 0).string(from:),
                        onFind: { santaFocusToken += 1 },
                        onRetry: { santaRetryToken += 1 },
                        onClose: { setSantaEnabled(false) }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                bottomDock
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        }
        .tint(theme.accent)
        .background { HorizonBackground() }
        .navigationTitle("Radar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .sheet(isPresented: $showLayersSheet) {
            layersSheet
        }
        .sheet(isPresented: $showAlertsSheet) {
            alertsListSheet
        }
        .sheet(item: $selectedAlert) { alert in
            alertDetailSheet(alert)
        }
        .sheet(item: $selectedTropicalPoint) { point in
            tropicalDetailSheet(point)
        }
        .sheet(isPresented: $showTropicalSheet) {
            TropicalSummarySheet(
                bundle: tropicalBundle,
                theme: theme,
                onFocusCoordinate: { coord, spanDelta in
                    focusToken += 1
                    focusTarget = RadarMapFocus(coordinate: coord, spanDelta: spanDelta, token: focusToken)
                    showTropicalSheet = false
                },
                onDismiss: {
                    showTropicalSheet = false
                }
            )
        }
        .task { await refreshLoop() }
        .task(id: SantaTaskKey(active: isActive, enabled: santaEnabled, retry: santaRetryToken)) {
            await santaLoop()
        }
        .onChange(of: isActive) { _, active in
            if active {
                Task {
                    async let noaaTask: Void = refreshNOAA(resetToLatest: false)
                    async let alertsTask: Void = refreshAlertsIfNeeded(force: false)
                    async let tropicalTask: Void = refreshTropicalIfNeeded(force: false)
                    async let goesTask: Void = refreshGOESFramesIfNeeded(force: false)
                    _ = await (noaaTask, alertsTask, tropicalTask, goesTask)
                }
            } else {
                setPlaying(false)
                setForecastPlaying(false)
            }
        }
        .onChange(of: satelliteLayer) { _, newLayer in
            if newLayer == .geoColor {
                Task { await refreshGOESFramesIfNeeded(force: true) }
            }
        }
        .onChange(of: weatherMapLayer) { _, newLayer in
            setPlaying(false)
            if newLayer == .none {
                setForecastPlaying(false)
            } else {
                forecastHourIndex = forecastStartHour
            }
        }
        .onChange(of: mosaic?.id) { old, new in
            guard old != new else { return }
            setPlaying(false)
            tilesSettled = false
            distancePin = nil
            if let newMosaic = mosaic, !selectedProduct.isAvailable(for: newMosaic) {
                selectedProduct = .baseReflectivity
            }
            if new == nil {
                allNoaaFrames = []
                noaaFrames = []
                noaaError = nil
                return
            }
            Task { await refreshNOAA(resetToLatest: true) }
        }
        .onChange(of: selectedProduct) { old, new in
            guard old != new else { return }
            setPlaying(false)
            tilesSettled = false
            allNoaaFrames = []
            noaaFrames = []
            noaaError = nil
            Task { await refreshNOAA(resetToLatest: true) }
        }
        .onChange(of: loopWindow) { _, _ in
            applyLoopWindow(resetToLatest: false)
        }
        .onChange(of: coordinateKey) { _, _ in
            distancePin = nil
            if satelliteLayer == .geoColor {
                Task { await refreshGOESFramesIfNeeded(force: false) }
            }
        }
        .onDisappear {
            setPlaying(false)
            setForecastPlaying(false)
        }
    }

    private var topControlsRow: some View {
        HStack(alignment: .top, spacing: 10) {
            statusPill
            Spacer(minLength: 8)
            floatingActionStack
        }
    }

    private var statusPill: some View {
        VStack(alignment: .leading, spacing: 3) {
            statusHeaderText
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if isForecastMode {
                HStack(spacing: 5) {
                    Circle()
                        .fill(forecastHourOffset == 0 ? JWTone.green : theme.accent)
                        .frame(width: 7, height: 7)
                    Text(forecastTimeLabel ?? "Loading 48h forecast…")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(forecastHourOffset == 0 ? theme.text : theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            } else if !radarEnabled {
                HStack(spacing: 6) {
                    Text(hasExtraActiveLayer ? "NOAA radar hidden · Active layers" : "NOAA radar hidden")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            } else if mosaic == nil {
                HStack(spacing: 6) {
                    Text(hasExtraActiveLayer ? "Outside NOAA radar · Showing active layers" : "Outside NOAA coverage")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            } else if radarLoading {
                HStack(spacing: 6) {
                    Text("Loading radar…")
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            } else if let status = frameStatus {
                HStack(spacing: 5) {
                    Circle()
                        .fill(status.isLive ? JWTone.green : theme.accent)
                        .frame(width: 7, height: 7)
                    Text(status.text)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(status.isLive ? theme.text : theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            } else if let noaaError {
                HStack(spacing: 6) {
                    Text(noaaError)
                        .font(.caption2)
                        .foregroundStyle(theme.muted)
                    if tropicalEnabled && tropicalBundle.activeSystemCount > 0 {
                        tropicalStatusButton
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(floatingGlassBackground(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(theme.cardStroke, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private var statusHeaderText: Text {
        var text = Text(model.locationName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.text)
        if weatherMapLayer != .none {
            text = text + Text(" ·\u{00A0}\(weatherMapLayer.shortLabel)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
        } else if radarEnabled && mosaic != nil {
            text = text + Text(" ·\u{00A0}\(effectiveProduct.shortLabel)")
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.muted)
        }
        if windEnabled {
            text = text + Text(" ·\u{00A0}Wind")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
        }
        if isobarsEnabled {
            text = text + Text(" ·\u{00A0}Isobars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted)
        }
        if satelliteLayer != .off {
            text = text + Text(" ·\u{00A0}\(satelliteLayer.shortLabel)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
        }
        return text
    }

    private var tropicalBadgeLabel: String {
        if tropicalBundle.activeStormCount > 0 {
            return "\(tropicalBundle.activeStormCount) Tropical"
        }
        return "\(tropicalBundle.sevenDayOutlooks.count) Outlook"
    }

    private var tropicalStatusButton: some View {
        Button {
            showTropicalSheet = true
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(theme.gold)
                    .frame(width: 6, height: 6)
                Text(tropicalBadgeLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.gold)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(theme.gold.opacity(0.14), in: Capsule())
            .overlay(Capsule().stroke(theme.gold.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tropicalBadgeLabel). Open active tropical systems and map key")
    }

    private var floatingActionStack: some View {
        VStack(spacing: 8) {
            Button {
                showLayersSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    RadarVectorIcon(kind: .layers, size: 17)
                        .foregroundStyle(theme.text)
                        .frame(width: 40, height: 40)
                        .background(floatingGlassBackground(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.cardStroke, lineWidth: 1)
                        )

                    if satelliteLayer != .off || windEnabled || weatherMapLayer != .none || isobarsEnabled {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(theme.background, lineWidth: 1.5))
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layersButtonAccessibilityLabel)

            floatingIconButton(
                icon: .recenter,
                label: "Recenter map",
                action: {
                    distancePin = nil
                    recenterToken += 1
                }
            )

            Button {
                is3DPitchEnabled.toggle()
            } label: {
                Text(is3DPitchEnabled ? "3D" : "2D")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(is3DPitchEnabled ? theme.accent : theme.text)
                    .frame(width: 40, height: 40)
                    .background(floatingGlassBackground(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(is3DPitchEnabled ? theme.accent.opacity(0.75) : theme.cardStroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(is3DPitchEnabled ? "Switch to 2D top-down view" : "Switch to 3D tilted view")

            if santaInSeason {
                Button {
                    setSantaEnabled(!santaEnabled)
                } label: {
                    SantaHatIcon(size: 24)
                        .frame(width: 40, height: 40)
                        .background(floatingGlassBackground(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(santaEnabled ? theme.accent.opacity(0.75) : theme.cardStroke, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(santaEnabled ? "Hide Santa" : "Track Santa")
            }

            if alertsEnabled && !visibleAlerts.isEmpty {
                Button {
                    if visibleAlerts.count == 1, let only = visibleAlerts.first {
                        selectedAlert = only
                    } else {
                        showAlertsSheet = true
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        RadarVectorIcon(kind: .alerts, size: 17)
                            .foregroundStyle(theme.text)
                            .frame(width: 40, height: 40)
                            .background(floatingGlassBackground(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.cardStroke, lineWidth: 1)
                            )

                        Text("\(visibleAlerts.count)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(badgeColor, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(visibleAlerts.count) active weather alerts in view")
            }
        }
    }

    private var badgeColor: Color {
        guard let highest = visibleAlerts.first?.category else { return JWTone.red }
        let rgb = highest.rgb
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    private func floatingIconButton(icon: RadarVectorIcon.Kind, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RadarVectorIcon(kind: icon, size: 17)
                .foregroundStyle(theme.text)
                .frame(width: 40, height: 40)
                .background(floatingGlassBackground(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.cardStroke, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var bottomDock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isForecastMode {
                forecastPlaybackControlsRow
                forecastSpeedAndCreditRow
                weatherMapLegendStrip
            } else if !radarEnabled {
                HStack {
                    Text(hasExtraActiveLayer ? "Showing active weather layers" : "NOAA radar is off")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: 6)
                    noaaCreditLink
                }
            } else if mosaic == nil {
                Text(hasExtraActiveLayer
                    ? "NOAA radar covers the mainland US, Alaska, Hawaii, the Caribbean, and Guam. Active satellite, tropical, and wind layers remain visible."
                    : "NOAA radar covers the mainland United States, Alaska, Hawaii, the Caribbean, and Guam. This place is outside that coverage, so there is no radar image to play.")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                noaaCreditLink
            } else {
                playbackControlsRow
                windowAndSpeedRow
                dynamicLegendStrip
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(floatingGlassBackground(cornerRadius: JWMetrics.radius))
        .overlay(
            RoundedRectangle(cornerRadius: JWMetrics.radius, style: .continuous)
                .stroke(theme.cardStroke, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
    }

    private var forecastPlaybackControlsRow: some View {
        let canScrub = forecastEndHour > forecastStartHour
        return HStack(spacing: 8) {
            Button {
                stepForecastHour(delta: -1)
            } label: {
                RadarVectorIcon(kind: .stepBack, size: 13)
                    .foregroundStyle(theme.text)
                    .frame(width: 30, height: 32)
                    .background(theme.stat, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!canScrub)
            .opacity(canScrub ? 1 : 0.45)
            .accessibilityLabel("Previous forecast hour")

            Button {
                setForecastPlaying(!forecastPlaying)
            } label: {
                RadarVectorIcon(kind: forecastPlaying ? .pause : .play, size: 14)
                    .foregroundStyle(theme.text)
                    .frame(width: 36, height: 34)
                    .background(theme.glassStrong, in: Circle())
                    .overlay(Circle().stroke(theme.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!canScrub)
            .opacity(canScrub ? 1 : 0.45)
            .accessibilityLabel(forecastPlaying ? "Pause forecast" : "Play forecast")

            Button {
                stepForecastHour(delta: 1)
            } label: {
                RadarVectorIcon(kind: .stepForward, size: 13)
                    .foregroundStyle(theme.text)
                    .frame(width: 30, height: 32)
                    .background(theme.stat, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!canScrub)
            .opacity(canScrub ? 1 : 0.45)
            .accessibilityLabel("Next forecast hour")

            if canScrub {
                Slider(
                    value: Binding(
                        get: { Double(effectiveForecastHour) },
                        set: { newValue in
                            setForecastPlaying(false)
                            forecastHourIndex = Int(newValue.rounded())
                        }
                    ),
                    in: Double(forecastStartHour)...Double(forecastEndHour),
                    step: 1
                )
                .tint(theme.accent)
                .accessibilityLabel("Forecast hour")
            } else {
                SkeletonBar(width: 110, height: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var forecastSpeedAndCreditRow: some View {
        HStack(spacing: 8) {
            Button {
                setForecastPlaying(false)
                forecastHourIndex = forecastStartHour
            } label: {
                Text("Now")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(forecastHourOffset == 0 ? theme.text : theme.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        forecastHourOffset == 0 ? theme.glassStrong : theme.chip,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            forecastHourOffset == 0 ? theme.cardStroke : theme.chipStroke,
                            lineWidth: 1
                        )
                    )
            }
            .buttonStyle(.plain)

            Text(forecastHourOffset == 0 ? "+0h" : "+\(forecastHourOffset)h")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.accent)

            Button {
                playbackSpeed = playbackSpeed.next
            } label: {
                Text(playbackSpeed.label)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(theme.stat, in: Capsule())
                    .overlay(Capsule().stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playback speed \(playbackSpeed.label)")

            Spacer(minLength: 6)

            noaaCreditLink
        }
    }

    private var weatherMapLegendStrip: some View {
        let stops = weatherMapLayer.colorStops
        let labels = weatherMapLayer.legendLabels
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                ForEach(Array(stops.enumerated()), id: \.offset) { _, stop in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(
                            red: stop.r / 255,
                            green: stop.g / 255,
                            blue: stop.b / 255,
                            opacity: max(0.30, stop.a / 255)
                        ))
                        .frame(height: 6)
                        .accessibilityHidden(true)
                }
            }
            HStack {
                ForEach(Array(labels.enumerated()), id: \.offset) { idx, label in
                    if idx > 0 { Spacer() }
                    Text(label)
                }
            }
            .font(.caption2)
            .foregroundStyle(theme.faint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(weatherMapLayer.rawValue) scale in \(weatherMapLayer.unit)")
    }

    private var playbackControlsRow: some View {
        HStack(spacing: 8) {
            Button {
                stepFrame(delta: -1)
            } label: {
                RadarVectorIcon(kind: .stepBack, size: 13)
                    .foregroundStyle(theme.text)
                    .frame(width: 30, height: 32)
                    .background(theme.stat, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(noaaFrames.count < 2)
            .opacity(noaaFrames.count < 2 ? 0.45 : 1)
            .accessibilityLabel("Previous radar frame")

            Button {
                setPlaying(!playing)
            } label: {
                RadarVectorIcon(kind: playing ? .pause : .play, size: 14)
                    .foregroundStyle(theme.text)
                    .frame(width: 36, height: 34)
                    .background(theme.glassStrong, in: Circle())
                    .overlay(Circle().stroke(theme.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(noaaFrames.count < 2)
            .opacity(noaaFrames.count < 2 ? 0.45 : 1)
            .accessibilityLabel(playing ? "Pause radar" : "Play radar")

            Button {
                stepFrame(delta: 1)
            } label: {
                RadarVectorIcon(kind: .stepForward, size: 13)
                    .foregroundStyle(theme.text)
                    .frame(width: 30, height: 32)
                    .background(theme.stat, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(noaaFrames.count < 2)
            .opacity(noaaFrames.count < 2 ? 0.45 : 1)
            .accessibilityLabel("Next radar frame")

            if noaaFrames.count > 1 {
                Slider(
                    value: Binding(
                        get: { Double(noaaIndex) },
                        set: { newValue in
                            setPlaying(false)
                            selectFrame(Int(newValue.rounded()))
                        }
                    ),
                    in: 0...Double(noaaFrames.count - 1),
                    step: 1
                )
                .tint(theme.accent)
                .accessibilityLabel("Radar time")
            } else if radarLoading {
                SkeletonBar(width: 110, height: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(noaaError ?? "One radar frame")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var windowAndSpeedRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(RadarLoopWindow.allCases) { window in
                    Button {
                        loopWindow = window
                    } label: {
                        Text(window.label)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(loopWindow == window ? theme.text : theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                loopWindow == window ? theme.glassStrong : theme.chip,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    loopWindow == window ? theme.cardStroke : theme.chipStroke,
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                playbackSpeed = playbackSpeed.next
            } label: {
                Text(playbackSpeed.label)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(theme.stat, in: Capsule())
                    .overlay(Capsule().stroke(theme.statStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playback speed \(playbackSpeed.label)")

            Spacer(minLength: 6)

            noaaCreditLink
        }
    }

    private var noaaCreditLink: some View {
        Link(destination: APIEndpoints.noaaRadarCredit) {
            Text(creditTitle)
                .font(.caption2.weight(.semibold))
                .underline()
                .lineLimit(1)
        }
        .accessibilityLabel(creditTitle)
        .accessibilityIdentifier("noaa-radar-credit")
    }

    @ViewBuilder
    private var dynamicLegendStrip: some View {
        switch effectiveProduct {
        case .baseReflectivity, .compositeReflectivity:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(Self.reflectivityStops, id: \.label) { stop in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(stop.color)
                            .frame(height: 6)
                            .accessibilityHidden(true)
                    }
                }
                HStack {
                    Text("Light")
                    Spacer()
                    Text("Moderate")
                    Spacer()
                    Text("Extreme")
                }
                .font(.caption2)
                .foregroundStyle(theme.faint)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Reflectivity intensity from light to extreme")

        case .precipType:
            HStack(spacing: 12) {
                ForEach(Self.precipTypeStops, id: \.label) { stop in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(stop.color)
                            .frame(width: 10, height: 10)
                        Text(stop.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Precipitation type: rain, mix, freezing rain, snow")

        case .echoTops:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(Self.echoTopStops, id: \.label) { stop in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(stop.color)
                            .frame(height: 6)
                            .accessibilityHidden(true)
                    }
                }
                HStack {
                    Text("10k ft")
                    Spacer()
                    Text("30k ft")
                    Spacer()
                    Text("50k+ ft")
                }
                .font(.caption2)
                .foregroundStyle(theme.faint)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Storm echo top height from 10 thousand to 50 thousand feet")
        }
    }

    private var layersSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if santaInSeason {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionEyebrow(title: "Christmas")
                            HStack(spacing: 10) {
                                SantaHatIcon(size: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Santa Tracker")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(theme.text)
                                    Text("Live from NORAD Tracks Santa")
                                        .font(.caption)
                                        .foregroundStyle(theme.muted)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(get: { santaEnabled }, set: setSantaEnabled))
                                    .labelsHidden()
                                    .tint(theme.accent)
                                    .accessibilityLabel("Santa Tracker")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.statStroke, lineWidth: 1)
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SectionEyebrow(title: "Weather Maps · 48h Global")
                            Spacer()
                            if weatherMapLayer != .none {
                                Text(weatherMapLayer.shortLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }

                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8)
                            ],
                            spacing: 8
                        ) {
                            ForEach(WeatherMapLayer.allCases) { layer in
                                let selected = weatherMapLayer == layer
                                Button {
                                    weatherMapLayer = layer
                                } label: {
                                    Text(layer.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? theme.text : theme.muted)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 10)
                                        .background(
                                            selected ? theme.glassStrong : theme.stat,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(selected ? theme.cardStroke : theme.statStroke, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if weatherMapLayer != .none {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Weather Map Opacity")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.muted)
                                    Spacer()
                                    Text("\(Int((weatherMapOpacity * 100).rounded()))%")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(theme.text)
                                }
                                Slider(value: $weatherMapOpacity, in: 0.25...1.0, step: 0.05)
                                    .tint(theme.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.statStroke, lineWidth: 1)
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Live NOAA Radar")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Show NOAA Radar")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text(mosaic == nil ? "Outside NOAA coverage" : "US, Alaska, Hawaii, Caribbean & Guam")
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $radarEnabled)
                                .labelsHidden()
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )

                        if radarEnabled {
                            ForEach(NOAARadarProduct.allCases) { product in
                                let available = mosaic.map { product.isAvailable(for: $0) } ?? false
                                let isSelected = effectiveProduct == product
                                Button {
                                    guard available else { return }
                                    selectedProduct = product
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(product.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(available ? theme.text : theme.faint)
                                            if !available {
                                                Text("CONUS only")
                                                    .font(.caption2)
                                                    .foregroundStyle(theme.faint)
                                            }
                                        }
                                        Spacer()
                                        Circle()
                                            .fill(isSelected ? theme.accent : Color.clear)
                                            .frame(width: 10, height: 10)
                                            .overlay(
                                                Circle().stroke(
                                                    isSelected ? theme.accent : theme.cardStroke,
                                                    lineWidth: 1.5
                                                )
                                            )
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        isSelected ? theme.glassStrong : theme.stat,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(isSelected ? theme.cardStroke : theme.statStroke, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!available)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SectionEyebrow(title: "Satellite Clouds")
                            Spacer()
                            if satelliteLayer != .off {
                                Text(satelliteLayer.shortLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(SatelliteCloudLayer.allCases) { layer in
                                let selected = satelliteLayer == layer
                                Button {
                                    satelliteLayer = layer
                                } label: {
                                    VStack(spacing: 2) {
                                        Text(layer.rawValue)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(selected ? theme.text : theme.muted)
                                        Text(layer.subtitle)
                                            .font(.system(size: 10))
                                            .foregroundStyle(theme.faint)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected ? theme.glassStrong : theme.stat,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(selected ? theme.cardStroke : theme.statStroke, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if satelliteLayer != .off {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Satellite Opacity")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.muted)
                                    Spacer()
                                    Text("\(Int((satelliteOpacity * 100).rounded()))%")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(theme.text)
                                }
                                Slider(value: $satelliteOpacity, in: 0.20...1.0, step: 0.05)
                                    .tint(theme.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.statStroke, lineWidth: 1)
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SectionEyebrow(title: "Wind Streamlines")
                            Spacer()
                            if windEnabled {
                                Text("Active")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Animated Wind Flow")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text("10m surface wind · mph")
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $windEnabled)
                                .labelsHidden()
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )

                        if windEnabled {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Wind Opacity")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(theme.muted)
                                    Spacer()
                                    Text("\(Int((windOpacity * 100).rounded()))%")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(theme.text)
                                }
                                Slider(value: $windOpacity, in: 0.25...1.0, step: 0.05)
                                    .tint(theme.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.statStroke, lineWidth: 1)
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Pressure Isobars")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Isobars & H/L Centers")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text("4 hPa sea-level pressure contours")
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $isobarsEnabled)
                                .labelsHidden()
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Tropical & Hurricanes")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("NHC Tracks, Cones & Outlooks")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text(tropicalBundle.statusSummary)
                                    .font(.caption)
                                    .foregroundStyle(tropicalBundle.activeSystemCount > 0 ? theme.gold : theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $tropicalEnabled)
                                .labelsHidden()
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Weather Alerts")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("NWS Alert Polygons")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.text)
                                Text(alertsSummaryLine)
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $alertsEnabled)
                                .labelsHidden()
                                .tint(theme.accent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Map Style")
                        HStack(spacing: 8) {
                            ForEach(RadarMapStyle.allCases) { style in
                                let selected = mapStyle == style
                                Button {
                                    mapStyle = style
                                } label: {
                                    Text(style.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? theme.text : theme.muted)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            selected ? theme.glassStrong : theme.stat,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(selected ? theme.cardStroke : theme.statStroke, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SectionEyebrow(title: "Radar Opacity")
                            Spacer()
                            Text("\(Int((radarOpacity * 100).rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(theme.text)
                        }
                        Slider(value: $radarOpacity, in: 0.30...1.0, step: 0.05)
                            .tint(theme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(theme.statStroke, lineWidth: 1)
                            )
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLayersSheet = false
                    } label: {
                        RadarVectorIcon(kind: .close, size: 13)
                            .foregroundStyle(theme.text)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("Close layers")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.background)
        .preferredColorScheme(.dark)
    }

    private var alertsListSheet: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if visibleAlerts.isEmpty {
                        Text("No active alert polygons in the current map view.")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                            .padding(16)
                    } else {
                        ForEach(visibleAlerts) { alert in
                            NavigationLink {
                                ScrollView {
                                    alertDetailContent(alert)
                                        .padding(16)
                                }
                                .background(theme.background.ignoresSafeArea())
                                .navigationTitle("Weather Alert")
                                .navigationBarTitleDisplayMode(.inline)
                            } label: {
                                alertSummaryRow(alert)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Active Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAlertsSheet = false
                    } label: {
                        RadarVectorIcon(kind: .close, size: 13)
                            .foregroundStyle(theme.text)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("Close alerts")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.background)
        .preferredColorScheme(.dark)
    }

    private func alertSummaryRow(_ alert: NWSRadarAlert) -> some View {
        let rgb = alert.category.rgb
        let tint = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(tint)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(alert.event)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.text)
                    Spacer()
                    Text(alert.severity)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                }
                if let expires = alert.expiresClock {
                    Text("Until \(expires)")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                }
                if let area = alert.areaDesc, !area.isEmpty {
                    Text(area)
                        .font(.caption)
                        .foregroundStyle(theme.faint)
                        .lineLimit(2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
    }

    private func alertDetailSheet(_ alert: NWSRadarAlert) -> some View {
        NavigationStack {
            ScrollView {
                alertDetailContent(alert)
                    .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Weather Alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        selectedAlert = nil
                    } label: {
                        RadarVectorIcon(kind: .close, size: 13)
                            .foregroundStyle(theme.text)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("Close alert details")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.background)
        .preferredColorScheme(.dark)
    }

    private func alertDetailContent(_ alert: NWSRadarAlert) -> some View {
        let rgb = alert.category.rgb
        let tint = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                Text(alert.severity.uppercased())
                    .font(JWFont.eyebrow)
                    .tracking(1.0)
                    .foregroundStyle(tint)
                if let urgency = alert.urgency, !urgency.isEmpty {
                    Text("· \(urgency)")
                        .font(JWFont.eyebrow)
                        .foregroundStyle(theme.muted)
                }
            }

            Text(alert.event)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text)

            VStack(alignment: .leading, spacing: 6) {
                if let effective = alert.effectiveClock {
                    HStack {
                        Text("Effective")
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text(effective)
                            .foregroundStyle(theme.text)
                    }
                    .font(.caption)
                }
                if let expires = alert.expiresClock {
                    HStack {
                        Text("Expires")
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text(expires)
                            .foregroundStyle(theme.text)
                    }
                    .font(.caption)
                }
            }
            .padding(12)
            .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(theme.statStroke, lineWidth: 1)
            )

            if let area = alert.areaDesc, !area.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionEyebrow(title: "Area")
                    Text(area)
                        .font(.subheadline)
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let headline = alert.headline, !headline.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionEyebrow(title: "Headline")
                    Text(headline)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let description = alert.description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionEyebrow(title: "Details")
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let instruction = alert.instruction, !instruction.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionEyebrow(title: "Preparedness")
                    Text(instruction)
                        .font(.caption)
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.statStroke, lineWidth: 1)
                )
            }
        }
    }

    private func tropicalDetailSheet(_ point: TropicalForecastPoint) -> some View {
        NavigationStack {
            ScrollView {
                TropicalDetailContent(
                    point: point,
                    theme: theme,
                    onFocusMap: {
                        focusToken += 1
                        focusTarget = RadarMapFocus(coordinate: point.coordinate, spanDelta: 7.5, token: focusToken)
                        selectedTropicalPoint = nil
                    }
                )
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Tropical Cyclone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        selectedTropicalPoint = nil
                    } label: {
                        RadarVectorIcon(kind: .close, size: 13)
                            .foregroundStyle(theme.text)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("Close storm details")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(theme.background)
        .preferredColorScheme(.dark)
    }

    private var layersButtonAccessibilityLabel: String {
        var active: [String] = []
        if weatherMapLayer != .none { active.append(weatherMapLayer.rawValue) }
        if satelliteLayer != .off { active.append(satelliteLayer.shortLabel) }
        if windEnabled { active.append("Wind") }
        if isobarsEnabled { active.append("Isobars") }
        if active.isEmpty { return "Radar layers" }
        return "Radar layers, \(active.joined(separator: " and ")) active"
    }

    private var alertsSummaryLine: String {
        if activeAlerts.isEmpty { return "No active polygon alerts" }
        let inView = visibleAlerts.count
        if inView > 0 {
            return "\(inView) in view · \(activeAlerts.count) nationwide"
        }
        return "\(activeAlerts.count) active nationwide"
    }

    private var unavailableBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Radar unavailable")
                .font(.headline)
            Text("This place is outside NOAA radar coverage.")
                .font(.subheadline)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(floatingGlassBackground(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(theme.cardStroke, lineWidth: 1)
        )
        .padding(28)
        .accessibilityIdentifier("radar-unavailable")
    }

    private func floatingGlassBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            shape.fill(.ultraThinMaterial).opacity(0.45)
            shape.fill(theme.background.opacity(0.84))
            shape.fill(theme.card.opacity(0.35))
        }
    }

    private var frameStatus: (isLive: Bool, text: String)? {
        guard noaaFrames.indices.contains(noaaIndex), let latest = noaaFrames.last else { return nil }
        let current = noaaFrames[noaaIndex]
        let formatter = Self.timeFormatter(utcOffset: model.weather?.utcOffset ?? 0)
        let localTime = formatter.string(from: current.time)
        return NOAATime.relativeLabel(for: current.time, latest: latest.time, localTime: localTime)
    }

    private static var timeFormatters: [Int: DateFormatter] = [:]

    private static func timeFormatter(utcOffset: Int) -> DateFormatter {
        if let cached = timeFormatters[utcOffset] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: utcOffset)
        formatter.dateFormat = "h:mm a"
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        timeFormatters[utcOffset] = formatter
        return formatter
    }

    private static var forecastTimeFormatters: [Int: DateFormatter] = [:]

    private static func forecastTimeFormatter(utcOffset: Int) -> DateFormatter {
        if let cached = forecastTimeFormatters[utcOffset] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: utcOffset)
        formatter.dateFormat = "EEE h:mm a"
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        forecastTimeFormatters[utcOffset] = formatter
        return formatter
    }

    private static let reflectivityStops: [(label: String, color: Color)] = [
        ("Light", Color(red: 110 / 255, green: 210 / 255, blue: 235 / 255)),
        ("Moderate", Color(red: 80 / 255, green: 200 / 255, blue: 90 / 255)),
        ("Steady", Color(red: 250 / 255, green: 214 / 255, blue: 60 / 255)),
        ("Heavy", Color(red: 245 / 255, green: 130 / 255, blue: 40 / 255)),
        ("Extreme", Color(red: 230 / 255, green: 50 / 255, blue: 55 / 255))
    ]

    private static let precipTypeStops: [(label: String, color: Color)] = [
        ("Rain", Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255)),
        ("Mix", Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)),
        ("Ice", Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)),
        ("Snow", Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
    ]

    private static let echoTopStops: [(label: String, color: Color)] = [
        ("10k", Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)),
        ("20k", Color(red: 74 / 255, green: 222 / 255, blue: 128 / 255)),
        ("30k", Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255)),
        ("40k", Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)),
        ("50k+", Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255))
    ]

    private struct SantaTaskKey: Equatable {
        let active: Bool
        let enabled: Bool
        let retry: Int
    }

    private func setSantaEnabled(_ enabled: Bool) {
        guard santaEnabled != enabled else { return }
        santaEnabled = enabled
        if enabled {
            distancePin = nil
            santaFocusToken += 1
        } else {
            recenterToken += 1
        }
    }

    private func santaLoop() async {
        while isActive && !Task.isCancelled {
            let now = SantaSeason.now
            let inSeason = SantaSeason.isDemoLaunch || SantaSeason.isActive(at: now)
            if santaInSeason != inSeason { santaInSeason = inSeason }
            guard inSeason else {
                setSantaEnabled(false)
                santaFlight = nil
                try? await Task.sleep(for: .seconds(60))
                continue
            }
            var wait = 5.0
            if santaEnabled, santaFlight.map({ now >= $0.refreshAfter }) ?? true {
                santaFailed = false
                do {
                    santaFlight = try await SantaFeed.load(at: now, route: santaFlight?.route)
                } catch {
                    if Task.isCancelled { return }
                    santaFailed = true
                    wait = 30
                }
            }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private func refreshLoop() async {
        async let noaaTask: Void = refreshNOAA(resetToLatest: false)
        async let alertsTask: Void = refreshAlertsIfNeeded(force: true)
        async let tropicalTask: Void = refreshTropicalIfNeeded(force: true)
        async let goesTask: Void = refreshGOESFramesIfNeeded(force: true)
        _ = await (noaaTask, alertsTask, tropicalTask, goesTask)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            if Task.isCancelled { return }
            if isActive {
                async let noaaTask: Void = refreshNOAA(resetToLatest: false)
                async let alertsTask: Void = refreshAlertsIfNeeded(force: false)
                async let tropicalTask: Void = refreshTropicalIfNeeded(force: false)
                async let goesTask: Void = refreshGOESFramesIfNeeded(force: false)
                _ = await (noaaTask, alertsTask, tropicalTask, goesTask)
            }
        }
    }

    private func refreshGOESFramesIfNeeded(force: Bool) async {
        guard satelliteLayer == .geoColor else { return }
        let isEast = model.coordinate.longitude >= -105
        let sectorChanged = lastGOESSectorEast != isEast
        if !force, !sectorChanged, let lastGOESFetch, Date().timeIntervalSince(lastGOESFetch) < 300 {
            return
        }
        let fetched = await GIBSSatelliteCatalog.loadFrames(
            longitude: model.coordinate.longitude,
            userAgent: Secrets.nwsUserAgent
        )
        guard (model.coordinate.longitude >= -105) == isEast else { return }
        goesFrames = fetched
        lastGOESSectorEast = isEast
        lastGOESFetch = Date()
    }

    private func refreshAlertsIfNeeded(force: Bool) async {
        if !force, let lastAlertsFetch, Date().timeIntervalSince(lastAlertsFetch) < 180 {
            return
        }
        do {
            let fetched = try await NWSRadarAlertsParser.fetchActiveAlerts(userAgent: Secrets.nwsUserAgent)
            activeAlerts = fetched
            alertsRevision += 1
            lastAlertsFetch = Date()
        } catch {
            if activeAlerts.isEmpty {
                lastAlertsFetch = nil
            }
        }
    }

    private func refreshTropicalIfNeeded(force: Bool) async {
        if NOAARadarCatalog.isDemoTropicalLaunch {
            if tropicalBundle.isEmpty {
                tropicalBundle = NHCTropicalParser.demoBundle
                tropicalRevision += 1
                lastTropicalFetch = Date()
            }
            return
        }
        if !force, let lastTropicalFetch, Date().timeIntervalSince(lastTropicalFetch) < 300 {
            return
        }
        do {
            let fetched = try await NHCTropicalParser.fetchAll(userAgent: Secrets.nwsUserAgent)
            tropicalBundle = fetched
            tropicalRevision += 1
            lastTropicalFetch = Date()
        } catch {
            if tropicalBundle.isEmpty {
                lastTropicalFetch = nil
            }
        }
    }

    private func refreshNOAA(resetToLatest: Bool) async {
        guard let mosaic else { return }
        let requestedMosaic = mosaic.id
        let requestedProduct = effectiveProduct
        do {
            let loaded = try await NOAARadarCatalog.load(
                mosaic: mosaic,
                product: requestedProduct,
                userAgent: Secrets.nwsUserAgent
            )
            guard self.mosaic?.id == requestedMosaic, self.effectiveProduct == requestedProduct else { return }
            allNoaaFrames = loaded
            applyLoopWindow(resetToLatest: resetToLatest)
            noaaError = loaded.isEmpty ? "NOAA radar unavailable" : nil
        } catch {
            guard self.mosaic?.id == requestedMosaic, self.effectiveProduct == requestedProduct else { return }
            if noaaFrames.isEmpty { noaaError = "NOAA radar unavailable" }
        }
    }

    private func applyLoopWindow(resetToLatest: Bool) {
        let wasLatest = noaaFrames.isEmpty || noaaIndex >= noaaFrames.count - 1
        let previousStamp = noaaFrames.indices.contains(noaaIndex) ? noaaFrames[noaaIndex].stamp : nil
        let oldToken = settleToken
        let filtered = loopWindow.filter(allNoaaFrames)
        noaaFrames = filtered
        if resetToLatest || wasLatest {
            noaaIndex = max(filtered.count - 1, 0)
        } else if let previousStamp, let kept = filtered.firstIndex(where: { $0.stamp == previousStamp }) {
            noaaIndex = kept
        } else {
            noaaIndex = max(filtered.count - 1, 0)
        }
        if settleToken != oldToken { tilesSettled = false }
        if filtered.count < 2 { setPlaying(false) }
    }

    private func stepFrame(delta: Int) {
        guard noaaFrames.count > 1 else { return }
        setPlaying(false)
        let count = noaaFrames.count
        let next = ((noaaIndex + delta) % count + count) % count
        selectFrame(next)
    }

    private func selectFrame(_ index: Int) {
        guard noaaFrames.indices.contains(index), index != noaaIndex else { return }
        tilesSettled = false
        noaaIndex = index
    }

    private func setPlaying(_ on: Bool) {
        playTask?.cancel()
        playTask = nil
        guard on, noaaFrames.count > 1 else {
            playing = false
            return
        }
        playing = true
        playTask = Task { await runPlayback() }
    }

    private func runPlayback() async {
        while !Task.isCancelled && playing && noaaFrames.count > 1 {
            let shownAt = Date()
            while !Task.isCancelled && playing && !tilesSettled && Date().timeIntervalSince(shownAt) < 4 {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            let isLatestFrame = noaaIndex >= noaaFrames.count - 1
            let targetDuration = isLatestFrame ? RadarPlaybackSpeed.latestFrameHoldSeconds : playbackSpeed.frameDuration
            let remain = targetDuration - Date().timeIntervalSince(shownAt)
            if remain > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remain * 1_000_000_000))
            }
            guard !Task.isCancelled, playing, noaaFrames.count > 1 else { return }
            selectFrame((noaaIndex + 1) % noaaFrames.count)
            await Task.yield()
        }
    }

    private func stepForecastHour(delta: Int) {
        let count = forecastEndHour - forecastStartHour + 1
        guard count > 1 else { return }
        setForecastPlaying(false)
        let currentOffset = effectiveForecastHour - forecastStartHour
        let nextOffset = ((currentOffset + delta) % count + count) % count
        forecastHourIndex = forecastStartHour + nextOffset
    }

    private func setForecastPlaying(_ on: Bool) {
        forecastPlayTask?.cancel()
        forecastPlayTask = nil
        let count = forecastEndHour - forecastStartHour + 1
        guard on, count > 1 else {
            forecastPlaying = false
            return
        }
        forecastPlaying = true
        forecastPlayTask = Task { await runForecastPlayback() }
    }

    private func runForecastPlayback() async {
        while !Task.isCancelled && forecastPlaying {
            let count = forecastEndHour - forecastStartHour + 1
            guard count > 1 else { return }
            let duration = playbackSpeed.frameDuration
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, forecastPlaying else { return }
            let currentOffset = effectiveForecastHour - forecastStartHour
            let nextOffset = (currentOffset + 1) % count
            forecastHourIndex = forecastStartHour + nextOffset
            await Task.yield()
        }
    }
}

private struct PointInspectorCard: View {
    let calloutText: String
    let timeText: String
    let sample: PointWeatherSample?
    let theme: JWPalette
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(calloutText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text(timeText)
                        .font(.caption2)
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button(action: onDismiss) {
                    RadarVectorIcon(kind: .close, size: 11)
                        .foregroundStyle(theme.muted)
                        .frame(width: 24, height: 24)
                        .background(theme.stat, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss point inspector")
            }

            if let sample {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6),
                        GridItem(.flexible(), spacing: 6)
                    ],
                    spacing: 6
                ) {
                    inspectorTile(
                        label: "Temp",
                        value: "\(Int(sample.temperatureF.rounded()))°",
                        subvalue: "Feels \(Int(sample.apparentTemperatureF.rounded()))°"
                    )
                    inspectorTile(
                        label: "Wind",
                        value: "\(Int(sample.windSpeedMph.rounded())) \(sample.windCompass16)",
                        subvalue: "Gusts \(Int(sample.windGustsMph.rounded()))"
                    )
                    inspectorTile(
                        label: "Humidity",
                        value: "\(Int(sample.humidityPercent.rounded()))%",
                        subvalue: "Clouds \(Int(sample.cloudCoverPercent.rounded()))%"
                    )
                    inspectorTile(
                        label: "Pressure",
                        value: "\(Int(sample.pressureHpa.rounded()))",
                        subvalue: sample.precipitationInPerHour >= 0.005
                            ? String(format: "%.2f in/h", sample.precipitationInPerHour)
                            : "hPa"
                    )
                }
            } else {
                Text("Loading point weather…")
                    .font(.caption2)
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial).opacity(0.45)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.background.opacity(0.88))
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.card.opacity(0.35))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(theme.cardStroke, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func inspectorTile(label: String, value: String, subvalue: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subvalue)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.faint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
    }
}

private struct SantaHatIcon: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            context.withCGContext { SantaArt.drawHat(in: $0, size: canvasSize.width) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct SantaCard: View {
    let flight: SantaFlight?
    let failed: Bool
    let place: GeoCoordinate
    let placeName: String
    let useMetric: Bool
    let theme: JWPalette
    let timeText: (Date) -> String
    let onFind: () -> Void
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let flight {
                let closest = flight.closestStop(to: place)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    content(flight, closest: closest, now: SantaSeason.now)
                }
            } else {
                header(
                    title: failed ? "Santa is hidden by clouds" : "Looking for Santa",
                    detail: failed ? "NORAD's map did not load." : "Checking with NORAD…",
                    countdown: nil
                )
            }
            HStack(spacing: 10) {
                if flight != nil {
                    action("Find Santa", perform: onFind)
                } else if failed {
                    action("Try Again", perform: onRetry)
                }
                Spacer(minLength: 0)
                Text("NORAD Tracks Santa")
                    .font(.caption2)
                    .foregroundStyle(theme.faint)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial).opacity(0.45)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.background.opacity(0.88))
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.card.opacity(0.35))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(theme.cardStroke, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func content(_ flight: SantaFlight, closest: SantaStop?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch flight.phase(at: now) {
            case .waiting:
                header(
                    title: "Santa is loading the sleigh",
                    detail: "Takeoff from the North Pole at \(timeText(flight.route.takeoff))",
                    countdown: Self.countdown(to: flight.route.takeoff, from: now)
                )
            case .flying:
                header(
                    title: "Next stop: \(flight.nextStop(at: now)?.shortName ?? "North Pole")",
                    detail: flyingDetail(flight, closest: closest, now: now),
                    countdown: flight.nextStop(at: now).map { Self.countdown(to: $0.arrival, from: now) }
                )
            case .home:
                header(
                    title: "Santa is back at the North Pole",
                    detail: "Every gift is delivered. Merry Christmas!",
                    countdown: nil
                )
            }

            HStack(spacing: 6) {
                if let closest {
                    tile(
                        "Near you at \(timeText(closest.arrival))",
                        closest.arrival > now ? Self.countdown(to: closest.arrival, from: now) : "Visited",
                        closest.shortName
                    )
                }
                distanceTile(flight.position(at: now))
                tile("Gifts", Self.giftText(flight.giftsDelivered(at: now)), "delivered")
            }
        }
    }

    private func flyingDetail(_ flight: SantaFlight, closest: SantaStop?, now: Date) -> String {
        if let closest {
            let wait = closest.arrival.timeIntervalSince(now)
            if wait > 0, wait < 30 * 60 { return "Santa is close. Time for bed!" }
            if wait <= 0, wait > -10 * 60 { return "Santa just visited \(closest.shortName)!" }
        }
        return "Last seen in \(flight.lastStop(at: now)?.name ?? "North Pole")"
    }

    private func distanceTile(_ position: GeoCoordinate?) -> some View {
        guard let position else { return tile("Distance", "--", "from \(placeName)") }
        let km = RadarGeoMath.distanceKilometers(from: place, to: position)
        let value = Int((useMetric ? km : km * RadarGeoMath.kmToMiles).rounded())
        let bearing = RadarGeoMath.compassBearing16(
            degrees: RadarGeoMath.initialBearingDegrees(from: place, to: position)
        )
        return tile("Distance", "\(value.formatted()) \(useMetric ? "km" : "mi")", "\(bearing) of \(placeName)")
    }

    private func header(title: String, detail: String, countdown: String?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            SantaHatIcon(size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            if let countdown {
                Text(countdown)
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.gold)
                    .fixedSize()
            }
            Button(action: onClose) {
                Text(verbatim: "×")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .frame(width: 26, height: 26)
                    .background(theme.stat, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Santa")
        }
    }

    private func tile(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.muted)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.text)
            Text(detail)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.faint)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(theme.glassStrong, in: Capsule())
                .overlay(Capsule().stroke(theme.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    static func countdown(to date: Date, from now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        if seconds >= 3_600 { return "\(seconds / 3_600)h \(seconds % 3_600 / 60)m" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func giftText(_ count: Double) -> String {
        count >= 1_000_000_000
            ? String(format: "%.3f billion", count / 1_000_000_000)
            : Int(count).formatted()
    }
}

struct RadarDistancePin: Equatable {
    let coordinate: GeoCoordinate
    let calloutText: String
}

struct RadarMapFocus: Equatable {
    let coordinate: GeoCoordinate
    let spanDelta: Double
    let token: Int
}

private struct TropicalDetailContent: View {
    let point: TropicalForecastPoint
    let theme: JWPalette
    var onFocusMap: (() -> Void)?

    var body: some View {
        let rgb = point.category.rgb
        let tint = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                Text(point.category.fullTitle.uppercased())
                    .font(JWFont.eyebrow)
                    .tracking(1.0)
                    .foregroundStyle(tint)
                Spacer()
                Text(point.leadTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.glassStrong, in: Capsule())
            }

            Text(point.formattedStormName)
                .font(.title2.weight(.semibold))
                .foregroundStyle(theme.text)

            if let timeLabel = point.timeLabel12h {
                Text(timeLabel)
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metricTile(
                    label: "Max Winds",
                    value: point.maxWindMph.map { "\($0) mph" } ?? "—"
                )
                metricTile(
                    label: "Gusts",
                    value: point.gustMph.map { "\($0) mph" } ?? "—"
                )
                metricTile(
                    label: "Pressure",
                    value: point.mslpMb.map { "\(Int($0.rounded())) mb" } ?? "—"
                )
                metricTile(
                    label: "Motion",
                    value: point.motionSummary ?? "—"
                )
            }

            if point.basin != nil || point.advisoryNumber != nil {
                HStack {
                    if let basin = point.basin {
                        Text("Basin: \(basin)")
                            .foregroundStyle(theme.muted)
                    }
                    Spacer()
                    if let advisory = point.advisoryNumber {
                        Text("Advisory \(advisory)")
                            .foregroundStyle(theme.muted)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.statStroke, lineWidth: 1)
                )
            }

            if let onFocusMap {
                Button(action: onFocusMap) {
                    HStack(spacing: 6) {
                        RadarVectorIcon(kind: .recenter, size: 14)
                        Text("Center on Map")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(theme.text)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(theme.glassStrong, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(theme.cardStroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func metricTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(theme.muted)
            Text(value)
                .font(.headline.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
    }
}

private struct TropicalSummarySheet: View {
    let bundle: TropicalWeatherBundle
    let theme: JWPalette
    let onFocusCoordinate: (GeoCoordinate, Double) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Active Systems")
                        let storms = bundle.activeStormSummaries
                        let outlooks = bundle.sevenDayOutlookItems

                        if storms.isEmpty && outlooks.isEmpty {
                            Text("No active tropical storms or 7-day development outlooks.")
                                .font(.subheadline)
                                .foregroundStyle(theme.muted)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(theme.statStroke, lineWidth: 1)
                                )
                        } else {
                            ForEach(storms) { storm in
                                NavigationLink {
                                    ScrollView {
                                        TropicalDetailContent(
                                            point: storm,
                                            theme: theme,
                                            onFocusMap: {
                                                onFocusCoordinate(storm.coordinate, 7.5)
                                            }
                                        )
                                        .padding(16)
                                    }
                                    .background(theme.background.ignoresSafeArea())
                                    .navigationTitle(storm.formattedStormName)
                                    .navigationBarTitleDisplayMode(.inline)
                                } label: {
                                    stormRow(storm)
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(outlooks) { outlook in
                                Button {
                                    onFocusCoordinate(outlook.centroid, 8.0)
                                } label: {
                                    outlookRow(outlook)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionEyebrow(title: "Map Key")
                        VStack(spacing: 10) {
                            mapKeyRow(kind: .forecastConeAndTrack, title: "Forecast track & cone")
                            mapKeyRow(kind: .pastTrack, title: "Past track")
                            mapKeyRow(kind: .windField, title: "Wind field (34 / 50 / 64 kt)")
                            mapKeyRow(kind: .watchWarning, title: "Hurricane & Tropical Storm watches/warnings")
                            mapKeyRow(kind: .sevenDayOutlook, title: "7-day development outlook")
                        }
                        .padding(12)
                        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.statStroke, lineWidth: 1)
                        )
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Tropical Systems")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onDismiss) {
                        RadarVectorIcon(kind: .close, size: 13)
                            .foregroundStyle(theme.text)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("Close tropical systems")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.background)
        .preferredColorScheme(.dark)
    }

    private func stormRow(_ storm: TropicalForecastPoint) -> some View {
        let rgb = storm.category.rgb
        let tint = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        let windText = storm.maxWindMph.map { "\($0) mph" }
        let summaryParts = [windText, storm.motionSummary].compactMap { $0 }

        return HStack(spacing: 10) {
            Circle()
                .fill(tint)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(storm.mapBadgeLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.text)
                if !summaryParts.isEmpty {
                    Text(summaryParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                }
            }
            Spacer(minLength: 8)
            RadarVectorIcon(kind: .chevronRight, size: 12)
                .foregroundStyle(theme.faint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
    }

    private func outlookRow(_ outlook: TropicalSevenDayOutlookItem) -> some View {
        let rgb = outlook.accentRGB
        let tint = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        return HStack(spacing: 10) {
            Circle()
                .fill(tint)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(outlook.mapBadgeLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.text)
                Text("\(outlook.risk) chance · \(outlook.basinTitle)")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            Spacer(minLength: 8)
            Text("Focus")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(theme.chip, in: Capsule())
                .overlay(Capsule().stroke(theme.chipStroke, lineWidth: 1))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.stat, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.statStroke, lineWidth: 1)
        )
    }

    private func mapKeyRow(kind: TropicalMapKeySwatch.Kind, title: String) -> some View {
        HStack(spacing: 12) {
            TropicalMapKeySwatch(kind: kind)
                .frame(width: 36, height: 20)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private struct TropicalMapKeySwatch: View {
    enum Kind {
        case forecastConeAndTrack
        case pastTrack
        case windField
        case watchWarning
        case sevenDayOutlook
    }

    let kind: Kind

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height

            switch kind {
            case .forecastConeAndTrack:
                var cone = Path()
                cone.move(to: CGPoint(x: 4, y: h * 0.50))
                cone.addLine(to: CGPoint(x: w - 3, y: 2))
                cone.addLine(to: CGPoint(x: w - 3, y: h - 2))
                cone.closeSubpath()
                context.fill(cone, with: .color(Color.white.opacity(0.18)))
                context.stroke(
                    cone,
                    with: .color(Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255).opacity(0.9)),
                    style: StrokeStyle(lineWidth: 1.25, lineJoin: .round)
                )
                var track = Path()
                track.move(to: CGPoint(x: 4, y: h * 0.50))
                track.addLine(to: CGPoint(x: w - 5, y: h * 0.50))
                context.stroke(track, with: .color(.white), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                let dot = CGRect(x: 2, y: h * 0.50 - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dot), with: .color(.white))

            case .pastTrack:
                var past = Path()
                past.move(to: CGPoint(x: 3, y: h * 0.65))
                past.addQuadCurve(
                    to: CGPoint(x: w - 3, y: h * 0.35),
                    control: CGPoint(x: w * 0.50, y: h * 0.58)
                )
                context.stroke(
                    past,
                    with: .color(Color(red: 203 / 255, green: 213 / 255, blue: 225 / 255).opacity(0.9)),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round, dash: [4, 3.5])
                )

            case .windField:
                let center = CGPoint(x: w * 0.50, y: h * 0.50)
                let radii: [(CGFloat, Color)] = [
                    (8.5, Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)),
                    (5.8, Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)),
                    (3.2, Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255))
                ]
                for (r, color) in radii {
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.18)))
                    context.stroke(Path(ellipseIn: rect), with: .color(color.opacity(0.95)), lineWidth: 1.2)
                }

            case .watchWarning:
                let colors: [(CGFloat, Color)] = [
                    (h * 0.25, Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)),
                    (h * 0.52, Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)),
                    (h * 0.79, Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255))
                ]
                for (y, color) in colors {
                    var seg = Path()
                    seg.move(to: CGPoint(x: 4, y: y))
                    seg.addLine(to: CGPoint(x: w - 4, y: y))
                    context.stroke(seg, with: .color(color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                }

            case .sevenDayOutlook:
                let box = CGRect(x: 4, y: 2.5, width: w - 8, height: h - 5)
                let rounded = Path(roundedRect: box, cornerRadius: 4)
                let orange = Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255)
                context.fill(rounded, with: .color(orange.opacity(0.20)))
                context.stroke(
                    rounded,
                    with: .color(orange.opacity(0.95)),
                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 2.5])
                )
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RadarVectorIcon: View {
    enum Kind {
        case play
        case pause
        case stepBack
        case stepForward
        case layers
        case recenter
        case alerts
        case close
        case chevronRight
    }

    let kind: Kind
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let stroke = StrokeStyle(lineWidth: max(1.5, w * 0.105), lineCap: .round, lineJoin: .round)

            switch kind {
            case .play:
                var path = Path()
                path.move(to: CGPoint(x: w * 0.24, y: h * 0.14))
                path.addLine(to: CGPoint(x: w * 0.86, y: h * 0.50))
                path.addLine(to: CGPoint(x: w * 0.24, y: h * 0.86))
                path.closeSubpath()
                context.fill(path, with: .foreground)

            case .pause:
                let barW = w * 0.24
                let left = CGRect(x: w * 0.20, y: h * 0.16, width: barW, height: h * 0.68)
                let right = CGRect(x: w * 0.56, y: h * 0.16, width: barW, height: h * 0.68)
                context.fill(Path(roundedRect: left, cornerRadius: 2), with: .foreground)
                context.fill(Path(roundedRect: right, cornerRadius: 2), with: .foreground)

            case .stepBack:
                let bar = CGRect(x: w * 0.16, y: h * 0.20, width: w * 0.14, height: h * 0.60)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .foreground)
                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.82, y: h * 0.20))
                tri.addLine(to: CGPoint(x: w * 0.36, y: h * 0.50))
                tri.addLine(to: CGPoint(x: w * 0.82, y: h * 0.80))
                tri.closeSubpath()
                context.fill(tri, with: .foreground)

            case .stepForward:
                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.18, y: h * 0.20))
                tri.addLine(to: CGPoint(x: w * 0.64, y: h * 0.50))
                tri.addLine(to: CGPoint(x: w * 0.18, y: h * 0.80))
                tri.closeSubpath()
                context.fill(tri, with: .foreground)
                let bar = CGRect(x: w * 0.70, y: h * 0.20, width: w * 0.14, height: h * 0.60)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .foreground)

            case .layers:
                var top = Path()
                top.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                top.addLine(to: CGPoint(x: w * 0.88, y: h * 0.34))
                top.addLine(to: CGPoint(x: w * 0.50, y: h * 0.54))
                top.addLine(to: CGPoint(x: w * 0.12, y: h * 0.34))
                top.closeSubpath()
                context.stroke(top, with: .foreground, style: stroke)

                var mid = Path()
                mid.move(to: CGPoint(x: w * 0.14, y: h * 0.52))
                mid.addLine(to: CGPoint(x: w * 0.50, y: h * 0.70))
                mid.addLine(to: CGPoint(x: w * 0.86, y: h * 0.52))
                context.stroke(mid, with: .foreground, style: stroke)

                var low = Path()
                low.move(to: CGPoint(x: w * 0.14, y: h * 0.70))
                low.addLine(to: CGPoint(x: w * 0.50, y: h * 0.88))
                low.addLine(to: CGPoint(x: w * 0.86, y: h * 0.70))
                context.stroke(low, with: .foreground, style: stroke)

            case .recenter:
                let ring = CGRect(x: w * 0.22, y: h * 0.22, width: w * 0.56, height: h * 0.56)
                context.stroke(Path(ellipseIn: ring), with: .foreground, style: stroke)
                let centerDot = CGRect(x: w * 0.42, y: h * 0.42, width: w * 0.16, height: h * 0.16)
                context.fill(Path(ellipseIn: centerDot), with: .foreground)
                var ticks = Path()
                ticks.move(to: CGPoint(x: w * 0.50, y: h * 0.08))
                ticks.addLine(to: CGPoint(x: w * 0.50, y: h * 0.22))
                ticks.move(to: CGPoint(x: w * 0.50, y: h * 0.78))
                ticks.addLine(to: CGPoint(x: w * 0.50, y: h * 0.92))
                ticks.move(to: CGPoint(x: h * 0.08, y: h * 0.50))
                ticks.addLine(to: CGPoint(x: h * 0.22, y: h * 0.50))
                ticks.move(to: CGPoint(x: h * 0.78, y: h * 0.50))
                ticks.addLine(to: CGPoint(x: h * 0.92, y: h * 0.50))
                context.stroke(ticks, with: .foreground, style: stroke)

            case .alerts:
                var tri = Path()
                tri.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                tri.addLine(to: CGPoint(x: w * 0.88, y: h * 0.84))
                tri.addLine(to: CGPoint(x: w * 0.12, y: h * 0.84))
                tri.closeSubpath()
                context.stroke(tri, with: .foreground, style: stroke)
                var stem = Path()
                stem.move(to: CGPoint(x: w * 0.50, y: h * 0.40))
                stem.addLine(to: CGPoint(x: w * 0.50, y: h * 0.60))
                context.stroke(stem, with: .foreground, style: stroke)
                let dot = CGRect(x: w * 0.44, y: h * 0.69, width: w * 0.12, height: h * 0.12)
                context.fill(Path(ellipseIn: dot), with: .foreground)

            case .close:
                var cross = Path()
                cross.move(to: CGPoint(x: w * 0.20, y: h * 0.20))
                cross.addLine(to: CGPoint(x: w * 0.80, y: h * 0.80))
                cross.move(to: CGPoint(x: w * 0.80, y: h * 0.20))
                cross.addLine(to: CGPoint(x: w * 0.20, y: h * 0.80))
                context.stroke(cross, with: .foreground, style: stroke)

            case .chevronRight:
                var chevron = Path()
                chevron.move(to: CGPoint(x: w * 0.34, y: h * 0.18))
                chevron.addLine(to: CGPoint(x: w * 0.68, y: h * 0.50))
                chevron.addLine(to: CGPoint(x: w * 0.34, y: h * 0.82))
                context.stroke(chevron, with: .foreground, style: stroke)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct RadarMapView: UIViewRepresentable {
    enum Layer: Equatable {
        case empty
        case noaa(
            mosaicID: String,
            product: NOAARadarProduct,
            stamp: String,
            allStamps: [String],
            token: String
        )
    }

    let coordinate: CLLocationCoordinate2D
    let title: String
    let layer: Layer
    let mapStyle: RadarMapStyle
    let radarOpacity: Double
    let weatherMapLayer: WeatherMapLayer
    let weatherMapOpacity: Double
    let isobarsEnabled: Bool
    let forecastHourIndex: Int
    let needsForecastGrid: Bool
    let inspectorFetchToken: Int
    let inspectorCoordinate: GeoCoordinate?
    let satelliteLayer: SatelliteCloudLayer
    let satelliteOpacity: Double
    let satelliteStamp: String
    let satelliteDate: Date?
    let is3DPitchEnabled: Bool
    let windEnabled: Bool
    let windOpacity: Double
    let windTopSafeInset: CGFloat
    let isActive: Bool
    let tropicalBundle: TropicalWeatherBundle
    let tropicalRevision: Int
    let demoTargetBounds: RadarBounds?
    let focusTarget: RadarMapFocus?
    let alerts: [NWSRadarAlert]
    let alertsRevision: Int
    let recenterToken: Int
    let distancePin: RadarDistancePin?
    let santaFlight: SantaFlight?
    let santaFocusToken: Int
    let onTilesSettled: (String) -> Void
    let onWeatherGridUpdated: (WeatherForecastGrid?) -> Void
    let onRegionChange: (RadarBounds) -> Void
    let onTapCoordinate: (GeoCoordinate) -> Void
    let onLongPressCoordinate: (GeoCoordinate) -> Void
    let onDismissDistancePin: () -> Void
    let onSelectTropicalPoint: (TropicalForecastPoint) -> Void
    let onSelectTropicalOutlook: () -> Void

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.noaa.satelliteOverlayProvider = coordinator.satellite
        coordinator.noaa.onSettled = { [weak coordinator] token in
            coordinator?.onTilesSettled?(token)
        }
        coordinator.weatherController.onGridUpdated = { [weak coordinator] grid in
            coordinator?.onWeatherGridUpdated?(grid)
        }
        return coordinator
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        applyMapStyle(mapStyle, to: map)
        context.coordinator.lastMapStyle = mapStyle

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.45
        longPress.delegate = context.coordinator
        map.addGestureRecognizer(longPress)

        let windView = context.coordinator.windOverlayView
        windView.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(windView)
        NSLayoutConstraint.activate([
            windView.topAnchor.constraint(equalTo: map.topAnchor),
            windView.bottomAnchor.constraint(equalTo: map.bottomAnchor),
            windView.leadingAnchor.constraint(equalTo: map.leadingAnchor),
            windView.trailingAnchor.constraint(equalTo: map.trailingAnchor)
        ])

        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onTilesSettled = onTilesSettled
        coordinator.onWeatherGridUpdated = onWeatherGridUpdated
        coordinator.onRegionChange = onRegionChange
        coordinator.onTapCoordinate = onTapCoordinate
        coordinator.onLongPressCoordinate = onLongPressCoordinate
        coordinator.onDismissDistancePin = onDismissDistancePin
        coordinator.onSelectTropicalPoint = onSelectTropicalPoint
        coordinator.onSelectTropicalOutlook = onSelectTropicalOutlook

        if coordinator.lastMapStyle != mapStyle {
            applyMapStyle(mapStyle, to: map)
            coordinator.lastMapStyle = mapStyle
        }

        let moved = coordinator.lastCoordinate.map { previous in
            abs(previous.latitude - coordinate.latitude) > 0.00001
                || abs(previous.longitude - coordinate.longitude) > 0.00001
        } ?? true

        if let demoTargetBounds, !coordinator.didFrameDemo {
            coordinator.didFrameDemo = true
            let center = CLLocationCoordinate2D(
                latitude: (demoTargetBounds.minLat + demoTargetBounds.maxLat) / 2,
                longitude: (demoTargetBounds.minLon + demoTargetBounds.maxLon) / 2
            )
            let span = MKCoordinateSpan(
                latitudeDelta: max(4.0, (demoTargetBounds.maxLat - demoTargetBounds.minLat) * 1.35),
                longitudeDelta: max(4.0, (demoTargetBounds.maxLon - demoTargetBounds.minLon) * 1.35)
            )
            map.setRegion(MKCoordinateRegion(center: center, span: span), animated: false)
            coordinator.lastCoordinate = coordinate
            coordinator.lastRecenterToken = recenterToken
            coordinator.notifyRegion(map)
        } else if moved {
            let initialSpan: CLLocationDegrees = NOAARadarCatalog.isDemoCloudsLaunch ? 4.8 : 1.2
            map.setRegion(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: initialSpan, longitudeDelta: initialSpan)
                ),
                animated: false
            )
            coordinator.lastCoordinate = coordinate
            coordinator.lastRecenterToken = recenterToken
            coordinator.notifyRegion(map)
        } else if coordinator.lastRecenterToken != recenterToken {
            coordinator.lastRecenterToken = recenterToken
            map.setRegion(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 1.2, longitudeDelta: 1.2)
                ),
                animated: true
            )
        }

        if coordinator.lastPitchEnabled != is3DPitchEnabled {
            let wasInitial = coordinator.lastPitchEnabled == nil
            coordinator.lastPitchEnabled = is3DPitchEnabled
            if !wasInitial || is3DPitchEnabled {
                let targetCenter = moved ? coordinate : map.centerCoordinate
                let spanDelta = moved ? (NOAARadarCatalog.isDemoCloudsLaunch ? 4.8 : 1.2) : map.region.span.latitudeDelta
                if map.bounds.width > 10 && map.bounds.height > 10 {
                    RadarMapView.applyPitch(is3DPitchEnabled, center: targetCenter, spanDelta: spanDelta, animated: !wasInitial, to: map)
                } else {
                    coordinator.pendingPitch = (is3DPitchEnabled, targetCenter, spanDelta)
                }
            }
        }

        if let focusTarget, coordinator.lastFocusToken != focusTarget.token {
            coordinator.lastFocusToken = focusTarget.token
            map.setRegion(
                MKCoordinateRegion(
                    center: CLLocationCoordinate2D(
                        latitude: focusTarget.coordinate.latitude,
                        longitude: focusTarget.coordinate.longitude
                    ),
                    span: MKCoordinateSpan(
                        latitudeDelta: focusTarget.spanDelta,
                        longitudeDelta: focusTarget.spanDelta
                    )
                ),
                animated: true
            )
        }

        if moved || coordinator.lastTitle != title {
            let existing = map.annotations.filter { $0 is RadarPlaceAnnotation }
            map.removeAnnotations(existing)
            let pin = RadarPlaceAnnotation()
            pin.coordinate = coordinate
            pin.title = title
            map.addAnnotation(pin)
            coordinator.lastTitle = title
        }

        if coordinator.lastDistancePin != distancePin {
            let existing = map.annotations.filter { $0 is RadarDistanceAnnotation }
            map.removeAnnotations(existing)
            if let distancePin {
                let pin = RadarDistanceAnnotation()
                pin.coordinate = CLLocationCoordinate2D(
                    latitude: distancePin.coordinate.latitude,
                    longitude: distancePin.coordinate.longitude
                )
                pin.calloutText = distancePin.calloutText
                map.addAnnotation(pin)
            }
            coordinator.lastDistancePin = distancePin
        }

        coordinator.satellite.sync(
            mode: satelliteLayer,
            opacity: satelliteOpacity,
            latitude: map.centerCoordinate.latitude,
            longitude: map.centerCoordinate.longitude,
            timeStamp: satelliteStamp,
            frameDate: satelliteDate,
            radarOverlay: coordinator.noaa.overlay,
            on: map
        )

        coordinator.weatherController.sync(
            needsGrid: needsForecastGrid,
            active: isActive,
            layer: weatherMapLayer,
            hourIndex: forecastHourIndex,
            opacity: weatherMapOpacity,
            map: map
        )
        coordinator.weatherMapOpacity = weatherMapOpacity

        if coordinator.lastInspectorFetchToken != inspectorFetchToken {
            coordinator.lastInspectorFetchToken = inspectorFetchToken
            if let inspectorCoordinate {
                coordinator.weatherController.fetchForInspector(around: inspectorCoordinate, map: map)
            }
        }

        coordinator.isobarController.sync(
            enabled: isobarsEnabled,
            active: isActive,
            grid: coordinator.weatherController.grid,
            hourIndex: forecastHourIndex,
            on: map
        )

        let externalWindField = coordinator.weatherController.grid?.windField(forHour: forecastHourIndex)
        coordinator.windOverlayView.topSafeInset = windTopSafeInset
        coordinator.windController.sync(
            enabled: windEnabled,
            active: isActive,
            opacity: windOpacity,
            externalWindField: externalWindField,
            suppressStandaloneFetch: coordinator.weatherController.isFetching,
            map: map,
            overlayView: coordinator.windOverlayView
        )

        let alertsKey = alerts.isEmpty ? -1 : alertsRevision
        if coordinator.lastAlertsKey != alertsKey {
            coordinator.syncAlertOverlays(alerts, on: map)
            coordinator.lastAlertsKey = alertsKey
        }

        let tropicalKey = tropicalBundle.isEmpty ? -1 : tropicalRevision
        if coordinator.lastTropicalKey != tropicalKey {
            coordinator.syncTropical(tropicalBundle, on: map)
            coordinator.lastTropicalKey = tropicalKey
        }

        coordinator.santa.sync(flight: santaFlight, active: isActive, focusToken: santaFocusToken, on: map)

        if abs(coordinator.radarOpacity - radarOpacity) > 0.001 {
            coordinator.radarOpacity = radarOpacity
            coordinator.noaa.applyOpacity(radarOpacity, on: map)
        }

        if abs(coordinator.satelliteOpacity - satelliteOpacity) > 0.001 {
            coordinator.satelliteOpacity = satelliteOpacity
            coordinator.satellite.applyOpacity(satelliteOpacity, on: map)
        }

        switch layer {
        case .empty:
            coordinator.noaa.deactivate(on: map)
        case .noaa(let mosaicID, let product, let stamp, let allStamps, let token):
            if let mosaic = NOAAMosaic.mosaic(id: mosaicID) {
                coordinator.noaa.activate(
                    mosaic: mosaic,
                    product: product,
                    stamp: stamp,
                    allStamps: allStamps,
                    token: token,
                    opacity: radarOpacity,
                    map: map
                )
            } else {
                coordinator.noaa.deactivate(on: map)
            }
        }
    }

    static func applyPitch(
        _ enabled: Bool,
        center: CLLocationCoordinate2D,
        spanDelta: CLLocationDegrees,
        animated: Bool,
        to map: MKMapView
    ) {
        let distance = enabled
            ? max(25_000, min(680_000, max(spanDelta, 0.2) * 140_000))
            : max(25_000, min(6_000_000, max(spanDelta, 0.2) * 220_000))
        let camera = MKMapCamera(
            lookingAtCenter: center,
            fromDistance: distance,
            pitch: enabled ? 58 : 0,
            heading: map.camera.heading
        )
        map.setCamera(camera, animated: animated)
    }

    private func applyMapStyle(_ style: RadarMapStyle, to map: MKMapView) {
        switch style {
        case .dark:
            map.overrideUserInterfaceStyle = .dark
            let config = MKStandardMapConfiguration(emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = config
        case .hybrid:
            map.overrideUserInterfaceStyle = .dark
            let config = MKHybridMapConfiguration()
            config.elevationStyle = .realistic
            config.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = config
        case .satellite:
            map.overrideUserInterfaceStyle = .dark
            let config = MKImageryMapConfiguration()
            config.elevationStyle = .realistic
            map.preferredConfiguration = config
        case .standard:
            map.overrideUserInterfaceStyle = .light
            let config = MKStandardMapConfiguration(emphasisStyle: .default)
            config.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = config
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        let noaa = NOAARadarLayer()
        let satellite = SatelliteTileLayer()
        let weatherController = WeatherForecastGridController()
        let isobarController = IsobarOverlayController()
        let windOverlayView = WindStreamlineOverlayView()
        let windController = WindStreamlineController()
        let santa = SantaMapController()
        var onTilesSettled: ((String) -> Void)?
        var onWeatherGridUpdated: ((WeatherForecastGrid?) -> Void)?
        var onRegionChange: ((RadarBounds) -> Void)?
        var onTapCoordinate: ((GeoCoordinate) -> Void)?
        var onLongPressCoordinate: ((GeoCoordinate) -> Void)?
        var onDismissDistancePin: (() -> Void)?
        var onSelectTropicalPoint: ((TropicalForecastPoint) -> Void)?
        var onSelectTropicalOutlook: (() -> Void)?

        var lastCoordinate: CLLocationCoordinate2D?
        var lastTitle: String?
        var lastMapStyle: RadarMapStyle?
        var lastPitchEnabled: Bool?
        var pendingPitch: (enabled: Bool, center: CLLocationCoordinate2D, spanDelta: CLLocationDegrees)?
        var lastRecenterToken = 0
        var lastFocusToken = 0
        var lastInspectorFetchToken = 0
        var lastDistancePin: RadarDistancePin?
        var lastAlertsKey = -2
        var lastTropicalKey = -2
        var lastDragPrefetchTime: CFTimeInterval = 0
        var didFrameDemo = false
        var radarOpacity: Double = 0.85
        var weatherMapOpacity: Double = 0.50
        var satelliteOpacity: Double = 0.50

        private var alertOverlays: [MKPolygon] = []
        private var alertCategories: [ObjectIdentifier: RadarAlertCategory] = [:]
        private var tropicalOverlays: [MKOverlay] = []
        private var tropicalStyles: [ObjectIdentifier: TropicalOverlayStyle] = [:]

        func syncAlertOverlays(_ alerts: [NWSRadarAlert], on map: MKMapView) {
            if !alertOverlays.isEmpty {
                map.removeOverlays(alertOverlays)
                alertOverlays.removeAll()
                alertCategories.removeAll()
            }
            guard !alerts.isEmpty else { return }

            var newPolygons: [MKPolygon] = []
            for alert in alerts {
                for poly in alert.polygons {
                    let mkPoly = makeMKPolygon(poly)
                    alertCategories[ObjectIdentifier(mkPoly)] = alert.category
                    newPolygons.append(mkPoly)
                }
            }
            alertOverlays = newPolygons
            if !newPolygons.isEmpty {
                map.addOverlays(newPolygons, level: .aboveLabels)
            }
        }

        func syncTropical(_ bundle: TropicalWeatherBundle, on map: MKMapView) {
            if !tropicalOverlays.isEmpty {
                map.removeOverlays(tropicalOverlays)
                tropicalOverlays.removeAll()
                tropicalStyles.removeAll()
            }
            let oldAnnotations = map.annotations.filter {
                $0 is TropicalPointAnnotation || $0 is TropicalOutlookAnnotation
            }
            if !oldAnnotations.isEmpty {
                map.removeAnnotations(oldAnnotations)
            }
            guard !bundle.isEmpty else { return }

            var added: [MKOverlay] = []
            let polygonGroups: [(TropicalPolygonOverlayData, TropicalOverlayStyle)] =
                bundle.sevenDayOutlooks.map { data in
                    if case .sevenDayOutlook(let risk, _) = data.kind {
                        return (data, .sevenDayOutlook(risk: risk))
                    }
                    return (data, .sevenDayOutlook(risk: "Low"))
                }
                + bundle.windFields.map { data in
                    if case .windField(let radii) = data.kind {
                        return (data, .windField(radiiKt: radii))
                    }
                    return (data, .windField(radiiKt: 34))
                }
                + bundle.cones.map { ($0, .forecastCone) }

            for (group, style) in polygonGroups {
                for poly in group.polygons {
                    let mkPoly = makeMKPolygon(poly)
                    tropicalStyles[ObjectIdentifier(mkPoly)] = style
                    added.append(mkPoly)
                }
            }

            let lineGroups: [(TropicalLineOverlayData, TropicalOverlayStyle)] =
                bundle.pastTracks.map { ($0, .pastTrack) }
                + bundle.forecastTracks.map { ($0, .forecastTrack) }
                + bundle.watchWarnings.map { data in
                    if case .watchWarning(let kind) = data.kind {
                        return (data, .watchWarning(kind))
                    }
                    return (data, .watchWarning(.tropicalStormWatch))
                }

            for (group, style) in lineGroups {
                for segment in group.coordinates where segment.count >= 2 {
                    var coords = segment.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    }
                    let line = MKPolyline(coordinates: &coords, count: coords.count)
                    tropicalStyles[ObjectIdentifier(line)] = style
                    added.append(line)
                }
            }

            tropicalOverlays = added
            if !added.isEmpty {
                map.addOverlays(added, level: .aboveLabels)
            }

            let pointAnnotations: [MKAnnotation] = bundle.forecastPoints.map { TropicalPointAnnotation(point: $0) }
            let outlookAnnotations: [MKAnnotation] = bundle.sevenDayOutlookItems.map {
                TropicalOutlookAnnotation(item: $0)
            }
            let annotations = pointAnnotations + outlookAnnotations
            if !annotations.isEmpty {
                map.addAnnotations(annotations)
            }
        }

        private func makeMKPolygon(_ poly: RadarAlertPolygon) -> MKPolygon {
            var outerCoords = poly.outer.map {
                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            }
            let holes = poly.holes.map { ring -> MKPolygon in
                var holeCoords = ring.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                return MKPolygon(coordinates: &holeCoords, count: holeCoords.count)
            }
            return MKPolygon(
                coordinates: &outerCoords,
                count: outerCoords.count,
                interiorPolygons: holes.isEmpty ? nil : holes
            )
        }

        func notifyRegion(_ mapView: MKMapView) {
            let region = mapView.region
            let halfLat = region.span.latitudeDelta / 2
            let halfLon = region.span.longitudeDelta / 2
            let bounds = RadarBounds(
                minLat: region.center.latitude - halfLat,
                maxLat: region.center.latitude + halfLat,
                minLon: region.center.longitude - halfLon,
                maxLon: region.center.longitude + halfLon
            )
            onRegionChange?(bounds)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            let now = CACurrentMediaTime()
            guard now - lastDragPrefetchTime >= 0.08 else { return }
            lastDragPrefetchTime = now
            noaa.visibleRegionDidChange()
            satellite.visibleRegionDidChange(map: mapView)
            weatherController.visibleRegionDidChange(map: mapView)
            windController.visibleRegionDidChange(map: mapView, overlayView: windOverlayView)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            windController.regionWillChange(overlayView: windOverlayView)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            if let pending = pendingPitch, mapView.bounds.width > 10 && mapView.bounds.height > 10 {
                pendingPitch = nil
                RadarMapView.applyPitch(pending.enabled, center: pending.center, spanDelta: pending.spanDelta, animated: false, to: mapView)
            }
            lastDragPrefetchTime = CACurrentMediaTime()
            noaa.regionDidChange()
            satellite.regionDidChange(map: mapView)
            weatherController.regionDidChange(map: mapView)
            windController.regionDidChange(map: mapView, overlayView: windOverlayView)
            notifyRegion(mapView)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is TiledRadarOverlay {
                let created = TiledRadarRenderer(overlay: overlay)
                created.alpha = CGFloat(radarOpacity)
                return created
            }
            if overlay is WeatherHeatmapOverlay {
                let created = WeatherHeatmapRenderer(overlay: overlay)
                created.alpha = CGFloat(weatherMapOpacity)
                return created
            }
            if let pressure = isobarController.pressure(for: overlay) {
                let renderer = MKPolylineRenderer(overlay: overlay)
                let isMajor = pressure % 8 == 0
                renderer.strokeColor = UIColor.white.withAlphaComponent(isMajor ? 0.80 : 0.56)
                renderer.lineWidth = isMajor ? 1.75 : 1.2
                return renderer
            }
            if overlay is TiledCloudOverlay {
                let created = TiledCloudRenderer(overlay: overlay)
                created.alpha = CGFloat(satelliteOpacity)
                return created
            }
            if let renderer = santa.renderer(for: overlay) {
                return renderer
            }
            if let style = tropicalStyles[ObjectIdentifier(overlay)] {
                return tropicalRenderer(for: overlay, style: style)
            }
            if let polygon = overlay as? MKPolygon {
                let renderer = MKPolygonRenderer(polygon: polygon)
                let category = alertCategories[ObjectIdentifier(polygon)] ?? .other
                let rgb = category.rgb
                let baseColor = UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
                renderer.fillColor = baseColor.withAlphaComponent(0.22)
                renderer.strokeColor = baseColor.withAlphaComponent(0.92)
                renderer.lineWidth = 2.0
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        private func tropicalRenderer(for overlay: MKOverlay, style: TropicalOverlayStyle) -> MKOverlayRenderer {
            switch style {
            case .forecastCone:
                let renderer = MKPolygonRenderer(overlay: overlay)
                renderer.fillColor = UIColor.white.withAlphaComponent(0.14)
                renderer.strokeColor = UIColor(red: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 0.88)
                renderer.lineWidth = 2.0
                return renderer

            case .windField(let radii):
                let renderer = MKPolygonRenderer(overlay: overlay)
                let color: UIColor
                let fillAlpha: CGFloat
                if radii >= 64 {
                    color = UIColor(red: 239 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1)
                    fillAlpha = 0.24
                } else if radii >= 50 {
                    color = UIColor(red: 249 / 255, green: 115 / 255, blue: 22 / 255, alpha: 1)
                    fillAlpha = 0.18
                } else {
                    color = UIColor(red: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
                    fillAlpha = 0.12
                }
                renderer.fillColor = color.withAlphaComponent(fillAlpha)
                renderer.strokeColor = color.withAlphaComponent(0.78)
                renderer.lineWidth = 1.25
                return renderer

            case .sevenDayOutlook(let risk):
                let renderer = MKPolygonRenderer(overlay: overlay)
                let rgb = TropicalSevenDayOutlookItem.accentRGB(forRisk: risk)
                let color = UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
                renderer.fillColor = color.withAlphaComponent(0.18)
                renderer.strokeColor = color.withAlphaComponent(0.88)
                renderer.lineDashPattern = [5, 4]
                renderer.lineWidth = 1.75
                return renderer

            case .forecastTrack:
                let renderer = MKPolylineRenderer(overlay: overlay)
                renderer.strokeColor = UIColor.white.withAlphaComponent(0.95)
                renderer.lineWidth = 2.8
                return renderer

            case .pastTrack:
                let renderer = MKPolylineRenderer(overlay: overlay)
                renderer.strokeColor = UIColor(red: 203 / 255, green: 213 / 255, blue: 225 / 255, alpha: 0.78)
                renderer.lineDashPattern = [5, 5]
                renderer.lineWidth = 2.2
                return renderer

            case .watchWarning(let kind):
                let renderer = MKPolylineRenderer(overlay: overlay)
                let rgb = kind.rgb
                renderer.strokeColor = UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.95)
                renderer.lineWidth = 4.5
                return renderer
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let view = santa.view(for: annotation, on: mapView) {
                return view
            }
            if let tropical = annotation as? TropicalPointAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: TropicalPointAnnotationView.reuseID)
                    as? TropicalPointAnnotationView)
                    ?? TropicalPointAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: TropicalPointAnnotationView.reuseID
                    )
                view.annotation = annotation
                view.configure(point: tropical.point)
                return view
            }
            if let outlook = annotation as? TropicalOutlookAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: TropicalOutlookAnnotationView.reuseID)
                    as? TropicalOutlookAnnotationView)
                    ?? TropicalOutlookAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: TropicalOutlookAnnotationView.reuseID
                    )
                view.annotation = annotation
                view.configure(item: outlook.item)
                return view
            }
            if let isobarLabel = annotation as? IsobarLabelAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: IsobarLabelAnnotationView.reuseID)
                    as? IsobarLabelAnnotationView)
                    ?? IsobarLabelAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: IsobarLabelAnnotationView.reuseID
                    )
                view.annotation = annotation
                view.configure(style: isobarLabel.style)
                return view
            }
            if annotation is RadarDistanceAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: RadarDistanceAnnotationView.reuseID)
                    as? RadarDistanceAnnotationView)
                    ?? RadarDistanceAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: RadarDistanceAnnotationView.reuseID
                    )
                view.annotation = annotation
                if let distance = annotation as? RadarDistanceAnnotation {
                    view.configure(text: distance.calloutText)
                }
                return view
            }
            if annotation is RadarPlaceAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: RadarPlaceAnnotationView.reuseID)
                    as? RadarPlaceAnnotationView)
                    ?? RadarPlaceAnnotationView(
                        annotation: annotation,
                        reuseIdentifier: RadarPlaceAnnotationView.reuseID
                    )
                view.annotation = annotation
                return view
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            mapView.deselectAnnotation(view.annotation, animated: false)
            if let santaView = view as? SantaAnnotationView {
                santaView.sayHoHoHo()
                return
            }
            if view.annotation is RadarDistanceAnnotation {
                onDismissDistancePin?()
                return
            }
            if let tropical = view.annotation as? TropicalPointAnnotation {
                onSelectTropicalPoint?(tropical.point)
                return
            }
            if view.annotation is TropicalOutlookAnnotation {
                onSelectTropicalOutlook?()
            }
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let mapView = recognizer.view as? MKMapView else { return }
            let point = recognizer.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            onTapCoordinate?(GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude))
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let mapView = recognizer.view as? MKMapView else { return }
            let point = recognizer.location(in: mapView)
            let coord = mapView.convert(point, toCoordinateFrom: mapView)
            onLongPressCoordinate?(GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var current = touch.view
            while let view = current {
                if view is MKAnnotationView {
                    return false
                }
                current = view.superview
            }
            return true
        }
    }
}
