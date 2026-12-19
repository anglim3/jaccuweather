import Foundation

enum NOAARadarProduct: String, CaseIterable, Identifiable, Sendable {
    case baseReflectivity = "bref"
    case compositeReflectivity = "cref"
    case precipType = "pcpn"
    case echoTops = "neet"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .baseReflectivity: return "Base Reflectivity"
        case .compositeReflectivity: return "Composite Reflectivity"
        case .precipType: return "Precipitation Type"
        case .echoTops: return "Echo Tops"
        }
    }

    var shortLabel: String {
        switch self {
        case .baseReflectivity: return "Reflectivity"
        case .compositeReflectivity: return "Composite"
        case .precipType: return "Precip Type"
        case .echoTops: return "Echo Tops"
        }
    }

    var isCONUSOnly: Bool { self == .echoTops }

    var layerSuffix: String {
        switch self {
        case .baseReflectivity: return "_bref_qcd"
        case .compositeReflectivity: return "_cref_qcd"
        case .precipType: return "_pcpn_typ"
        case .echoTops: return "_neet_v18"
        }
    }

    func isAvailable(for mosaic: NOAAMosaic) -> Bool {
        !isCONUSOnly || mosaic.regionKey == "conus"
    }

    static func availableProducts(for mosaic: NOAAMosaic) -> [NOAARadarProduct] {
        allCases.filter { $0.isAvailable(for: mosaic) }
    }

    func layerID(for mosaic: NOAAMosaic) -> String? {
        guard isAvailable(for: mosaic) else { return nil }
        return "\(mosaic.regionKey)\(layerSuffix)"
    }

    func endpoint(for mosaic: NOAAMosaic) -> URL? {
        guard let layer = layerID(for: mosaic) else { return nil }
        return URL(string: "https://opengeo.ncep.noaa.gov/geoserver/\(mosaic.regionKey)/\(layer)/ows")
    }

    func capabilitiesURL(for mosaic: NOAAMosaic) -> URL? {
        guard let url = endpoint(for: mosaic),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "service", value: "WMS"),
            URLQueryItem(name: "version", value: "1.3.0"),
            URLQueryItem(name: "request", value: "GetCapabilities")
        ]
        return components.url
    }
}

enum RadarLoopWindow: Int, CaseIterable, Identifiable, Sendable {
    case oneHour = 1
    case twoHours = 2
    case threeHours = 3

    var id: Int { rawValue }
    var label: String { "\(rawValue)h" }
    var seconds: TimeInterval { TimeInterval(rawValue * 3600) }

    func filter(_ frames: [NOAARadarCatalog.Frame]) -> [NOAARadarCatalog.Frame] {
        guard let latest = frames.last?.time else { return [] }
        let filtered = frames.filter { latest.timeIntervalSince($0.time) <= seconds }
        if filtered.count < 2, frames.count >= 2 {
            return Array(frames.suffix(2))
        }
        return filtered
    }
}

enum RadarPlaybackSpeed: Double, CaseIterable, Identifiable, Sendable {
    case half = 0.5
    case normal = 1.0
    case fast = 2.0

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .half: return "0.5x"
        case .normal: return "1x"
        case .fast: return "2x"
        }
    }

    var frameDuration: TimeInterval {
        switch self {
        case .half: return 1.5
        case .normal: return 0.75
        case .fast: return 0.38
        }
    }

    static let latestFrameHoldSeconds: TimeInterval = 1.2

    var next: RadarPlaybackSpeed {
        switch self {
        case .half: return .normal
        case .normal: return .fast
        case .fast: return .half
        }
    }
}

/// One NOAA opengeo MRMS radar mosaic. Bounds are CRS:84 (west, south, east, north).
struct NOAAMosaic: Equatable, Identifiable, Sendable {
    let id: String
    let regionKey: String
    let title: String
    let endpoint: URL
    let west: Double
    let south: Double
    let east: Double
    let north: Double

    var capabilitiesURL: URL {
        capabilitiesURL(for: .baseReflectivity) ?? endpoint
    }

    func capabilitiesURL(for product: NOAARadarProduct) -> URL? {
        product.capabilitiesURL(for: self)
    }

    func layerID(for product: NOAARadarProduct) -> String? {
        product.layerID(for: self)
    }

    func endpoint(for product: NOAARadarProduct) -> URL? {
        product.endpoint(for: self)
    }

    func contains(latitude: Double, longitude: Double) -> Bool {
        let lon = Self.normalizeLongitude(longitude)
        return lon >= west && lon <= east && latitude >= south && latitude <= north
    }

    /// CONUS wins where it overlaps the Caribbean or Alaska. Outside every box, returns nil.
    static func containing(latitude: Double, longitude: Double) -> NOAAMosaic? {
        let lon = normalizeLongitude(longitude)
        if conus.contains(latitude: latitude, longitude: lon) { return conus }
        return [alaska, hawaii, caribbean, guam].first { $0.contains(latitude: latitude, longitude: lon) }
    }

    static func mosaic(id: String) -> NOAAMosaic? {
        all.first { $0.id == id }
    }

    static func normalizeLongitude(_ longitude: Double) -> Double {
        var lon = longitude.truncatingRemainder(dividingBy: 360)
        if lon > 180 { lon -= 360 }
        if lon < -180 { lon += 360 }
        return lon
    }

    static let conus = NOAAMosaic(
        id: "conus_bref_qcd",
        regionKey: "conus",
        title: "CONUS",
        endpoint: URL(string: "https://opengeo.ncep.noaa.gov/geoserver/conus/conus_bref_qcd/ows")!,
        west: -130, south: 20, east: -60, north: 55
    )
    static let alaska = NOAAMosaic(
        id: "alaska_bref_qcd",
        regionKey: "alaska",
        title: "Alaska",
        endpoint: URL(string: "https://opengeo.ncep.noaa.gov/geoserver/alaska/alaska_bref_qcd/ows")!,
        west: -176, south: 50, east: -126, north: 72
    )
    static let hawaii = NOAAMosaic(
        id: "hawaii_bref_qcd",
        regionKey: "hawaii",
        title: "Hawaii",
        endpoint: URL(string: "https://opengeo.ncep.noaa.gov/geoserver/hawaii/hawaii_bref_qcd/ows")!,
        west: -164, south: 15, east: -151, north: 26
    )
    static let caribbean = NOAAMosaic(
        id: "carib_bref_qcd",
        regionKey: "carib",
        title: "Caribbean",
        endpoint: URL(string: "https://opengeo.ncep.noaa.gov/geoserver/carib/carib_bref_qcd/ows")!,
        west: -90, south: 10, east: -60, north: 25
    )
    static let guam = NOAAMosaic(
        id: "guam_bref_qcd",
        regionKey: "guam",
        title: "Guam",
        endpoint: URL(string: "https://opengeo.ncep.noaa.gov/geoserver/guam/guam_bref_qcd/ows")!,
        west: 140, south: 9, east: 150, north: 18
    )
    static let all = [conus, alaska, hawaii, caribbean, guam]
}

enum WebMercator {
    /// WGS84 sphere radius used by EPSG:3857, in meters.
    static let radius = 6_378_137.0
    static var halfExtent: Double { radius * Double.pi }

    static func forward(latitude: Double, longitude: Double) -> (x: Double, y: Double) {
        let lat = min(85.05112878, max(-85.05112878, latitude))
        let x = longitude * Double.pi / 180 * radius
        let latR = lat * Double.pi / 180
        let y = log(tan(Double.pi / 4 + latR / 2)) * radius
        return (x, y)
    }

    /// MKMapPoint is east from the antimeridian and south from the north pole.
    /// EPSG:3857 is easting and northing from the origin.
    static func epsg3857(mapX: Double, mapY: Double, worldWidth: Double) -> (x: Double, y: Double) {
        let span = halfExtent * 2
        let x = (mapX / worldWidth) * span - halfExtent
        let y = halfExtent - (mapY / worldWidth) * span
        return (x, y)
    }

    static func box(
        originX: Double,
        originY: Double,
        width: Double,
        height: Double,
        worldWidth: Double
    ) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let northwest = epsg3857(mapX: originX, mapY: originY, worldWidth: worldWidth)
        let southeast = epsg3857(mapX: originX + width, mapY: originY + height, worldWidth: worldWidth)
        return (
            min(northwest.x, southeast.x),
            min(northwest.y, southeast.y),
            max(northwest.x, southeast.x),
            max(northwest.y, southeast.y)
        )
    }
}

enum NOAAGetMap {
    /// WMS 1.3.0 GetMap on EPSG:3857. BBOX is minX,minY,maxX,maxY (easting, northing).
    /// `time` is a capabilities stamp passed through unchanged. Nil omits TIME.
    static func url(
        endpoint: URL,
        layer: String,
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
        width: Int,
        height: Int,
        time: String?
    ) -> URL? {
        let pixelsW = min(2048, max(1, width))
        let pixelsH = min(2048, max(1, height))
        func num(_ value: Double) -> String { String(format: "%.2f", value) }
        var query = [
            "SERVICE=WMS",
            "VERSION=1.3.0",
            "REQUEST=GetMap",
            "LAYERS=\(layer)",
            "STYLES=",
            "CRS=EPSG:3857",
            "BBOX=\(num(minX)),\(num(minY)),\(num(maxX)),\(num(maxY))",
            "WIDTH=\(pixelsW)",
            "HEIGHT=\(pixelsH)",
            "FORMAT=image/png",
            "TRANSPARENT=TRUE"
        ]
        if let time, !time.isEmpty {
            query.append("TIME=\(time)")
        }
        let base = endpoint.absoluteString
        let joiner = base.contains("?") ? "&" : "?"
        return URL(string: base + joiner + query.joined(separator: "&"))
    }
}

enum NOAATime {
    /// Values inside `<Dimension name="time">`, oldest first, unchanged.
    static func dimensionStamps(in xml: String) -> [String] {
        guard let name = xml.range(of: "name=\"time\"") else { return [] }
        let head = xml[..<name.lowerBound]
        guard let dimStart = head.range(of: "<Dimension", options: .backwards) else { return [] }
        guard head[dimStart.upperBound...].contains("<") == false else { return [] }
        guard let openEnd = xml[name.upperBound...].range(of: ">") else { return [] }
        guard let close = xml[openEnd.upperBound...].range(of: "</Dimension>") else { return [] }
        let body = xml[openEnd.upperBound..<close.lowerBound]
        return body
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("T") }
    }

    /// Newest stamp, then every other stamp walking backward (~4 minutes). Oldest-first for the slider.
    static func playbackStamps(_ stamps: [String]) -> [String] {
        guard !stamps.isEmpty else { return [] }
        var chosen: [String] = []
        var index = stamps.count - 1
        while index >= 0 {
            chosen.append(stamps[index])
            index -= 2
        }
        return chosen.reversed()
    }

    static func date(from stamp: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: stamp) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: stamp)
    }

    static func relativeLabel(for frameTime: Date, latest: Date, localTime: String) -> (isLive: Bool, text: String) {
        let deltaMinutes = Int((latest.timeIntervalSince(frameTime) / 60.0).rounded())
        if deltaMinutes <= 0 {
            return (true, "LIVE · \(localTime)")
        }
        return (false, "-\(deltaMinutes)m · \(localTime)")
    }
}

enum NOAARadarCatalog {
    struct Frame: Equatable, Identifiable, Sendable {
        let stamp: String
        let time: Date
        var id: String { stamp }
    }

    static func load(mosaic: NOAAMosaic, userAgent: String) async throws -> [Frame] {
        try await load(mosaic: mosaic, product: .baseReflectivity, userAgent: userAgent)
    }

    static func load(mosaic: NOAAMosaic, product: NOAARadarProduct, userAgent: String) async throws -> [Frame] {
        guard let url = mosaic.capabilitiesURL(for: product) else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let xml = String(data: data, encoding: .utf8) ?? ""
        let frames = frames(from: xml)
        if frames.isEmpty { throw URLError(.cannotParseResponse) }
        return frames
    }

    static func frames(from xml: String) -> [Frame] {
        NOAATime.playbackStamps(NOAATime.dimensionStamps(in: xml)).compactMap { stamp in
            guard let time = NOAATime.date(from: stamp) else { return nil }
            return Frame(stamp: stamp, time: time)
        }
    }
}

struct GeoCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
}

struct RadarBounds: Equatable, Sendable {
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double

    func intersects(_ other: RadarBounds) -> Bool {
        minLat <= other.maxLat && maxLat >= other.minLat
            && minLon <= other.maxLon && maxLon >= other.minLon
    }

    func contains(_ coordinate: GeoCoordinate) -> Bool {
        coordinate.latitude >= minLat && coordinate.latitude <= maxLat
            && coordinate.longitude >= minLon && coordinate.longitude <= maxLon
    }

    var areaEstimate: Double {
        max(0, maxLat - minLat) * max(0, maxLon - minLon)
    }
}

enum RadarAlertCategory: String, Equatable, Sendable {
    case tornado
    case severeThunderstorm
    case flood
    case winter
    case windHeat
    case other

    var priority: Int {
        switch self {
        case .tornado: return 0
        case .severeThunderstorm: return 1
        case .flood: return 2
        case .winter: return 3
        case .windHeat: return 4
        case .other: return 5
        }
    }

    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .tornado: return (239 / 255, 68 / 255, 68 / 255)
        case .severeThunderstorm: return (249 / 255, 115 / 255, 22 / 255)
        case .flood: return (34 / 255, 197 / 255, 94 / 255)
        case .winter: return (56 / 255, 189 / 255, 248 / 255)
        case .windHeat: return (251 / 255, 191 / 255, 36 / 255)
        case .other: return (168 / 255, 85 / 255, 247 / 255)
        }
    }

    static func classify(event: String) -> RadarAlertCategory {
        let lower = event.lowercased()
        if lower.contains("tornado") {
            return .tornado
        }
        if lower.contains("severe thunderstorm") || lower.contains("severe weather") {
            return .severeThunderstorm
        }
        if lower.contains("flood") || lower.contains("hydrologic") || lower.contains("storm surge") {
            return .flood
        }
        if lower.contains("winter") || lower.contains("blizzard") || lower.contains("ice")
            || lower.contains("snow") || lower.contains("freezing") || lower.contains("freeze")
            || lower.contains("frost") || lower.contains("wind chill") || lower.contains("cold") {
            return .winter
        }
        if lower.contains("wind") || lower.contains("heat") || lower.contains("gale")
            || lower.contains("fire") || lower.contains("red flag") {
            return .windHeat
        }
        return .other
    }
}

struct RadarAlertPolygon: Equatable, Sendable {
    let outer: [GeoCoordinate]
    let holes: [[GeoCoordinate]]

    func contains(_ coordinate: GeoCoordinate) -> Bool {
        guard Self.ringContains(outer, coordinate: coordinate) else { return false }
        for hole in holes where Self.ringContains(hole, coordinate: coordinate) {
            return false
        }
        return true
    }

    private static func ringContains(_ ring: [GeoCoordinate], coordinate: GeoCoordinate) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let yi = ring[i].latitude
            let xi = ring[i].longitude
            let yj = ring[j].latitude
            let xj = ring[j].longitude
            let intersectsY = (yi > coordinate.latitude) != (yj > coordinate.latitude)
            if intersectsY {
                let slopeX = (xj - xi) * (coordinate.latitude - yi) / (yj - yi) + xi
                if coordinate.longitude < slopeX {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }
}

struct NWSRadarAlert: Equatable, Identifiable, Sendable {
    let id: String
    let event: String
    let severity: String
    let urgency: String?
    let effective: String?
    let expires: String?
    let ends: String?
    let areaDesc: String?
    let headline: String?
    let description: String?
    let instruction: String?
    let category: RadarAlertCategory
    let polygons: [RadarAlertPolygon]
    let bounds: RadarBounds

    func contains(_ coordinate: GeoCoordinate) -> Bool {
        guard bounds.contains(coordinate) else { return false }
        return polygons.contains { $0.contains(coordinate) }
    }

    func intersects(_ region: RadarBounds) -> Bool {
        bounds.intersects(region)
    }

    var effectiveClock: String? {
        effective.flatMap(NWSRadarAlertsParser.format12HourClock)
    }

    var expiresClock: String? {
        (ends ?? expires).flatMap(NWSRadarAlertsParser.format12HourClock)
    }
}

enum NWSRadarAlertsParser {
    static let activeAlertsURL = URL(string: "https://api.weather.gov/alerts/active?status=actual")!

    private struct FeatureCollection: Decodable {
        let features: [Feature]
    }

    private struct Feature: Decodable {
        let id: String?
        let geometry: Geometry?
        let properties: Properties
    }

    private struct Properties: Decodable {
        let id: String?
        let event: String?
        let severity: String?
        let urgency: String?
        let effective: String?
        let expires: String?
        let ends: String?
        let areaDesc: String?
        let headline: String?
        let description: String?
        let instruction: String?
    }

    private struct Geometry: Decodable {
        let type: String
        let polygons: [[[GeoCoordinate]]]

        enum CodingKeys: String, CodingKey {
            case type
            case coordinates
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            switch type {
            case "Polygon":
                let rawRings = (try? container.decode([[[Double]]].self, forKey: .coordinates)) ?? []
                let converted = Self.convertPolygon(rawRings)
                polygons = converted.isEmpty ? [] : [converted]
            case "MultiPolygon":
                let rawPolygons = (try? container.decode([[[[Double]]]].self, forKey: .coordinates)) ?? []
                polygons = rawPolygons.compactMap { rings in
                    let converted = Self.convertPolygon(rings)
                    return converted.isEmpty ? nil : converted
                }
            default:
                polygons = []
            }
        }

        private static func convertPolygon(_ rawRings: [[[Double]]]) -> [[GeoCoordinate]] {
            rawRings.compactMap { ring in
                let coords: [GeoCoordinate] = ring.compactMap { pair in
                    guard pair.count >= 2 else { return nil }
                    let lon = pair[0]
                    let lat = pair[1]
                    guard lat.isFinite, lon.isFinite, lat >= -90, lat <= 90, lon >= -180, lon <= 180 else {
                        return nil
                    }
                    return GeoCoordinate(latitude: lat, longitude: lon)
                }
                return coords.count >= 3 ? coords : nil
            }
        }
    }

    static func parse(data: Data) throws -> [NWSRadarAlert] {
        let decoded = try JSONDecoder().decode(FeatureCollection.self, from: data)
        return decoded.features.compactMap { feature in
            guard let geometry = feature.geometry, !geometry.polygons.isEmpty else { return nil }
            let polygons: [RadarAlertPolygon] = geometry.polygons.compactMap { rings in
                guard let outer = rings.first, outer.count >= 3 else { return nil }
                return RadarAlertPolygon(outer: outer, holes: Array(rings.dropFirst()))
            }
            guard !polygons.isEmpty else { return nil }
            let allOuter = polygons.flatMap(\.outer)
            guard let minLat = allOuter.map(\.latitude).min(),
                  let maxLat = allOuter.map(\.latitude).max(),
                  let minLon = allOuter.map(\.longitude).min(),
                  let maxLon = allOuter.map(\.longitude).max() else {
                return nil
            }
            let props = feature.properties
            let event = (props.event ?? "Weather Alert").trimmingCharacters(in: .whitespacesAndNewlines)
            let idSource = props.id ?? feature.id ?? "\(event)|\(props.effective ?? "")|\(minLat),\(minLon)"
            let id = idSource.trimmingCharacters(in: .whitespacesAndNewlines)
            return NWSRadarAlert(
                id: id.isEmpty ? UUID().uuidString : id,
                event: event.isEmpty ? "Weather Alert" : event,
                severity: (props.severity ?? "Unknown").trimmingCharacters(in: .whitespacesAndNewlines),
                urgency: props.urgency,
                effective: props.effective,
                expires: props.expires,
                ends: props.ends,
                areaDesc: props.areaDesc,
                headline: props.headline,
                description: props.description,
                instruction: props.instruction,
                category: RadarAlertCategory.classify(event: event),
                polygons: polygons,
                bounds: RadarBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
            )
        }
    }

    static func fetchActiveAlerts(userAgent: String) async throws -> [NWSRadarAlert] {
        var request = URLRequest(url: activeAlertsURL, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try parse(data: data)
    }

    static func visibleAlerts(in alerts: [NWSRadarAlert], region: RadarBounds) -> [NWSRadarAlert] {
        alerts
            .filter { $0.intersects(region) }
            .sorted {
                if $0.category.priority != $1.category.priority {
                    return $0.category.priority < $1.category.priority
                }
                return $0.bounds.areaEstimate < $1.bounds.areaEstimate
            }
    }

    static func hitTest(alerts: [NWSRadarAlert], at coordinate: GeoCoordinate) -> NWSRadarAlert? {
        alerts
            .filter { $0.contains(coordinate) }
            .min { lhs, rhs in
                if lhs.category.priority != rhs.category.priority {
                    return lhs.category.priority < rhs.category.priority
                }
                return lhs.bounds.areaEstimate < rhs.bounds.areaEstimate
            }
    }

    static func format12HourClock(_ iso: String) -> String? {
        let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let date = parseISO(trimmed) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = parseOffsetTimeZone(trimmed) ?? TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d, h:mm a"
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        return formatter.string(from: date)
    }

    private static func parseISO(_ iso: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: iso) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: iso)
    }

    private static func parseOffsetTimeZone(_ iso: String) -> TimeZone? {
        if iso.hasSuffix("Z") || iso.hasSuffix("z") { return TimeZone(secondsFromGMT: 0) }
        guard let regex = try? NSRegularExpression(pattern: #"([+-])(\d{2}):?(\d{2})$"#),
              let match = regex.firstMatch(in: iso, range: NSRange(iso.startIndex..., in: iso)),
              match.numberOfRanges >= 4,
              let signRange = Range(match.range(at: 1), in: iso),
              let hourRange = Range(match.range(at: 2), in: iso),
              let minuteRange = Range(match.range(at: 3), in: iso),
              let hours = Int(iso[hourRange]),
              let minutes = Int(iso[minuteRange]) else {
            return nil
        }
        let seconds = (hours * 3600) + (minutes * 60)
        return TimeZone(secondsFromGMT: iso[signRange] == "-" ? -seconds : seconds)
    }
}

enum RadarGeoMath {
    static let earthRadiusKm = 6371.0088
    static let kmToMiles = 0.621371192237334
    static let compassPoints16 = [
        "N", "NNE", "NE", "ENE",
        "E", "ESE", "SE", "SSE",
        "S", "SSW", "SW", "WSW",
        "W", "WNW", "NW", "NNW"
    ]

    static func distanceKilometers(from origin: GeoCoordinate, to target: GeoCoordinate) -> Double {
        let lat1 = origin.latitude * .pi / 180
        let lat2 = target.latitude * .pi / 180
        let dLat = (target.latitude - origin.latitude) * .pi / 180
        let dLon = (target.longitude - origin.longitude) * .pi / 180
        let sinHalfLat = sin(dLat / 2)
        let sinHalfLon = sin(dLon / 2)
        let a = sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon
        let c = 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
        return earthRadiusKm * c
    }

    static func distanceMiles(from origin: GeoCoordinate, to target: GeoCoordinate) -> Double {
        distanceKilometers(from: origin, to: target) * kmToMiles
    }

    static func initialBearingDegrees(from origin: GeoCoordinate, to target: GeoCoordinate) -> Double {
        let lat1 = origin.latitude * .pi / 180
        let lat2 = target.latitude * .pi / 180
        let dLon = (target.longitude - origin.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let raw = atan2(y, x) * 180 / .pi
        let normalized = raw.truncatingRemainder(dividingBy: 360)
        return normalized < 0 ? normalized + 360 : normalized
    }

    static func compassBearing16(degrees: Double) -> String {
        let normalized = ((degrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let index = Int(((normalized + 11.25) / 22.5).rounded(.down)) % 16
        return compassPoints16[index]
    }

    static func distanceCallout(
        from origin: GeoCoordinate,
        to target: GeoCoordinate,
        placeName: String,
        useMetric: Bool = false
    ) -> String {
        let km = distanceKilometers(from: origin, to: target)
        let value = useMetric ? km : km * kmToMiles
        let unit = useMetric ? "km" : "mi"
        let formattedValue: String
        if value < 10 {
            formattedValue = String(format: "%.1f", value)
        } else {
            formattedValue = String(Int(value.rounded()))
        }
        let bearing = compassBearing16(degrees: initialBearingDegrees(from: origin, to: target))
        let cleanPlace = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanPlace.isEmpty {
            return "\(formattedValue) \(unit) \(bearing)"
        }
        return "\(formattedValue) \(unit) \(bearing) of \(cleanPlace)"
    }
}
