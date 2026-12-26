import SwiftUI
import Charts

/// Shared forecast-chart menu. Ids match the website `<select>` values
/// (`temp`, `feelslike`, `niceweather`, …). `conditions` is the old hourly default.
enum ForecastSeries: String, CaseIterable, Identifiable {
    case temp, feelslike, niceweather, precip, wind, uv, humidity, pressure, snow, cloud, brightness, tides, moon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .temp: return "Temperature"
        case .feelslike: return "Feels Like"
        case .niceweather: return "Nice Weather"
        case .precip: return "Precipitation"
        case .wind: return "Wind Speed"
        case .uv: return "UV Index"
        case .humidity: return "Humidity"
        case .pressure: return "Pressure"
        case .snow: return "Snowfall"
        case .cloud: return "Cloud Cover"
        case .brightness: return "Brightness"
        case .tides: return "Tides"
        case .moon: return "Moon Phase"
        }
    }

    static func normalized(_ raw: String) -> String {
        switch raw {
        case "conditions": return temp.rawValue
        case "feelsLike": return feelslike.rawValue
        case "niceWeather": return niceweather.rawValue
        case "moonPhase": return moon.rawValue
        default: return ForecastSeries(rawValue: raw)?.rawValue ?? temp.rawValue
        }
    }

    static func options(includeTides: Bool) -> [ForecastSeries] {
        allCases.filter { includeTides || $0 != .tides }
    }
}

struct ForecastView: View {
    @Environment(WeatherViewModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        TabScreenScroll(scrollTo: LaunchArgs.anchor, bottomPadding: ForecastLayout.scrollEndPadding) {
            HourlyForecastSection(
                rows: model.hourlyRows,
                tides: model.tides,
                skeleton: hourlySkeleton,
                forecastStatus: forecastStatus,
                theme: theme,
                menuBuilder: { selection, label in seriesMenu(selection: selection, label: label) }
            )
            .id("hourly")

            DailyForecastSection(
                days: model.dailyRows,
                tides: model.tides,
                hasHourly: !model.hourlyRows.isEmpty,
                skeleton: dailySkeleton,
                theme: theme,
                menuBuilder: { selection, label in seriesMenu(selection: selection, label: label) }
            )
            .id("daily")

            Color.clear
                .frame(height: 1)
                .id("forecast-end")
        }
        .navigationTitle("Forecast")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("forecast-screen")
    }

    private var hourlySkeleton: Bool { model.showsWeatherSkeleton }

    /// A half-loaded forecast (hourly in, daily not) keeps its empty line unless forced or switching place.
    private var dailySkeleton: Bool {
        model.showsWeatherSkeleton
            && (LaunchArgs.showSkeleton || model.hidingStalePlace || model.hourlyRows.isEmpty)
    }

    private func seriesMenu(selection: Binding<String>, label: String) -> some View {
        let options = ForecastSeries.options(includeTides: model.tides != nil)
        let current = options.first { $0.rawValue == selection.wrappedValue } ?? .temp
        return Menu {
            Picker(label, selection: selection) {
                ForEach(options) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
        } label: {
            HStack(spacing: ForecastLayout.spacingTight) {
                Text(current.title)
                    .font(ForecastType.control)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(theme.muted)
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, ForecastLayout.pillPaddingH)
            .padding(.vertical, ForecastLayout.pillPaddingV)
            .jwInsetTile(emphasized: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var forecastStatus: String? {
        if model.isLoading { return nil }
        if let message = model.errorMessage, !message.isEmpty { return message }
        if model.showsPlacePrompt { return nil }
        return "Forecast will appear here."
    }
}

// MARK: - Isolated 48-Hour Section

private struct HourlyForecastSection<MenuContent: View>: View {
    let rows: [HourRow]
    let tides: TideSnapshot?
    let skeleton: Bool
    let forecastStatus: String?
    let theme: JWPalette
    let menuBuilder: (Binding<String>, String) -> MenuContent

    @State private var mode = ForecastSeries.normalized(LaunchArgs.hourly)
    @State private var selectedIndex: Int?
    @State private var tideSelection: Date?
    @State private var prepared = PreparedChartData.empty

    var body: some View {
        ForecastPanel(title: "48-Hour Forecast") {
            if skeleton {
                SeriesMenuSkeleton()
            } else {
                menuBuilder($mode, "48-hour chart")
            }
        } content: {
            if skeleton {
                HourlyForecastSkeleton().transition(.opacity)
            } else if rows.isEmpty {
                if let forecastStatus {
                    ForecastEmptyLine(text: forecastStatus, theme: theme)
                }
            } else {
                chartView
                HourlyStrip(
                    rows: rows,
                    mode: mode,
                    theme: theme,
                    selectedIndex: mode == "tides" ? nil : selectedIndex,
                    selectedTideDate: mode == "tides" ? tideSelection : nil,
                    onSelectIndex: { idx in
                        if mode == "tides" {
                            if rows.indices.contains(idx) {
                                tideSelection = rows[idx].axisDate
                            }
                        } else if selectedIndex != idx {
                            selectedIndex = idx
                        }
                    }
                )
                .equatable()
            }
        }
        .jwSkeletonFade(skeleton)
        .onAppear {
            if LaunchArgs.value("hourly") != nil { mode = ForecastSeries.normalized(LaunchArgs.hourly) }
            rebuildPrepared()
            applyLaunchScrub()
        }
        .onChange(of: mode) { _, _ in
            selectedIndex = nil
            tideSelection = nil
            rebuildPrepared()
            applyLaunchScrub()
        }
        .onChange(of: rows) { _, _ in
            rebuildPrepared()
            applyLaunchScrub()
        }
        .onChange(of: tides?.curve) { _, _ in
            if mode == "tides" { rebuildPrepared() }
        }
    }

    private func rebuildPrepared() {
        prepared = PreparedChartData.buildHourly(rows: rows, mode: mode, tides: tides)
    }

    private func applyLaunchScrub() {
        #if DEBUG
        guard let index = LaunchArgs.scrubHour, rows.indices.contains(index) else { return }
        if mode == "tides" {
            let date = rows[index].axisDate
            if tideSelection != date { tideSelection = date }
        } else if selectedIndex != index {
            selectedIndex = index
        }
        #endif
    }

    private var selectedReadout: String? {
        if mode == "tides" {
            guard let tideSelection, let point = nearestTide(tideSelection, in: prepared.tideCurve) else { return nil }
            return ForecastDisplay.tideReadout(date: point.time, feet: point.value)
        }
        guard let idx = selectedIndex, rows.indices.contains(idx) else { return nil }
        return hourlyScrubText(for: rows[idx])
    }

    private var selectedOverlayPoint: (date: Date, yValues: [Double])? {
        if mode == "tides" {
            guard let tideSelection, let point = nearestTide(tideSelection, in: prepared.tideCurve) else { return nil }
            return (point.time, [point.value])
        }
        guard let idx = selectedIndex, rows.indices.contains(idx) else { return nil }
        let row = rows[idx]
        switch mode {
        case "cloud":
            return (row.axisDate, [row.cloudLow ?? 0, row.cloudMid ?? 0, row.cloudHigh ?? 0])
        case "wind":
            var ys = [row.wind ?? 0]
            if let g = row.windGust { ys.append(g) }
            return (row.axisDate, ys)
        default:
            return (row.axisDate, [prepared.singlePoints.indices.contains(idx) ? prepared.singlePoints[idx].value : 0])
        }
    }

    @ViewBuilder
    private var chartView: some View {
        let overlayPoint = selectedOverlayPoint
        let readout = selectedReadout
        if mode == "tides", !prepared.tideCurve.isEmpty {
            StaticTideChart(curve: prepared.tideCurve, hourly: true, domain: prepared.domain, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [],
                        theme: theme,
                        onSelectDate: { date in
                            if tideSelection != date { tideSelection = date }
                        },
                        onSelectIndex: nil
                    )
                }
                .accessibilityIdentifier("hourly-chart")
        } else if mode == "cloud" {
            StaticCloudChart(samples: prepared.cloudSamples, hourly: true, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [("Low", theme.cloudLow), ("Mid", theme.cloudMid), ("High", theme.cloudHigh)],
                        theme: theme,
                        onSelectDate: nil,
                        onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                    )
                }
                .accessibilityIdentifier("hourly-chart")
        } else if mode == "wind" {
            StaticWindChart(samples: prepared.windSamples, hourly: true, domain: prepared.domain, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [("Speed", JWChart.wind), ("Gust", JWChart.orange)],
                        theme: theme,
                        onSelectDate: nil,
                        onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                    )
                }
                .accessibilityIdentifier("hourly-chart")
        } else {
            StaticSingleSeriesChart(
                samples: prepared.singlePoints,
                series: mode,
                hourly: true,
                domain: prepared.domain,
                unit: ForecastChartHelpers.seriesUnit(mode),
                theme: theme
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ForecastLayout.chartHeight)
            .chartOverlay { proxy in
                ChartScrubOverlay(
                    proxy: proxy,
                    dates: prepared.axes,
                    selectedDate: overlayPoint?.date,
                    selectedYValues: overlayPoint?.yValues ?? [],
                    readout: readout,
                    legend: [],
                    theme: theme,
                    onSelectDate: nil,
                    onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                )
            }
            .accessibilityIdentifier("hourly-chart")
        }
    }

    private func hourlyScrubText(for row: HourRow) -> String {
        let when = row.compactClock
        switch mode {
        case "feelslike":
            return "\(when)  \(ForecastDisplay.temperature(row.feels))"
        case "precip":
            return "\(when)  \(ForecastDisplay.rainDetail(chance: row.precipChance, amount: row.precip))"
        case "wind":
            let speed = ForecastDisplay.milesPerHour(row.wind)
            let dir = row.windDir.map { " \(WindCompass.label($0))" } ?? ""
            let gust = row.windGust.flatMap { $0 >= 1 ? " · gust \(Int($0.rounded()))" : nil } ?? ""
            return "\(when)  \(speed)\(dir)\(gust)"
        case "uv":
            return "\(when)  \(row.uv.map { "UV \(Int($0.rounded()))" } ?? "—")"
        case "humidity":
            return "\(when)  \(ForecastDisplay.percent(row.humidity))"
        case "pressure":
            return "\(when)  \(ForecastDisplay.pressure(hPa: row.pressure))"
        case "snow":
            return "\(when)  \(ForecastDisplay.inches(row.snow ?? 0))"
        case "cloud":
            return "\(when)  \(ForecastDisplay.cloudDetail(low: row.cloudLow ?? 0, mid: row.cloudMid ?? 0, high: row.cloudHigh ?? 0))"
        case "brightness":
            return "\(when)  \(ForecastDisplay.percent(row.brightness))"
        case "niceweather":
            return "\(when)  \(ForecastDisplay.niceScore(row.niceScore))"
        case "moon":
            return "\(when)  \(ForecastDisplay.moonPercent(row.moonPhase))"
        default:
            return "\(when)  \(ForecastDisplay.temperature(row.temp))"
        }
    }
}

// MARK: - Isolated 14-Day Section

private struct DailyForecastSection<MenuContent: View>: View {
    let days: [DayRow]
    let tides: TideSnapshot?
    let hasHourly: Bool
    let skeleton: Bool
    let theme: JWPalette
    let menuBuilder: (Binding<String>, String) -> MenuContent

    @State private var series = ForecastSeries.normalized(LaunchArgs.daily)
    @State private var selectedIndex: Int?
    @State private var tideSelection: Date?
    @State private var prepared = PreparedChartData.empty

    var body: some View {
        ForecastPanel(title: "14-Day Forecast") {
            if skeleton {
                SeriesMenuSkeleton()
            } else {
                menuBuilder($series, "14-day chart")
            }
        } content: {
            if skeleton {
                DailyForecastSkeleton().transition(.opacity)
            } else if days.isEmpty {
                if hasHourly {
                    ForecastEmptyLine(text: "Daily forecast will appear here.", theme: theme)
                }
            } else {
                chartView
                DailyDetailList(days: days, theme: theme)
                    .equatable()
            }
        }
        .jwSkeletonFade(skeleton)
        .onAppear {
            if LaunchArgs.value("daily") != nil { series = ForecastSeries.normalized(LaunchArgs.daily) }
            rebuildPrepared()
        }
        .onChange(of: series) { _, _ in
            selectedIndex = nil
            tideSelection = nil
            rebuildPrepared()
        }
        .onChange(of: days) { _, _ in
            rebuildPrepared()
        }
        .onChange(of: tides?.curve) { _, _ in
            if series == "tides" { rebuildPrepared() }
        }
    }

    private func rebuildPrepared() {
        prepared = PreparedChartData.buildDaily(days: days, series: series, tides: tides)
    }

    private var selectedReadout: String? {
        if series == "tides" {
            guard let tideSelection, let point = nearestTide(tideSelection, in: prepared.tideCurve) else { return nil }
            return ForecastDisplay.tideReadout(date: point.time, feet: point.value)
        }
        guard let idx = selectedIndex, days.indices.contains(idx) else { return nil }
        return dailyScrubText(for: days[idx])
    }

    private var selectedOverlayPoint: (date: Date, yValues: [Double])? {
        if series == "tides" {
            guard let tideSelection, let point = nearestTide(tideSelection, in: prepared.tideCurve) else { return nil }
            return (point.time, [point.value])
        }
        guard let idx = selectedIndex, days.indices.contains(idx) else { return nil }
        let day = days[idx]
        switch series {
        case "cloud":
            return (day.axisDate, [day.cloudLowAvg, day.cloudMidAvg, day.cloudHighAvg])
        case "wind":
            var ys = [day.wind ?? 0]
            if let g = day.gust { ys.append(g) }
            return (day.axisDate, ys)
        case "temp", "feelslike":
            guard prepared.rangeSamples.indices.contains(idx) else { return nil }
            let r = prepared.rangeSamples[idx]
            return (day.axisDate, [r.high, r.low])
        default:
            return (day.axisDate, [prepared.singlePoints.indices.contains(idx) ? prepared.singlePoints[idx].value : 0])
        }
    }

    @ViewBuilder
    private var chartView: some View {
        let overlayPoint = selectedOverlayPoint
        let readout = selectedReadout
        if series == "cloud" {
            StaticCloudChart(samples: prepared.cloudSamples, hourly: false, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [("Low", theme.cloudLow), ("Mid", theme.cloudMid), ("High", theme.cloudHigh)],
                        theme: theme,
                        onSelectDate: nil,
                        onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                    )
                }
                .accessibilityIdentifier("daily-chart")
        } else if series == "tides", !prepared.tideCurve.isEmpty {
            StaticTideChart(curve: prepared.tideCurve, hourly: false, domain: prepared.domain, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [],
                        theme: theme,
                        onSelectDate: { date in if tideSelection != date { tideSelection = date } },
                        onSelectIndex: nil
                    )
                }
                .accessibilityIdentifier("daily-chart")
        } else if series == "wind" {
            StaticWindChart(samples: prepared.windSamples, hourly: false, domain: prepared.domain, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [("Speed", JWChart.wind), ("Gust", JWChart.orange)],
                        theme: theme,
                        onSelectDate: nil,
                        onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                    )
                }
                .accessibilityIdentifier("daily-chart")
        } else if series == "temp" || series == "feelslike" {
            StaticRangeChart(samples: prepared.rangeSamples, series: series, hourly: false, domain: prepared.domain, theme: theme)
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ForecastLayout.chartHeight)
                .chartOverlay { proxy in
                    ChartScrubOverlay(
                        proxy: proxy,
                        dates: prepared.axes,
                        selectedDate: overlayPoint?.date,
                        selectedYValues: overlayPoint?.yValues ?? [],
                        readout: readout,
                        legend: [("High", JWChart.high(series)), ("Low", JWChart.low(series))],
                        theme: theme,
                        onSelectDate: nil,
                        onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                    )
                }
                .accessibilityIdentifier("daily-chart")
        } else {
            StaticSingleSeriesChart(
                samples: prepared.singlePoints,
                series: series,
                hourly: false,
                domain: prepared.domain,
                unit: ForecastChartHelpers.seriesUnit(series),
                theme: theme
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ForecastLayout.chartHeight)
            .chartOverlay { proxy in
                ChartScrubOverlay(
                    proxy: proxy,
                    dates: prepared.axes,
                    selectedDate: overlayPoint?.date,
                    selectedYValues: overlayPoint?.yValues ?? [],
                    readout: readout,
                    legend: [],
                    theme: theme,
                    onSelectDate: nil,
                    onSelectIndex: { idx in if selectedIndex != idx { selectedIndex = idx } }
                )
            }
            .accessibilityIdentifier("daily-chart")
        }
    }

    private func dailyScrubText(for day: DayRow) -> String {
        switch series {
        case "temp":
            return "\(day.label)  H \(ForecastDisplay.temperature(day.high))  L \(ForecastDisplay.temperature(day.low))"
        case "feelslike":
            return "\(day.label)  H \(ForecastDisplay.temperature(day.feelsHigh))  L \(ForecastDisplay.temperature(day.feelsLow))"
        case "precip":
            return "\(day.label)  \(ForecastDisplay.rainDetail(chance: day.precipChance, amount: day.precip))"
        case "wind":
            return "\(day.label)  \(ForecastDisplay.windDetail(speed: day.wind, gust: day.gust))"
        case "uv":
            return "\(day.label)  \(day.uv.map { "UV \(Int($0.rounded()))" } ?? "—")"
        case "humidity":
            return "\(day.label)  \(ForecastDisplay.percent(day.humidityAvg))"
        case "pressure":
            return "\(day.label)  \(ForecastDisplay.pressure(inHg: day.pressureInHg))"
        case "snow":
            return "\(day.label)  \(ForecastDisplay.inches(day.snowSum))"
        case "cloud":
            return "\(day.label)  \(ForecastDisplay.cloudDetail(low: day.cloudLowAvg, mid: day.cloudMidAvg, high: day.cloudHighAvg))"
        case "brightness":
            return "\(day.label)  \(ForecastDisplay.percent(day.brightness))"
        case "niceweather":
            return "\(day.label)  \(ForecastDisplay.niceScore(day.niceScore))"
        case "moon":
            return "\(day.label)  \(ForecastDisplay.moonPercent(day.moonPhase))"
        default:
            return "\(day.label)  \(ForecastDisplay.temperature(day.high))"
        }
    }
}

private func nearestTide(_ date: Date, in curve: [TideExtreme]) -> TideExtreme? {
    curve.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
}

// MARK: - Prepared Chart Data (built only on data/mode change)

private struct PreparedChartData: Equatable {
    var singlePoints: [PlotPoint] = []
    var windSamples: [WindSample] = []
    var rangeSamples: [RangeSample] = []
    var cloudSamples: [CloudSample] = []
    var tideCurve: [TideExtreme] = []
    var axes: [Date] = []
    var domain: ClosedRange<Double> = 0...1

    static let empty = PreparedChartData()

    static func buildHourly(rows: [HourRow], mode: String, tides: TideSnapshot?) -> PreparedChartData {
        guard !rows.isEmpty else { return .empty }
        if mode == "tides", let tides {
            let curve = Array(tides.curve.prefix(192))
            let span = ForecastChartHelpers.chartDomain(curve.map(\.value), includeZero: false)
            return PreparedChartData(tideCurve: curve, axes: curve.map(\.time), domain: span)
        }
        if mode == "cloud" {
            let samples = rows.flatMap { row in
                [
                    CloudSample(id: "\(row.id)-low", axis: row.axisDate, label: row.clock, series: "Low", value: row.cloudLow ?? 0),
                    CloudSample(id: "\(row.id)-mid", axis: row.axisDate, label: row.clock, series: "Mid", value: row.cloudMid ?? 0),
                    CloudSample(id: "\(row.id)-high", axis: row.axisDate, label: row.clock, series: "High", value: row.cloudHigh ?? 0)
                ]
            }
            return PreparedChartData(cloudSamples: samples, axes: rows.map(\.axisDate), domain: 0...100)
        }
        if mode == "wind" {
            let samples = rows.map { row in
                WindSample(id: "h\(row.id)", axis: row.axisDate, speed: row.wind ?? 0, gust: row.windGust ?? 0)
            }
            let span = ForecastChartHelpers.chartDomain(samples.flatMap { sample -> [Double] in
                var v = [sample.speed]
                if let g = sample.gust { v.append(g) }
                return v
            }, includeZero: true)
            return PreparedChartData(windSamples: samples, axes: rows.map(\.axisDate), domain: span)
        }
        let points = rows.map { row in
            PlotPoint(id: "h\(row.id)", axis: row.axisDate, value: hourlyValue(row, mode: mode))
        }
        let yDomain: ClosedRange<Double>? = {
            switch mode {
            case "humidity", "brightness", "moon": return 0...100
            case "niceweather": return 0...10
            case "uv": return 0...max(1, rows.map { $0.uv ?? 0 }.max() ?? 1)
            default: return nil
            }
        }()
        let includeZero = yDomain?.lowerBound == 0 || mode == "precip" || mode == "snow" || mode == "wind"
        let span = yDomain ?? ForecastChartHelpers.chartDomain(points.map(\.value), includeZero: includeZero)
        return PreparedChartData(singlePoints: points, axes: rows.map(\.axisDate), domain: span)
    }

    static func buildDaily(days: [DayRow], series: String, tides: TideSnapshot?) -> PreparedChartData {
        guard !days.isEmpty else { return .empty }
        if series == "tides", let tides {
            let curve = tides.curve
            let span = ForecastChartHelpers.chartDomain(curve.map(\.value), includeZero: false)
            return PreparedChartData(tideCurve: curve, axes: curve.map(\.time), domain: span)
        }
        if series == "cloud" {
            let samples = days.flatMap { day in
                [
                    CloudSample(id: "\(day.id)-low", axis: day.axisDate, label: day.label, series: "Low", value: day.cloudLowAvg),
                    CloudSample(id: "\(day.id)-mid", axis: day.axisDate, label: day.label, series: "Mid", value: day.cloudMidAvg),
                    CloudSample(id: "\(day.id)-high", axis: day.axisDate, label: day.label, series: "High", value: day.cloudHighAvg)
                ]
            }
            return PreparedChartData(cloudSamples: samples, axes: days.map(\.axisDate), domain: 0...100)
        }
        if series == "wind" {
            let samples = days.map { day in
                WindSample(id: "d\(day.id)", axis: day.axisDate, speed: day.wind ?? 0, gust: day.gust)
            }
            let span = ForecastChartHelpers.chartDomain(samples.flatMap { sample -> [Double] in
                var v = [sample.speed]
                if let g = sample.gust { v.append(g) }
                return v
            }, includeZero: true)
            return PreparedChartData(windSamples: samples, axes: days.map(\.axisDate), domain: span)
        }
        if series == "temp" || series == "feelslike" {
            let feels = series == "feelslike"
            let samples = days.map { day in
                RangeSample(
                    id: "r\(day.id)",
                    axis: day.axisDate,
                    high: (feels ? day.feelsHigh : day.high) ?? 0,
                    low: (feels ? day.feelsLow : day.low) ?? 0
                )
            }
            let span = ForecastChartHelpers.chartDomain(samples.flatMap { [$0.high, $0.low] }, includeZero: false)
            return PreparedChartData(rangeSamples: samples, axes: days.map(\.axisDate), domain: span)
        }
        let points = days.map { day in
            PlotPoint(id: "d\(day.id)", axis: day.axisDate, value: dailyValue(day, series: series))
        }
        let yDomain: ClosedRange<Double>? = {
            switch series {
            case "humidity", "brightness", "moon": return 0...100
            case "niceweather": return 0...10
            case "uv": return 0...max(1, days.map { $0.uv ?? 0 }.max() ?? 1)
            default: return nil
            }
        }()
        let includeZero = yDomain?.lowerBound == 0 || series == "precip" || series == "snow" || series == "wind"
        let span = yDomain ?? ForecastChartHelpers.chartDomain(points.map(\.value), includeZero: includeZero)
        return PreparedChartData(singlePoints: points, axes: days.map(\.axisDate), domain: span)
    }

    private static func hourlyValue(_ row: HourRow, mode: String) -> Double {
        switch mode {
        case "feelslike": return row.feels ?? 0
        case "precip": return row.precip ?? 0
        case "snow": return row.snow ?? 0
        case "uv": return row.uv ?? 0
        case "humidity": return row.humidity ?? 0
        case "pressure": return (row.pressure ?? 0) * 0.02953
        case "niceweather": return row.niceScore
        case "brightness": return row.brightness
        case "moon": return row.moonPhase * 100
        default: return row.temp ?? 0
        }
    }

    private static func dailyValue(_ day: DayRow, series: String) -> Double {
        switch series {
        case "precip": return day.precip ?? 0
        case "snow": return day.snowSum
        case "uv": return day.uv ?? 0
        case "humidity": return day.humidityAvg
        case "pressure": return day.pressureInHg
        case "niceweather": return day.niceScore
        case "brightness": return day.brightness
        case "moon": return day.moonPhase * 100
        default: return day.high ?? 0
        }
    }
}

private enum ForecastChartHelpers {
    static func chartDomain(_ values: [Double], includeZero: Bool) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        guard let lo = finite.min(), let hi = finite.max() else { return 0...1 }
        if includeZero {
            return 0...max(hi * 1.12, 0.05)
        }
        let span = max(hi - lo, 1)
        let pad = span * 0.22
        return (lo - pad)...(hi + pad)
    }

    static func seriesUnit(_ series: String) -> String {
        switch series {
        case "precip", "snow": return "in"
        case "wind": return "mph"
        case "uv": return "UV"
        case "humidity", "cloud", "brightness": return "%"
        case "pressure": return "inHg"
        case "niceweather": return "Score"
        case "tides": return "ft"
        case "moon": return "%"
        default: return "°F"
        }
    }
}

// MARK: - Static Equatable Chart Subviews (never re-evaluated during scrub)

private struct StaticSingleSeriesChart: View, Equatable {
    let samples: [PlotPoint]
    let series: String
    let hourly: Bool
    let domain: ClosedRange<Double>
    let unit: String
    let theme: JWPalette

    static func == (lhs: StaticSingleSeriesChart, rhs: StaticSingleSeriesChart) -> Bool {
        lhs.samples == rhs.samples
            && lhs.series == rhs.series
            && lhs.hourly == rhs.hourly
            && lhs.domain == rhs.domain
            && lhs.unit == rhs.unit
    }

    var body: some View {
        let color = JWChart.line(series)
        Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", domain.lowerBound),
                    yEnd: .value("v", sample.value)
                )
                .foregroundStyle(JWChart.area(color))
                .interpolationMethod(.monotone)
                LineMark(x: .value("t", sample.axis), y: .value("v", sample.value))
                    .foregroundStyle(color)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: domain)
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly, unit: unit))
    }
}

private struct StaticRangeChart: View, Equatable {
    let samples: [RangeSample]
    let series: String
    let hourly: Bool
    let domain: ClosedRange<Double>
    let theme: JWPalette

    static func == (lhs: StaticRangeChart, rhs: StaticRangeChart) -> Bool {
        lhs.samples == rhs.samples
            && lhs.series == rhs.series
            && lhs.hourly == rhs.hourly
            && lhs.domain == rhs.domain
    }

    var body: some View {
        let highColor = JWChart.high(series)
        let lowColor = JWChart.low(series)
        Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", domain.lowerBound),
                    yEnd: .value("high", sample.high)
                )
                .foregroundStyle(by: .value("band", "HighFill"))
                .interpolationMethod(.monotone)
            }
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", domain.lowerBound),
                    yEnd: .value("low", sample.low)
                )
                .foregroundStyle(by: .value("band", "LowFill"))
                .interpolationMethod(.monotone)
            }
            ForEach(samples) { sample in
                LineMark(x: .value("t", sample.axis), y: .value("high", sample.high))
                    .foregroundStyle(by: .value("series", "High"))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
                LineMark(x: .value("t", sample.axis), y: .value("low", sample.low))
                    .foregroundStyle(by: .value("series", "Low"))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: domain)
        .chartForegroundStyleScale([
            "HighFill": highColor.opacity(0.22),
            "LowFill": lowColor.opacity(0.18),
            "High": highColor,
            "Low": lowColor
        ])
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly, unit: "°F"))
    }
}

private struct StaticWindChart: View, Equatable {
    let samples: [WindSample]
    let hourly: Bool
    let domain: ClosedRange<Double>
    let theme: JWPalette

    static func == (lhs: StaticWindChart, rhs: StaticWindChart) -> Bool {
        lhs.samples == rhs.samples && lhs.hourly == rhs.hourly && lhs.domain == rhs.domain
    }

    var body: some View {
        Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", domain.lowerBound),
                    yEnd: .value("mph", sample.speed)
                )
                .foregroundStyle(JWChart.area(JWChart.wind))
                .interpolationMethod(.monotone)
                LineMark(x: .value("t", sample.axis), y: .value("mph", sample.speed))
                    .foregroundStyle(by: .value("series", "Speed"))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
            ForEach(samples) { sample in
                if let gust = sample.gust {
                    LineMark(x: .value("t", sample.axis), y: .value("mph", gust))
                        .foregroundStyle(by: .value("series", "Gust"))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
                }
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: domain)
        .chartForegroundStyleScale(["Speed": JWChart.wind, "Gust": JWChart.orange])
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly, unit: "mph"))
    }
}

private struct StaticCloudChart: View, Equatable {
    let samples: [CloudSample]
    let hourly: Bool
    let theme: JWPalette

    static func == (lhs: StaticCloudChart, rhs: StaticCloudChart) -> Bool {
        lhs.samples == rhs.samples && lhs.hourly == rhs.hourly
    }

    var body: some View {
        Chart {
            ForEach(samples) { sample in
                LineMark(x: .value("t", sample.axis), y: .value("%", sample.value))
                    .foregroundStyle(by: .value("Layer", sample.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
        }
        .chartLegend(.hidden)
        .chartForegroundStyleScale([
            "Low": theme.cloudLow,
            "Mid": theme.cloudMid,
            "High": theme.cloudHigh
        ])
        .chartYScale(domain: 0...100)
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly, unit: "%"))
    }
}

private struct StaticTideChart: View, Equatable {
    let curve: [TideExtreme]
    let hourly: Bool
    let domain: ClosedRange<Double>
    let theme: JWPalette

    static func == (lhs: StaticTideChart, rhs: StaticTideChart) -> Bool {
        lhs.curve == rhs.curve && lhs.hourly == rhs.hourly && lhs.domain == rhs.domain
    }

    var body: some View {
        Chart {
            ForEach(curve) { point in
                AreaMark(
                    x: .value("t", point.time),
                    yStart: .value("base", domain.lowerBound),
                    yEnd: .value("ft", point.value)
                )
                .foregroundStyle(JWChart.area(JWChart.tide))
                .interpolationMethod(.monotone)
                LineMark(x: .value("t", point.time), y: .value("ft", point.value))
                    .foregroundStyle(JWChart.tide)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: domain)
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly, unit: "ft"))
    }
}

// MARK: - Lightweight Live Scrub Overlay (draws rule, dot, and badge without touching Chart)

private struct ChartScrubOverlay: View {
    let proxy: ChartProxy
    let dates: [Date]
    let selectedDate: Date?
    let selectedYValues: [Double]
    let readout: String?
    let legend: [(title: String, color: Color)]
    let theme: JWPalette
    let onSelectDate: ((Date) -> Void)?
    let onSelectIndex: ((Int) -> Void)?

    private static let dotDiameter: CGFloat = 9.4

    var body: some View {
        GeometryReader { geo in
            let plotRect = proxy.plotFrame.map { geo[$0] } ?? geo.frame(in: .local)
            ZStack(alignment: .topLeading) {
                ChartScrubSurface { x in
                    guard !dates.isEmpty, plotRect.width > 0 else { return }
                    let localX = x - plotRect.minX
                    if let onSelectDate {
                        if let date: Date = proxy.value(atX: localX) {
                            onSelectDate(date)
                        }
                    } else if let onSelectIndex {
                        if let date: Date = proxy.value(atX: localX),
                           let idx = ForecastStripSync.nearestIndex(to: date, dates: dates) {
                            onSelectIndex(idx)
                        } else {
                            let idx = ForecastScrub.nearestIndex(x: localX, plotMinX: 0, plotWidth: plotRect.width, count: dates.count)
                            onSelectIndex(idx)
                        }
                    }
                }

                if let selectedDate,
                   let posX = proxy.position(forX: selectedDate),
                   posX.isFinite,
                   plotRect.width > 0 {
                    let clampedX = min(max(posX, 0), plotRect.width)
                    let screenX = plotRect.minX + clampedX
                    Rectangle()
                        .fill(theme.text.opacity(0.85))
                        .frame(width: ForecastLayout.chartRuleWidth, height: plotRect.height)
                        .position(x: screenX, y: plotRect.midY)
                        .allowsHitTesting(false)

                    ForEach(Array(selectedYValues.enumerated()), id: \.offset) { _, yVal in
                        if let posY = proxy.position(forY: yVal), posY.isFinite {
                            let clampedY = min(max(posY, 0), plotRect.height)
                            Circle()
                                .fill(theme.gold)
                                .frame(width: Self.dotDiameter, height: Self.dotDiameter)
                                .position(x: screenX, y: plotRect.minY + clampedY)
                                .allowsHitTesting(false)
                        }
                    }
                }

                chartBadge
                    .padding(.leading, ForecastLayout.badgeLeading)
                    .padding(.top, ForecastLayout.spacingXS)
                    .padding(.trailing, ForecastLayout.spacingS)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var chartBadge: some View {
        if let readout {
            Text(readout)
                .font(ForecastType.readout)
                .monospacedDigit()
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.horizontal, ForecastLayout.pillPaddingH)
                .padding(.vertical, ForecastLayout.pillPaddingV)
                .jwInsetTile()
                .accessibilityAddTraits(.updatesFrequently)
        } else if !legend.isEmpty {
            HStack(spacing: ForecastLayout.legendSpacing) {
                ForEach(legend, id: \.title) { key in
                    HStack(spacing: ForecastLayout.spacingTight) {
                        Circle().fill(key.color).frame(width: ForecastLayout.legendDot, height: ForecastLayout.legendDot)
                        Text(key.title)
                            .font(ForecastType.legend)
                            .foregroundStyle(theme.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ForecastLayout.pillPaddingH)
            .padding(.vertical, ForecastLayout.pillPaddingV)
            .jwInsetTile()
        }
    }
}

private struct ForecastEmptyLine: View {
    let text: String
    let theme: JWPalette

    var body: some View {
        Text(text)
            .font(ForecastType.detail)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, ForecastLayout.spacingXS)
            .accessibilityIdentifier("forecast-empty")
    }
}

// MARK: - Hourly Strip

/// Hour chips under the 48-hour chart. Scrubbing the chart centers the matching
/// chip; dragging the strip moves the chart's rule to the chip in the middle.
private struct HourlyStrip: View, Equatable {
    let rows: [HourRow]
    let mode: String
    let theme: JWPalette
    let selectedIndex: Int?
    let selectedTideDate: Date?
    let onSelectIndex: (Int) -> Void

    @ScaledMetric(relativeTo: .footnote) private var chipWidth = ForecastLayout.hourChipWidth
    @ScaledMetric(relativeTo: .footnote) private var wideChipWidth = ForecastLayout.hourChipWideWidth
    @State private var viewport: CGFloat = 0
    @State private var centeredID: Int?
    @State private var lastCenteredTargetID: Int?
    @State private var ignoreStripUntil = Date.distantPast
    @State private var stripOwnsSelection = false
    @State private var userMovedStrip = false

    static func == (lhs: HourlyStrip, rhs: HourlyStrip) -> Bool {
        lhs.rows == rhs.rows
            && lhs.mode == rhs.mode
            && lhs.selectedIndex == rhs.selectedIndex
            && lhs.selectedTideDate == rhs.selectedTideDate
    }

    private var activeIndex: Int? {
        if let selectedIndex { return selectedIndex }
        if let selectedTideDate {
            return rows.indices.min { lhs, rhs in
                abs(rows[lhs].axisDate.timeIntervalSince(selectedTideDate)) < abs(rows[rhs].axisDate.timeIntervalSince(selectedTideDate))
            }
        }
        return nil
    }

    var body: some View {
        let active = activeIndex
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: ForecastLayout.rowSpacing) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let previous = index > 0 ? rows[index - 1] : nil
                        let selected = active == index
                        chip(row, previous: previous, emphasized: selected || (active == nil && index == 0), selected: selected)
                            .id(row.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, ForecastLayout.spacingXS)
                .padding(.vertical, ForecastLayout.spacingXXS)
            }
            .scrollPosition(id: $centeredID, anchor: .center)
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { viewport = geo.size.width }
                        .onChange(of: geo.size.width) { _, width in viewport = width }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            userMovedStrip = true
                        }
                    }
            )
            .onChange(of: centeredID) { _, id in
                guard userMovedStrip, Date() >= ignoreStripUntil, viewport > 0, let id,
                      let index = rows.firstIndex(where: { $0.id == id }) else { return }
                guard active != index else { return }
                lastCenteredTargetID = id
                stripOwnsSelection = true
                onSelectIndex(index)
            }
            .onChange(of: active) { _, nextIdx in
                if stripOwnsSelection {
                    stripOwnsSelection = false
                    return
                }
                center(index: nextIdx, with: proxy, forceAsync: false)
            }
            .onChange(of: viewport) { _, width in
                guard width > 0 else { return }
                center(index: active, with: proxy, forceAsync: true)
            }
            .onAppear { center(index: active, with: proxy, forceAsync: true) }
        }
    }

    private func center(index: Int?, with proxy: ScrollViewProxy, forceAsync: Bool) {
        guard let index, rows.indices.contains(index) else {
            lastCenteredTargetID = nil
            return
        }
        let id = rows[index].id
        if !forceAsync && lastCenteredTargetID == id { return }
        lastCenteredTargetID = id
        ignoreStripUntil = Date().addingTimeInterval(0.45)
        proxy.scrollTo(id, anchor: .center)
        if forceAsync {
            DispatchQueue.main.async {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    /// Every chip in the strip shares one width. Pressure ("29.91 inHg") gets a wider one.
    private var tileWidth: CGFloat {
        mode == "pressure" ? wideChipWidth : chipWidth
    }

    private var showsConditionIcon: Bool {
        mode == "temp" || mode == "feelslike" || mode == "tides"
    }

    /// Wind keeps the arrow slot on every chip, so an hour without a direction is the same height.
    private var showsIconSlot: Bool {
        showsConditionIcon || mode == "wind"
    }

    /// Modes with a second line reserve it on every chip, so all chips are the same height.
    private var showsSecondaryLine: Bool {
        mode == "precip" || mode == "wind" || mode == "uv" || mode == "niceweather"
    }

    private func chip(_ row: HourRow, previous: HourRow?, emphasized: Bool, selected: Bool) -> some View {
        let markDay = ForecastDisplay.marksNewDay(stamp: row.time, previous: previous?.time)
        let clock = ForecastDisplay.chipClock(clock: row.compactClock, stamp: row.time, markDay: markDay)
        let reading = chipReading(row)
        return VStack(spacing: ForecastLayout.spacingTight) {
            Text(clock)
                .font(ForecastType.time)
                .foregroundStyle(emphasized ? theme.text : theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if showsIconSlot {
                iconSlot(row)
                    .frame(width: ForecastLayout.hourlyIconSize, height: ForecastLayout.hourlyIconSize)
                    .accessibilityHidden(true)
            }
            Text(reading.primary)
                .font(ForecastType.value)
                .monospacedDigit()
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if showsSecondaryLine {
                Text(reading.secondary ?? " ")
                    .font(ForecastType.valueNote)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .opacity(reading.secondary == nil ? 0 : 1)
            }
        }
        .padding(.vertical, ForecastLayout.tilePaddingV)
        .padding(.horizontal, ForecastLayout.hourChipPaddingH)
        .frame(width: tileWidth)
        .jwInsetTile(emphasized: emphasized)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: ForecastLayout.tileRadius, style: .continuous)
                    .strokeBorder(theme.gold, lineWidth: ForecastLayout.chartRuleWidth)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.spoken)
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
        .accessibilityIdentifier(selected ? "hourly-chip-selected" : "hourly-chip")
    }

    /// Meteocon for condition modes. Wind keeps its existing direction arrow (a pointer, not a weather icon).
    @ViewBuilder
    private func iconSlot(_ row: HourRow) -> some View {
        if mode == "wind" {
            if let dir = row.windDir {
                Image(systemName: "location.north.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .rotationEffect(.degrees(WindCompass.arrowDegrees(dir)))
            } else {
                Color.clear
            }
        } else {
            SVGIconView(fileName: row.iconFile, folder: "weather", pointSize: ForecastLayout.hourlyIconSize)
        }
    }

    private func chipReading(_ row: HourRow) -> (primary: String, secondary: String?, spoken: String) {
        let when = ForecastDisplay.chipClock(
            clock: row.compactClock,
            stamp: row.time,
            markDay: true
        )
        switch mode {
        case "precip":
            let amount = ForecastDisplay.inches(row.precip ?? 0)
            let chance = row.precipChance.map { "\($0)%" }
            return (amount, chance, [when, amount, chance].compactMap { $0 }.joined(separator: ", "))
        case "wind":
            let speed = ForecastDisplay.milesPerHour(row.wind)
            let gust = row.windGust.flatMap { $0 >= 1 ? "Gust \(Int($0.rounded()))" : nil }
            let from = row.windDir.map { "from \(WindCompass.label($0))" }
            return (speed, gust, [when, speed, gust, from].compactMap { $0 }.joined(separator: ", "))
        case "uv":
            let value = row.uv.map { "\(Int($0.rounded()))" } ?? "—"
            let band = row.uvLabel.isEmpty ? nil : row.uvLabel
            return (value, band, [when, "UV \(value)", band].compactMap { $0 }.joined(separator: ", "))
        case "humidity":
            let value = ForecastDisplay.percent(row.humidity)
            return (value, nil, "\(when), humidity \(value)")
        case "pressure":
            let value = ForecastDisplay.pressure(hPa: row.pressure)
            return (value, nil, "\(when), \(value)")
        case "cloud":
            let value = ForecastDisplay.cloudPercent(total: row.cloud, low: row.cloudLow, mid: row.cloudMid, high: row.cloudHigh)
            return (value, nil, "\(when), cloud cover \(value)")
        case "feelslike":
            let value = ForecastDisplay.temperature(row.feels)
            return (value, nil, "\(when), feels like \(value)")
        case "snow":
            let value = ForecastDisplay.inches(row.snow ?? 0)
            return (value, nil, "\(when), snow \(value)")
        case "brightness":
            let value = ForecastDisplay.percent(row.brightness)
            return (value, nil, "\(when), brightness \(value)")
        case "niceweather":
            let points = ForecastDisplay.nicePoints(row.niceScore)
            let phrase = ForecastDisplay.niceScore(row.niceScore)
            return (points, points == "—" ? nil : "out of 10", "\(when), nice weather \(phrase)")
        case "moon":
            let value = ForecastDisplay.moonPercent(row.moonPhase)
            return (value, nil, "\(when), moon \(value)")
        default:
            let value = ForecastDisplay.temperature(row.temp)
            return (value, nil, "\(when), \(value)")
        }
    }
}

// MARK: - Lazy 14-Day List

private struct DailyDetailList: View, Equatable {
    let days: [DayRow]
    let theme: JWPalette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expandedID: Int?
    @State private var didApplyLaunchDetail = false
    @ScaledMetric(relativeTo: .body) private var dayColumnWidth = ForecastLayout.dayColumnWidth
    @ScaledMetric(relativeTo: .footnote) private var precipColumnWidth = ForecastLayout.precipColumnWidth
    @ScaledMetric(relativeTo: .headline) private var tempColumnWidth = ForecastLayout.tempColumnWidth

    static func == (lhs: DailyDetailList, rhs: DailyDetailList) -> Bool {
        lhs.days == rhs.days
    }

    var body: some View {
        let span = temperatureSpan
        let stackedLayout = typeSize >= .accessibility1
        LazyVStack(spacing: ForecastLayout.rowSpacing) {
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                if index > 0, index.isMultiple(of: 7) {
                    weekSeparator(index / 7 + 1)
                }
                DailyDayCard(
                    day: day,
                    span: span,
                    expanded: expandedID == day.id,
                    stackedLayout: stackedLayout,
                    dayColumnWidth: dayColumnWidth,
                    precipColumnWidth: precipColumnWidth,
                    tempColumnWidth: tempColumnWidth,
                    theme: theme,
                    onToggle: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            expandedID = (expandedID == day.id) ? nil : day.id
                        }
                    }
                )
                .equatable()
            }
        }
        .onChange(of: days.map(\.id), initial: true) { _, ids in
            guard LaunchArgs.expandsForecastDetail, !didApplyLaunchDetail, let first = ids.first else { return }
            expandedID = first
            didApplyLaunchDetail = true
        }
    }

    /// Lowest low to highest high across the whole list, so range bars share one scale.
    private var temperatureSpan: ClosedRange<Double> {
        let values = (days.compactMap(\.low) + days.compactMap(\.high)).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        return lo...max(hi, lo + 1)
    }

    private func weekSeparator(_ week: Int) -> some View {
        HStack(spacing: ForecastLayout.spacingM) {
            Rectangle().fill(theme.divider).frame(height: ForecastLayout.hairline)
            Text("Week \(week)")
                .font(ForecastType.groupLabel)
                .foregroundStyle(theme.muted)
            Rectangle().fill(theme.divider).frame(height: ForecastLayout.hairline)
        }
        .padding(.vertical, ForecastLayout.spacingXS)
        .padding(.horizontal, ForecastLayout.spacingXS)
        .accessibilityElement(children: .combine)
    }
}

private struct PrecipDropShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midX = rect.midX
        var path = Path()
        path.move(to: CGPoint(x: midX, y: rect.minY + h * 0.06))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.14, y: rect.minY + h * 0.62),
            control1: CGPoint(x: midX - w * 0.08, y: rect.minY + h * 0.28),
            control2: CGPoint(x: rect.minX + w * 0.14, y: rect.minY + h * 0.44)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.maxY - h * 0.06),
            control1: CGPoint(x: rect.minX + w * 0.14, y: rect.minY + h * 0.82),
            control2: CGPoint(x: midX - w * 0.18, y: rect.maxY - h * 0.06)
        )
        path.addCurve(
            to: CGPoint(x: rect.maxX - w * 0.14, y: rect.minY + h * 0.62),
            control1: CGPoint(x: midX + w * 0.18, y: rect.maxY - h * 0.06),
            control2: CGPoint(x: rect.maxX - w * 0.14, y: rect.minY + h * 0.82)
        )
        path.addCurve(
            to: CGPoint(x: midX, y: rect.minY + h * 0.06),
            control1: CGPoint(x: rect.maxX - w * 0.14, y: rect.minY + h * 0.44),
            control2: CGPoint(x: midX + w * 0.08, y: rect.minY + h * 0.28)
        )
        path.closeSubpath()
        return path
    }
}

private struct PrecipSnowflakeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.44
        let branchOffset = r * 0.56
        let branchLength = r * 0.30
        var path = Path()
        for index in 0..<6 {
            let angle = (Double(index) * 60.0 + 30.0) * .pi / 180.0
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            path.move(to: center)
            path.addLine(to: CGPoint(x: center.x + dx * r, y: center.y + dy * r))

            let base = CGPoint(x: center.x + dx * branchOffset, y: center.y + dy * branchOffset)
            for delta in [-48.0, 48.0] {
                let bAngle = angle + delta * .pi / 180.0
                path.move(to: base)
                path.addLine(to: CGPoint(
                    x: base.x + CGFloat(cos(bAngle)) * branchLength,
                    y: base.y + CGFloat(sin(bAngle)) * branchLength
                ))
            }
        }
        return path
    }
}

private struct DailyDayCard: View, Equatable {
    let day: DayRow
    let span: ClosedRange<Double>
    let expanded: Bool
    let stackedLayout: Bool
    let dayColumnWidth: CGFloat
    let precipColumnWidth: CGFloat
    let tempColumnWidth: CGFloat
    let theme: JWPalette
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    static func == (lhs: DailyDayCard, rhs: DailyDayCard) -> Bool {
        lhs.day == rhs.day
            && lhs.span == rhs.span
            && lhs.expanded == rhs.expanded
            && lhs.stackedLayout == rhs.stackedLayout
            && lhs.dayColumnWidth == rhs.dayColumnWidth
            && lhs.precipColumnWidth == rhs.precipColumnWidth
            && lhs.tempColumnWidth == rhs.tempColumnWidth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ForecastLayout.tileStackSpacing) {
            Button(action: onToggle) {
                Group {
                    if stackedLayout {
                        stacked
                    } else {
                        columns
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summarySpoken)
            .accessibilityHint(expanded ? "Hides the rest of this day" : "Shows the rest of this day")
            .accessibilityIdentifier("forecast-day-header")

            if expanded {
                dayDetail
                    .accessibilityIdentifier("forecast-day-detail")
            }
        }
        .padding(.horizontal, ForecastLayout.tilePaddingH)
        .padding(.vertical, ForecastLayout.tilePaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jwInsetTile()
    }

    private var columns: some View {
        HStack(alignment: .center, spacing: ForecastLayout.dayColumnSpacing) {
            dateBlock
                .frame(width: dayColumnWidth, alignment: .leading)
            dayIcon
            precipCue
                .frame(width: precipColumnWidth, alignment: .leading)
            lowLabel
            TemperatureRangeBar(low: day.low, high: day.high, span: span, theme: theme)
            highLabel
            chevron
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: ForecastLayout.spacingS) {
            HStack(spacing: ForecastLayout.spacingM) {
                dayIcon
                dateBlock
                Spacer(minLength: ForecastLayout.spacingS)
                chevron
            }
            HStack(alignment: .center, spacing: ForecastLayout.dayColumnSpacing) {
                lowLabel
                TemperatureRangeBar(low: day.low, high: day.high, span: span, theme: theme)
                highLabel
                precipCue
                    .frame(width: precipColumnWidth, alignment: .trailing)
            }
        }
    }

    private var dayIcon: some View {
        SVGIconView(fileName: day.iconFile, folder: "weather", pointSize: ForecastLayout.dailyIconSize)
            .frame(width: ForecastLayout.dailyIconSize, height: ForecastLayout.dailyIconSize)
            .accessibilityHidden(true)
    }

    private var dateBlock: some View {
        let parts = day.label.split(separator: " ", maxSplits: 1).map(String.init)
        let weekday = parts.first ?? day.label
        let dateLabel = parts.count > 1 ? parts[1] : day.date
        return VStack(alignment: .leading, spacing: 0) {
            Text(weekday)
                .font(ForecastType.dayName)
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(dateLabel)
                .font(ForecastType.dayDate)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .layoutPriority(1)
    }

    private var precipCue: some View {
        let cue = ForecastDisplay.precipCue(chance: day.precipChance, amount: day.precip, snow: day.snowSum)
        return Group {
            if let cue {
                HStack(alignment: .center, spacing: 4) {
                    Group {
                        if cue.kind == .snow {
                            PrecipSnowflakeShape()
                                .stroke(theme.text, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                        } else {
                            PrecipDropShape()
                                .fill(theme.accent)
                        }
                    }
                    .frame(width: 11, height: 11)

                    VStack(alignment: .leading, spacing: 1) {
                        if let chanceText = cue.chanceText {
                            Text(chanceText)
                                .font(ForecastType.cue)
                                .foregroundStyle(cue.kind == .snow ? theme.text : theme.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        if let amountText = cue.amountText {
                            Text(amountText)
                                .font(ForecastType.valueNote)
                                .foregroundStyle(cue.kind == .snow ? theme.text : theme.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .monospacedDigit()
                }
            } else {
                Color.clear
                    .frame(height: 1)
            }
        }
        .accessibilityHidden(true)
    }

    private var lowLabel: some View {
        Text(ForecastDisplay.temperature(day.low))
            .font(ForecastType.valueSecondary)
            .monospacedDigit()
            .foregroundStyle(theme.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: tempColumnWidth, alignment: .trailing)
    }

    private var highLabel: some View {
        Text(ForecastDisplay.temperature(day.high))
            .font(ForecastType.value)
            .monospacedDigit()
            .foregroundStyle(theme.text)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: tempColumnWidth, alignment: .trailing)
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.caption.weight(.bold))
            .foregroundStyle(theme.muted)
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .frame(width: ForecastLayout.chevronWidth)
            .accessibilityHidden(true)
    }

    private var summarySpoken: String {
        let high = ForecastDisplay.temperature(day.high)
        let low = ForecastDisplay.temperature(day.low)
        let cue = ForecastDisplay.precipCue(chance: day.precipChance, amount: day.precip, snow: day.snowSum)?.spoken
        let state = expanded ? "expanded" : "collapsed"
        return [day.fullLabel, day.summary, "high \(high)", "low \(low)", cue, state]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private var dayDetail: some View {
        let rows = detailRows
        return VStack(alignment: .leading, spacing: ForecastLayout.rowSpacing) {
            Rectangle()
                .fill(theme.divider)
                .frame(height: ForecastLayout.hairline)
            if !day.summary.isEmpty {
                Text(day.summary)
                    .font(ForecastType.detailEmphasis)
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows, id: \.label) { row in
                detailLine(row.label, row.value)
            }
        }
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        let stacks = typeSize >= .accessibility1
        return Group {
            if stacks {
                VStack(alignment: .leading, spacing: ForecastLayout.spacingXXS) {
                    Text(label).foregroundStyle(theme.muted)
                    Text(value).foregroundStyle(theme.text)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: ForecastLayout.spacingM) {
                    Text(label)
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: ForecastLayout.spacingS)
                    Text(value)
                        .foregroundStyle(theme.text)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .font(ForecastType.detail)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private var detailRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if day.feelsHigh != nil || day.feelsLow != nil {
            rows.append(("Feels like", ForecastDisplay.temperaturePair(day.feelsHigh, day.feelsLow)))
        }
        if day.snowSum > 0 {
            rows.append(("Snow", ForecastDisplay.inches(day.snowSum, places: day.snowSum >= 0.1 ? 1 : 2)))
        }
        rows.append(("Rain", ForecastDisplay.rainDetail(chance: day.precipChance, amount: day.precip)))
        rows.append(("Wind", ForecastDisplay.windDetail(speed: day.wind, gust: day.gust)))
        if let uv = day.uv {
            let band = Self.uvLabel(uv)
            let number = "\(Int(uv.rounded()))"
            rows.append(("UV", band.isEmpty ? number : "\(number) \(band)"))
        }
        rows.append(("Humidity", ForecastDisplay.percent(day.humidityAvg)))
        if !day.sunriseClock.isEmpty, !day.sunsetClock.isEmpty {
            let rise = ForecastDisplay.timeLabel(day.sunriseClock, stamp: day.sunrise)
            let set = ForecastDisplay.timeLabel(day.sunsetClock, stamp: day.sunset)
            rows.append(("Sun", "\(rise) – \(set)"))
        }
        rows.append(("Pressure", ForecastDisplay.pressure(inHg: day.pressureInHg)))
        rows.append(("Clouds", ForecastDisplay.cloudDetail(low: day.cloudLowAvg, mid: day.cloudMidAvg, high: day.cloudHighAvg)))
        rows.append(("Brightness", ForecastDisplay.percent(day.brightness)))
        rows.append(("Nice weather", ForecastDisplay.niceScore(day.niceScore)))
        rows.append(("Moon", ForecastDisplay.moonPercent(day.moonPhase)))
        return rows
    }

    private static func uvLabel(_ value: Double) -> String {
        guard value.isFinite else { return "Low" }
        if value < 3 { return "Low" }
        if value < 6 { return "Moderate" }
        if value < 8 { return "High" }
        if value < 11 { return "Very high" }
        return "Extreme"
    }
}

/// Day low-to-high bar on the 14-day scale. Uses the chart's Low/High colors.
private struct TemperatureRangeBar: View {
    let low: Double?
    let high: Double?
    let span: ClosedRange<Double>
    let theme: JWPalette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(theme.tile)
                if let segment = segment(width: geo.size.width) {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [JWChart.low("temp"), JWChart.high("temp")],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: segment.width)
                        .offset(x: segment.x)
                }
            }
        }
        .frame(height: ForecastLayout.rangeBarHeight)
        .frame(minWidth: ForecastLayout.rangeBarMinWidth, maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private func segment(width: CGFloat) -> (x: CGFloat, width: CGFloat)? {
        guard let low, let high, low.isFinite, high.isFinite, width > 0 else { return nil }
        let total = max(span.upperBound - span.lowerBound, 1)
        let start = CGFloat(min(max((min(low, high) - span.lowerBound) / total, 0), 1))
        let end = CGFloat(min(max((max(low, high) - span.lowerBound) / total, 0), 1))
        let barWidth = min(max((end - start) * width, ForecastLayout.rangeBarHeight), width)
        return (x: min(start * width, width - barWidth), width: barWidth)
    }
}

struct PlotPoint: Identifiable, Equatable {
    let id: String
    let axis: Date
    let value: Double
}

struct WindSample: Identifiable, Equatable {
    let id: String
    let axis: Date
    let speed: Double
    let gust: Double?
}

struct RangeSample: Identifiable, Equatable {
    let id: String
    let axis: Date
    let high: Double
    let low: Double
}

struct CloudSample: Identifiable, Equatable {
    let id: String
    let axis: Date
    let label: String
    let series: String
    let value: Double
}

private enum ForecastDates {
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }()

    static func axisLabel(_ date: Date, hourly: Bool) -> String {
        ForecastDisplay.axisLabel(date: date, hourly: hourly)
    }
}

private struct ForecastAxisStyle: ViewModifier {
    let theme: JWPalette
    let hourly: Bool
    let unit: String

    func body(content: Content) -> some View {
        content
            .chartPlotStyle { $0.background(.clear) }
            .chartXScale(range: .plotDimension(startPadding: 16, endPadding: 16))
            .jwChartYAxisUnit(unit, color: theme.text.opacity(0.82))
            .chartXAxis {
                AxisMarks(values: .stride(by: hourly ? .hour : .day, count: hourly ? 6 : 2, calendar: ForecastDates.calendar)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: ForecastLayout.chartGridWidth, dash: ForecastLayout.chartGridDash)).foregroundStyle(theme.grid)
                    AxisValueLabel(centered: false, anchor: .top, collisionResolution: .disabled, offsetsMarks: false, horizontalSpacing: 0) {
                        if let date = value.as(Date.self) {
                            Color.clear
                                .frame(width: 1, height: ForecastLayout.xAxisLabelHeight)
                                .overlay(alignment: .top) {
                                    Text(ForecastDates.axisLabel(date, hourly: hourly))
                                        .font(ForecastType.axis)
                                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                        .multilineTextAlignment(.center)
                                        .foregroundStyle(theme.text.opacity(0.92))
                                        .lineLimit(2)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.top, 4)
                                }
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: ForecastLayout.chartGridWidth, dash: ForecastLayout.chartGridDash)).foregroundStyle(theme.grid)
                    AxisValueLabel(horizontalSpacing: 0) {
                        Text(ForecastDisplay.axisValue(value.as(Double.self)))
                            .font(ForecastType.axisValue)
                            .monospacedDigit()
                            .foregroundStyle(theme.text.opacity(0.82))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: ForecastLayout.yAxisValueWidth, alignment: .trailing)
                            .padding(.trailing, ForecastLayout.yAxisTrailingPadding)
                    }
                }
            }
    }
}

/// Horizontal chart scrub that leaves vertical drags to the scroll view, so pull-to-refresh still works.
private struct ChartScrubSurface: UIViewRepresentable {
    var onX: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = UIColor.white.withAlphaComponent(0.001)
        view.accessibilityIdentifier = TabEdgeSwipe.chartScrubIdentifier
        view.isAccessibilityElement = false
        let pan = VerticalDeferringPan()
        let coordinator = context.coordinator
        pan.onX = { [weak pan, weak view] in
            guard let pan, let view else { return }
            coordinator.onX?(pan.location(in: view).x)
        }
        pan.delegate = pan
        view.addGestureRecognizer(pan)
        context.coordinator.pan = pan
        context.coordinator.onX = onX
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onX = onX
    }

    final class Coordinator {
        var onX: ((CGFloat) -> Void)?
        weak var pan: VerticalDeferringPan?
    }
}

private final class VerticalDeferringPan: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    var onX: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        addTarget(self, action: #selector(handle))
    }

    convenience init() { self.init(target: nil, action: nil) }

    @objc private func handle() {
        guard state == .began || state == .changed else { return }
        onX?()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let velocity = velocity(in: view)
        return abs(velocity.x) >= abs(velocity.y)
    }
}
