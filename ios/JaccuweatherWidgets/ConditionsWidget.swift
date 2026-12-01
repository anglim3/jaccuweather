import SwiftUI
import UIKit
import WidgetKit

struct ConditionsEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetConditionsSnapshot?
    /// Set when a place is chosen but neither WeatherKit nor Open-Meteo returned a reading.
    let unavailablePlaceName: String?
}

struct ConditionsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ConditionsEntry {
        ConditionsEntry(date: Date(), snapshot: .gallery, unavailablePlaceName: nil)
    }

    /// Fast path: no network. Uses the App Group snapshot when it is this widget's place.
    func snapshot(for configuration: PlaceWidgetIntent, in context: Context) async -> ConditionsEntry {
        let place = Self.chosenPlace(configuration)
        let stored = WidgetSnapshotStore.load()
        if let stored, WidgetTimelineLoader.snapshotBelongsToWidget(stored, place: place) {
            return ConditionsEntry(date: Date(), snapshot: stored, unavailablePlaceName: nil)
        }
        if context.isPreview {
            let sample = place.map(WidgetConditionsSnapshot.preview(for:)) ?? .gallery
            return ConditionsEntry(date: Date(), snapshot: sample, unavailablePlaceName: nil)
        }
        if let place {
            return ConditionsEntry(
                date: Date(),
                snapshot: .shell(
                    locationId: place.id,
                    locationName: place.name,
                    latitude: place.latitude,
                    longitude: place.longitude
                ),
                unavailablePlaceName: nil
            )
        }
        return ConditionsEntry(date: Date(), snapshot: nil, unavailablePlaceName: nil)
    }

    /// Every reload tries WeatherKit (Open-Meteo when it fails) for this widget's place,
    /// then lays out one entry now and one per upcoming hour so the shown hour,
    /// temperature, and condition advance without another network call.
    func timeline(for configuration: PlaceWidgetIntent, in context: Context) async -> Timeline<ConditionsEntry> {
        let now = Date()
        let loaded = await WidgetTimelineLoader.load(place: Self.chosenPlace(configuration))
        let reload = WidgetTimelinePlan.reloadDate(now: now, outcome: loaded.outcome)
        guard let snapshot = loaded.snapshot else {
            let entry = ConditionsEntry(date: now, snapshot: nil, unavailablePlaceName: loaded.unavailablePlaceName)
            return Timeline(entries: [entry], policy: .after(reload))
        }
        // Hourly entries only for a reading fetched just now. A stale fallback stays one entry.
        let steps = loaded.outcome == .live
            ? WidgetTimelinePlan.steps(from: snapshot, now: now)
            : [WidgetTimelinePlan.Step(date: now, snapshot: snapshot)]
        let entries = steps.map { ConditionsEntry(date: $0.date, snapshot: $0.snapshot, unavailablePlaceName: nil) }
        return Timeline(entries: entries, policy: .after(reload))
    }

    /// The place from Edit Widget. Debug builds can also read a JSON stand-in
    /// while the App Group container is forced off.
    static func chosenPlace(_ configuration: PlaceWidgetIntent) -> WidgetPlace? {
        if let place = configuration.place { return place }
        #if DEBUG
        return WidgetPlace.debugOverride()
        #else
        return nil
        #endif
    }
}

enum WidgetTimelineLoader {
    struct Loaded {
        var snapshot: WidgetConditionsSnapshot?
        var unavailablePlaceName: String?
        var outcome: WidgetReloadOutcome
    }

    /// A chosen place is always loaded live (WeatherKit, then Open-Meteo). With no chosen
    /// place the widget follows the app: the snapshot's own coordinates are loaded live.
    /// A fresh App Group snapshot never skips that fetch. It is only the fallback when
    /// the fetch fails inside the stale window, and only when it is this widget's place.
    /// Only a snapshot that already represents the place is written back.
    static func load(place: WidgetPlace?) async -> Loaded {
        let stored = WidgetSnapshotStore.load()
        let matches = stored.map { snapshotBelongsToWidget($0, place: place) } ?? false
        switch WidgetTimelinePlan.decideTimeline(hasSnapshot: stored != nil, hasConfiguredPlace: place != nil) {
        case .fetchConfiguredPlace:
            guard let place else { return Loaded(snapshot: nil, unavailablePlaceName: nil, outcome: .none) }
            if let stored, matches {
                return await refreshLive(base: stored, writeBack: true, fallback: stored, place: place)
            }
            let shell = WidgetConditionsSnapshot.shell(
                locationId: place.id,
                locationName: place.name,
                latitude: place.latitude,
                longitude: place.longitude
            )
            return await refreshLive(base: shell, writeBack: false, fallback: nil, place: place)
        case .refreshSnapshot:
            guard let stored else { return Loaded(snapshot: nil, unavailablePlaceName: nil, outcome: .none) }
            return await refreshLive(base: stored, writeBack: true, fallback: stored, place: nil)
        default:
            return Loaded(snapshot: nil, unavailablePlaceName: place?.name, outcome: .none)
        }
    }

    /// The snapshot belongs to this widget when there is no chosen place, or the coordinates match.
    static func snapshotBelongsToWidget(_ stored: WidgetConditionsSnapshot, place: WidgetPlace?) -> Bool {
        guard let place else { return true }
        return WidgetTimelinePlan.samePlace(
            snapshotLatitude: stored.latitude,
            snapshotLongitude: stored.longitude,
            snapshotLocationId: stored.locationId,
            placeLatitude: place.latitude,
            placeLongitude: place.longitude,
            placeId: place.id
        )
    }

    private static func refreshLive(
        base: WidgetConditionsSnapshot,
        writeBack: Bool,
        fallback: WidgetConditionsSnapshot?,
        place: WidgetPlace?
    ) async -> Loaded {
        if let refreshed = await WidgetCurrentRefresh.refresh(base) {
            if writeBack {
                WidgetSnapshotStore.save(refreshed, reloadWidgets: false)
            }
            return Loaded(snapshot: refreshed, unavailablePlaceName: nil, outcome: .live)
        }
        if let fallback,
           WidgetTimelinePlan.afterFailedRefresh(
               hasConfiguredPlace: place != nil,
               withinStaleWindow: fallback.age < WidgetConditionsSnapshot.showStaleUntil
           ) == .keepStaleSnapshot {
            return Loaded(snapshot: fallback, unavailablePlaceName: nil, outcome: .fallback)
        }
        return Loaded(snapshot: nil, unavailablePlaceName: place?.name, outcome: .none)
    }
}

struct ConditionsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetSnapshotStore.kind, intent: PlaceWidgetIntent.self, provider: ConditionsProvider()) { entry in
            ConditionsWidgetView(entry: entry)
        }
        .configurationDisplayName("Current conditions")
        .description("Temperature, sky, and the next hours for a place you choose.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

// MARK: Shared pieces

/// Flat card color, the same as the app's cards: navy field, faint white fill, and the
/// flat sky-blue overlay. No gradient and no glow.
struct WidgetFlatBackground: View {
    var body: some View {
        ZStack {
            WidgetHorizon.background
            Color.white.opacity(0.06)
            Color(red: 0.36, green: 0.58, blue: 0.86).opacity(0.26)
        }
    }
}

/// Meteocon PNGs from the widget bundle's `Meteocons` folder. No WebKit, no SVG.
enum MeteoconStore {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(named name: String) -> UIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Meteocons"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}

/// A Meteocon for a WMO code. Full color when the widget renders in full color; tinted
/// when the system recolors it (Lock Screen, tinted Home Screen).
struct MeteoconImage: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    var code: Int?
    var isDay: Bool
    var size: CGFloat

    var body: some View {
        Group {
            if let image = MeteoconStore.image(named: WidgetMeteocon.fileName(code: code, isDay: isDay)) {
                icon(image)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func icon(_ image: UIImage) -> some View {
        if renderingMode == .fullColor {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else if #available(iOS 18.0, *) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .widgetAccentedRenderingMode(.desaturated)
                .scaledToFit()
                .widgetAccentable()
        } else {
            Image(uiImage: image.withRenderingMode(.alwaysTemplate))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .widgetAccentable()
        }
    }
}

/// Faint white fill with a thin light border: the app's metric tile.
private struct WidgetTileBackground: ViewModifier {
    var fullColor: Bool

    func body(content: Content) -> some View {
        content.background {
            if fullColor {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    }
            }
        }
    }
}

// MARK: View

struct ConditionsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    var entry: ConditionsEntry

    static let legalURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")

    /// Full-color home widgets, and any accessory context that still paints a background.
    private var fullColor: Bool {
        showsBackground && renderingMode == .fullColor && family != .accessoryInline
    }

    private var titleColor: Color {
        fullColor ? WidgetHorizon.text : .primary
    }

    private var mutedColor: Color {
        fullColor ? WidgetHorizon.muted : .secondary
    }

    private var contentPadding: EdgeInsets {
        switch family {
        case .systemSmall:
            return EdgeInsets(top: 12, leading: 12, bottom: 10, trailing: 12)
        case .systemMedium:
            return EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)
        case .systemLarge:
            return EdgeInsets(top: 16, leading: 16, bottom: 14, trailing: 16)
        case .accessoryRectangular:
            return EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        default:
            return EdgeInsets()
        }
    }

    var body: some View {
        content
            .padding(contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .containerBackground(for: .widget) { background }
    }

    private var alignment: Alignment {
        switch family {
        case .accessoryCircular, .accessoryInline:
            return .center
        default:
            return .leading
        }
    }

    @ViewBuilder
    private var background: some View {
        switch family {
        case .accessoryInline, .accessoryRectangular:
            Color.clear
        case .accessoryCircular:
            AccessoryWidgetBackground()
        default:
            WidgetFlatBackground()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = entry.snapshot {
            populated(snapshot)
        } else if let name = entry.unavailablePlaceName {
            unavailable(name)
        } else {
            configurePrompt
        }
    }

    @ViewBuilder
    private func populated(_ snapshot: WidgetConditionsSnapshot) -> some View {
        switch family {
        case .systemLarge:
            large(snapshot)
        case .systemMedium:
            medium(snapshot)
        case .accessoryCircular:
            circular(snapshot)
        case .accessoryRectangular:
            rectangular(snapshot)
        case .accessoryInline:
            inline(snapshot)
        default:
            small(snapshot)
        }
    }

    // MARK: Home Screen

    private func small(_ snapshot: WidgetConditionsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(snapshot.locationName)
                .font(WidgetHorizon.placeFont(size: 15))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(alignment: .center, spacing: 4) {
                Text(degrees(snapshot.temperatureF))
                    .font(WidgetHorizon.tempFont(size: 42))
                    .tracking(-1.4)
                    .foregroundStyle(titleColor)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .widgetAccentable()
                Spacer(minLength: 0)
                MeteoconImage(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 40)
            }
            if !snapshot.conditionText.isEmpty {
                Text(snapshot.conditionText)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 3) {
                    summaryBar(snapshot)
                    if snapshot.usesAppleWeather == true { attribution(link: false) }
                }
                summaryBar(snapshot)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(snapshot))
    }

    private func medium(_ snapshot: WidgetConditionsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(snapshot.locationName)
                    .font(WidgetHorizon.placeFont(size: 17))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                if snapshot.usesAppleWeather == true { attribution(link: true) }
            }
            HStack(alignment: .center, spacing: 8) {
                Text(degrees(snapshot.temperatureF))
                    .font(WidgetHorizon.tempFont(size: 38))
                    .tracking(-1.4)
                    .foregroundStyle(titleColor)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .widgetAccentable()
                MeteoconImage(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    if !snapshot.conditionText.isEmpty {
                        Text(snapshot.conditionText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    if let range = highLow(snapshot) {
                        Text(range)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(mutedColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            hourlySection(snapshot, columns: 5, rows: 1, showChance: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(snapshot))
    }

    private func large(_ snapshot: WidgetConditionsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.locationName)
                .font(WidgetHorizon.placeFont(size: 24))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(alignment: .center, spacing: 10) {
                Text(degrees(snapshot.temperatureF))
                    .font(WidgetHorizon.tempFont(size: 58))
                    .tracking(-2)
                    .foregroundStyle(titleColor)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .widgetAccentable()
                MeteoconImage(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    if !snapshot.conditionText.isEmpty {
                        Text(snapshot.conditionText)
                            .font(.headline.weight(.medium))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    if let range = highLow(snapshot) {
                        Text(range)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(mutedColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            chipRow(snapshot)
            hourlySection(snapshot, columns: 5, rows: 2, showChance: true)
            if snapshot.usesAppleWeather == true {
                attribution(link: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(snapshot))
    }

    /// Equal tiles: every one has the same width and height, whatever it shows.
    /// Missing hours stay as empty slots so the grid never reflows.
    @ViewBuilder
    private func hourlySection(_ snapshot: WidgetConditionsSnapshot, columns: Int, rows: Int, showChance: Bool) -> some View {
        let slots = snapshot.upcomingSlots(after: entry.date, limit: columns * rows)
        if slots.isEmpty {
            if !snapshot.nextHoursHint.isEmpty {
                Text(snapshot.nextHoursHint)
                    .font(.caption2)
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            Spacer(minLength: 0)
        } else {
            GeometryReader { proxy in
                let gap: CGFloat = 5
                let width = (proxy.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
                let height = min((proxy.size.height - gap * CGFloat(rows - 1)) / CGFloat(rows), 84)
                VStack(spacing: gap) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<columns, id: \.self) { column in
                                let index = row * columns + column
                                hourTile(index < slots.count ? slots[index] : nil, showChance: showChance)
                                    .frame(width: width, height: height)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func hourTile(_ slot: WidgetHourSlot?, showChance: Bool) -> some View {
        if let slot {
            VStack(spacing: 2) {
                Text(slot.label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                MeteoconImage(code: slot.weatherCode, isDay: slot.isDay, size: showChance ? 32 : 30)
                Text(degrees(slot.temperatureF))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if showChance {
                    Text(chanceText(slot.precipChance))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(fullColor ? WidgetHorizon.accent : mutedColor)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(WidgetTileBackground(fullColor: fullColor))
        } else {
            Color.clear
        }
    }

    /// Rain chance shows from 20%, like the older hint line. Blank keeps the tile height.
    private func chanceText(_ chance: Int?) -> String {
        guard let chance, chance >= 20 else { return " " }
        return "\(chance)%"
    }

    // MARK: Lock Screen

    private func circular(_ snapshot: WidgetConditionsSnapshot) -> some View {
        VStack(spacing: 1) {
            MeteoconImage(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 26)
            Text(degrees(snapshot.temperatureF))
                .font(.system(size: 14, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .widgetAccentable()
        }
        .accessibilityLabel(spoken(snapshot))
    }

    private func rectangular(_ snapshot: WidgetConditionsSnapshot) -> some View {
        HStack(spacing: 8) {
            MeteoconImage(code: snapshot.weatherCode, isDay: snapshot.isDay, size: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text(snapshot.locationName)
                    .font(WidgetHorizon.placeFont(size: 12))
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(degrees(snapshot.temperatureF))
                        .font(WidgetHorizon.tempFont(size: 22))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .widgetAccentable()
                    Text(snapshot.conditionText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(mutedColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text(detailLine(snapshot))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(snapshot))
    }

    /// Text only: the inline family has no room for a Meteocon and never uses an SF Symbol.
    private func inline(_ snapshot: WidgetConditionsSnapshot) -> some View {
        Text("\(degrees(snapshot.temperatureF)) \(snapshot.conditionText)")
            .widgetAccentable()
            .accessibilityLabel(spoken(snapshot))
    }

    // MARK: Empty and error

    @ViewBuilder
    private var configurePrompt: some View {
        let hint = "Touch and hold, tap Edit Widget, then pick a city or enter coordinates."
        switch family {
        case .accessoryCircular:
            VStack(spacing: 0) {
                Text("Choose")
                Text("place")
            }
            .font(.caption2.weight(.semibold))
            .accessibilityLabel("Choose a place. \(hint)")
        case .accessoryInline:
            Text("Choose a place")
                .accessibilityLabel("Choose a place. \(hint)")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Choose a place")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("Edit this widget")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Choose a place. \(hint)")
        default:
            VStack(alignment: .leading, spacing: 6) {
                MeteoconImage(code: 2, isDay: true, size: family == .systemSmall ? 36 : 48)
                Text("Choose a place")
                    .font(WidgetHorizon.placeFont(size: family == .systemSmall ? 17 : 22))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                Text(hint)
                    .font(family == .systemSmall ? .caption2 : .footnote)
                    .foregroundStyle(mutedColor)
                    .lineLimit(4)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Choose a place. \(hint)")
        }
    }

    @ViewBuilder
    private func unavailable(_ name: String) -> some View {
        switch family {
        case .accessoryCircular:
            Text("—")
                .font(.title3.weight(.semibold))
                .accessibilityLabel("Couldn't load weather for \(name)")
        case .accessoryInline:
            Text(name)
                .accessibilityLabel("Couldn't load weather for \(name)")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("Couldn't load weather")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Couldn't load weather for \(name)")
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(name)
                    .font(WidgetHorizon.placeFont(size: family == .systemSmall ? 15 : 20))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                Text("Couldn't load weather")
                    .font(.headline.weight(.medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Couldn't load weather for \(name)")
        }
    }

    // MARK: Pieces

    /// Apple Weather credit. The legal page link works in medium and large widgets only.
    @ViewBuilder
    private func attribution(link: Bool) -> some View {
        let label = Text("Apple Weather")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(fullColor ? WidgetHorizon.faint : mutedColor)
            .lineLimit(1)
        if link, let url = Self.legalURL {
            Link(destination: url) { label }
        } else {
            label
        }
    }

    @ViewBuilder
    private func summaryBar(_ snapshot: WidgetConditionsSnapshot) -> some View {
        let bits = summaryBits(snapshot)
        if !bits.isEmpty {
            WidgetGlassLabel(
                text: bits.joined(separator: "  "),
                fullColor: fullColor,
                foreground: fullColor ? WidgetHorizon.text : mutedColor
            )
        }
    }

    @ViewBuilder
    private func chipRow(_ snapshot: WidgetConditionsSnapshot) -> some View {
        let bits = chipBits(snapshot)
        if !bits.isEmpty {
            HStack(spacing: 6) {
                ForEach(bits, id: \.self) { bit in
                    WidgetGlassLabel(text: bit, fullColor: fullColor, foreground: titleColor)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        }
    }

    /// Compact high and low, with the rain chance when there is one.
    private func summaryBits(_ snapshot: WidgetConditionsSnapshot) -> [String] {
        var bits: [String] = []
        if let range = highLow(snapshot) {
            bits.append(range)
        }
        if let chance = snapshot.precipChance, chance >= 20 {
            bits.append("\(chance)%")
        }
        return bits
    }

    private func chipBits(_ snapshot: WidgetConditionsSnapshot) -> [String] {
        var bits: [String] = []
        if snapshot.feelsLikeF != nil {
            bits.append("Feels \(degrees(snapshot.feelsLikeF))")
        }
        if let chance = snapshot.precipChance {
            bits.append("Rain \(chance)%")
        }
        if let humidity = snapshot.humidityPercent, humidity.isFinite {
            bits.append("Humidity \(Int(humidity.rounded()))%")
        }
        return bits
    }

    /// "68°/54°", the same form as the Now tab.
    private func highLow(_ snapshot: WidgetConditionsSnapshot) -> String? {
        guard snapshot.highF != nil || snapshot.lowF != nil else { return nil }
        return "\(degrees(snapshot.highF))/\(degrees(snapshot.lowF))"
    }

    private func degrees(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int(value.rounded()))°"
    }

    private func detailLine(_ snapshot: WidgetConditionsSnapshot) -> String {
        var bits: [String] = []
        if let range = highLow(snapshot) { bits.append(range) }
        if let chance = snapshot.precipChance, chance >= 20 { bits.append("\(chance)%") }
        return bits.joined(separator: " · ")
    }

    private func spoken(_ snapshot: WidgetConditionsSnapshot) -> String {
        var parts = [snapshot.locationName, degrees(snapshot.temperatureF), snapshot.conditionText]
        if let feels = snapshot.feelsLikeF {
            parts.append("feels like \(Int(feels.rounded())) degrees")
        }
        if let chance = snapshot.precipChance {
            parts.append("\(chance) percent chance of precipitation")
        }
        if snapshot.usesAppleWeather == true {
            parts.append("Apple Weather")
        }
        return parts.joined(separator: ", ")
    }
}

private extension WidgetConditionsSnapshot {
    static func preview(for place: WidgetPlace) -> WidgetConditionsSnapshot {
        var sample = gallery
        sample.locationId = place.id
        sample.locationName = place.name
        sample.latitude = place.latitude
        sample.longitude = place.longitude
        return sample
    }

    /// Sample shown in the gallery and as the placeholder. Hours are built from now.
    static var gallery: WidgetConditionsSnapshot {
        let now = Date()
        let hourStart = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        let temps: [Double] = [64, 63, 61, 59, 58, 57, 56, 55, 55, 54]
        let codes = [2, 2, 61, 63, 3, 3, 2, 1, 1, 0]
        let chances = [10, 15, 40, 60, 30, 20, 10, 5, 0, 0]
        let slots = (1...10).map { step -> WidgetHourSlot in
            let date = hourStart.addingTimeInterval(Double(step) * 3600)
            return WidgetHourSlot(
                date: date,
                label: WidgetClock.hourLabel(date, utcOffsetSeconds: nil),
                temperatureF: temps[step - 1],
                weatherCode: codes[step - 1],
                isDay: true,
                precipChance: chances[step - 1]
            )
        }
        var sample = WidgetConditionsSnapshot.shell(
            locationId: "47.6062,-122.3321",
            locationName: "Seattle",
            latitude: 47.6062,
            longitude: -122.3321
        )
        sample.temperatureF = 62
        sample.feelsLikeF = 60
        sample.weatherCode = 2
        sample.conditionText = "Partly cloudy"
        sample.precipChance = 20
        sample.highF = 68
        sample.lowF = 54
        sample.fetchedAt = now
        sample.hourly = slots
        sample.usesAppleWeather = true
        return sample
    }
}

@main
struct JaccuweatherWidgets: WidgetBundle {
    var body: some Widget {
        ConditionsWidget()
        if #available(iOS 18.0, *) {
            OpenNowControl()
        }
    }
}
