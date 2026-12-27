import SwiftUI

struct HealthPollenView: View {
    @Environment(WeatherViewModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var plantsOpen = false

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        TabScreenScroll(scrollTo: LaunchArgs.anchor) {
            if model.showsWeatherSkeleton {
                HealthSkeleton().transition(.opacity)
            } else if let weather = model.weather {
                // One stack, not a late first child of the screen's lazy stack.
                // Pollen arrives after the forecast, and a new row inserted above
                // the Health card stays offscreen at the current scroll offset.
                VStack(alignment: .leading, spacing: JWMetrics.sectionGap) {
                    todayCard(weather)
                    if let airUV = airUVCard(weather) {
                        airUV.id("air-uv")
                    }
                    if let pollen = model.pollen, pollenHasReading(pollen) {
                        pollenCard(pollen)
                    }
                }
            } else if let message = model.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.body)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("health-load-error")
            } else {
                Text("Load a location first.")
                    .font(.body)
                    .foregroundStyle(theme.muted)
            }
        }
        .jwSkeletonFade(model.showsWeatherSkeleton)
        .navigationTitle("Health")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func todayCard(_ weather: WeatherBundle) -> some View {
        let health = model.health
        let nice = niceDisplay(health)
        let aq = health?.airQuality ?? AirQualityBreakdown.from(pollen: model.pollen)
        let uv = health?.uv ?? UVHealthSummary.from(weather: weather)
        let comfort = health?.airComfort ?? AirComfortSummary.from(weather: weather)
        let mosquito = health?.mosquito ?? MosquitoSummary.from(weather: weather)
        return WeatherCard(title: "Today", titleStyle: .section) {
            VStack(alignment: .leading, spacing: 0) {
                if let aqi = aq.current {
                    NavigationLink {
                        MethodologySheet(kind: .airQuality, weather: weather, pollen: model.pollen)
                    } label: {
                        airRow(aqi, detail: aq.rowDetail)
                    }
                    .buttonStyle(.plain)
                    hairline
                }
                NavigationLink {
                    MethodologySheet(kind: .uv, weather: weather, pollen: model.pollen)
                } label: {
                    scoreRow(
                        title: "UV",
                        icon: "uv-index",
                        value: uv.label == "No data" ? "—" : uv.label,
                        detail: uv.detail,
                        tint: tone(uv.label)
                    )
                }
                .buttonStyle(.plain)
                hairline
                NavigationLink {
                    MethodologySheet(kind: .airComfort, weather: weather, pollen: model.pollen)
                } label: {
                    scoreRow(
                        title: "Air Comfort",
                        icon: comfort.icon,
                        value: comfort.label == "No data" ? "—" : comfort.label,
                        detail: comfort.detail,
                        tint: tone(comfort.label)
                    )
                }
                .buttonStyle(.plain)
                hairline
                NavigationLink {
                    MethodologySheet(kind: .sinus, weather: weather, pollen: model.pollen)
                } label: {
                    scoreRow(
                        title: "Sinus",
                        symbol: "stethoscope",
                        value: health?.sinusLabel ?? "—",
                        detail: health?.sinusDetail ?? "",
                        tint: tone(health?.sinusLabel ?? "")
                    )
                }
                .buttonStyle(.plain)
                hairline
                if pollenUnavailable {
                    pollenNote
                } else {
                    NavigationLink {
                        MethodologySheet(kind: .allergy, weather: weather, pollen: model.pollen)
                    } label: {
                        scoreRow(
                            title: "Allergy",
                            icon: "pollen",
                            value: health?.allergyLabel ?? "—",
                            detail: allergyDetail(health),
                            tint: tone(health?.allergyLabel ?? "")
                        )
                    }
                    .buttonStyle(.plain)
                }
                hairline
                NavigationLink {
                    MethodologySheet(kind: .mosquito, weather: weather, pollen: model.pollen)
                } label: {
                    scoreRow(
                        title: "Mosquito",
                        icon: "water",
                        iconFolder: "alerts",
                        value: mosquito.label == "No data" ? "—" : mosquito.label,
                        detail: mosquito.detail,
                        tint: tone(mosquito.label)
                    )
                }
                .buttonStyle(.plain)
                hairline
                NavigationLink {
                    MethodologySheet(kind: .nice, weather: weather, pollen: model.pollen)
                } label: {
                    scoreRow(
                        title: "Nice Weather",
                        icon: "clear-day",
                        value: nice.score,
                        detail: nice.label,
                        tint: tone(nice.label.isEmpty ? nice.score : nice.label)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private struct AirUVDayRow: Identifiable {
        var id: String { date }
        let index: Int
        let date: String
        let aqi: DailyAQIItem?
        let uv: DailyUVItem?
    }

    private func airUVCard(_ weather: WeatherBundle) -> AnyView? {
        let aq = model.health?.airQuality ?? AirQualityBreakdown.from(pollen: model.pollen)
        let uv = model.health?.uv ?? UVHealthSummary.from(weather: weather)
        if aq.daily.isEmpty && uv.daily.isEmpty { return nil }

        let aqiByDate = Dictionary(uniqueKeysWithValues: aq.daily.map { ($0.date, $0) })
        let uvByDate = Dictionary(uniqueKeysWithValues: uv.daily.map { ($0.date, $0) })

        var orderedDates: [String] = []
        for item in uv.daily where !orderedDates.contains(item.date) {
            orderedDates.append(item.date)
        }
        for item in aq.daily where !orderedDates.contains(item.date) {
            orderedDates.append(item.date)
        }
        orderedDates.sort()
        let rows = orderedDates.prefix(5).enumerated().map { idx, date in
            AirUVDayRow(index: idx, date: date, aqi: aqiByDate[date], uv: uvByDate[date])
        }
        guard !rows.isEmpty else { return nil }
        let showAQI = !aq.daily.isEmpty

        return AnyView(
            WeatherCard(title: "5-Day Air & UV", titleStyle: .section) {
                ViewThatFits(in: .horizontal) {
                    airUVGrid(rows, showAQI: showAQI).fixedSize(horizontal: true, vertical: false)
                    airUVStacked(rows, showAQI: showAQI)
                }
            }
            .accessibilityIdentifier("air-uv-forecast-card")
        )
    }

    private func airUVGrid(_ rows: [AirUVDayRow], showAQI: Bool) -> some View {
        Grid(alignment: .center, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text(" ")
                    .gridColumnAlignment(.leading)
                if showAQI {
                    columnHeader("AQI")
                }
                columnHeader("UV")
            }
            ForEach(rows) { row in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dayTitle(row.date, index: row.index))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.text)
                        Text(daySubtitle(row.date))
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if showAQI {
                        if let aqi = row.aqi {
                            let tint = JWTone.color(forAQI: aqi.colorToken)
                            HStack(spacing: 4) {
                                Text("\(aqi.value)")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(tint)
                                Text(aqi.shortCategory)
                                    .foregroundStyle(tint)
                            }
                            .font(.subheadline)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text("—")
                                .font(.subheadline)
                                .foregroundStyle(theme.muted)
                        }
                    }
                    if let uv = row.uv {
                        let tint = tone(uv.label)
                        HStack(spacing: 4) {
                            Text("\(uv.peakRounded)")
                                .fontWeight(.semibold)
                                .foregroundStyle(tint)
                            Text(uv.label)
                                .foregroundStyle(tint)
                        }
                        .font(.subheadline)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Text("—")
                            .font(.subheadline)
                            .foregroundStyle(theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(airUVAccessibilityLabel(row, showAQI: showAQI))
            }
        }
    }

    private func airUVStacked(_ rows: [AirUVDayRow], showAQI: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(dayTitle(row.date, index: row.index)) · \(daySubtitle(row.date))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.text)
                    if showAQI {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("AQI")
                                .foregroundStyle(theme.muted)
                            Spacer(minLength: 8)
                            if let aqi = row.aqi {
                                Text("\(aqi.value) \(aqi.shortCategory)")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(JWTone.color(forAQI: aqi.colorToken))
                                    .multilineTextAlignment(.trailing)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("—")
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        .font(.body)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("UV")
                            .foregroundStyle(theme.muted)
                        Spacer(minLength: 8)
                        if let uv = row.uv {
                            Text("\(uv.peakRounded) \(uv.label)")
                                .fontWeight(.semibold)
                                .foregroundStyle(tone(uv.label))
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("—")
                                .foregroundStyle(theme.muted)
                        }
                    }
                    .font(.body)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(airUVAccessibilityLabel(row, showAQI: showAQI))
            }
        }
    }

    private func airUVAccessibilityLabel(_ row: AirUVDayRow, showAQI: Bool) -> String {
        var parts = [dayTitle(row.date, index: row.index)]
        if showAQI {
            if let aqi = row.aqi {
                parts.append("AQI \(aqi.value) \(aqi.category)")
            } else {
                parts.append("AQI unavailable")
            }
        }
        if let uv = row.uv {
            parts.append("UV peak \(uv.peakRounded) \(uv.label)")
        }
        return parts.joined(separator: ", ")
    }

    /// A measured level, including a reported zero ("None"). Missing fields are not a reading.
    private func pollenHasReading(_ pollen: JSONMap) -> Bool {
        let categories = currentCategories(pollen.map("current"), pollen: pollen)
        let days = LogicEngine.shared.pollenForecastDays(pollen)
        return PollenReading.worstLabel(categories.map(\.label) + days.flatMap(dayLabels)) != nil
    }

    /// Pollen has finished loading and nothing was reported. The allergy score needs those readings.
    private var pollenUnavailable: Bool {
        if model.pollenPending { return false }
        guard let pollen = model.pollen else { return true }
        return !pollenHasReading(pollen)
    }

    /// Same slot as the allergy row, so a missing reading does not leave a blank card.
    private var pollenNote: some View {
        HStack(alignment: .center, spacing: 12) {
            SVGIconView(fileName: "pollen.svg", folder: "cards", pointSize: 22)
                .frame(width: 28, height: 28)
            Text("Pollen is unavailable.")
                .font(.subheadline)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pollen-unavailable")
        .accessibilityLabel("Pollen is unavailable.")
    }

    private func pollenCard(_ pollen: JSONMap) -> some View {
        let categories = currentCategories(pollen.map("current"), pollen: pollen)
        let days = LogicEngine.shared.pollenForecastDays(pollen)
        return WeatherCard(title: "Pollen", titleStyle: .section) {
            reportedPollen(categories, days: days, pollen: pollen)
        }
    }

    private func reportedPollen(_ categories: [PollenCategory], days: [JSONMap], pollen: JSONMap) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let dominant = PollenReading.worstLabel(categories.map(\.label)) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Right now")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.muted)
                    Spacer(minLength: 8)
                    Text(dominant)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tone(dominant))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Pollen right now, \(dominant)")
                categoryStrip(categories)
            } else {
                Text("Nothing reported right now.")
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !days.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("5-day")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.muted)
                    forecastBlock(days)
                }
            }

            plantsDisclosure(pollen.map("current"), pollen: pollen)

            Text(sourceCaption(pollen.string("pollen_source")))
                .font(.caption)
                .foregroundStyle(theme.muted)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(theme.divider)
            .frame(height: 1)
    }

    private func airRow(_ reading: USAQIDisplay, detail: String) -> some View {
        let tint = JWTone.color(forAQI: reading.colorToken)
        return scoreRowBar(
            title: "Air quality",
            icon: "smoke",
            value: "\(reading.value)",
            detail: detail,
            tint: tint
        )
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("air-quality-card")
        .accessibilityLabel("Air Quality \(reading.value), \(detail)")
        .accessibilityHint("Shows pollutant details and 5-day forecast")
    }

    private func scoreRow(title: String, symbol: String? = nil, icon: String? = nil, iconFolder: String = "cards", value: String, detail: String, tint: Color) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                scoreRowStack(title: title, symbol: symbol, icon: icon, iconFolder: iconFolder, value: value, detail: detail, tint: tint)
            } else {
                scoreRowBar(title: title, symbol: symbol, icon: icon, iconFolder: iconFolder, value: value, detail: detail, tint: tint)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.isEmpty ? "\(title), \(value)" : "\(title), \(value), \(detail)")
        .accessibilityHint("Shows score details")
    }

    private func scoreRowBar(title: String, symbol: String? = nil, icon: String? = nil, iconFolder: String = "cards", value: String, detail: String, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 12) {
            tileIcon(symbol: symbol, icon: icon, folder: iconFolder)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted)
        }
    }

    private func scoreRowStack(title: String, symbol: String? = nil, icon: String? = nil, iconFolder: String = "cards", value: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                tileIcon(symbol: symbol, icon: icon, folder: iconFolder)
                Text(title)
                    .font(.title3)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.muted)
            }
            if !detail.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(detailLines(detail).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.body)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(value)
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Split "Weed pollen · Windy" so a wrapped separator is not left on its own line.
    private func detailLines(_ detail: String) -> [String] {
        let lines = detail
            .split(separator: "·", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.isEmpty ? [detail] : lines
    }

    private func allergyDetail(_ health: CachedHealth?) -> String {
        guard let health else { return "" }
        if health.allergyLabel == "No data" { return "Pollen unavailable" }
        return health.allergyDetail
    }

    @ViewBuilder
    private func tileIcon(symbol: String? = nil, icon: String? = nil, folder: String = "cards") -> some View {
        if let icon {
            SVGIconView(
                fileName: icon + ".svg",
                folder: folder,
                pointSize: 22,
                contentViewBox: icon == "water" ? "28 42 72 46" : nil
            )
            .frame(width: 28, height: 28)
        } else if let symbol {
            // A font-sized symbol grows with Dynamic Type and paints outside a
            // fixed frame, covering the title. Draw it to a fixed box instead.
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(JWTone.blue)
                .frame(width: 28, height: 28)
        }
    }

    private func niceDisplay(_ health: CachedHealth?) -> (score: String, label: String) {
        (HealthScores.niceScoreText(health?.niceScore), health?.niceLabel ?? "")
    }

    private func tone(_ label: String) -> Color {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "—", "-", "n/a", "none", "no data":
            return theme.muted
        default:
            return JWTone.color(forLabel: label)
        }
    }

    private struct PollenCategory: Identifiable {
        var id: String { name }
        var name: String
        var count: String
        var label: String
        var icon: String
    }

    private func currentCategories(_ current: JSONMap, pollen: JSONMap) -> [PollenCategory] {
        let tree = maxTree(current)
        let grass = current.number("grass_pollen")
        let weed = maxWeed(current)
        return [
            PollenCategory(name: "Tree", count: PollenReading.countText(tree), label: PollenReading.levelText(tree, nullAsNone: nullAsNone(pollen, ["alder_pollen", "birch_pollen", "olive_pollen", "tree_pollen"])), icon: "pollen-tree"),
            PollenCategory(name: "Grass", count: PollenReading.countText(grass), label: PollenReading.levelText(grass, nullAsNone: nullAsNone(pollen, ["grass_pollen"])), icon: "pollen-grass"),
            PollenCategory(name: "Weed", count: PollenReading.countText(weed), label: PollenReading.levelText(weed, nullAsNone: nullAsNone(pollen, ["weed_pollen", "mugwort_pollen", "ragweed_pollen"])), icon: "pollen-weed")
        ]
    }

    private func maxTree(_ current: JSONMap) -> Double? {
        LogicEngine.shared.number("maxAvailablePollen", [[
            current.number("tree_pollen") as Any,
            current.number("alder_pollen") as Any,
            current.number("birch_pollen") as Any,
            current.number("olive_pollen") as Any
        ]])
    }

    private func maxWeed(_ current: JSONMap) -> Double? {
        LogicEngine.shared.number("maxAvailablePollen", [[
            current.number("weed_pollen") as Any,
            current.number("mugwort_pollen") as Any,
            current.number("ragweed_pollen") as Any
        ]])
    }

    private func nullAsNone(_ pollen: JSONMap, _ fields: [String]) -> Bool {
        let flags = pollen.map("pollen_null_display_as_none").map("current")
        return fields.contains { flags.bool($0) }
    }

    @ViewBuilder
    private func categoryStrip(_ items: [PollenCategory]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(items) { item in
                    categoryColumn(item)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    categoryLine(item)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func categoryColumn(_ item: PollenCategory) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                SVGIconView(fileName: item.icon + ".svg", folder: "cards", pointSize: 16)
                    .frame(width: 16, height: 16)
                Text(item.name)
                    .font(.subheadline)
                    .foregroundStyle(theme.muted)
            }
            Text(item.count)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text)
            Text(item.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tone(item.label))
                .fixedSize(horizontal: true, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name) \(item.count), \(item.label)")
    }

    private func categoryLine(_ item: PollenCategory) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.name)
                .foregroundStyle(theme.muted)
            Spacer(minLength: 8)
            Text(item.count)
                .foregroundStyle(theme.text)
            Text(item.label)
                .fontWeight(.semibold)
                .foregroundStyle(tone(item.label))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name) \(item.count), \(item.label)")
    }

    private func dayLabels(_ day: JSONMap) -> [String] {
        ["treeLabel", "grassLabel", "weedLabel"].map { day.string($0) ?? "n/a" }
    }

    @ViewBuilder
    private func forecastBlock(_ days: [JSONMap]) -> some View {
        ViewThatFits(in: .horizontal) {
            forecastGrid(days).fixedSize(horizontal: true, vertical: false)
            forecastStacked(days)
        }
    }

    private func forecastGrid(_ days: [JSONMap]) -> some View {
        Grid(alignment: .center, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text(" ")
                    .gridColumnAlignment(.leading)
                columnHeader("Tree")
                columnHeader("Grass")
                columnHeader("Weed")
            }
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                let index = day.int("index") ?? 0
                let date = day.string("date") ?? ""
                let labels = dayLabels(day)
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dayTitle(date, index: index))
                            .font(.subheadline.weight(.semibold))
                        Text(daySubtitle(date))
                            .font(.caption)
                            .foregroundStyle(theme.muted)
                    }
                    .fixedSize(horizontal: true, vertical: true)
                    .gridColumnAlignment(.leading)
                    levelText(labels[0])
                    levelText(labels[1])
                    levelText(labels[2])
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(dayTitle(date, index: index)), tree \(labels[0]), grass \(labels[1]), weed \(labels[2])")
            }
        }
    }

    private func columnHeader(_ name: String) -> some View {
        Text(name)
            .font(.caption)
            .foregroundStyle(theme.muted)
            .gridColumnAlignment(.center)
    }

    private func levelText(_ label: String) -> some View {
        Text(label)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tone(label))
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .fixedSize(horizontal: true, vertical: true)
            .gridColumnAlignment(.center)
    }

    private func forecastStacked(_ days: [JSONMap]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                let index = day.int("index") ?? 0
                let date = day.string("date") ?? ""
                let labels = dayLabels(day)
                VStack(alignment: .leading, spacing: 4) {
                    Text(dayTitle(date, index: index))
                        .font(.subheadline.weight(.semibold))
                    Text(daySubtitle(date))
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                    ForEach(Array(zip(["Tree", "Grass", "Weed"], labels)), id: \.0) { name, label in
                        HStack(alignment: .firstTextBaseline) {
                            Text(name)
                                .foregroundStyle(theme.muted)
                            Spacer(minLength: 8)
                            Text(label)
                                .fontWeight(.semibold)
                                .foregroundStyle(tone(label))
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.body)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(dayTitle(date, index: index)), tree \(labels[0]), grass \(labels[1]), weed \(labels[2])")
            }
        }
    }

    private func plantsDisclosure(_ current: JSONMap, pollen: JSONMap) -> some View {
        let fields = [
            ("Alder", "alder_pollen"),
            ("Birch", "birch_pollen"),
            ("Olive", "olive_pollen"),
            ("Mugwort", "mugwort_pollen"),
            ("Ragweed", "ragweed_pollen")
        ]
        return DisclosureGroup(isExpanded: $plantsOpen) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(fields, id: \.0) { name, key in
                    let value = current.number(key)
                    let label = PollenReading.levelText(value, nullAsNone: nullAsNone(pollen, [key]))
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(name)
                            .foregroundStyle(theme.muted)
                        Spacer(minLength: 8)
                        Text(PollenReading.countText(value))
                            .foregroundStyle(theme.text)
                        Text(label)
                            .fontWeight(.semibold)
                            .foregroundStyle(tone(label))
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(name) \(PollenReading.countText(value)), \(label)")
                }
            }
            .padding(.top, 8)
        } label: {
            Text("Plants")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
        }
        .tint(theme.muted)
        .accessibilityIdentifier("pollen-plants")
    }

    private func dayTitle(_ date: String, index: Int) -> String {
        if index == 0 { return "Today" }
        if index == 1 { return "Tomorrow" }
        guard let parsed = Self.dayParser.date(from: date) else { return date }
        return Self.weekday.string(from: parsed)
    }

    private func daySubtitle(_ date: String) -> String {
        guard let parsed = Self.dayParser.date(from: date) else { return date }
        return Self.monthDay.string(from: parsed)
    }

    private func sourceCaption(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "google": return "Source · Google"
        case "tomorrow", "tomorrow.io": return "Source · Tomorrow.io"
        case "open-meteo", nil, "": return "Source · Open-Meteo"
        default: return "Source · \(raw!)"
        }
    }

    private static let dayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let weekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter
    }()

    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()
}
