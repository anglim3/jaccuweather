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
    @State private var hourlyMode = ForecastSeries.normalized(LaunchArgs.hourly)
    @State private var dailySeries = ForecastSeries.normalized(LaunchArgs.daily)
    @State private var hourlySelection: Date?
    @State private var dailySelection: Date?
    @State private var hourlyTideSelection: Date?
    @State private var dailyTideSelection: Date?

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        TabScreenScroll(scrollTo: LaunchArgs.anchor, bottomPadding: ForecastLayout.scrollEndPadding) {
            ForecastPanel(title: "48-Hour Forecast") {
                if hourlySkeleton {
                    SeriesMenuSkeleton()
                } else {
                    seriesMenu(selection: $hourlyMode, label: "48-hour chart")
                }
            } content: {
                if hourlySkeleton {
                    HourlyForecastSkeleton().transition(.opacity)
                } else if model.hourlyRows.isEmpty {
                    if let status = forecastStatus {
                        emptyLine(status)
                    }
                } else {
                    chart48
                    HourlyStrip(
                        rows: model.hourlyRows,
                        mode: hourlyMode,
                        theme: theme,
                        selection: hourlyMode == "tides" ? $hourlyTideSelection : $hourlySelection
                    )
                }
            }
            .jwSkeletonFade(hourlySkeleton)
            .id("hourly")

            ForecastPanel(title: "14-Day Forecast") {
                if dailySkeleton {
                    SeriesMenuSkeleton()
                } else {
                    seriesMenu(selection: $dailySeries, label: "14-day chart")
                }
            } content: {
                if dailySkeleton {
                    DailyForecastSkeleton().transition(.opacity)
                } else if model.dailyRows.isEmpty {
                    if model.hourlyRows.isEmpty == false {
                        emptyLine("Daily forecast will appear here.")
                    }
                } else {
                    dailyChart
                    DailyDetailList(days: model.dailyRows, theme: theme)
                        .equatable()
                }
            }
            .jwSkeletonFade(dailySkeleton)
            .id("daily")
            Color.clear
                .frame(height: 1)
                .id("forecast-end")
        }
        .navigationTitle("Forecast")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("forecast-screen")
        .onAppear {
            if LaunchArgs.value("hourly") != nil { hourlyMode = ForecastSeries.normalized(LaunchArgs.hourly) }
            if LaunchArgs.value("daily") != nil { dailySeries = ForecastSeries.normalized(LaunchArgs.daily) }
            applyLaunchScrub()
        }
        .onChange(of: hourlyMode) { _, _ in
            hourlySelection = nil
            hourlyTideSelection = nil
            applyLaunchScrub()
        }
        .onChange(of: dailySeries) { _, _ in
            dailySelection = nil
            dailyTideSelection = nil
        }
        .onChange(of: model.hourlyRows.map(\.id)) { _, _ in applyLaunchScrub() }
    }

    private func applyLaunchScrub() {
        #if DEBUG
        guard let index = LaunchArgs.scrubHour, model.hourlyRows.indices.contains(index) else { return }
        let date = ForecastDates.hour(model.hourlyRows[index].time)
        if hourlyMode == "tides" {
            if hourlyTideSelection != date { hourlyTideSelection = date }
        } else if hourlySelection != date {
            hourlySelection = date
        }
        #endif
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

    @ViewBuilder
    private var chart48: some View {
        if hourlyMode == "tides", let tides = model.tides {
            let curve = Array(tides.curve.prefix(192))
            tideChart(curve, selection: $hourlyTideSelection, hourly: true, readout: tideReadout(hourlyTideSelection, curve: curve))
                .accessibilityIdentifier("hourly-chart")
        } else if hourlyMode == "cloud" {
            cloudChart(samples: hourlyCloudSamples, hourly: true, selection: $hourlySelection, readout: hourlyScrubText)
                .accessibilityIdentifier("hourly-chart")
        } else if hourlyMode == "wind" {
            windChart(model.hourlyRows.map { row in
                WindSample(id: "h\(row.id)", axis: ForecastDates.hour(row.time), speed: row.wind ?? 0, gust: row.windGust ?? 0)
            }, hourly: true, selection: $hourlySelection, readout: hourlyScrubText)
                .accessibilityIdentifier("hourly-chart")
        } else {
            singleSeriesChart(
                hourlyPoints,
                series: hourlyMode,
                hourly: true,
                domain: hourlyYDomain,
                unit: seriesUnit(hourlyMode),
                selection: $hourlySelection,
                readout: hourlyScrubText
            )
            .accessibilityIdentifier("hourly-chart")
        }
    }

    @ViewBuilder
    private var dailyChart: some View {
        if dailySeries == "cloud" {
            cloudChart(samples: dailyCloudSamples, hourly: false, selection: $dailySelection, readout: dailyScrubText)
                .accessibilityIdentifier("daily-chart")
        } else if dailySeries == "tides", let tides = model.tides {
            tideChart(tides.curve, selection: $dailyTideSelection, hourly: false, readout: tideReadout(dailyTideSelection, curve: tides.curve))
                .accessibilityIdentifier("daily-chart")
        } else if dailySeries == "wind" {
            windChart(model.dailyRows.map { day in
                WindSample(id: "d\(day.id)", axis: ForecastDates.day(day.date), speed: day.wind ?? 0, gust: day.gust)
            }, hourly: false, selection: $dailySelection, readout: dailyScrubText)
                .accessibilityIdentifier("daily-chart")
        } else if dailySeries == "temp" || dailySeries == "feelslike" {
            rangeChart(dailyRangeSamples, hourly: false, selection: $dailySelection, readout: dailyScrubText)
                .accessibilityIdentifier("daily-chart")
        } else {
            singleSeriesChart(
                dailyPoints,
                series: dailySeries,
                hourly: false,
                domain: dailyYDomain,
                unit: seriesUnit(dailySeries),
                selection: $dailySelection,
                readout: dailyScrubText
            )
            .accessibilityIdentifier("daily-chart")
        }
    }

    /// Legend and scrub value float on the plot. They never join the layout,
    /// so the chart frame stays put when either appears.
    private func fittedChart<V: View>(
        readout: String?,
        legend keys: [(title: String, color: Color)] = [],
        @ViewBuilder chart: () -> V
    ) -> some View {
        chart()
            .chartLegend(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ForecastLayout.chartHeight)
            .overlay(alignment: .topLeading) {
                chartBadge(readout: readout, keys: keys)
                    .padding(.leading, ForecastLayout.badgeLeading)
                    .padding(.top, ForecastLayout.spacingXS)
                    .padding(.trailing, ForecastLayout.spacingS)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func chartBadge(readout: String?, keys: [(title: String, color: Color)]) -> some View {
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
        } else if !keys.isEmpty {
            legend(keys)
                .padding(.horizontal, ForecastLayout.pillPaddingH)
                .padding(.vertical, ForecastLayout.pillPaddingV)
                .jwInsetTile()
        }
    }

    private func tideChart(_ curve: [TideExtreme], selection: Binding<Date?>, hourly: Bool, readout: String?) -> some View {
        let nearest = selection.wrappedValue.flatMap { nearestTide($0, in: curve) }
        let values = curve.map(\.value)
        let span = chartDomain(values, includeZero: false)
        return fittedChart(readout: readout) {
            Chart {
            ForEach(curve) { point in
                AreaMark(
                    x: .value("t", point.time),
                    yStart: .value("base", span.lowerBound),
                    yEnd: .value("ft", point.value)
                )
                .foregroundStyle(JWChart.area(JWChart.tide))
                .interpolationMethod(.monotone)
                LineMark(x: .value("t", point.time), y: .value("ft", point.value))
                    .foregroundStyle(JWChart.tide)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
            if let nearest {
                RuleMark(x: .value("t", nearest.time))
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartRuleWidth))
                PointMark(x: .value("t", nearest.time), y: .value("ft", nearest.value))
                    .foregroundStyle(theme.gold)
                    .symbolSize(ForecastLayout.chartPointSize)
            }
        }
        .chartYScale(domain: span)
        .chartYAxisLabel("ft")
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly))
        .modifier(DateScrubber(selection: selection))
        }
    }

    private func windChart(_ samples: [WindSample], hourly: Bool, selection: Binding<Date?>, readout: String?) -> some View {
        let axes = ForecastDates.unique(samples.map(\.axis))
        let selected = selection.wrappedValue.flatMap { axis in samples.first { $0.axis == axis } }
        let span = chartDomain(samples.flatMap { sample in
            var values = [sample.speed]
            if let gust = sample.gust { values.append(gust) }
            return values
        }, includeZero: true)
        return fittedChart(readout: readout, legend: [("Speed", JWChart.wind), ("Gust", JWChart.orange)]) {
            Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", span.lowerBound),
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
            if let selected {
                RuleMark(x: .value("t", selected.axis))
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartRuleWidth))
                PointMark(x: .value("t", selected.axis), y: .value("mph", selected.speed))
                    .foregroundStyle(theme.gold)
                    .symbolSize(ForecastLayout.chartPointSize)
                if let gust = selected.gust {
                    PointMark(x: .value("t", selected.axis), y: .value("mph", gust))
                        .foregroundStyle(theme.gold)
                        .symbolSize(ForecastLayout.chartPointSize)
                }
            }
        }
        .chartYScale(domain: span)
        .chartForegroundStyleScale(["Speed": JWChart.wind, "Gust": JWChart.orange])
        .chartYAxisLabel("mph")
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly))
        .modifier(SeriesScrubber(dates: axes, selection: selection))
        }
    }

    private func rangeChart(_ samples: [RangeSample], hourly: Bool, selection: Binding<Date?>, readout: String?) -> some View {
        let axes = ForecastDates.unique(samples.map(\.axis))
        let selected = selection.wrappedValue.flatMap { axis in samples.first { $0.axis == axis } }
        let series = hourly ? hourlyMode : dailySeries
        let highColor = JWChart.high(series)
        let lowColor = JWChart.low(series)
        let span = chartDomain(samples.flatMap { [$0.high, $0.low] }, includeZero: false)
        return fittedChart(readout: readout, legend: [("High", highColor), ("Low", lowColor)]) {
            Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", span.lowerBound),
                    yEnd: .value("high", sample.high)
                )
                .foregroundStyle(by: .value("band", "HighFill"))
                .interpolationMethod(.monotone)
            }
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", span.lowerBound),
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
            if let selected {
                RuleMark(x: .value("t", selected.axis))
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartRuleWidth))
                PointMark(x: .value("t", selected.axis), y: .value("°", selected.high))
                    .foregroundStyle(theme.gold)
                    .symbolSize(ForecastLayout.chartPointSize)
                PointMark(x: .value("t", selected.axis), y: .value("°", selected.low))
                    .foregroundStyle(theme.gold)
                    .symbolSize(ForecastLayout.chartPointSize)
            }
        }
        .chartYScale(domain: span)
        .chartForegroundStyleScale([
            "HighFill": highColor.opacity(0.22),
            "LowFill": lowColor.opacity(0.18),
            "High": highColor,
            "Low": lowColor
        ])
        .chartYAxisLabel("°F")
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly))
        .modifier(SeriesScrubber(dates: axes, selection: selection))
        }
    }

    private func singleSeriesChart(_ samples: [PlotPoint], series: String, hourly: Bool, domain: ClosedRange<Double>?, unit: String, selection: Binding<Date?>, readout: String?) -> some View {
        let axes = ForecastDates.unique(samples.map(\.axis))
        let selected = selection.wrappedValue.flatMap { axis in samples.first { $0.axis == axis } }
        let color = JWChart.line(series)
        let includeZero = domain?.lowerBound == 0 || series == "precip" || series == "snow" || series == "wind"
        let span = domain ?? chartDomain(samples.map(\.value), includeZero: includeZero)
        return fittedChart(readout: readout) {
            Chart {
            ForEach(samples) { sample in
                AreaMark(
                    x: .value("t", sample.axis),
                    yStart: .value("base", span.lowerBound),
                    yEnd: .value("v", sample.value)
                )
                .foregroundStyle(JWChart.area(color))
                .interpolationMethod(.monotone)
                LineMark(x: .value("t", sample.axis), y: .value("v", sample.value))
                    .foregroundStyle(color)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
            if let selected {
                RuleMark(x: .value("t", selected.axis))
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartRuleWidth))
                PointMark(x: .value("t", selected.axis), y: .value("v", selected.value))
                    .foregroundStyle(theme.gold)
                    .symbolSize(ForecastLayout.chartPointSize)
            }
        }
        .chartYScale(domain: span)
        .chartYAxisLabel(unit)
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly))
        .modifier(SeriesScrubber(dates: axes, selection: selection))
        }
    }

    /// One legend style for every chart with more than one line.
    private func legend(_ keys: [(title: String, color: Color)]) -> some View {
        HStack(spacing: ForecastLayout.legendSpacing) {
            ForEach(keys, id: \.title) { key in
                seriesKey(key.title, key.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func seriesKey(_ title: String, _ color: Color) -> some View {
        HStack(spacing: ForecastLayout.spacingTight) {
            Circle().fill(color).frame(width: ForecastLayout.legendDot, height: ForecastLayout.legendDot)
            Text(title)
                .font(ForecastType.legend)
                .foregroundStyle(theme.text)
        }
        .accessibilityElement(children: .combine)
    }

    private func chartDomain(_ values: [Double], includeZero: Bool) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        guard let lo = finite.min(), let hi = finite.max() else { return 0...1 }
        if includeZero {
            return 0...max(hi * 1.12, 0.05)
        }
        let span = max(hi - lo, 1)
        let pad = span * 0.22
        return (lo - pad)...(hi + pad)
    }

    private var forecastStatus: String? {
        if model.isLoading { return nil }
        if let message = model.errorMessage, !message.isEmpty { return message }
        if model.showsPlacePrompt { return nil }
        return "Forecast will appear here."
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(ForecastType.detail)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, ForecastLayout.spacingXS)
            .accessibilityIdentifier("forecast-empty")
    }

    private var hourlyScrubText: String? {
        guard let axis = hourlySelection, let row = model.hourlyRows.first(where: { ForecastDates.sameHour($0.time, axis) }) else { return nil }
        let when = ForecastDisplay.timeLabel(row.clock, stamp: row.time)
        switch hourlyMode {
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

    private var dailyScrubText: String? {
        guard let axis = dailySelection, let day = model.dailyRows.first(where: { ForecastDates.sameDay($0.date, axis) }) else { return nil }
        switch dailySeries {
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

    private func tideReadout(_ date: Date?, curve: [TideExtreme]) -> String? {
        guard let date, let point = nearestTide(date, in: curve) else { return nil }
        return ForecastDisplay.tideReadout(date: point.time, feet: point.value)
    }

    private func nearestTide(_ date: Date, in curve: [TideExtreme]) -> TideExtreme? {
        curve.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
    }

    private func seriesUnit(_ series: String) -> String {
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

    private var hourlyPoints: [PlotPoint] {
        model.hourlyRows.map { row in
            PlotPoint(id: "h\(row.id)", axis: ForecastDates.hour(row.time), value: hourlyValue(row))
        }
    }

    private var dailyPoints: [PlotPoint] {
        model.dailyRows.map { day in
            PlotPoint(id: "d\(day.id)", axis: ForecastDates.day(day.date), value: dailyValue(day))
        }
    }

    private var dailyRangeSamples: [RangeSample] {
        let feels = dailySeries == "feelslike"
        return model.dailyRows.map { day in
            RangeSample(
                id: "r\(day.id)",
                axis: ForecastDates.day(day.date),
                high: (feels ? day.feelsHigh : day.high) ?? 0,
                low: (feels ? day.feelsLow : day.low) ?? 0
            )
        }
    }

    private func hourlyValue(_ row: HourRow) -> Double {
        switch hourlyMode {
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

    private func dailyValue(_ day: DayRow) -> Double {
        switch dailySeries {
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

    private var hourlyYDomain: ClosedRange<Double>? {
        switch hourlyMode {
        case "humidity", "brightness", "moon": return 0...100
        case "niceweather": return 0...10
        case "uv": return 0...max(1, model.hourlyRows.map { $0.uv ?? 0 }.max() ?? 1)
        default: return nil
        }
    }

    private var dailyYDomain: ClosedRange<Double>? {
        switch dailySeries {
        case "humidity", "brightness", "moon": return 0...100
        case "niceweather": return 0...10
        case "uv": return 0...max(1, model.dailyRows.map { $0.uv ?? 0 }.max() ?? 1)
        default: return nil
        }
    }

    private var hourlyCloudSamples: [CloudSample] {
        model.hourlyRows.flatMap { row in
            [
                CloudSample(id: "\(row.id)-low", axis: ForecastDates.hour(row.time), label: row.clock, series: "Low", value: row.cloudLow ?? 0),
                CloudSample(id: "\(row.id)-mid", axis: ForecastDates.hour(row.time), label: row.clock, series: "Mid", value: row.cloudMid ?? 0),
                CloudSample(id: "\(row.id)-high", axis: ForecastDates.hour(row.time), label: row.clock, series: "High", value: row.cloudHigh ?? 0)
            ]
        }
    }

    private var dailyCloudSamples: [CloudSample] {
        model.dailyRows.flatMap { day in
            [
                CloudSample(id: "\(day.id)-low", axis: ForecastDates.day(day.date), label: day.label, series: "Low", value: day.cloudLowAvg),
                CloudSample(id: "\(day.id)-mid", axis: ForecastDates.day(day.date), label: day.label, series: "Mid", value: day.cloudMidAvg),
                CloudSample(id: "\(day.id)-high", axis: ForecastDates.day(day.date), label: day.label, series: "High", value: day.cloudHighAvg)
            ]
        }
    }

    private func cloudChart(samples: [CloudSample], hourly: Bool, selection: Binding<Date?>, readout: String?) -> some View {
        let axes = ForecastDates.unique(samples.map(\.axis))
        let selectedAxis = selection.wrappedValue
        let selected = samples.filter { $0.axis == selectedAxis }
        return fittedChart(readout: readout, legend: [("Low", theme.cloudLow), ("Mid", theme.cloudMid), ("High", theme.cloudHigh)]) {
            Chart {
            ForEach(samples) { sample in
                LineMark(x: .value("t", sample.axis), y: .value("%", sample.value))
                    .foregroundStyle(by: .value("Layer", sample.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartLineWidth, lineCap: .round))
            }
            if let selectedAxis, !selected.isEmpty {
                RuleMark(x: .value("t", selectedAxis))
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: ForecastLayout.chartRuleWidth))
                ForEach(selected) { sample in
                    PointMark(x: .value("t", sample.axis), y: .value("%", sample.value))
                        .foregroundStyle(theme.gold)
                        .symbolSize(ForecastLayout.chartPointSize)
                }
            }
        }
        .chartForegroundStyleScale([
            "Low": theme.cloudLow,
            "Mid": theme.cloudMid,
            "High": theme.cloudHigh
        ])
        .chartYScale(domain: 0...100)
        .chartYAxisLabel("%")
        .modifier(ForecastAxisStyle(theme: theme, hourly: hourly))
        .modifier(SeriesScrubber(dates: axes, selection: selection))
        }
    }

}

/// Hour chips under the 48-hour chart. Scrubbing the chart centers the matching
/// chip; dragging the strip moves the chart's rule to the chip in the middle.
private struct HourlyStrip: View {
    let rows: [HourRow]
    let mode: String
    let theme: JWPalette
    @Binding var selection: Date?
    @ScaledMetric(relativeTo: .footnote) private var chipWidth = ForecastLayout.hourChipWidth
    @ScaledMetric(relativeTo: .footnote) private var wideChipWidth = ForecastLayout.hourChipWideWidth
    @State private var viewport: CGFloat = 0
    @State private var centeredID: Int?
    @State private var ignoreStripUntil = Date.distantPast
    @State private var stripOwnsSelection = false
    @State private var userMovedStrip = false
    /// Parsed once per strip, index-aligned with `rows`.
    private let hourDates: [Date]

    init(rows: [HourRow], mode: String, theme: JWPalette, selection: Binding<Date?>) {
        self.rows = rows
        self.mode = mode
        self.theme = theme
        self._selection = selection
        self.hourDates = rows.map { ForecastDates.hour($0.time) }
    }

    var body: some View {
        let selectedIndex = selection.flatMap { ForecastStripSync.nearestIndex(to: $0, dates: hourDates) }
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: ForecastLayout.rowSpacing) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let previous = index > 0 ? rows[index - 1] : nil
                        let selected = selectedIndex == index
                        chip(row, previous: previous, emphasized: selected || (selectedIndex == nil && index == 0), selected: selected)
                            .id(row.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, ForecastStripSync.sideInset(viewport: viewport, chip: tileWidth))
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
                      let index = rows.firstIndex(where: { $0.id == id }), hourDates.indices.contains(index) else { return }
                let axis = hourDates[index]
                guard selection.map({ abs($0.timeIntervalSince(axis)) > 30 }) ?? true else { return }
                stripOwnsSelection = true
                selection = axis
            }
            .onChange(of: selection) { _, date in
                if stripOwnsSelection {
                    stripOwnsSelection = false
                    return
                }
                center(date, with: proxy)
            }
            .onChange(of: viewport) { _, width in
                guard width > 0 else { return }
                center(selection, with: proxy)
            }
            .onAppear { center(selection, with: proxy) }
        }
    }

    private func center(_ date: Date?, with proxy: ScrollViewProxy) {
        guard let date, let index = ForecastStripSync.nearestIndex(to: date, dates: hourDates) else { return }
        let id = rows[index].id
        ignoreStripUntil = Date().addingTimeInterval(0.45)
        proxy.scrollTo(id, anchor: .center)
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .center)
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
        let clock = ForecastDisplay.chipClock(clock: row.clock, stamp: row.time, markDay: markDay)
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
            clock: row.clock,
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
        VStack(spacing: ForecastLayout.rowSpacing) {
            let span = temperatureSpan
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                if index > 0, index.isMultiple(of: 7) {
                    weekSeparator(index / 7 + 1)
                }
                dayCard(day, span: span)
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

    private func dayCard(_ day: DayRow, span: ClosedRange<Double>) -> some View {
        let expanded = expandedID == day.id
        return VStack(alignment: .leading, spacing: ForecastLayout.tileStackSpacing) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedID = expanded ? nil : day.id
                }
            } label: {
                ViewThatFits(in: .horizontal) {
                    columns(day, span: span, expanded: expanded)
                    stacked(day, span: span, expanded: expanded)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summarySpoken(day, expanded: expanded))
            .accessibilityHint(expanded ? "Hides the rest of this day" : "Shows the rest of this day")
            .accessibilityIdentifier("forecast-day-header")

            if expanded {
                dayDetail(day)
                    .accessibilityIdentifier("forecast-day-detail")
            }
        }
        .padding(.horizontal, ForecastLayout.tilePaddingH)
        .padding(.vertical, ForecastLayout.tilePaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jwInsetTile()
    }

    /// Fixed columns: day, icon, precip, low, range bar, high, chevron. Every
    /// column but the bar has a set width, so rows line up and all rows pick
    /// the same layout from `ViewThatFits`.
    private func columns(_ day: DayRow, span: ClosedRange<Double>, expanded: Bool) -> some View {
        HStack(alignment: .center, spacing: ForecastLayout.dayColumnSpacing) {
            dateBlock(day)
                .frame(width: dayColumnWidth, alignment: .leading)
            dayIcon(day)
            precipCue(day)
                .frame(width: precipColumnWidth, alignment: .leading)
            lowLabel(day)
            TemperatureRangeBar(low: day.low, high: day.high, span: span, theme: theme)
            highLabel(day)
            chevron(expanded: expanded)
        }
    }

    /// Large Dynamic Type: the day on one line, the temperatures and cue below.
    private func stacked(_ day: DayRow, span: ClosedRange<Double>, expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: ForecastLayout.spacingS) {
            HStack(spacing: ForecastLayout.spacingM) {
                dayIcon(day)
                dateBlock(day)
                Spacer(minLength: ForecastLayout.spacingS)
                chevron(expanded: expanded)
            }
            HStack(alignment: .center, spacing: ForecastLayout.dayColumnSpacing) {
                lowLabel(day)
                TemperatureRangeBar(low: day.low, high: day.high, span: span, theme: theme)
                highLabel(day)
                precipCue(day)
                    .frame(width: precipColumnWidth, alignment: .trailing)
            }
        }
    }

    private func dayIcon(_ day: DayRow) -> some View {
        SVGIconView(fileName: day.iconFile, folder: "weather", pointSize: ForecastLayout.dailyIconSize)
            .frame(width: ForecastLayout.dailyIconSize, height: ForecastLayout.dailyIconSize)
            .accessibilityHidden(true)
    }

    private func dateBlock(_ day: DayRow) -> some View {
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

    /// Chance, amount, or snow. Dry days keep the empty column so rows stay aligned.
    private func precipCue(_ day: DayRow) -> some View {
        let cue = ForecastDisplay.precipCue(chance: day.precipChance, amount: day.precip, snow: day.snowSum)
        return Text(cue ?? " ")
            .font(ForecastType.cue)
            .monospacedDigit()
            .foregroundStyle(theme.muted)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .opacity(cue == nil ? 0 : 1)
            .accessibilityHidden(true)
    }

    private func lowLabel(_ day: DayRow) -> some View {
        Text(ForecastDisplay.temperature(day.low))
            .font(ForecastType.valueSecondary)
            .monospacedDigit()
            .foregroundStyle(theme.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: tempColumnWidth, alignment: .trailing)
    }

    private func highLabel(_ day: DayRow) -> some View {
        Text(ForecastDisplay.temperature(day.high))
            .font(ForecastType.value)
            .monospacedDigit()
            .foregroundStyle(theme.text)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: tempColumnWidth, alignment: .trailing)
    }

    private func chevron(expanded: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.caption.weight(.bold))
            .foregroundStyle(theme.muted)
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .frame(width: ForecastLayout.chevronWidth)
            .accessibilityHidden(true)
    }

    private func summarySpoken(_ day: DayRow, expanded: Bool) -> String {
        let high = ForecastDisplay.temperature(day.high)
        let low = ForecastDisplay.temperature(day.low)
        let cue = ForecastDisplay.precipCue(chance: day.precipChance, amount: day.precip, snow: day.snowSum)
        let state = expanded ? "expanded" : "collapsed"
        return [day.fullLabel, day.summary, "high \(high)", "low \(low)", cue, state]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private func dayDetail(_ day: DayRow) -> some View {
        let rows = detailRows(day)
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

    private func detailRows(_ day: DayRow) -> [(label: String, value: String)] {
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
            let band = LogicEngine.shared.uvLabel(uv)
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

struct PlotPoint: Identifiable {
    let id: String
    let axis: Date
    let value: Double
}

struct WindSample: Identifiable {
    let id: String
    let axis: Date
    let speed: Double
    let gust: Double?
}

struct RangeSample: Identifiable {
    let id: String
    let axis: Date
    let high: Double
    let low: Double
}

struct CloudSample: Identifiable {
    let id: String
    let axis: Date
    let label: String
    let series: String
    let value: Double
}

private enum ForecastDates {
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    private static let hourParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter
    }()

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Each distinct trimmed string is parsed once. Bodies and scrub ticks call
    /// these for every sample, so the formatters stay off the hot path.
    private final class Memo {
        private var values: [String: Date] = [:]
        private let lock = NSLock()
        private let limit = 4096

        func value(for key: String, parse: (String) -> Date?) -> Date {
            lock.lock()
            if let cached = values[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()
            let parsed = parse(key) ?? .distantPast
            lock.lock()
            if values.count >= limit { values.removeAll(keepingCapacity: true) }
            values[key] = parsed
            lock.unlock()
            return parsed
        }
    }

    private static let hourMemo = Memo()
    private static let dayMemo = Memo()

    static func hour(_ iso: String) -> Date {
        hourMemo.value(for: String(iso.prefix(16))) { hourParser.date(from: $0) }
    }

    static func day(_ ymd: String) -> Date {
        dayMemo.value(for: String(ymd.prefix(10))) { dayParser.date(from: $0) }
    }

    static func sameHour(_ iso: String, _ date: Date) -> Bool {
        abs(hour(iso).timeIntervalSince(date)) < 60
    }

    static func sameDay(_ ymd: String, _ date: Date) -> Bool {
        abs(day(ymd).timeIntervalSince(date)) < 12 * 3600
    }

    static func unique(_ dates: [Date]) -> [Date] {
        var seen = Set<TimeInterval>()
        return dates.filter { seen.insert($0.timeIntervalSince1970).inserted }
    }

    static func axisLabel(_ date: Date, hourly: Bool) -> String {
        ForecastDisplay.axisLabel(date: date, hourly: hourly)
    }
}

private struct ForecastAxisStyle: ViewModifier {
    let theme: JWPalette
    let hourly: Bool

    func body(content: Content) -> some View {
        content
            .chartPlotStyle { $0.background(.clear) }
            .chartXAxis {
                AxisMarks(values: .stride(by: hourly ? .hour : .day, count: hourly ? 6 : 2, calendar: ForecastDates.calendar)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: ForecastLayout.chartGridWidth, dash: ForecastLayout.chartGridDash)).foregroundStyle(theme.grid)
                    AxisValueLabel(centered: true) {
                        if let date = value.as(Date.self) {
                            Text(ForecastDates.axisLabel(date, hourly: hourly))
                                .font(ForecastType.axis)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(theme.text.opacity(0.92))
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                                .frame(height: ForecastLayout.xAxisLabelHeight, alignment: .top)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: ForecastLayout.chartGridWidth, dash: ForecastLayout.chartGridDash)).foregroundStyle(theme.grid)
                    AxisValueLabel {
                        Text(ForecastDisplay.axisValue(value.as(Double.self)))
                            .font(ForecastType.axisValue)
                            .monospacedDigit()
                            .foregroundStyle(theme.text.opacity(0.82))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: ForecastLayout.yAxisValueWidth, alignment: .trailing)
                    }
                }
            }
    }
}

private struct SeriesScrubber: ViewModifier {
    let dates: [Date]
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        content.chartOverlay { proxy in
            GeometryReader { geo in
                ChartScrubSurface { x in
                    guard !dates.isEmpty else { return }
                    let frame = proxy.plotFrame.map { geo[$0] } ?? geo.frame(in: .local)
                    guard frame.width > 0 else { return }
                    let localX = x - frame.minX
                    if let date: Date = proxy.value(atX: localX) {
                        let nearest = dates.min {
                            abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date))
                        }
                        if selection != nearest { selection = nearest }
                    } else {
                        let index = ForecastScrub.nearestIndex(x: localX, plotMinX: 0, plotWidth: frame.width, count: dates.count)
                        let nearest = dates[index]
                        if selection != nearest { selection = nearest }
                    }
                }
            }
        }
    }
}

private struct DateScrubber: ViewModifier {
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        content.chartOverlay { proxy in
            GeometryReader { geo in
                ChartScrubSurface { x in
                    guard let plot = proxy.plotFrame else { return }
                    let frame = geo[plot]
                    let localX = x - frame.minX
                    if let date: Date = proxy.value(atX: localX) {
                        selection = date
                    }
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
