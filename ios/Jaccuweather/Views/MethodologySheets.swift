import SwiftUI

struct MethodologySheet: View {
    enum Kind { case airQuality, uv, airComfort, mosquito, sinus, allergy, nice }
    let kind: Kind
    let weather: WeatherBundle
    let pollen: JSONMap?
    @Environment(\.colorScheme) private var colorScheme

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JWMetrics.sectionGap) {
                switch kind {
                case .airQuality:
                    let aq = AirQualityBreakdown.from(pollen: pollen)
                    if let current = aq.current {
                        let tint = JWTone.color(forAQI: current.colorToken)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(current.value)")
                                .font(.system(size: 34, weight: .bold))
                                .foregroundStyle(tint)
                            Text("US AQI")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        }
                        Text(current.category)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(tint)
                    } else {
                        Text("—")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(theme.muted)
                    }
                    if !aq.pollutants.isEmpty {
                        detailCard(title: "Current Pollutants", icon: "smoke", tint: theme.accent) {
                            ForEach(aq.pollutants) { item in
                                HStack {
                                    Text(item.label)
                                        .foregroundStyle(theme.text)
                                    Spacer()
                                    Text("\(item.valueText) \(item.unit)")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(theme.muted)
                                }
                            }
                        }
                    }
                    if !aq.daily.isEmpty {
                        detailCard(title: "5-Day Peak AQI", icon: "smoke", tint: theme.accent) {
                            ForEach(Array(aq.daily.enumerated()), id: \.element.id) { idx, day in
                                HStack {
                                    Text(dayLabel(day.date, index: idx))
                                        .foregroundStyle(theme.text)
                                    Spacer()
                                    Text("\(day.value) \(day.shortCategory)")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(JWTone.color(forAQI: day.colorToken))
                                }
                            }
                        }
                    }
                    detailCard(title: "US AQI Scale", icon: "smoke", tint: theme.accent) {
                        Text("0–50 Good · 51–100 Moderate · 101–150 Unhealthy for Sensitive Groups · 151–200 Unhealthy · 201–300 Very Unhealthy · 301+ Hazardous.")
                    }
                case .uv:
                    let uv = UVHealthSummary.from(weather: weather)
                    let tint = labelColor(uv.label)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(uv.peakRounded.map { "\($0)" } ?? "—")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(tint)
                        Text(uv.label == "No data" ? "" : uv.label)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(tint)
                    }
                    if let window = uv.windowText {
                        noteCard("UV 3 or higher from \(window) today.")
                    } else if let peak = uv.peak, peak < 3 {
                        noteCard("Peak UV stays below 3 all day.")
                    }
                    if !uv.daily.isEmpty {
                        detailCard(title: "5-Day Peak UV", icon: "uv-index", tint: tint) {
                            ForEach(Array(uv.daily.enumerated()), id: \.element.id) { idx, day in
                                HStack {
                                    Text(dayLabel(day.date, index: idx))
                                        .foregroundStyle(theme.text)
                                    Spacer()
                                    Text("\(day.peakRounded) \(day.label)")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(labelColor(day.label))
                                }
                            }
                        }
                    }
                    detailCard(title: "UV Scale", icon: "uv-index", tint: theme.accent) {
                        Text("0–2 Low · 3–5 Moderate · 6–7 High · 8–10 Very High · 11+ Extreme.")
                    }
                case .airComfort:
                    let comfort = AirComfortSummary.from(weather: weather)
                    let tint = labelColor(comfort.label)
                    Text(comfort.label == "No data" ? "—" : comfort.label)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(tint)
                    if !comfort.detail.isEmpty {
                        Text(comfort.detail)
                            .foregroundStyle(theme.muted)
                    }
                    detailCard(title: "Current Readings", icon: comfort.icon, tint: tint) {
                        if let feels = comfort.feelsLike {
                            metricRow("Feels Like", value: "\(Int(feels.rounded()))°F")
                        }
                        if let dew = comfort.dewPoint {
                            metricRow("Dew Point", value: "\(Int(dew.rounded()))°F")
                        }
                        if let humidity = comfort.humidity {
                            metricRow("Humidity", value: "\(Int(humidity.rounded()))%")
                        }
                        if let wind = comfort.windSpeed {
                            metricRow("Wind", value: "\(Int(wind.rounded())) mph")
                        }
                    }
                    if comfort.feelsLikeMin != nil || comfort.feelsLikeMax != nil || comfort.dewPointMin != nil || comfort.dewPointMax != nil {
                        detailCard(title: "Today\u{2019}s Range", icon: "thermometer", tint: theme.accent) {
                            if let minF = comfort.feelsLikeMin, let maxF = comfort.feelsLikeMax {
                                metricRow("Feels Like", value: "\(Int(minF.rounded()))° to \(Int(maxF.rounded()))°F")
                            }
                            if let minD = comfort.dewPointMin, let maxD = comfort.dewPointMax {
                                metricRow("Dew Point", value: "\(Int(minD.rounded()))° to \(Int(maxD.rounded()))°F")
                            }
                        }
                    }
                    detailCard(title: "Scales", icon: "humidity", tint: theme.accent) {
                        Text("Cold stress (feels like): 45°F and below Chilly · 32°F Freezing · 20°F Very Cold · 0°F Extreme Cold.")
                        Text("Heat stress (feels like): 90°F+ Heat Stress · 100°F+ Dangerous Heat.")
                        Text("Dew point: under 30°F Dry · 30–54°F Comfortable · 55–64°F Humid · 65–69°F Muggy · 70°F+ Oppressive.")
                    }
                case .mosquito:
                    let mosquito = HealthScores.mosquito(from: weather)
                    let tint = labelColor(mosquito.label)
                    Text(mosquito.label == "No data" ? "—" : mosquito.label)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(tint)
                    if !mosquito.detail.isEmpty {
                        Text(mosquito.detail)
                            .foregroundStyle(theme.muted)
                    }
                    detailCard(title: "Today\u{2019}s Factors", icon: "water", folder: "alerts", tint: tint) {
                        if let high = mosquito.highTemp {
                            metricRow("High Temp", value: "\(Int(high.rounded()))°F")
                        }
                        if let hum = mosquito.avgHumidity {
                            metricRow("Avg Humidity", value: "\(Int(hum.rounded()))%")
                        }
                        if let dew = mosquito.dewPoint {
                            metricRow("Dew Point", value: "\(Int(dew.rounded()))°F")
                        }
                        if let wind = mosquito.maxWind {
                            metricRow("Max Wind", value: "\(Int(wind.rounded())) mph")
                        }
                        metricRow("48h Rain", value: String(format: "%.2f\"", mosquito.rain48h))
                    }
                    detailCard(title: "Scoring", icon: "water", folder: "alerts", tint: theme.accent) {
                        Text("Highs below 50°F rate None.")
                        Text("Points: Warm (+1/+2), Humidity/Dew Point (+1/+2), 48h Rain (+1/+2), Calm wind (+1) or Breezy/Windy (−1/−2).")
                        Text("0–1 Low · 2–3 Moderate · 4–5 High · 6+ Very High.")
                    }
                case .sinus:
                    let sinus = HealthScores.sinus(from: weather)
                    Text(sinus.label)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(JWTone.color(forLabel: sinus.label))
                    if !sinus.detail.isEmpty {
                        Text(sinus.detail).foregroundStyle(theme.muted)
                    }
                    noteCard("Falling pressure is the main driver. Humid or rainy conditions and large day-night temperature swings add to it.")
                    detailCard(title: "Pressure", symbol: "arrow.down", tint: JWTone.blue) {
                        bullet("Steady")
                        bullet("Falling")
                        bullet("Falling fast")
                    }
                    detailCard(title: "Humidity and temperature", symbol: "drop.fill", tint: JWTone.blue) {
                        Text("Humid, rain, or a swing over 20°F.")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                    detailCard(title: "Scoring", symbol: "list.bullet", tint: theme.accent) {
                        Text("Falling +2. Falling fast +3. Humid, rain, or swing over 20°F: +1.")
                        Text("0–1 Low · 2 Elevated · 3–4 High.")
                    }
                case .allergy:
                    let allergy = HealthScores.allergy(pollen: pollen, weather: weather)
                    Text(allergy.label)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(JWTone.color(forLabel: allergy.label))
                    if !allergy.detail.isEmpty {
                        Text(allergy.detail).foregroundStyle(theme.muted)
                    }
                    noteCard("Follows the highest pollen count: tree, grass, or weed.")
                    detailCard(title: "Pollen", icon: "pollen", tint: JWTone.green) {
                        bullet("None / Low", result: "Low", resultColor: JWTone.green)
                        bullet("Moderate", result: "Elevated", resultColor: JWTone.yellow)
                        bullet("High / Very high", result: "High", resultColor: JWTone.orange)
                    }
                    detailCard(title: "Wind and rain", symbol: "wind", tint: JWTone.green) {
                        Text("Wind spreads pollen. Rain washes it out. Neither changes the score.")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                    detailCard(title: "Scoring", symbol: "list.bullet", tint: theme.accent) {
                        Text("Grains/m³: 0–20 Low · 20–80 Moderate · 80–200 High · 200+ Very high.")
                    }
                case .nice:
                    let nice = HealthScores.niceWeather(from: weather)
                    if let score = nice.score {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(score)")
                                .font(.system(size: 34, weight: .bold))
                                .foregroundStyle(JWTone.color(forLabel: nice.label))
                            Text("out of 10")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(HealthScores.niceScoreText(score))
                    } else {
                        Text("—")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(JWTone.color(forLabel: nice.label))
                    }
                    Text(nice.label)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(JWTone.color(forLabel: nice.label))
                    Text("Current Components")
                        .font(JWFont.section)
                    ForEach(Array(nice.factors.enumerated()), id: \.offset) { _, factor in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(factor.string("name") ?? "")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(factor.string("value") ?? "")
                                    .font(.subheadline)
                                Text("\(factor.int("points") ?? 0) pts")
                                    .font(.caption)
                                    .foregroundStyle(theme.muted)
                            }
                            Text(factor.string("note") ?? "")
                                .font(.caption)
                                .foregroundStyle(theme.muted)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .jwGlass(.stat)
                    }
                    noteCard("The Nice Weather index starts at 10 and subtracts points for conditions that make outdoor weather less comfortable.")
                }
                Text("Estimates only, not medical advice.")
                    .font(.caption2)
                    .foregroundStyle(theme.faint)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(20)
            .font(.subheadline)
            .foregroundStyle(theme.text)
        }
        .scrollContentBackground(.hidden)
        .jwScreenChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metricRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(theme.text)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(theme.muted)
        }
    }

    private func labelColor(_ label: String) -> Color {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "—", "-", "n/a", "none", "no data":
            return theme.muted
        default:
            return JWTone.color(forLabel: label)
        }
    }

    private func dayLabel(_ date: String, index: Int) -> String {
        if index == 0 { return "Today" }
        if index == 1 { return "Tomorrow" }
        guard let parsed = Self.dayParser.date(from: date) else { return date }
        return Self.weekdayDay.string(from: parsed)
    }

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let weekdayDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter
    }()

    private func noteCard(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .jwGlass(.stat)
    }

    private func detailCard<Content: View>(title: String, symbol: String? = nil, icon: String? = nil, folder: String = "cards", tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let icon {
                    SVGIconView(
                        fileName: icon + ".svg",
                        folder: folder,
                        pointSize: 18,
                        contentViewBox: icon == "water" ? "28 42 72 46" : nil
                    )
                    .frame(width: 20, height: 20)
                } else if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(tint)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            content()
                .font(.subheadline)
                .foregroundStyle(theme.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jwGlass(.stat)
    }

    private func bullet(_ text: String, result: String? = nil, resultColor: Color = .white) -> some View {
        HStack(spacing: 6) {
            Text("•")
            Text(text).foregroundStyle(theme.text)
            if let result {
                Text("→").foregroundStyle(theme.faint)
                Text(result)
                    .fontWeight(.semibold)
                    .foregroundStyle(resultColor)
            }
        }
    }

    private var title: String {
        switch kind {
        case .airQuality: return "Air Quality"
        case .uv: return "UV"
        case .airComfort: return "Air Comfort"
        case .mosquito: return "Mosquito"
        case .sinus: return "Sinus"
        case .allergy: return "Allergy"
        case .nice: return "Nice Weather"
        }
    }
}

struct MoonSheet: View {
    @Environment(WeatherViewModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        let moon = model.moon
        NavigationStack {
            VStack(spacing: 16) {
                Text(moon.emoji).font(.system(size: 72))
                Text(moon.name).font(.title.bold())
                LabeledContent("Moonrise", value: moon.rise)
                LabeledContent("Moonset", value: moon.set)
                LabeledContent("Illumination", value: moon.illumination)
                LabeledContent("Next full", value: moon.nextFull)
                LabeledContent("Next new", value: moon.nextNew)
                Spacer()
            }
            .padding(24)
            .navigationTitle("Moon")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}
