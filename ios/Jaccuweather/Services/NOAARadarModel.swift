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

enum SatelliteCloudLayer: String, CaseIterable, Identifiable, Sendable {
    case off = "Off"
    case geoColor = "True Color"
    case visible = "Visible"
    case infrared = "Infrared"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .geoColor: return "GOES Color"
        case .visible: return "GOES Vis"
        case .infrared: return "GOES IR"
        }
    }

    var subtitle: String {
        switch self {
        case .off: return "Hidden"
        case .geoColor: return "Sunlit clouds & night IR"
        case .visible: return "Daytime (0.5 km)"
        case .infrared: return "Day & night (2 km)"
        }
    }

    var maximumZoom: Int {
        switch self {
        case .off: return 0
        case .geoColor: return 7
        case .visible, .infrared: return 10
        }
    }

    var tileURLTemplate: String? {
        tileURLTemplate(longitude: -75, time: "default")
    }

    func gibsLayerID(longitude: Double) -> String? {
        guard self == .geoColor else { return nil }
        return longitude >= -105 ? "GOES-East_ABI_GeoColor" : "GOES-West_ABI_GeoColor"
    }

    func tileURLTemplate(longitude: Double, time: String) -> String? {
        switch self {
        case .off:
            return nil
        case .geoColor:
            let layer = gibsLayerID(longitude: longitude) ?? "GOES-East_ABI_GeoColor"
            let stamp = time.isEmpty ? "default" : time
            return "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/\(layer)/default/\(stamp)/GoogleMapsCompatible_Level7/{z}/{y}/{x}.png"
        case .visible:
            return "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch02/{z}/{x}/{y}.png"
        case .infrared:
            return "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch13/{z}/{x}/{y}.png"
        }
    }
}

enum GIBSSatelliteCatalog {
    struct Frame: Equatable, Sendable {
        let stamp: String
        let time: Date
    }

    private static let maxFramesPerInterval = 64
    private static let isoSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func domainURL(layer: String, start: Date, end: Date) -> URL? {
        let startISO = isoSeconds.string(from: start)
        let endISO = isoSeconds.string(from: end)
        return URL(string: "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/1.0.0/\(layer)/default/GoogleMapsCompatible_Level7/all/\(startISO)--\(endISO).xml")
    }

    static func parseDurationSeconds(_ iso: String) -> TimeInterval? {
        guard iso.hasPrefix("PT") || iso.hasPrefix("P") else { return nil }
        var body = iso.dropFirst()
        if body.hasPrefix("T") {
            body = body.dropFirst()
        } else if body.contains("T") {
            body = body.split(separator: "T", maxSplits: 1).last ?? Substring()
        }
        var total: TimeInterval = 0
        var numberBuffer = ""
        for ch in body {
            if ch.isNumber || ch == "." {
                numberBuffer.append(ch)
            } else if let value = Double(numberBuffer) {
                switch ch {
                case "H": total += value * 3600
                case "M": total += value * 60
                case "S": total += value
                default: return nil
                }
                numberBuffer = ""
            } else {
                return nil
            }
        }
        return total > 0 ? total : nil
    }

    static func parseDomainFrames(in xml: String) -> [Frame] {
        guard let startTag = xml.range(of: "<Domain>"),
              let endTag = xml[startTag.upperBound...].range(of: "</Domain>") else {
            return []
        }
        let content = xml[startTag.upperBound..<endTag.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return [] }

        var byStamp: [String: Frame] = [:]
        for entry in content.split(separator: ",") {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "/").map(String.init)
            if parts.count == 1, let date = NOAATime.date(from: parts[0]) {
                let stamp = isoSeconds.string(from: date)
                byStamp[stamp] = Frame(stamp: stamp, time: date)
            } else if parts.count >= 2,
                      let startDate = NOAATime.date(from: parts[0]),
                      let endDate = NOAATime.date(from: parts[1]) {
                let step = parts.count >= 3 ? (parseDurationSeconds(parts[2]) ?? 600) : 600
                var current = startDate
                var emitted = 0
                while current <= endDate && emitted < maxFramesPerInterval {
                    let stamp = isoSeconds.string(from: current)
                    byStamp[stamp] = Frame(stamp: stamp, time: current)
                    current = current.addingTimeInterval(step)
                    emitted += 1
                }
            }
        }
        return byStamp.values.sorted { $0.time < $1.time }
    }

    static func nearestFrame(to target: Date, in frames: [Frame]) -> Frame? {
        guard !frames.isEmpty else { return nil }
        return frames.min { lhs, rhs in
            abs(lhs.time.timeIntervalSince(target)) < abs(rhs.time.timeIntervalSince(target))
        }
    }

    static func loadFrames(longitude: Double, now: Date = Date(), userAgent: String) async -> [Frame] {
        guard let layer = SatelliteCloudLayer.geoColor.gibsLayerID(longitude: longitude),
              let url = domainURL(layer: layer, start: now.addingTimeInterval(-3 * 3600), end: now) else {
            return [Frame(stamp: "default", time: now)]
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let xml = String(data: data, encoding: .utf8) else {
                return [Frame(stamp: "default", time: now)]
            }
            let parsed = parseDomainFrames(in: xml)
            return parsed.isEmpty ? [Frame(stamp: "default", time: now)] : parsed
        } catch {
            return [Frame(stamp: "default", time: now)]
        }
    }
}

enum CloudSunGeometry {
    /// Unit vector pointing toward the sun in Web Mercator tile pixel space (+x east, +y south).
    static func sunVector(latitude: Double, longitude: Double, date: Date = Date()) -> (dx: Double, dy: Double) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 172
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        let utcHours = Double(hour) + Double(minute) / 60.0 + Double(second) / 3600.0

        let declRad = (23.44 * sin(2.0 * .pi * Double(dayOfYear - 81) / 365.0)) * .pi / 180.0
        let latRad = latitude * .pi / 180.0
        let solarHours = utcHours + longitude / 15.0
        let hourAngleRad = (solarHours - 12.0) * 15.0 * .pi / 180.0

        let sinAlt = sin(latRad) * sin(declRad) + cos(latRad) * cos(declRad) * cos(hourAngleRad)
        guard sinAlt > 0.05 else {
            return (-0.68, -0.73)
        }

        let east = -sin(hourAngleRad) * cos(declRad)
        let north = sin(declRad) * cos(latRad) - cos(declRad) * sin(latRad) * cos(hourAngleRad)
        let dx = east
        let dy = -north
        let mag = hypot(dx, dy)
        guard mag > 0.01 else {
            return (-0.68, -0.73)
        }
        return (dx / mag, dy / mag)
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

    static func clampedPixelSize(
        boundsWidth: Double,
        boundsHeight: Double,
        scale: Double,
        maxLongestEdge: Int = 800
    ) -> (width: Int, height: Int) {
        let screen = scale > 1 ? min(scale, 2) : 1
        var width = Int((max(1, boundsWidth) * screen).rounded())
        var height = Int((max(1, boundsHeight) * screen).rounded())
        let cap = max(64, maxLongestEdge)
        let longest = max(width, height, 1)
        if longest > cap {
            let factor = Double(cap) / Double(longest)
            width = Int((Double(width) * factor).rounded())
            height = Int((Double(height) * factor).rounded())
        }
        return (max(width, 64), max(height, 64))
    }

    static func tileURL(
        endpoint: URL,
        layer: String,
        tile: SlippyTileCoord,
        time: String?,
        tilePixels: Int = 256
    ) -> URL? {
        let box = tile.epsg3857Box
        let size = min(512, max(64, tilePixels))
        func num(_ value: Double) -> String { String(format: "%.2f", value) }
        var query = [
            "SERVICE=WMS",
            "VERSION=1.3.0",
            "REQUEST=GetMap",
            "LAYERS=\(layer)",
            "STYLES=",
            "CRS=EPSG:3857",
            "BBOX=\(num(box.minX)),\(num(box.minY)),\(num(box.maxX)),\(num(box.maxY))",
            "WIDTH=\(size)",
            "HEIGHT=\(size)",
            "FORMAT=image/png",
            "TRANSPARENT=TRUE",
            "TILED=true"
        ]
        if let time, !time.isEmpty {
            query.append("TIME=\(time)")
        }
        let base = endpoint.absoluteString
        let joiner = base.contains("?") ? "&" : "?"
        return URL(string: base + joiner + query.joined(separator: "&"))
    }
}

struct SlippyTileCoord: Hashable, Equatable, Sendable {
    let z: Int
    let x: Int
    let y: Int

    var gridCount: Int {
        guard z >= 0 && z <= 22 else { return 1 }
        return 1 << z
    }

    var wrappedX: Int {
        let n = gridCount
        return ((x % n) + n) % n
    }

    var isValidY: Bool {
        y >= 0 && y < gridCount
    }

    var normalized: SlippyTileCoord {
        SlippyTileCoord(z: z, x: wrappedX, y: y)
    }

    func key(prefix: String) -> String {
        "\(prefix)|\(z)|\(wrappedX)|\(y)"
    }

    var normalizedRect: (x: Double, y: Double, width: Double, height: Double) {
        let n = Double(gridCount)
        let size = 1.0 / n
        return (x: Double(wrappedX) * size, y: Double(y) * size, width: size, height: size)
    }

    var epsg3857Box: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let n = Double(gridCount)
        let span = WebMercator.halfExtent * 2.0
        let tileMeters = span / n
        let minX = -WebMercator.halfExtent + Double(wrappedX) * tileMeters
        let maxX = minX + tileMeters
        let maxY = WebMercator.halfExtent - Double(y) * tileMeters
        let minY = maxY - tileMeters
        return (minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    var geoBounds: RadarBounds {
        let n = Double(gridCount)
        let lonMin = (Double(wrappedX) / n) * 360.0 - 180.0
        let lonMax = (Double(wrappedX + 1) / n) * 360.0 - 180.0
        let latMaxRad = atan(sinh(.pi * (1.0 - 2.0 * Double(y) / n)))
        let latMinRad = atan(sinh(.pi * (1.0 - 2.0 * Double(y + 1) / n)))
        return RadarBounds(
            minLat: latMinRad * 180.0 / .pi,
            maxLat: latMaxRad * 180.0 / .pi,
            minLon: lonMin,
            maxLon: lonMax
        )
    }

    func parent(at targetZ: Int) -> (coord: SlippyTileCoord, srcX: Double, srcY: Double, srcSize: Double)? {
        guard targetZ >= 0 && targetZ < z else { return nil }
        let delta = z - targetZ
        let factor = 1 << delta
        let wx = wrappedX
        let px = wx >> delta
        let py = y >> delta
        let srcSize = 1.0 / Double(factor)
        let srcX = Double(wx - (px << delta)) * srcSize
        let srcY = Double(y - (py << delta)) * srcSize
        return (SlippyTileCoord(z: targetZ, x: px, y: py), srcX, srcY, srcSize)
    }

    func children() -> [SlippyTileCoord] {
        let cz = z + 1
        let cx = wrappedX << 1
        let cy = y << 1
        return [
            SlippyTileCoord(z: cz, x: cx, y: cy),
            SlippyTileCoord(z: cz, x: cx + 1, y: cy),
            SlippyTileCoord(z: cz, x: cx, y: cy + 1),
            SlippyTileCoord(z: cz, x: cx + 1, y: cy + 1)
        ]
    }

    static func from(latitude: Double, longitude: Double, zoom: Int) -> SlippyTileCoord {
        let clampedZ = max(0, min(20, zoom))
        let maxIdx = (1 << clampedZ) - 1
        guard latitude.isFinite, longitude.isFinite else {
            return SlippyTileCoord(z: clampedZ, x: 0, y: 0)
        }
        let n = Double(1 << clampedZ)
        let lat = min(85.05112878, max(-85.05112878, latitude))
        let lon = NOAAMosaic.normalizeLongitude(longitude)
        let xRaw = (lon + 180.0) / 360.0 * n
        let x = xRaw.isFinite ? Int(min(Double(maxIdx), max(0.0, floor(xRaw)))) : 0
        let latRad = lat * .pi / 180.0
        let yRaw = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * n
        let y = yRaw.isFinite ? Int(min(Double(maxIdx), max(0.0, floor(yRaw)))) : 0
        return SlippyTileCoord(z: clampedZ, x: x, y: y)
    }

    static func idealZoom(
        visibleWorldWidth: Double,
        worldWidth: Double,
        viewWidthPoints: Double,
        tilePixels: Double = 256.0,
        minZoom: Int = 2,
        maxZoom: Int = 8,
        bias: Double = -0.35
    ) -> Int {
        guard visibleWorldWidth.isFinite, worldWidth.isFinite, viewWidthPoints.isFinite, tilePixels.isFinite, bias.isFinite,
              visibleWorldWidth > 1, worldWidth > 1, viewWidthPoints > 1, tilePixels > 1 else {
            return minZoom
        }
        let ratio = (worldWidth / visibleWorldWidth) * (viewWidthPoints / tilePixels)
        guard ratio.isFinite, ratio > 0 else {
            return minZoom
        }
        let raw = log2(ratio) + bias
        guard raw.isFinite else {
            return minZoom
        }
        let clamped = min(Double(maxZoom), max(Double(minZoom), ceil(raw)))
        return Int(clamped)
    }

    static func zoom(
        forZoomScale zoomScale: Double,
        worldWidth: Double,
        tilePixels: Double = 256.0,
        minZoom: Int = 2,
        maxZoom: Int = 8,
        bias: Double = -0.35
    ) -> Int {
        guard zoomScale.isFinite, worldWidth.isFinite, tilePixels.isFinite, bias.isFinite,
              zoomScale > 0, worldWidth > 1, tilePixels > 1 else {
            return minZoom
        }
        let ratio = zoomScale * (worldWidth / tilePixels)
        guard ratio.isFinite, ratio > 0 else {
            return minZoom
        }
        let raw = log2(ratio) + bias
        guard raw.isFinite else {
            return minZoom
        }
        let clamped = min(Double(maxZoom), max(Double(minZoom), ceil(raw)))
        return Int(clamped)
    }

    static func clampedZoomForTileBudget(
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
        worldWidth: Double,
        initialZoom: Int,
        minZoom: Int,
        maxTiles: Int = 64
    ) -> Int {
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite,
              worldWidth.isFinite, worldWidth > 0 else {
            return minZoom
        }
        let budget = max(1, maxTiles)
        var z = max(minZoom, min(20, initialZoom))
        let eps = worldWidth * 1e-9
        while z > minZoom {
            let n = Double(1 << z)
            let tileWorld = worldWidth / n
            guard tileWorld.isFinite, tileWorld > 0 else {
                z -= 1
                continue
            }
            let fX0 = floor(minX / tileWorld)
            let fX1 = floor(max(minX, maxX - eps) / tileWorld)
            let fY0 = floor(minY / tileWorld)
            let fY1 = floor(max(minY, maxY - eps) / tileWorld)
            guard fX0.isFinite, fX1.isFinite, fY0.isFinite, fY1.isFinite else {
                return minZoom
            }
            let spanXRaw = fX1 - fX0
            let spanX = (!spanXRaw.isFinite || spanXRaw >= n) ? n : max(0.0, spanXRaw + 1.0)
            let y0 = max(0.0, fY0)
            let y1 = min(n - 1.0, fY1)
            let spanY = max(0.0, y1 - y0 + 1.0)
            if spanX * spanY <= Double(budget) {
                return z
            }
            z -= 1
        }
        return z
    }

    static func tileRange(
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
        worldWidth: Double,
        zoom: Int,
        ringPadding: Int = 0
    ) -> [SlippyTileCoord] {
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite,
              worldWidth.isFinite, worldWidth > 0 else { return [] }
        let clampedZ = max(0, min(20, zoom))
        let n = 1 << clampedZ
        let nDouble = Double(n)
        let tileWorld = worldWidth / nDouble
        guard tileWorld.isFinite, tileWorld > 0 else { return [] }
        let pad = max(0, ringPadding)
        let padDouble = Double(pad)
        let eps = worldWidth * 1e-9

        let fX0 = floor(minX / tileWorld)
        let fX1 = floor(max(minX, maxX - eps) / tileWorld)
        let fY0 = floor(minY / tileWorld)
        let fY1 = floor(max(minY, maxY - eps) / tileWorld)
        guard fX0.isFinite, fX1.isFinite, fY0.isFinite, fY1.isFinite else { return [] }

        if fY0 - padDouble >= nDouble || fY1 + padDouble < 0 {
            return []
        }

        let xDiff = fX1 - fX0
        let spanX: Int
        let startX: Int
        if !xDiff.isFinite || xDiff >= nDouble {
            spanX = n
            startX = 0
        } else {
            let rawSpan = xDiff + 1.0 + padDouble * 2.0
            guard rawSpan.isFinite, rawSpan > 0 else { return [] }
            spanX = rawSpan >= nDouble ? n : Int(rawSpan)
            if spanX == n {
                startX = 0
            } else {
                let shifted = fX0 - padDouble
                guard shifted.isFinite else { return [] }
                let mod = shifted.truncatingRemainder(dividingBy: nDouble)
                guard mod.isFinite else { return [] }
                startX = ((Int(mod) % n) + n) % n
            }
        }

        let rawY0 = Int(max(0.0, min(nDouble - 1.0, fY0 - padDouble)))
        let rawY1 = Int(max(0.0, min(nDouble - 1.0, fY1 + padDouble)))
        guard spanX > 0, rawY0 <= rawY1 else { return [] }

        var result: [SlippyTileCoord] = []
        result.reserveCapacity(spanX * (rawY1 - rawY0 + 1))
        for ty in rawY0...rawY1 {
            for dx in 0..<spanX {
                let wx = (startX + dx) % n
                result.append(SlippyTileCoord(z: clampedZ, x: wx, y: ty))
            }
        }
        return result
    }

    static func orderedTiles(
        visible: [SlippyTileCoord],
        all: [SlippyTileCoord],
        centerMapX: Double,
        centerMapY: Double,
        worldWidth: Double
    ) -> [SlippyTileCoord] {
        let visibleSet = Set(visible)
        let safeWorld = max(1.0, worldWidth)
        let normCX = centerMapX / safeWorld
        let normCY = centerMapY / safeWorld

        func distSq(_ tile: SlippyTileCoord) -> Double {
            let n = Double(tile.gridCount)
            let tx = (Double(tile.wrappedX) + 0.5) / n
            let ty = (Double(tile.y) + 0.5) / n
            var dx = abs(tx - normCX)
            if dx > 0.5 { dx = 1.0 - dx }
            let dy = ty - normCY
            return dx * dx + dy * dy
        }

        let sortedVisible = visible.sorted { distSq($0) < distSq($1) }
        var seen = visibleSet
        let ring = all.filter { seen.insert($0).inserted }.sorted { distSq($0) < distSq($1) }
        return sortedVisible + ring
    }

    static func overviewTiles(forBounds bounds: RadarBounds, zoom: Int = 4) -> [SlippyTileCoord] {
        let nw = WebMercator.forward(latitude: bounds.maxLat, longitude: bounds.minLon)
        let se = WebMercator.forward(latitude: bounds.minLat, longitude: bounds.maxLon)
        let span = WebMercator.halfExtent * 2.0
        let minX = (nw.x + WebMercator.halfExtent) / span
        let maxX = (se.x + WebMercator.halfExtent) / span
        let minY = (WebMercator.halfExtent - nw.y) / span
        let maxY = (WebMercator.halfExtent - se.y) / span
        return tileRange(
            minX: min(minX, maxX),
            minY: min(minY, maxY),
            maxX: max(minX, maxX),
            maxY: max(minY, maxY),
            worldWidth: 1.0,
            zoom: zoom,
            ringPadding: 0
        )
    }

    static func intersects(tile: SlippyTileCoord, bounds: RadarBounds) -> Bool {
        tile.geoBounds.intersects(bounds)
    }

    static func snappedTierZoom(rawZoom: Int, tiers: [Int]) -> Int {
        guard !tiers.isEmpty else { return rawZoom }
        let sorted = tiers.sorted()
        return sorted.first(where: { $0 >= rawZoom }) ?? sorted[sorted.count - 1]
    }

    static func clampedTierZoom(
        minX: Double,
        minY: Double,
        maxX: Double,
        maxY: Double,
        worldWidth: Double,
        rawZoom: Int,
        tiers: [Int],
        minZoom: Int,
        maxTiles: Int = 64
    ) -> Int {
        let sorted = tiers.sorted()
        let snapped = snappedTierZoom(rawZoom: rawZoom, tiers: sorted)
        let budgetZ = clampedZoomForTileBudget(
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            worldWidth: worldWidth,
            initialZoom: snapped,
            minZoom: minZoom,
            maxTiles: maxTiles
        )
        if budgetZ >= snapped || sorted.isEmpty {
            return snapped
        }
        return sorted.last(where: { $0 <= budgetZ }) ?? budgetZ
    }

    static func keepingZooms(
        targetZ: Int,
        minZoom: Int,
        overviewZoom: Int,
        rendererZoom: Int = 0,
        tiers: [Int] = []
    ) -> Set<Int> {
        if !tiers.isEmpty {
            var keep = Set(tiers)
            keep.insert(targetZ)
            if rendererZoom > 0 {
                keep.insert(rendererZoom)
            }
            return keep
        }
        var keep: Set<Int> = [targetZ, max(minZoom, targetZ - 1), overviewZoom]
        if rendererZoom > 0 {
            keep.insert(rendererZoom)
        }
        return keep
    }
}

enum TileCacheTTL {
    static let liveSeconds: TimeInterval = 120
    static let maxDiskBytes: Int = 150 * 1024 * 1024

    static func isImmutable(stamp: String) -> Bool {
        let trimmed = stamp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return lower != "default" && lower != "live"
    }

    static func isFresh(storedAt: Date, stamp: String, now: Date = Date()) -> Bool {
        if isImmutable(stamp: stamp) { return true }
        return now.timeIntervalSince(storedAt) <= liveSeconds
    }
}

struct TileFailureBackoff {
    static let scheduleSeconds: [TimeInterval] = [3, 8, 20, 30]
    private var entries: [String: (until: Date, attempts: Int)] = [:]

    mutating func recordFailure(forKey key: String, now: Date = Date()) -> TimeInterval {
        let attempts = (entries[key]?.attempts ?? 0) + 1
        let idx = min(attempts - 1, Self.scheduleSeconds.count - 1)
        let delay = Self.scheduleSeconds[idx]
        entries[key] = (until: now.addingTimeInterval(delay), attempts: attempts)
        return delay
    }

    mutating func clear(forKey key: String) {
        entries.removeValue(forKey: key)
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    func isBackedOff(forKey key: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key] else { return false }
        return now < entry.until
    }

    func attempts(forKey key: String) -> Int {
        entries[key]?.attempts ?? 0
    }
}

final class PinnedOverviewStore<Value> {
    static var defaultMaxEntries: Int { 32 }

    private let lock = NSLock()
    private let maxEntries: Int
    private var entries: [String: (value: Value, storedAt: Date)] = [:]
    private var order: [String] = []

    init(maxEntries: Int = PinnedOverviewStore.defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    func set(_ value: Value, forKey key: String, storedAt: Date = Date()) {
        lock.lock()
        entries[key] = (value: value, storedAt: storedAt)
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        lock.unlock()
    }

    func get(forKey key: String) -> (value: Value, storedAt: Date)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return entry
    }

    func removeAll() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        lock.unlock()
    }

    func remove(matchingPrefix prefix: String) {
        lock.lock()
        let keys = entries.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            entries.removeValue(forKey: key)
        }
        order.removeAll { $0.hasPrefix(prefix) }
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}

enum TileRendererOpacityGuard {
    static func shouldUpdate(current: Double, target: Double, epsilon: Double = 0.001) -> Bool {
        abs(current - target) > epsilon
    }
}

enum TileFallbackResolver {
    struct AncestorTile<Image> {
        let image: Image
        let srcX: Double
        let srcY: Double
        let srcSize: Double
    }

    enum Resolution<Image> {
        case exact(Image)
        case ancestor(Image, srcX: Double, srcY: Double, srcSize: Double)
        case children([(image: Image, dstX: Double, dstY: Double, dstSize: Double)])
        case composite(base: AncestorTile<Image>, children: [(image: Image, dstX: Double, dstY: Double, dstSize: Double)])
    }

    static func resolve<Image>(
        coord: SlippyTileCoord,
        minZoom: Int,
        maxZoom: Int,
        lookup: (SlippyTileCoord) -> Image?
    ) -> Resolution<Image>? {
        if let exact = lookup(coord) {
            return .exact(exact)
        }

        // Prefer sharper descendant tiles (depth 1, then depth 2 so z=4 reuses z=6).
        var bestPartial: [(image: Image, dstX: Double, dstY: Double, dstSize: Double)]?
        var bestCoverage = 0.0
        if coord.z < maxZoom {
            let maxDepth = min(2, maxZoom - coord.z)
            for depth in 1...maxDepth {
                let gridSide = 1 << depth
                let expectedCount = gridSide * gridSide
                let cellSize = 1.0 / Double(gridSide)
                let baseX = coord.wrappedX << depth
                let baseY = coord.y << depth
                let targetZ = coord.z + depth
                var found: [(image: Image, dstX: Double, dstY: Double, dstSize: Double)] = []
                for dy in 0..<gridSide {
                    for dx in 0..<gridSide {
                        let desc = SlippyTileCoord(z: targetZ, x: baseX + dx, y: baseY + dy)
                        if let img = lookup(desc) {
                            found.append((
                                image: img,
                                dstX: Double(dx) * cellSize,
                                dstY: Double(dy) * cellSize,
                                dstSize: cellSize
                            ))
                        }
                    }
                }
                if found.count == expectedCount {
                    return .children(found)
                }
                if !found.isEmpty {
                    let coverage = Double(found.count) / Double(expectedCount)
                    if coverage > bestCoverage {
                        bestCoverage = coverage
                        bestPartial = found
                    }
                }
            }
        }

        var closestAncestor: AncestorTile<Image>?
        if coord.z > minZoom {
            for ancestorZ in stride(from: coord.z - 1, through: max(0, minZoom), by: -1) {
                guard let parent = coord.parent(at: ancestorZ) else { continue }
                if let img = lookup(parent.coord) {
                    closestAncestor = AncestorTile(
                        image: img,
                        srcX: parent.srcX,
                        srcY: parent.srcY,
                        srcSize: parent.srcSize
                    )
                    break
                }
            }
        }

        if let bestPartial {
            if let closestAncestor {
                return .composite(base: closestAncestor, children: bestPartial)
            }
            return .children(bestPartial)
        }
        if let closestAncestor {
            return .ancestor(
                closestAncestor.image,
                srcX: closestAncestor.srcX,
                srcY: closestAncestor.srcY,
                srcSize: closestAncestor.srcSize
            )
        }
        return nil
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

    static var isDemoTropicalLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("-demoTropical")
    }

    static var isDemoWindLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("-demoWind")
    }

    static var isDemoVentuskyLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("-demoVentusky")
    }

    static var isDemoCloudsLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-demoClouds")
        #else
        return false
        #endif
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

    var latSpan: Double {
        max(0, maxLat - minLat)
    }

    var lonSpan: Double {
        max(0, maxLon - minLon)
    }

    func containsBounds(_ inner: RadarBounds, tolerance: Double = 1e-4) -> Bool {
        guard inner.minLat >= minLat - tolerance && inner.maxLat <= maxLat + tolerance else {
            return false
        }
        if inner.minLon >= minLon - tolerance && inner.maxLon <= maxLon + tolerance {
            return true
        }
        if inner.minLon + 360.0 >= minLon - tolerance && inner.maxLon + 360.0 <= maxLon + tolerance {
            return true
        }
        if inner.minLon - 360.0 >= minLon - tolerance && inner.maxLon - 360.0 <= maxLon + tolerance {
            return true
        }
        return false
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

    var unsignedAreaEstimate: Double {
        abs(Self.signedRingArea(outer))
    }

    var centroid: GeoCoordinate? {
        guard outer.count >= 3 else { return nil }
        let ring: [GeoCoordinate]
        if let first = outer.first, let last = outer.last,
           abs(first.latitude - last.latitude) < 1e-9,
           abs(first.longitude - last.longitude) < 1e-9,
           outer.count > 3 {
            ring = Array(outer.dropLast())
        } else {
            ring = outer
        }
        guard ring.count >= 3 else { return outer.first }
        var twiceArea = 0.0
        var lonSum = 0.0
        var latSum = 0.0
        for i in 0..<ring.count {
            let p0 = ring[i]
            let p1 = ring[(i + 1) % ring.count]
            let cross = (p0.longitude * p1.latitude) - (p1.longitude * p0.latitude)
            twiceArea += cross
            lonSum += (p0.longitude + p1.longitude) * cross
            latSum += (p0.latitude + p1.latitude) * cross
        }
        if abs(twiceArea) > 1e-9 {
            let factor = 1.0 / (3.0 * twiceArea)
            return GeoCoordinate(latitude: latSum * factor, longitude: lonSum * factor)
        }
        let count = Double(ring.count)
        let avgLat = ring.reduce(0.0) { $0 + $1.latitude } / count
        let avgLon = ring.reduce(0.0) { $0 + $1.longitude } / count
        return GeoCoordinate(latitude: avgLat, longitude: avgLon)
    }

    private static func signedRingArea(_ coords: [GeoCoordinate]) -> Double {
        guard coords.count >= 3 else { return 0 }
        var sum = 0.0
        for i in 0..<coords.count {
            let p0 = coords[i]
            let p1 = coords[(i + 1) % coords.count]
            sum += (p0.longitude * p1.latitude) - (p1.longitude * p0.latitude)
        }
        return sum * 0.5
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

enum NHCTropicalEndpoint {
    static let mapServerBase = "https://mapservices.weather.noaa.gov/tropical/rest/services/tropical/NHC_tropical_weather_summary/MapServer"

    enum LayerID: Int, CaseIterable, Sendable {
        case potentialDevelopment = 3
        case forecastPoints = 5
        case forecastTrack = 6
        case forecastCone = 7
        case watchWarning = 8
        case pastTrack = 11
        case windField = 16
    }

    static func queryURL(layer: LayerID) -> URL {
        URL(string: "\(mapServerBase)/\(layer.rawValue)/query?where=1%3D1&outFields=*&f=geojson")!
    }
}

enum TropicalCategory: String, Equatable, Sendable {
    case depression = "TD"
    case tropicalStorm = "TS"
    case hurricane1 = "Cat 1"
    case hurricane2 = "Cat 2"
    case hurricane3 = "Cat 3"
    case hurricane4 = "Cat 4"
    case hurricane5 = "Cat 5"
    case postTropical = "Post-Trop"
    case disturbance = "Low"

    var shortBadge: String { rawValue }

    var fullTitle: String {
        switch self {
        case .depression: return "Tropical Depression"
        case .tropicalStorm: return "Tropical Storm"
        case .hurricane1: return "Category 1 Hurricane"
        case .hurricane2: return "Category 2 Hurricane"
        case .hurricane3: return "Category 3 Hurricane"
        case .hurricane4: return "Category 4 Hurricane"
        case .hurricane5: return "Category 5 Hurricane"
        case .postTropical: return "Post-Tropical Cyclone"
        case .disturbance: return "Tropical Disturbance"
        }
    }

    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .hurricane5, .hurricane4, .hurricane3:
            return (239 / 255, 68 / 255, 68 / 255)
        case .hurricane2, .hurricane1:
            return (249 / 255, 115 / 255, 22 / 255)
        case .tropicalStorm:
            return (56 / 255, 189 / 255, 248 / 255)
        case .depression:
            return (125 / 255, 211 / 255, 252 / 255)
        case .postTropical:
            return (148 / 255, 163 / 255, 184 / 255)
        case .disturbance:
            return (250 / 255, 204 / 255, 21 / 255)
        }
    }

    static func classify(stormType: String?, ssnum: Double?, maxWindKt: Double?) -> TropicalCategory {
        if let ss = ssnum, ss >= 1 {
            let level = Int(ss.rounded())
            switch level {
            case 5...: return .hurricane5
            case 4: return .hurricane4
            case 3: return .hurricane3
            case 2: return .hurricane2
            case 1: return .hurricane1
            default: break
            }
        }
        let typeUpper = (stormType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if typeUpper == "HU" || typeUpper == "MH" || typeUpper.contains("HURRICANE") {
            if let wind = maxWindKt {
                if wind >= 137 { return .hurricane5 }
                if wind >= 113 { return .hurricane4 }
                if wind >= 96 { return .hurricane3 }
                if wind >= 83 { return .hurricane2 }
            }
            return .hurricane1
        }
        if typeUpper == "EX" || typeUpper == "PTC" || typeUpper.contains("POST") {
            return .postTropical
        }
        if typeUpper == "TS" || typeUpper == "SS" || typeUpper.contains("TROPICAL STORM") {
            return .tropicalStorm
        }
        if typeUpper == "TD" || typeUpper == "SD" || typeUpper.contains("DEPRESSION") {
            return .depression
        }
        if typeUpper == "LO" || typeUpper == "DB" || typeUpper == "WV" {
            return .disturbance
        }
        if let wind = maxWindKt {
            if wind >= 137 { return .hurricane5 }
            if wind >= 113 { return .hurricane4 }
            if wind >= 96 { return .hurricane3 }
            if wind >= 83 { return .hurricane2 }
            if wind >= 64 { return .hurricane1 }
            if wind >= 34 { return .tropicalStorm }
            return .depression
        }
        return .disturbance
    }
}

enum TropicalWatchWarningKind: String, Equatable, Sendable {
    case hurricaneWarning = "HWR"
    case hurricaneWatch = "HWA"
    case tropicalStormWarning = "TWR"
    case tropicalStormWatch = "TWA"

    init(code: String?) {
        let normalized = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self = TropicalWatchWarningKind(rawValue: normalized) ?? .tropicalStormWatch
    }

    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .hurricaneWarning: return (239 / 255, 68 / 255, 68 / 255)
        case .hurricaneWatch: return (249 / 255, 115 / 255, 22 / 255)
        case .tropicalStormWarning: return (34 / 255, 197 / 255, 94 / 255)
        case .tropicalStormWatch: return (250 / 255, 204 / 255, 21 / 255)
        }
    }
}

struct TropicalForecastPoint: Equatable, Identifiable, Sendable {
    let id: String
    let stormName: String
    let stormNumber: Int?
    let basin: String?
    let stormType: String
    let category: TropicalCategory
    let coordinate: GeoCoordinate
    let tauHours: Int
    let maxWindKt: Double?
    let gustKt: Double?
    let mslpMb: Double?
    let motionDegrees: Double?
    let motionSpeedKt: Double?
    let advisoryNumber: String?
    let timeLabel12h: String?

    var isCurrentCenter: Bool { tauHours == 0 }

    var maxWindMph: Int? {
        maxWindKt.map(NHCTropicalParser.knotsToMph)
    }

    var gustMph: Int? {
        gustKt.map(NHCTropicalParser.knotsToMph)
    }

    var motionSummary: String? {
        guard let dir = motionDegrees, dir.isFinite else { return nil }
        let compass = RadarGeoMath.compassBearing16(degrees: dir)
        if let speedKt = motionSpeedKt, speedKt.isFinite {
            let mph = NHCTropicalParser.knotsToMph(speedKt)
            return "\(compass) at \(mph) mph"
        }
        return compass
    }

    var leadTitle: String {
        tauHours == 0 ? "Current Center" : "+\(tauHours)h Forecast"
    }

    var formattedStormName: String {
        let trimmed = stormName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unnamed System" : trimmed.capitalized
    }

    var mapBadgeLabel: String {
        guard isCurrentCenter else {
            return "+\(tauHours)h \(category.shortBadge)"
        }
        switch category {
        case .hurricane1, .hurricane2, .hurricane3, .hurricane4, .hurricane5:
            return "Hurricane \(formattedStormName) · \(category.shortBadge)"
        case .tropicalStorm:
            return "TS \(formattedStormName)"
        case .depression:
            return "TD \(formattedStormName)"
        case .postTropical:
            return "Post-Trop \(formattedStormName)"
        case .disturbance:
            return "Low \(formattedStormName)"
        }
    }
}

struct TropicalLineOverlayData: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case forecastTrack
        case pastTrack
        case watchWarning(TropicalWatchWarningKind)
    }

    let coordinates: [[GeoCoordinate]]
    let kind: Kind
    let stormName: String?
}

struct TropicalPolygonOverlayData: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case forecastCone
        case windField(radiiKt: Int)
        case sevenDayOutlook(risk: String, prob7Day: String?)
    }

    let polygons: [RadarAlertPolygon]
    let kind: Kind
    let stormName: String?

    var primaryCentroid: GeoCoordinate? {
        polygons.max { $0.unsignedAreaEstimate < $1.unsignedAreaEstimate }?.centroid
    }
}

struct TropicalSevenDayOutlookItem: Equatable, Identifiable, Sendable {
    let id: String
    let basin: String?
    let risk: String
    let prob7Day: String?
    let centroid: GeoCoordinate

    var formattedProb7Day: String? {
        guard let raw = prob7Day?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if raw.contains("%") {
            return raw
        }
        if Double(raw) != nil {
            return "\(raw)%"
        }
        return raw
    }

    var mapBadgeLabel: String {
        if let prob = formattedProb7Day {
            return "7-Day Outlook · \(prob)"
        }
        return "7-Day Outlook"
    }

    var basinTitle: String {
        switch (basin ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "AL": return "Atlantic Basin"
        case "EP": return "East Pacific Basin"
        case "CP": return "Central Pacific Basin"
        case "": return "Tropical Basin"
        default: return "\(basin ?? "") Basin"
        }
    }

    var accentRGB: (r: Double, g: Double, b: Double) {
        Self.accentRGB(forRisk: risk)
    }

    static func accentRGB(forRisk risk: String) -> (r: Double, g: Double, b: Double) {
        let lower = risk.lowercased()
        if lower.contains("high") {
            return (239 / 255, 68 / 255, 68 / 255)
        }
        if lower.contains("medium") {
            return (249 / 255, 115 / 255, 22 / 255)
        }
        return (251 / 255, 146 / 255, 60 / 255)
    }
}

struct TropicalWeatherBundle: Equatable, Sendable {
    var cones: [TropicalPolygonOverlayData] = []
    var windFields: [TropicalPolygonOverlayData] = []
    var sevenDayOutlooks: [TropicalPolygonOverlayData] = []
    var forecastTracks: [TropicalLineOverlayData] = []
    var pastTracks: [TropicalLineOverlayData] = []
    var watchWarnings: [TropicalLineOverlayData] = []
    var forecastPoints: [TropicalForecastPoint] = []

    static let empty = TropicalWeatherBundle()

    var isEmpty: Bool {
        cones.isEmpty && windFields.isEmpty && sevenDayOutlooks.isEmpty
            && forecastTracks.isEmpty && pastTracks.isEmpty
            && watchWarnings.isEmpty && forecastPoints.isEmpty
    }

    var activeStormCount: Int {
        var keys = Set<String>()
        for point in forecastPoints {
            if let num = point.stormNumber {
                keys.insert("num:\(num)")
            } else {
                keys.insert("name:\(point.stormName.lowercased())")
            }
        }
        if keys.isEmpty {
            for cone in cones {
                if let name = cone.stormName, !name.isEmpty {
                    keys.insert("name:\(name.lowercased())")
                }
            }
        }
        return keys.count
    }

    var activeSystemCount: Int {
        activeStormCount + sevenDayOutlooks.count
    }

    var statusSummary: String {
        let count = activeSystemCount
        if count == 0 {
            return "No active tropical systems"
        }
        return "\(count) active"
    }

    var activeStormSummaries: [TropicalForecastPoint] {
        var grouped: [String: [TropicalForecastPoint]] = [:]
        var order: [String] = []
        for point in forecastPoints {
            let key = point.stormNumber.map { "num:\($0)" } ?? "name:\(point.stormName.lowercased())"
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(point)
        }
        return order.compactMap { key in
            guard let points = grouped[key] else { return nil }
            return points.first(where: \.isCurrentCenter)
                ?? points.min(by: { $0.tauHours < $1.tauHours })
        }
    }

    var sevenDayOutlookItems: [TropicalSevenDayOutlookItem] {
        sevenDayOutlooks.enumerated().compactMap { index, data in
            guard case .sevenDayOutlook(let risk, let prob) = data.kind,
                  let centroid = data.primaryCentroid else {
                return nil
            }
            return TropicalSevenDayOutlookItem(
                id: "outlook-\(index)-\(centroid.latitude)-\(centroid.longitude)",
                basin: data.stormName,
                risk: risk,
                prob7Day: prob,
                centroid: centroid
            )
        }
    }

    var boundingRegion: RadarBounds? {
        var coords: [GeoCoordinate] = forecastPoints.map(\.coordinate)
        for poly in cones + windFields + sevenDayOutlooks {
            for ring in poly.polygons {
                coords.append(contentsOf: ring.outer)
            }
        }
        for line in forecastTracks + pastTracks + watchWarnings {
            for segment in line.coordinates {
                coords.append(contentsOf: segment)
            }
        }
        guard let minLat = coords.map(\.latitude).min(),
              let maxLat = coords.map(\.latitude).max(),
              let minLon = coords.map(\.longitude).min(),
              let maxLon = coords.map(\.longitude).max() else {
            return nil
        }
        return RadarBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }
}

enum NHCTropicalParser {
    private static let knotsToMphFactor = 1.15077945

    static func knotsToMph(_ knots: Double) -> Int {
        Int((knots * knotsToMphFactor).rounded())
    }

    private struct FeatureCollection: Decodable {
        let features: [Feature]
    }

    private struct Feature: Decodable {
        let geometry: RawGeometry?
        let properties: [String: JSONValue]?
    }

    private enum JSONValue: Decodable {
        case string(String)
        case number(Double)
        case bool(Bool)
        case null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let number = try? container.decode(Double.self) {
                self = .number(number)
            } else if let string = try? container.decode(String.self) {
                self = .string(string)
            } else if let bool = try? container.decode(Bool.self) {
                self = .bool(bool)
            } else {
                self = .null
            }
        }

        var stringValue: String? {
            switch self {
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            case .number(let n):
                if n.rounded() == n {
                    return String(Int(n))
                }
                return String(n)
            default:
                return nil
            }
        }

        var doubleValue: Double? {
            switch self {
            case .number(let n): return n.isFinite ? n : nil
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let v = Double(trimmed), v.isFinite else { return nil }
                return v
            default:
                return nil
            }
        }
    }

    private struct RawGeometry: Decodable {
        let type: String
        let polygons: [[[GeoCoordinate]]]
        let lines: [[GeoCoordinate]]
        let point: GeoCoordinate?

        enum CodingKeys: String, CodingKey {
            case type
            case coordinates
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            switch type {
            case "Point":
                let pair = (try? container.decode([Double].self, forKey: .coordinates)) ?? []
                point = Self.makeCoordinate(pair)
                polygons = []
                lines = []
            case "LineString":
                let raw = (try? container.decode([[Double]].self, forKey: .coordinates)) ?? []
                let converted = Self.convertRing(raw)
                lines = converted.count >= 2 ? [converted] : []
                polygons = []
                point = nil
            case "MultiLineString":
                let raw = (try? container.decode([[[Double]]].self, forKey: .coordinates)) ?? []
                lines = raw.compactMap { segment in
                    let converted = Self.convertRing(segment)
                    return converted.count >= 2 ? converted : nil
                }
                polygons = []
                point = nil
            case "Polygon":
                let raw = (try? container.decode([[[Double]]].self, forKey: .coordinates)) ?? []
                let converted = Self.convertPolygon(raw)
                polygons = converted.isEmpty ? [] : [converted]
                lines = []
                point = nil
            case "MultiPolygon":
                let raw = (try? container.decode([[[[Double]]]].self, forKey: .coordinates)) ?? []
                polygons = raw.compactMap { rings in
                    let converted = Self.convertPolygon(rings)
                    return converted.isEmpty ? nil : converted
                }
                lines = []
                point = nil
            default:
                polygons = []
                lines = []
                point = nil
            }
        }

        private static func makeCoordinate(_ pair: [Double]) -> GeoCoordinate? {
            guard pair.count >= 2 else { return nil }
            let lon = pair[0]
            let lat = pair[1]
            guard lat.isFinite, lon.isFinite, lat >= -90, lat <= 90, lon >= -180, lon <= 180 else {
                return nil
            }
            return GeoCoordinate(latitude: lat, longitude: lon)
        }

        private static func convertRing(_ raw: [[Double]]) -> [GeoCoordinate] {
            raw.compactMap(makeCoordinate)
        }

        private static func convertPolygon(_ rawRings: [[[Double]]]) -> [[GeoCoordinate]] {
            rawRings.compactMap { ring in
                let coords = convertRing(ring)
                return coords.count >= 3 ? coords : nil
            }
        }
    }

    static func parseLayer(
        _ layer: NHCTropicalEndpoint.LayerID,
        data: Data,
        into bundle: inout TropicalWeatherBundle
    ) throws {
        let decoded = try JSONDecoder().decode(FeatureCollection.self, from: data)
        for (index, feature) in decoded.features.enumerated() {
            guard let geom = feature.geometry else { continue }
            let props = feature.properties ?? [:]

            switch layer {
            case .forecastPoints:
                let coord = geom.point ?? coordinateFromProps(props)
                guard let coord else { continue }
                let stormName = props["stormname"]?.stringValue ?? "Unnamed System"
                let stormType = props["stormtype"]?.stringValue ?? props["dvlbl"]?.stringValue ?? "TS"
                let ssnum = props["ssnum"]?.doubleValue
                let maxWindKt = props["maxwind"]?.doubleValue
                let gustKt = props["gust"]?.doubleValue
                let mslpMb = props["mslp"]?.doubleValue.flatMap { $0 > 0 ? $0 : nil }
                let tauHours = Int((props["tau"]?.doubleValue ?? props["fcstprd"]?.doubleValue ?? 0).rounded())
                let stormNumber = props["stormnum"]?.doubleValue.map { Int($0.rounded()) }
                let category = TropicalCategory.classify(
                    stormType: stormType,
                    ssnum: ssnum,
                    maxWindKt: maxWindKt
                )
                let pointID = "\(stormName)-\(stormNumber ?? 0)-\(tauHours)-\(index)"
                let time12h = formatAdvisoryTime12h(
                    validTime: props["validtime"]?.stringValue,
                    advDate: props["advdate"]?.stringValue,
                    dateLabel: props["datelbl"]?.stringValue
                )
                bundle.forecastPoints.append(
                    TropicalForecastPoint(
                        id: pointID,
                        stormName: stormName,
                        stormNumber: stormNumber,
                        basin: props["basin"]?.stringValue,
                        stormType: stormType,
                        category: category,
                        coordinate: coord,
                        tauHours: tauHours,
                        maxWindKt: maxWindKt,
                        gustKt: gustKt,
                        mslpMb: mslpMb,
                        motionDegrees: props["tcdir"]?.doubleValue,
                        motionSpeedKt: props["tcspd"]?.doubleValue,
                        advisoryNumber: props["advisnum"]?.stringValue,
                        timeLabel12h: time12h
                    )
                )

            case .forecastCone:
                let polys = makeAlertPolygons(geom.polygons)
                guard !polys.isEmpty else { continue }
                bundle.cones.append(
                    TropicalPolygonOverlayData(
                        polygons: polys,
                        kind: .forecastCone,
                        stormName: props["stormname"]?.stringValue
                    )
                )

            case .windField:
                let polys = makeAlertPolygons(geom.polygons)
                guard !polys.isEmpty else { continue }
                let radii = Int((props["radii"]?.doubleValue ?? 34).rounded())
                bundle.windFields.append(
                    TropicalPolygonOverlayData(
                        polygons: polys,
                        kind: .windField(radiiKt: radii),
                        stormName: props["stormid"]?.stringValue
                    )
                )

            case .potentialDevelopment:
                let polys = makeAlertPolygons(geom.polygons)
                guard !polys.isEmpty else { continue }
                let risk = props["risk7day"]?.stringValue ?? props["risk2day"]?.stringValue ?? "Low"
                let prob = props["prob7day"]?.stringValue
                bundle.sevenDayOutlooks.append(
                    TropicalPolygonOverlayData(
                        polygons: polys,
                        kind: .sevenDayOutlook(risk: risk, prob7Day: prob),
                        stormName: props["basin"]?.stringValue
                    )
                )

            case .forecastTrack:
                guard !geom.lines.isEmpty else { continue }
                bundle.forecastTracks.append(
                    TropicalLineOverlayData(
                        coordinates: geom.lines,
                        kind: .forecastTrack,
                        stormName: props["stormname"]?.stringValue
                    )
                )

            case .pastTrack:
                guard !geom.lines.isEmpty else { continue }
                bundle.pastTracks.append(
                    TropicalLineOverlayData(
                        coordinates: geom.lines,
                        kind: .pastTrack,
                        stormName: nil
                    )
                )

            case .watchWarning:
                guard !geom.lines.isEmpty else { continue }
                let kind = TropicalWatchWarningKind(code: props["tcww"]?.stringValue)
                bundle.watchWarnings.append(
                    TropicalLineOverlayData(
                        coordinates: geom.lines,
                        kind: .watchWarning(kind),
                        stormName: props["stormname"]?.stringValue
                    )
                )
            }
        }
    }

    static func fetchAll(userAgent: String) async throws -> TropicalWeatherBundle {
        let layers = NHCTropicalEndpoint.LayerID.allCases
        var bundle = TropicalWeatherBundle()
        var successes = 0

        try await withThrowingTaskGroup(of: (NHCTropicalEndpoint.LayerID, Data?).self) { group in
            for layer in layers {
                group.addTask {
                    var request = URLRequest(url: NHCTropicalEndpoint.queryURL(layer: layer), timeoutInterval: 20)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                            return (layer, nil)
                        }
                        return (layer, data)
                    } catch {
                        return (layer, nil)
                    }
                }
            }

            for try await (layer, data) in group {
                guard let data else { continue }
                if (try? parseLayer(layer, data: data, into: &bundle)) != nil {
                    successes += 1
                }
            }
        }

        if successes == 0 {
            throw URLError(.cannotLoadFromNetwork)
        }
        return bundle
    }

    static func formatAdvisoryTime12h(
        validTime: String?,
        advDate: String?,
        dateLabel: String?
    ) -> String? {
        if let validTime, let formatted = NWSRadarAlertsParser.format12HourClock(validTime) {
            return formatted
        }
        if let advDate, let formatted = NWSRadarAlertsParser.format12HourClock(advDate) {
            return formatted
        }
        if let advDate, let formatted = formatNHCSpaceUTC(advDate) {
            return formatted
        }
        if let dateLabel {
            let trimmed = dateLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return normalizeTo12HourLabel(trimmed)
            }
        }
        return nil
    }

    private static func formatNHCSpaceUTC(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyyMMddHH"]
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            parser.dateFormat = format
            if let date = parser.date(from: trimmed.replacingOccurrences(of: " UTC", with: "")) {
                let out = DateFormatter()
                out.locale = Locale(identifier: "en_US_POSIX")
                out.timeZone = TimeZone(secondsFromGMT: 0)
                out.dateFormat = "MMM d, h:mm a"
                out.amSymbol = "AM"
                out.pmSymbol = "PM"
                return "\(out.string(from: date)) UTC"
            }
        }
        return nil
    }

    private static func normalizeTo12HourLabel(_ label: String) -> String {
        let patterns = ["h:mm a", "h a", "EEE h a", "EEE h:mm a"]
        let upper = label.uppercased()
        if upper.contains("AM") || upper.contains("PM") {
            return label
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["HH:mm", "HHmm"] {
            parser.dateFormat = fmt
            if let date = parser.date(from: label) {
                let out = DateFormatter()
                out.locale = Locale(identifier: "en_US_POSIX")
                out.dateFormat = patterns[0]
                out.amSymbol = "AM"
                out.pmSymbol = "PM"
                return out.string(from: date)
            }
        }
        return label
    }

    private static func coordinateFromProps(_ props: [String: JSONValue]) -> GeoCoordinate? {
        guard let lat = props["lat"]?.doubleValue,
              let lon = props["lon"]?.doubleValue,
              lat >= -90, lat <= 90, lon >= -180, lon <= 180 else {
            return nil
        }
        return GeoCoordinate(latitude: lat, longitude: lon)
    }

    private static func makeAlertPolygons(_ raw: [[[GeoCoordinate]]]) -> [RadarAlertPolygon] {
        raw.compactMap { rings in
            guard let outer = rings.first, outer.count >= 3 else { return nil }
            return RadarAlertPolygon(outer: outer, holes: Array(rings.dropFirst()))
        }
    }

    static var demoBundle: TropicalWeatherBundle {
        var bundle = TropicalWeatherBundle()
        let layers: [(NHCTropicalEndpoint.LayerID, String)] = [
            (.forecastCone, demoConeGeoJSON),
            (.forecastTrack, demoForecastTrackGeoJSON),
            (.pastTrack, demoPastTrackGeoJSON),
            (.windField, demoWindFieldGeoJSON),
            (.watchWarning, demoWatchWarningGeoJSON),
            (.potentialDevelopment, demoSevenDayGeoJSON),
            (.forecastPoints, demoForecastPointsGeoJSON)
        ]
        for (layer, json) in layers {
            try? parseLayer(layer, data: Data(json.utf8), into: &bundle)
        }
        return bundle
    }

    private static let demoConeGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "Polygon",
            "coordinates": [[
              [-77.8, 25.0], [-77.1, 25.3], [-77.9, 27.6], [-79.2, 29.8],
              [-80.4, 31.6], [-81.6, 31.0], [-80.6, 28.9], [-79.3, 26.8],
              [-78.4, 24.9], [-77.8, 25.0]
            ]]
          },
          "properties": { "stormname": "ELENA", "stormtype": "HU", "stormnum": 5, "advisnum": "14" }
        }
      ]
    }
    """

    private static let demoForecastTrackGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "LineString",
            "coordinates": [[-77.7, 25.3], [-78.8, 27.2], [-79.9, 29.2], [-80.9, 31.2]]
          },
          "properties": { "stormname": "ELENA", "stormtype": "HU", "stormnum": 5 }
        }
      ]
    }
    """

    private static let demoPastTrackGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "LineString",
            "coordinates": [[-73.2, 22.8], [-74.8, 23.6], [-76.3, 24.4], [-77.7, 25.3]]
          },
          "properties": { "stormtype": "HU", "stormnum": 5, "ss": 3 }
        }
      ]
    }
    """

    private static let demoWindFieldGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "Polygon",
            "coordinates": [[
              [-79.1, 25.3], [-78.7, 26.5], [-77.7, 26.9], [-76.4, 26.3],
              [-76.2, 25.1], [-76.9, 24.0], [-78.1, 24.0], [-79.0, 24.6], [-79.1, 25.3]
            ]]
          },
          "properties": { "radii": 34, "stormid": "AL052026" }
        },
        {
          "type": "Feature",
          "geometry": {
            "type": "Polygon",
            "coordinates": [[
              [-78.5, 25.3], [-78.2, 26.0], [-77.7, 26.2], [-76.9, 25.8],
              [-76.8, 25.1], [-77.2, 24.5], [-78.0, 24.6], [-78.5, 25.3]
            ]]
          },
          "properties": { "radii": 50, "stormid": "AL052026" }
        },
        {
          "type": "Feature",
          "geometry": {
            "type": "Polygon",
            "coordinates": [[
              [-78.1, 25.3], [-77.9, 25.7], [-77.6, 25.8], [-77.2, 25.5],
              [-77.2, 25.0], [-77.6, 24.8], [-78.0, 25.0], [-78.1, 25.3]
            ]]
          },
          "properties": { "radii": 64, "stormid": "AL052026" }
        }
      ]
    }
    """

    private static let demoWatchWarningGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "LineString",
            "coordinates": [[-80.1, 25.8], [-80.0, 26.7], [-80.3, 27.6], [-80.6, 28.4]]
          },
          "properties": { "stormname": "ELENA", "tcww": "HWR" }
        },
        {
          "type": "Feature",
          "geometry": {
            "type": "LineString",
            "coordinates": [[-80.6, 28.4], [-81.1, 29.5], [-81.4, 30.5]]
          },
          "properties": { "stormname": "ELENA", "tcww": "HWA" }
        }
      ]
    }
    """

    private static let demoSevenDayGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": {
            "type": "Polygon",
            "coordinates": [[
              [-89.5, 22.0], [-86.0, 22.2], [-85.4, 24.6], [-88.8, 24.8], [-89.5, 22.0]
            ]]
          },
          "properties": { "basin": "AL", "prob7day": "60%", "risk7day": "Medium" }
        }
      ]
    }
    """

    private static let demoForecastPointsGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "geometry": { "type": "Point", "coordinates": [-77.7, 25.3] },
          "properties": {
            "stormname": "ELENA", "stormtype": "HU", "ssnum": 3, "maxwind": 105,
            "gust": 130, "mslp": 954, "tau": 0, "tcdir": 310, "tcspd": 12,
            "basin": "AL", "advisnum": "14", "stormnum": 5,
            "validtime": "2026-09-25T18:00:00Z", "datelbl": "2:00 PM"
          }
        },
        {
          "type": "Feature",
          "geometry": { "type": "Point", "coordinates": [-78.8, 27.2] },
          "properties": {
            "stormname": "ELENA", "stormtype": "HU", "ssnum": 3, "maxwind": 100,
            "gust": 120, "mslp": 958, "tau": 24, "tcdir": 325, "tcspd": 13,
            "basin": "AL", "advisnum": "14", "stormnum": 5,
            "validtime": "2026-09-26T18:00:00Z", "datelbl": "2:00 PM"
          }
        },
        {
          "type": "Feature",
          "geometry": { "type": "Point", "coordinates": [-79.9, 29.2] },
          "properties": {
            "stormname": "ELENA", "stormtype": "HU", "ssnum": 2, "maxwind": 90,
            "gust": 110, "mslp": 966, "tau": 48, "tcdir": 335, "tcspd": 14,
            "basin": "AL", "advisnum": "14", "stormnum": 5,
            "validtime": "2026-09-27T18:00:00Z", "datelbl": "2:00 PM"
          }
        },
        {
          "type": "Feature",
          "geometry": { "type": "Point", "coordinates": [-80.9, 31.2] },
          "properties": {
            "stormname": "ELENA", "stormtype": "TS", "ssnum": 0, "maxwind": 55,
            "gust": 70, "mslp": 988, "tau": 72, "tcdir": 340, "tcspd": 15,
            "basin": "AL", "advisnum": "14", "stormnum": 5,
            "validtime": "2026-09-28T18:00:00Z", "datelbl": "2:00 PM"
          }
        }
      ]
    }
    """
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

struct WindVector: Equatable, Sendable {
    let u: Double
    let v: Double
    let speedMph: Double

    init(u: Double, v: Double, speedMph: Double) {
        self.u = u
        self.v = v
        self.speedMph = speedMph
    }

    init(speedMph: Double, directionDeg: Double) {
        let clampedSpeed = max(0, speedMph.isFinite ? speedMph : 0)
        let deg = directionDeg.isFinite ? directionDeg : 0
        let rad = deg * .pi / 180.0
        self.u = -clampedSpeed * sin(rad)
        self.v = -clampedSpeed * cos(rad)
        self.speedMph = clampedSpeed
    }
}

struct WindGridField: Equatable, Sendable {
    static let defaultRows = 7
    static let defaultCols = 7
    static let minAllowedLatitude = -85.0
    static let maxAllowedLatitude = 85.0
    static let maxLongitudeSpan = 359.0
    static let minGridSpan = 0.02

    let rows: Int
    let cols: Int
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double
    let vectors: [WindVector]

    private struct OpenMeteoGridPoint: Decodable {
        struct Current: Decodable {
            let wind_speed_10m: Double?
            let wind_direction_10m: Double?
        }

        let current: Current?
    }

    static func viewportGridBounds(
        centerLat: Double,
        centerLon: Double,
        latDelta: Double,
        lonDelta: Double,
        paddingFraction: Double = 0.10
    ) -> RadarBounds {
        let safeLat = min(maxAllowedLatitude, max(minAllowedLatitude, centerLat.isFinite ? centerLat : 0))
        let safeLon = NOAAMosaic.normalizeLongitude(centerLon.isFinite ? centerLon : 0)
        let safeLatDelta = max(minGridSpan, min(170.0, latDelta.isFinite ? abs(latDelta) : 1.0))
        let safeLonDelta = max(minGridSpan, min(maxLongitudeSpan, lonDelta.isFinite ? abs(lonDelta) : 1.0))
        let padFactor = 1.0 + max(0, paddingFraction) * 2.0
        let paddedLatSpan = min(170.0, safeLatDelta * padFactor)
        let paddedLonSpan = min(maxLongitudeSpan, safeLonDelta * padFactor)
        return clampBounds(
            minLat: safeLat - paddedLatSpan * 0.5,
            maxLat: safeLat + paddedLatSpan * 0.5,
            minLon: safeLon - paddedLonSpan * 0.5,
            maxLon: safeLon + paddedLonSpan * 0.5
        )
    }

    static func clampBounds(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double
    ) -> RadarBounds {
        let rawLowLat = minLat.isFinite ? minLat : minAllowedLatitude
        let rawHighLat = maxLat.isFinite ? maxLat : maxAllowedLatitude
        var lowLat = min(maxAllowedLatitude, max(minAllowedLatitude, min(rawLowLat, rawHighLat)))
        var highLat = min(maxAllowedLatitude, max(minAllowedLatitude, max(rawLowLat, rawHighLat)))
        if highLat - lowLat < minGridSpan {
            let mid = min(maxAllowedLatitude - minGridSpan * 0.5, max(minAllowedLatitude + minGridSpan * 0.5, (lowLat + highLat) * 0.5))
            lowLat = mid - minGridSpan * 0.5
            highLat = mid + minGridSpan * 0.5
        }

        let rawLowLon = minLon.isFinite ? minLon : -179.5
        let rawHighLon = maxLon.isFinite ? maxLon : 179.5
        var lowLon = min(rawLowLon, rawHighLon)
        var highLon = max(rawLowLon, rawHighLon)
        let lonSpan = highLon - lowLon
        if lonSpan >= maxLongitudeSpan {
            lowLon = -179.5
            highLon = 179.5
        } else {
            while lowLon < -180.0 && highLon <= 180.0 {
                lowLon += 360.0
                highLon += 360.0
            }
            while highLon > 540.0 {
                lowLon -= 360.0
                highLon -= 360.0
            }
            if highLon - lowLon < minGridSpan {
                let mid = NOAAMosaic.normalizeLongitude((lowLon + highLon) * 0.5)
                lowLon = mid - minGridSpan * 0.5
                highLon = mid + minGridSpan * 0.5
            }
        }
        return RadarBounds(minLat: lowLat, maxLat: highLat, minLon: lowLon, maxLon: highLon)
    }

    static func gridCoordinates(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        rows: Int = defaultRows,
        cols: Int = defaultCols
    ) -> (bounds: RadarBounds, latitudes: [Double], longitudes: [Double]) {
        let safeRows = max(2, min(15, rows))
        let safeCols = max(2, min(15, cols))
        let clamped = clampBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        var lats: [Double] = []
        var lons: [Double] = []
        lats.reserveCapacity(safeRows * safeCols)
        lons.reserveCapacity(safeRows * safeCols)

        let latStep = (clamped.maxLat - clamped.minLat) / Double(safeRows - 1)
        let lonStep = (clamped.maxLon - clamped.minLon) / Double(safeCols - 1)

        for r in 0..<safeRows {
            let lat = min(maxAllowedLatitude, max(minAllowedLatitude, clamped.minLat + Double(r) * latStep))
            for c in 0..<safeCols {
                let rawLon = clamped.minLon + Double(c) * lonStep
                let lon = NOAAMosaic.normalizeLongitude(rawLon)
                lats.append(lat)
                lons.append(lon)
            }
        }
        return (clamped, lats, lons)
    }

    static func buildGridURL(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        rows: Int = defaultRows,
        cols: Int = defaultCols
    ) -> URL? {
        let grid = gridCoordinates(
            minLat: minLat,
            maxLat: maxLat,
            minLon: minLon,
            maxLon: maxLon,
            rows: rows,
            cols: cols
        )
        let posix = Locale(identifier: "en_US_POSIX")
        let latCSV = grid.latitudes.map { String(format: "%.4f", locale: posix, $0) }.joined(separator: ",")
        let lonCSV = grid.longitudes.map { String(format: "%.4f", locale: posix, $0) }.joined(separator: ",")
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: latCSV),
            URLQueryItem(name: "longitude", value: lonCSV),
            URLQueryItem(name: "current", value: "wind_speed_10m,wind_direction_10m"),
            URLQueryItem(name: "wind_speed_unit", value: "mph")
        ]
        return components?.url
    }

    static func parseOpenMeteoGrid(
        data: Data,
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        rows: Int = defaultRows,
        cols: Int = defaultCols
    ) throws -> WindGridField {
        let safeRows = max(2, min(15, rows))
        let safeCols = max(2, min(15, cols))
        let clamped = clampBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        let decoder = JSONDecoder()
        let items: [OpenMeteoGridPoint]
        if let list = try? decoder.decode([OpenMeteoGridPoint].self, from: data) {
            items = list
        } else if let single = try? decoder.decode(OpenMeteoGridPoint.self, from: data) {
            items = [single]
        } else {
            throw URLError(.cannotParseResponse)
        }

        let expectedCount = safeRows * safeCols
        guard items.count == expectedCount else {
            throw URLError(.cannotParseResponse)
        }

        let vectors = items.map { item -> WindVector in
            let speed = item.current?.wind_speed_10m ?? 0
            let direction = item.current?.wind_direction_10m ?? 0
            return WindVector(speedMph: speed, directionDeg: direction)
        }
        return WindGridField(
            rows: safeRows,
            cols: safeCols,
            minLat: clamped.minLat,
            maxLat: clamped.maxLat,
            minLon: clamped.minLon,
            maxLon: clamped.maxLon,
            vectors: vectors
        )
    }

    func sample(lat: Double, lon: Double) -> WindVector? {
        guard rows >= 2, cols >= 2, vectors.count == rows * cols else { return nil }
        guard lat.isFinite, lon.isFinite, lat >= minLat, lat <= maxLat else { return nil }

        let adjustedLon: Double
        if lon >= minLon && lon <= maxLon {
            adjustedLon = lon
        } else if lon + 360.0 >= minLon && lon + 360.0 <= maxLon {
            adjustedLon = lon + 360.0
        } else if lon - 360.0 >= minLon && lon - 360.0 <= maxLon {
            adjustedLon = lon - 360.0
        } else {
            return nil
        }

        let latSpan = maxLat - minLat
        let lonSpan = maxLon - minLon
        guard latSpan > 0, lonSpan > 0 else { return nil }

        let fy = min(Double(rows - 1), max(0, ((lat - minLat) / latSpan) * Double(rows - 1)))
        let fx = min(Double(cols - 1), max(0, ((adjustedLon - minLon) / lonSpan) * Double(cols - 1)))

        let r0 = min(rows - 2, max(0, Int(floor(fy))))
        let c0 = min(cols - 2, max(0, Int(floor(fx))))
        let r1 = r0 + 1
        let c1 = c0 + 1

        let ty = fy - Double(r0)
        let tx = fx - Double(c0)

        let v00 = vectors[r0 * cols + c0]
        let v01 = vectors[r0 * cols + c1]
        let v10 = vectors[r1 * cols + c0]
        let v11 = vectors[r1 * cols + c1]

        let u0 = v00.u + (v01.u - v00.u) * tx
        let u1 = v10.u + (v11.u - v10.u) * tx
        let u = u0 + (u1 - u0) * ty

        let y0 = v00.v + (v01.v - v00.v) * tx
        let y1 = v10.v + (v11.v - v10.v) * tx
        let v = y0 + (y1 - y0) * ty

        return WindVector(u: u, v: v, speedMph: hypot(u, v))
    }
}

struct WeatherColorStop: Equatable, Sendable {
    let value: Double
    let r: Double
    let g: Double
    let b: Double
    let a: Double
}

enum WeatherMapLayer: String, CaseIterable, Identifiable, Sendable {
    case none = "Off"
    case temperature = "Temperature"
    case feelsLike = "Feels Like"
    case windSpeed = "Wind Speed"
    case windGusts = "Wind Gusts"
    case humidity = "Humidity"
    case pressure = "Air Pressure"
    case cloudCover = "Cloud Cover"
    case forecastPrecip = "Forecast Precip"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .none: return "Off"
        case .temperature: return "Temp"
        case .feelsLike: return "Feels"
        case .windSpeed: return "Wind"
        case .windGusts: return "Gusts"
        case .humidity: return "Humidity"
        case .pressure: return "Pressure"
        case .cloudCover: return "Clouds"
        case .forecastPrecip: return "Precip"
        }
    }

    var unit: String {
        switch self {
        case .none: return ""
        case .temperature, .feelsLike: return "°F"
        case .windSpeed, .windGusts: return "mph"
        case .humidity, .cloudCover: return "%"
        case .pressure: return "hPa"
        case .forecastPrecip: return "in/h"
        }
    }

    var legendLabels: [String] {
        switch self {
        case .none:
            return []
        case .temperature, .feelsLike:
            return ["0°", "32°", "65°", "95°+"]
        case .windSpeed, .windGusts:
            return ["0", "15", "30", "50+ mph"]
        case .humidity:
            return ["15%", "45%", "75%", "100%"]
        case .pressure:
            return ["980", "1005", "1020", "1040 hPa"]
        case .cloudCover:
            return ["0%", "35%", "70%", "100%"]
        case .forecastPrecip:
            return ["0", "0.1", "0.4", "1.0+ in/h"]
        }
    }

    var colorStops: [WeatherColorStop] {
        switch self {
        case .none:
            return []
        case .temperature, .feelsLike:
            return [
                WeatherColorStop(value: -10, r: 109, g: 40, b: 217, a: 215),
                WeatherColorStop(value: 15, r: 59, g: 130, b: 246, a: 210),
                WeatherColorStop(value: 32, r: 56, g: 189, b: 248, a: 205),
                WeatherColorStop(value: 50, r: 34, g: 197, b: 94, a: 200),
                WeatherColorStop(value: 68, r: 250, g: 204, b: 21, a: 205),
                WeatherColorStop(value: 82, r: 249, g: 115, b: 22, a: 215),
                WeatherColorStop(value: 98, r: 239, g: 68, b: 68, a: 225),
                WeatherColorStop(value: 112, r: 190, g: 24, b: 93, a: 230)
            ]
        case .windSpeed, .windGusts:
            return [
                WeatherColorStop(value: 0, r: 30, g: 58, b: 138, a: 110),
                WeatherColorStop(value: 8, r: 56, g: 189, b: 248, a: 165),
                WeatherColorStop(value: 18, r: 34, g: 197, b: 94, a: 190),
                WeatherColorStop(value: 28, r: 250, g: 204, b: 21, a: 205),
                WeatherColorStop(value: 40, r: 249, g: 115, b: 22, a: 220),
                WeatherColorStop(value: 55, r: 239, g: 68, b: 68, a: 230),
                WeatherColorStop(value: 75, r: 192, g: 38, b: 211, a: 235)
            ]
        case .humidity:
            return [
                WeatherColorStop(value: 15, r: 180, g: 83, b: 9, a: 160),
                WeatherColorStop(value: 35, r: 250, g: 204, b: 21, a: 170),
                WeatherColorStop(value: 55, r: 34, g: 197, b: 94, a: 185),
                WeatherColorStop(value: 75, r: 6, g: 182, b: 212, a: 200),
                WeatherColorStop(value: 95, r: 37, g: 99, b: 235, a: 215)
            ]
        case .pressure:
            return [
                WeatherColorStop(value: 980, r: 168, g: 85, b: 247, a: 210),
                WeatherColorStop(value: 996, r: 59, g: 130, b: 246, a: 195),
                WeatherColorStop(value: 1012, r: 34, g: 197, b: 94, a: 175),
                WeatherColorStop(value: 1024, r: 250, g: 204, b: 21, a: 190),
                WeatherColorStop(value: 1040, r: 239, g: 68, b: 68, a: 210)
            ]
        case .cloudCover:
            return [
                WeatherColorStop(value: 0, r: 15, g: 23, b: 42, a: 0),
                WeatherColorStop(value: 25, r: 148, g: 163, b: 184, a: 75),
                WeatherColorStop(value: 60, r: 203, g: 213, b: 225, a: 145),
                WeatherColorStop(value: 100, r: 248, g: 250, b: 252, a: 210)
            ]
        case .forecastPrecip:
            return [
                WeatherColorStop(value: 0.0, r: 0, g: 0, b: 0, a: 0),
                WeatherColorStop(value: 0.01, r: 56, g: 189, b: 248, a: 130),
                WeatherColorStop(value: 0.08, r: 34, g: 197, b: 94, a: 185),
                WeatherColorStop(value: 0.25, r: 250, g: 204, b: 21, a: 205),
                WeatherColorStop(value: 0.50, r: 249, g: 115, b: 22, a: 220),
                WeatherColorStop(value: 1.00, r: 239, g: 68, b: 68, a: 230)
            ]
        }
    }

    func rgba(for value: Double) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let stops = colorStops
        guard let first = stops.first, let last = stops.last, value.isFinite else {
            return (0, 0, 0, 0)
        }
        if value <= first.value {
            return (
                UInt8(clamping: Int(first.r.rounded())),
                UInt8(clamping: Int(first.g.rounded())),
                UInt8(clamping: Int(first.b.rounded())),
                UInt8(clamping: Int(first.a.rounded()))
            )
        }
        if value >= last.value {
            return (
                UInt8(clamping: Int(last.r.rounded())),
                UInt8(clamping: Int(last.g.rounded())),
                UInt8(clamping: Int(last.b.rounded())),
                UInt8(clamping: Int(last.a.rounded()))
            )
        }
        for idx in 0..<(stops.count - 1) {
            let low = stops[idx]
            let high = stops[idx + 1]
            if value <= high.value {
                let span = max(1e-9, high.value - low.value)
                let t = (value - low.value) / span
                let r = low.r + (high.r - low.r) * t
                let g = low.g + (high.g - low.g) * t
                let b = low.b + (high.b - low.b) * t
                let a = low.a + (high.a - low.a) * t
                return (
                    UInt8(clamping: Int(r.rounded())),
                    UInt8(clamping: Int(g.rounded())),
                    UInt8(clamping: Int(b.rounded())),
                    UInt8(clamping: Int(a.rounded()))
                )
            }
        }
        return (0, 0, 0, 0)
    }

    var colorLUT: WeatherColorLUT {
        WeatherColorLUT.lut(for: self)
    }
}

struct WeatherColorLUT: Sendable {
    static let entryCount = 256

    let minValue: Double
    let maxValue: Double
    let invSpan: Double
    let rgbaBytes: [UInt8]

    private static let cachedLUTs: [WeatherMapLayer: WeatherColorLUT] = {
        var map: [WeatherMapLayer: WeatherColorLUT] = [:]
        for layer in WeatherMapLayer.allCases {
            map[layer] = WeatherColorLUT(layer: layer)
        }
        return map
    }()

    static func lut(for layer: WeatherMapLayer) -> WeatherColorLUT {
        cachedLUTs[layer] ?? WeatherColorLUT(layer: layer)
    }

    init(layer: WeatherMapLayer) {
        let stops = layer.colorStops
        guard let first = stops.first, let last = stops.last else {
            minValue = 0
            maxValue = 1
            invSpan = 0
            rgbaBytes = [UInt8](repeating: 0, count: Self.entryCount * 4)
            return
        }
        minValue = first.value
        maxValue = last.value
        let span = max(1e-9, last.value - first.value)
        invSpan = Double(Self.entryCount - 1) / span
        var bytes = [UInt8](repeating: 0, count: Self.entryCount * 4)
        for i in 0..<Self.entryCount {
            let value = first.value + (Double(i) / Double(Self.entryCount - 1)) * span
            let rgba = layer.rgba(for: value)
            let base = i * 4
            bytes[base] = rgba.r
            bytes[base + 1] = rgba.g
            bytes[base + 2] = rgba.b
            bytes[base + 3] = rgba.a
        }
        rgbaBytes = bytes
    }

    @inline(__always)
    func index(for value: Double) -> Int {
        guard value.isFinite else { return 0 }
        if value <= minValue { return 0 }
        if value >= maxValue { return Self.entryCount - 1 }
        let idx = Int(((value - minValue) * invSpan).rounded())
        return min(Self.entryCount - 1, max(0, idx))
    }

    @inline(__always)
    func rgba(for value: Double) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard value.isFinite else { return (0, 0, 0, 0) }
        let base = index(for: value) * 4
        return (rgbaBytes[base], rgbaBytes[base + 1], rgbaBytes[base + 2], rgbaBytes[base + 3])
    }
}

struct PointWeatherSample: Equatable, Sendable {
    let temperatureF: Double
    let apparentTemperatureF: Double
    let humidityPercent: Double
    let windSpeedMph: Double
    let windDirectionDeg: Double
    let windGustsMph: Double
    let pressureHpa: Double
    let cloudCoverPercent: Double
    let precipitationInPerHour: Double
    let windVector: WindVector

    var windCompass16: String {
        RadarGeoMath.compassBearing16(degrees: windDirectionDeg)
    }
}

struct IsobarContourLine: Equatable, Sendable {
    let pressureHpa: Int
    let segments: [[GeoCoordinate]]
}

struct IsobarPressureCenter: Equatable, Identifiable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case high = "H"
        case low = "L"
    }

    let id: String
    let kind: Kind
    let pressureHpa: Int
    let coordinate: GeoCoordinate
}

struct IsobarContourSet: Equatable, Sendable {
    let contours: [IsobarContourLine]
    let centers: [IsobarPressureCenter]

    static let empty = IsobarContourSet(contours: [], centers: [])
}

struct WeatherForecastGrid: Equatable, Sendable {
    struct HourSlice: Equatable, Sendable {
        let temperature: [Double]
        let apparentTemperature: [Double]
        let humidity: [Double]
        let windSpeed: [Double]
        let windVectors: [WindVector]
        let windGusts: [Double]
        let pressureMsl: [Double]
        let cloudCover: [Double]
        let precipitation: [Double]

        func values(for layer: WeatherMapLayer) -> [Double]? {
            switch layer {
            case .none: return nil
            case .temperature: return temperature
            case .feelsLike: return apparentTemperature
            case .windSpeed: return windSpeed
            case .windGusts: return windGusts
            case .humidity: return humidity
            case .pressure: return pressureMsl
            case .cloudCover: return cloudCover
            case .forecastPrecip: return precipitation
            }
        }
    }

    let rows: Int
    let cols: Int
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double
    let hourTimestamps: [String]
    let hourDates: [Date?]
    let hours: [HourSlice]

    init(
        rows: Int,
        cols: Int,
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        hourTimestamps: [String],
        hourDates: [Date?]? = nil,
        hours: [HourSlice]
    ) {
        self.rows = rows
        self.cols = cols
        self.minLat = minLat
        self.maxLat = maxLat
        self.minLon = minLon
        self.maxLon = maxLon
        self.hourTimestamps = hourTimestamps
        self.hourDates = hourDates ?? hourTimestamps.map { Self.parseOpenMeteoGMTDate($0) }
        self.hours = hours
    }

    var bounds: RadarBounds {
        RadarBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }

    private struct OpenMeteoForecastGridPoint: Decodable {
        struct Hourly: Decodable {
            let time: [String]?
            let temperature_2m: [Double?]?
            let apparent_temperature: [Double?]?
            let relative_humidity_2m: [Double?]?
            let wind_speed_10m: [Double?]?
            let wind_direction_10m: [Double?]?
            let wind_gusts_10m: [Double?]?
            let pressure_msl: [Double?]?
            let cloud_cover: [Double?]?
            let precipitation: [Double?]?
        }

        let hourly: Hourly?
    }

    static func buildForecastGridURL(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        rows: Int = WindGridField.defaultRows,
        cols: Int = WindGridField.defaultCols
    ) -> URL? {
        let grid = WindGridField.gridCoordinates(
            minLat: minLat,
            maxLat: maxLat,
            minLon: minLon,
            maxLon: maxLon,
            rows: rows,
            cols: cols
        )
        let posix = Locale(identifier: "en_US_POSIX")
        let latCSV = grid.latitudes.map { String(format: "%.4f", locale: posix, $0) }.joined(separator: ",")
        let lonCSV = grid.longitudes.map { String(format: "%.4f", locale: posix, $0) }.joined(separator: ",")
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: latCSV),
            URLQueryItem(name: "longitude", value: lonCSV),
            URLQueryItem(
                name: "hourly",
                value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,cloud_cover,precipitation"
            ),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "precipitation_unit", value: "inch")
        ]
        return components?.url
    }

    static func parseOpenMeteoForecastGrid(
        data: Data,
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        rows: Int = WindGridField.defaultRows,
        cols: Int = WindGridField.defaultCols
    ) throws -> WeatherForecastGrid {
        let safeRows = max(2, min(15, rows))
        let safeCols = max(2, min(15, cols))
        let clamped = WindGridField.clampBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
        let decoder = JSONDecoder()
        let items: [OpenMeteoForecastGridPoint]
        if let list = try? decoder.decode([OpenMeteoForecastGridPoint].self, from: data) {
            items = list
        } else if let single = try? decoder.decode(OpenMeteoForecastGridPoint.self, from: data) {
            items = [single]
        } else {
            throw URLError(.cannotParseResponse)
        }

        let pointCount = safeRows * safeCols
        guard items.count == pointCount else {
            throw URLError(.cannotParseResponse)
        }

        let timestamps = items.compactMap { $0.hourly?.time }.first(where: { !$0.isEmpty }) ?? []
        let hourCount = timestamps.count
        guard hourCount > 0 else {
            throw URLError(.cannotParseResponse)
        }

        func value(_ list: [Double?]?, at index: Int, fallback: Double) -> Double {
            guard let list, list.indices.contains(index), let val = list[index], val.isFinite else {
                return fallback
            }
            return val
        }

        var slices: [HourSlice] = []
        slices.reserveCapacity(hourCount)

        for hour in 0..<hourCount {
            var temp = [Double](repeating: 0, count: pointCount)
            var apparent = [Double](repeating: 0, count: pointCount)
            var humidity = [Double](repeating: 0, count: pointCount)
            var windSpeed = [Double](repeating: 0, count: pointCount)
            var windVectors = [WindVector]()
            windVectors.reserveCapacity(pointCount)
            var windGusts = [Double](repeating: 0, count: pointCount)
            var pressure = [Double](repeating: 1013.25, count: pointCount)
            var cloud = [Double](repeating: 0, count: pointCount)
            var precip = [Double](repeating: 0, count: pointCount)

            for idx in 0..<pointCount {
                let h = items[idx].hourly
                temp[idx] = value(h?.temperature_2m, at: hour, fallback: 0)
                apparent[idx] = value(h?.apparent_temperature, at: hour, fallback: temp[idx])
                humidity[idx] = min(100, max(0, value(h?.relative_humidity_2m, at: hour, fallback: 0)))
                let speed = max(0, value(h?.wind_speed_10m, at: hour, fallback: 0))
                let dir = value(h?.wind_direction_10m, at: hour, fallback: 0)
                windSpeed[idx] = speed
                windVectors.append(WindVector(speedMph: speed, directionDeg: dir))
                windGusts[idx] = max(speed, value(h?.wind_gusts_10m, at: hour, fallback: speed))
                pressure[idx] = value(h?.pressure_msl, at: hour, fallback: 1013.25)
                cloud[idx] = min(100, max(0, value(h?.cloud_cover, at: hour, fallback: 0)))
                precip[idx] = max(0, value(h?.precipitation, at: hour, fallback: 0))
            }

            slices.append(
                HourSlice(
                    temperature: temp,
                    apparentTemperature: apparent,
                    humidity: humidity,
                    windSpeed: windSpeed,
                    windVectors: windVectors,
                    windGusts: windGusts,
                    pressureMsl: pressure,
                    cloudCover: cloud,
                    precipitation: precip
                )
            )
        }

        return WeatherForecastGrid(
            rows: safeRows,
            cols: safeCols,
            minLat: clamped.minLat,
            maxLat: clamped.maxLat,
            minLon: clamped.minLon,
            maxLon: clamped.maxLon,
            hourTimestamps: timestamps,
            hours: slices
        )
    }

    func windField(forHour hourIndex: Int) -> WindGridField? {
        guard hours.indices.contains(hourIndex) else { return nil }
        return WindGridField(
            rows: rows,
            cols: cols,
            minLat: minLat,
            maxLat: maxLat,
            minLon: minLon,
            maxLon: maxLon,
            vectors: hours[hourIndex].windVectors
        )
    }

    func interpolationWeights(lat: Double, lon: Double) -> (r0: Int, c0: Int, r1: Int, c1: Int, tx: Double, ty: Double)? {
        guard rows >= 2, cols >= 2 else { return nil }
        guard lat.isFinite, lon.isFinite, lat >= minLat, lat <= maxLat else { return nil }

        let adjustedLon: Double
        if lon >= minLon && lon <= maxLon {
            adjustedLon = lon
        } else if lon + 360.0 >= minLon && lon + 360.0 <= maxLon {
            adjustedLon = lon + 360.0
        } else if lon - 360.0 >= minLon && lon - 360.0 <= maxLon {
            adjustedLon = lon - 360.0
        } else {
            return nil
        }

        let latSpan = maxLat - minLat
        let lonSpan = maxLon - minLon
        guard latSpan > 0, lonSpan > 0 else { return nil }

        let fy = min(Double(rows - 1), max(0, ((lat - minLat) / latSpan) * Double(rows - 1)))
        let fx = min(Double(cols - 1), max(0, ((adjustedLon - minLon) / lonSpan) * Double(cols - 1)))

        let r0 = min(rows - 2, max(0, Int(floor(fy))))
        let c0 = min(cols - 2, max(0, Int(floor(fx))))
        let r1 = r0 + 1
        let c1 = c0 + 1

        return (r0, c0, r1, c1, fx - Double(c0), fy - Double(r0))
    }

    private func bilerp(_ values: [Double], _ w: (r0: Int, c0: Int, r1: Int, c1: Int, tx: Double, ty: Double)) -> Double {
        let a = values[w.r0 * cols + w.c0]
        let b = values[w.r0 * cols + w.c1]
        let c = values[w.r1 * cols + w.c0]
        let d = values[w.r1 * cols + w.c1]
        let top = a + (b - a) * w.tx
        let bottom = c + (d - c) * w.tx
        return top + (bottom - top) * w.ty
    }

    func sampleLayerValue(
        _ layer: WeatherMapLayer,
        at lat: Double,
        lon: Double,
        hourIndex: Int
    ) -> Double? {
        guard hours.indices.contains(hourIndex),
              let values = hours[hourIndex].values(for: layer),
              values.count == rows * cols,
              let w = interpolationWeights(lat: lat, lon: lon) else {
            return nil
        }
        return bilerp(values, w)
    }

    func sampleWeather(at lat: Double, lon: Double, hourIndex: Int) -> PointWeatherSample? {
        guard hours.indices.contains(hourIndex),
              let w = interpolationWeights(lat: lat, lon: lon) else {
            return nil
        }
        let slice = hours[hourIndex]
        guard slice.temperature.count == rows * cols else { return nil }

        let v00 = slice.windVectors[w.r0 * cols + w.c0]
        let v01 = slice.windVectors[w.r0 * cols + w.c1]
        let v10 = slice.windVectors[w.r1 * cols + w.c0]
        let v11 = slice.windVectors[w.r1 * cols + w.c1]
        let u0 = v00.u + (v01.u - v00.u) * w.tx
        let u1 = v10.u + (v11.u - v10.u) * w.tx
        let u = u0 + (u1 - u0) * w.ty
        let y0 = v00.v + (v01.v - v00.v) * w.tx
        let y1 = v10.v + (v11.v - v10.v) * w.tx
        let v = y0 + (y1 - y0) * w.ty
        let speed = hypot(u, v)
        let windVector = WindVector(u: u, v: v, speedMph: speed)

        var dirDeg = atan2(-u, -v) * 180.0 / .pi
        if dirDeg < 0 { dirDeg += 360.0 }

        return PointWeatherSample(
            temperatureF: bilerp(slice.temperature, w),
            apparentTemperatureF: bilerp(slice.apparentTemperature, w),
            humidityPercent: bilerp(slice.humidity, w),
            windSpeedMph: speed,
            windDirectionDeg: dirDeg,
            windGustsMph: max(speed, bilerp(slice.windGusts, w)),
            pressureHpa: bilerp(slice.pressureMsl, w),
            cloudCoverPercent: bilerp(slice.cloudCover, w),
            precipitationInPerHour: bilerp(slice.precipitation, w),
            windVector: windVector
        )
    }

    func nearestHourIndex(to date: Date) -> Int {
        guard !hourDates.isEmpty else { return 0 }
        var bestIndex = 0
        var bestDelta = Double.greatestFiniteMagnitude
        for (idx, parsed) in hourDates.enumerated() {
            guard let parsed else { continue }
            let delta = abs(parsed.timeIntervalSince(date))
            if delta < bestDelta {
                bestDelta = delta
                bestIndex = idx
            }
        }
        return bestIndex
    }

    private static let gmtDateLock = NSLock()
    private static let gmtISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let gmtShortFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return df
    }()

    static func parseOpenMeteoGMTDate(_ stamp: String) -> Date? {
        let trimmed = stamp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        gmtDateLock.lock()
        defer { gmtDateLock.unlock() }
        if let d = gmtISOFormatter.date(from: trimmed) { return d }
        return gmtShortFormatter.date(from: trimmed)
    }

    func isobars(forHour hourIndex: Int, stepHpa: Int = 4) -> IsobarContourSet {
        guard hours.indices.contains(hourIndex),
              rows >= 2, cols >= 2,
              hours[hourIndex].pressureMsl.count == rows * cols else {
            return .empty
        }
        let pressures = hours[hourIndex].pressureMsl
        guard let minP = pressures.min(), let maxP = pressures.max(), minP.isFinite, maxP.isFinite else {
            return .empty
        }

        let step = max(1, stepHpa)
        let latStep = (maxLat - minLat) / Double(rows - 1)
        let lonStep = (maxLon - minLon) / Double(cols - 1)

        func coord(row r: Double, col c: Double) -> GeoCoordinate {
            GeoCoordinate(
                latitude: minLat + r * latStep,
                longitude: NOAAMosaic.normalizeLongitude(minLon + c * lonStep)
            )
        }

        func interpPoint(
            rA: Double, cA: Double, vA: Double,
            rB: Double, cB: Double, vB: Double,
            level: Double
        ) -> GeoCoordinate {
            let denom = vB - vA
            let t = abs(denom) > 1e-9 ? min(1.0, max(0.0, (level - vA) / denom)) : 0.5
            return coord(row: rA + (rB - rA) * t, col: cA + (cB - cA) * t)
        }

        let startLevel = Int(floor(minP / Double(step))) * step
        let endLevel = Int(ceil(maxP / Double(step))) * step
        var contourLines: [IsobarContourLine] = []

        for levelInt in stride(from: startLevel, through: endLevel, by: step) {
            let level = Double(levelInt)
            var rawSegments: [(GeoCoordinate, GeoCoordinate)] = []

            for r in 0..<(rows - 1) {
                for c in 0..<(cols - 1) {
                    let vBL = pressures[r * cols + c]
                    let vBR = pressures[r * cols + (c + 1)]
                    let vTR = pressures[(r + 1) * cols + (c + 1)]
                    let vTL = pressures[(r + 1) * cols + c]

                    var mask = 0
                    if vBL >= level { mask |= 1 }
                    if vBR >= level { mask |= 2 }
                    if vTR >= level { mask |= 4 }
                    if vTL >= level { mask |= 8 }
                    if mask == 0 || mask == 15 { continue }

                    let rf = Double(r)
                    let cf = Double(c)
                    func edgePoint(_ edge: Int) -> GeoCoordinate {
                        switch edge {
                        case 0:
                            return interpPoint(rA: rf, cA: cf, vA: vBL, rB: rf, cB: cf + 1, vB: vBR, level: level)
                        case 1:
                            return interpPoint(rA: rf, cA: cf + 1, vA: vBR, rB: rf + 1, cB: cf + 1, vB: vTR, level: level)
                        case 2:
                            return interpPoint(rA: rf + 1, cA: cf + 1, vA: vTR, rB: rf + 1, cB: cf, vB: vTL, level: level)
                        default:
                            return interpPoint(rA: rf + 1, cA: cf, vA: vTL, rB: rf, cB: cf, vB: vBL, level: level)
                        }
                    }

                    let edgePairs: [(Int, Int)]
                    switch mask {
                    case 1, 14: edgePairs = [(3, 0)]
                    case 2, 13: edgePairs = [(0, 1)]
                    case 3, 12: edgePairs = [(3, 1)]
                    case 4, 11: edgePairs = [(1, 2)]
                    case 5:
                        let center = (vBL + vBR + vTR + vTL) * 0.25
                        edgePairs = center >= level ? [(3, 2), (0, 1)] : [(3, 0), (1, 2)]
                    case 6, 9: edgePairs = [(0, 2)]
                    case 7, 8: edgePairs = [(3, 2)]
                    case 10:
                        let center = (vBL + vBR + vTR + vTL) * 0.25
                        edgePairs = center >= level ? [(0, 3), (2, 1)] : [(0, 1), (2, 3)]
                    default:
                        edgePairs = []
                    }

                    for (eA, eB) in edgePairs {
                        rawSegments.append((edgePoint(eA), edgePoint(eB)))
                    }
                }
            }

            if !rawSegments.isEmpty {
                let chained = Self.chainSegments(rawSegments)
                contourLines.append(IsobarContourLine(pressureHpa: levelInt, segments: chained))
            }
        }

        var centers: [IsobarPressureCenter] = []
        if rows >= 3, cols >= 3 {
            for r in 1..<(rows - 1) {
                for c in 1..<(cols - 1) {
                    let centerVal = pressures[r * cols + c]
                    var isMax = true
                    var isMin = true
                    for dr in -1...1 {
                        for dc in -1...1 where dr != 0 || dc != 0 {
                            let neighbor = pressures[(r + dr) * cols + (c + dc)]
                            if neighbor >= centerVal { isMax = false }
                            if neighbor <= centerVal { isMin = false }
                        }
                    }
                    let rounded = Int(centerVal.rounded())
                    if isMax && centerVal >= 1020.0 {
                        centers.append(
                            IsobarPressureCenter(
                                id: "H-\(r)-\(c)-\(rounded)",
                                kind: .high,
                                pressureHpa: rounded,
                                coordinate: coord(row: Double(r), col: Double(c))
                            )
                        )
                    } else if isMin && centerVal <= 1004.0 {
                        centers.append(
                            IsobarPressureCenter(
                                id: "L-\(r)-\(c)-\(rounded)",
                                kind: .low,
                                pressureHpa: rounded,
                                coordinate: coord(row: Double(r), col: Double(c))
                            )
                        )
                    }
                }
            }
        }

        return IsobarContourSet(contours: contourLines, centers: centers)
    }

    private static func chainSegments(_ segments: [(GeoCoordinate, GeoCoordinate)]) -> [[GeoCoordinate]] {
        var remaining = segments
        var polylines: [[GeoCoordinate]] = []
        let eps = 1e-4

        func matches(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Bool {
            abs(a.latitude - b.latitude) < eps && abs(a.longitude - b.longitude) < eps
        }

        while !remaining.isEmpty {
            let first = remaining.removeFirst()
            var chain = [first.0, first.1]
            var extended = true
            while extended {
                extended = false
                for idx in remaining.indices {
                    let seg = remaining[idx]
                    if matches(chain.last!, seg.0) {
                        chain.append(seg.1)
                        remaining.remove(at: idx)
                        extended = true
                        break
                    } else if matches(chain.last!, seg.1) {
                        chain.append(seg.0)
                        remaining.remove(at: idx)
                        extended = true
                        break
                    } else if matches(chain.first!, seg.1) {
                        chain.insert(seg.0, at: 0)
                        remaining.remove(at: idx)
                        extended = true
                        break
                    } else if matches(chain.first!, seg.0) {
                        chain.insert(seg.1, at: 0)
                        remaining.remove(at: idx)
                        extended = true
                        break
                    }
                }
            }
            polylines.append(chain)
        }
        return polylines
    }
}

final class SpatialGridCache<Value> {
    struct Entry {
        let id: String
        let bounds: RadarBounds
        let value: Value
        let fetchedAt: Date
    }

    static var defaultOverscanPadding: Double { 1.10 }
    static var defaultTTL: TimeInterval { 12 * 60 }
    static var defaultCoarseTTL: TimeInterval { 30 * 60 }
    static var defaultCoarseOverscanMultiplier: Double { 3.0 }
    static var defaultMaxZoomRatio: Double { 6.0 }
    static var defaultFallbackMaxZoomRatio: Double { 14.0 }

    private var entries: [Entry] = []
    private var nextID = 1
    private let maxEntries: Int
    private let ttl: TimeInterval
    private let maxZoomRatio: Double

    init(
        maxEntries: Int = 8,
        ttl: TimeInterval = defaultTTL,
        maxZoomRatio: Double = defaultMaxZoomRatio
    ) {
        self.maxEntries = max(1, maxEntries)
        self.ttl = ttl
        self.maxZoomRatio = maxZoomRatio
    }

    static func canReuse(
        cachedBounds: RadarBounds,
        fetchedAt: Date,
        forViewport viewport: RadarBounds,
        now: Date = Date(),
        ttl: TimeInterval = defaultTTL,
        maxZoomRatio: Double = defaultMaxZoomRatio
    ) -> Bool {
        guard now.timeIntervalSince(fetchedAt) <= ttl else { return false }
        guard cachedBounds.containsBounds(viewport) else { return false }
        let latRatio = cachedBounds.latSpan / max(WindGridField.minGridSpan, viewport.latSpan)
        let lonRatio = cachedBounds.lonSpan / max(WindGridField.minGridSpan, viewport.lonSpan)
        return latRatio <= maxZoomRatio && lonRatio <= maxZoomRatio
    }

    func lookup(forViewport viewport: RadarBounds, now: Date = Date()) -> Entry? {
        entries.removeAll { now.timeIntervalSince($0.fetchedAt) > ttl }
        var bestIndex: Int?
        var bestArea = Double.greatestFiniteMagnitude
        for (idx, entry) in entries.enumerated() {
            guard Self.canReuse(
                cachedBounds: entry.bounds,
                fetchedAt: entry.fetchedAt,
                forViewport: viewport,
                now: now,
                ttl: ttl,
                maxZoomRatio: maxZoomRatio
            ) else { continue }
            let area = entry.bounds.areaEstimate
            if area < bestArea {
                bestArea = area
                bestIndex = idx
            }
        }
        guard let idx = bestIndex else { return nil }
        let match = entries.remove(at: idx)
        entries.append(match)
        return match
    }

    func lookupFallback(
        forViewport viewport: RadarBounds,
        now: Date = Date(),
        maxZoomRatio fallbackZoomRatio: Double = defaultFallbackMaxZoomRatio
    ) -> Entry? {
        entries.removeAll { now.timeIntervalSince($0.fetchedAt) > ttl }
        var bestContainingIndex: Int?
        var bestContainingArea = Double.greatestFiniteMagnitude
        var bestOverlapIndex: Int?
        var bestOverlapArea = 0.0

        for (idx, entry) in entries.enumerated() {
            if Self.canReuse(
                cachedBounds: entry.bounds,
                fetchedAt: entry.fetchedAt,
                forViewport: viewport,
                now: now,
                ttl: ttl,
                maxZoomRatio: fallbackZoomRatio
            ) {
                let area = entry.bounds.areaEstimate
                if area < bestContainingArea {
                    bestContainingArea = area
                    bestContainingIndex = idx
                }
                continue
            }
            guard entry.bounds.intersects(viewport) else { continue }
            let latOverlap = max(0, min(entry.bounds.maxLat, viewport.maxLat) - max(entry.bounds.minLat, viewport.minLat))
            let lonOverlap = max(0, min(entry.bounds.maxLon, viewport.maxLon) - max(entry.bounds.minLon, viewport.minLon))
            let overlap = latOverlap * lonOverlap
            if overlap > bestOverlapArea {
                bestOverlapArea = overlap
                bestOverlapIndex = idx
            }
        }
        guard let idx = bestContainingIndex ?? bestOverlapIndex else { return nil }
        return entries[idx]
    }

    @discardableResult
    func store(bounds: RadarBounds, value: Value, fetchedAt: Date = Date()) -> Entry {
        let id = "g\(nextID)"
        nextID += 1
        let entry = Entry(id: id, bounds: bounds, value: value, fetchedAt: fetchedAt)
        entries.removeAll { $0.bounds == bounds }
        entries.append(entry)
        while entries.count > maxEntries {
            entries.removeFirst()
        }
        return entry
    }

    func clear() {
        entries.removeAll()
    }
}

enum WeatherHeatmapPixelBuffer {
    struct AxisSample: Sendable {
        let i0: Int
        let i1: Int
        let t: Double
    }

    struct GridAxes: Sendable {
        let width: Int
        let height: Int
        let rows: Int
        let cols: Int
        let rowSamples: [AxisSample]
        let colSamples: [AxisSample]

        init(grid: WeatherForecastGrid, width: Int, height: Int) {
            self.width = width
            self.height = height
            self.rows = grid.rows
            self.cols = grid.cols

            let latSpan = max(1e-6, grid.maxLat - grid.minLat)
            let lonSpan = max(1e-6, grid.maxLon - grid.minLon)
            let epsgMaxY = WebMercator.forward(latitude: grid.maxLat, longitude: 0).y
            let epsgMinY = WebMercator.forward(latitude: grid.minLat, longitude: 0).y
            let epsgSpanY = epsgMinY - epsgMaxY
            let radius = WebMercator.radius

            var rSamples: [AxisSample] = []
            rSamples.reserveCapacity(height)
            for py in 0..<height {
                let fracY = (Double(py) + 0.5) / Double(height)
                let epsgY = epsgMaxY + fracY * epsgSpanY
                let latRad = (2.0 * atan(exp(epsgY / radius))) - (.pi / 2.0)
                let lat = min(grid.maxLat, max(grid.minLat, latRad * 180.0 / .pi))
                let fy = min(Double(grid.rows - 1), max(0, ((lat - grid.minLat) / latSpan) * Double(grid.rows - 1)))
                let r0 = min(grid.rows - 2, max(0, Int(floor(fy))))
                rSamples.append(AxisSample(i0: r0, i1: r0 + 1, t: fy - Double(r0)))
            }
            self.rowSamples = rSamples

            var cSamples: [AxisSample] = []
            cSamples.reserveCapacity(width)
            for px in 0..<width {
                let fracX = (Double(px) + 0.5) / Double(width)
                let lon = grid.minLon + fracX * lonSpan
                let fx = min(Double(grid.cols - 1), max(0, ((lon - grid.minLon) / lonSpan) * Double(grid.cols - 1)))
                let c0 = min(grid.cols - 2, max(0, Int(floor(fx))))
                cSamples.append(AxisSample(i0: c0, i1: c0 + 1, t: fx - Double(c0)))
            }
            self.colSamples = cSamples
        }
    }

    static func renderRGBA(
        grid: WeatherForecastGrid,
        layer: WeatherMapLayer,
        hourIndex: Int,
        width: Int,
        height: Int,
        axes precomputedAxes: GridAxes? = nil
    ) -> Data? {
        guard layer != .none,
              grid.rows >= 2,
              grid.cols >= 2,
              grid.hours.indices.contains(hourIndex),
              let values = grid.hours[hourIndex].values(for: layer),
              values.count == grid.rows * grid.cols,
              width > 1,
              height > 1 else {
            return nil
        }

        let axes: GridAxes
        if let precomputedAxes,
           precomputedAxes.width == width,
           precomputedAxes.height == height,
           precomputedAxes.rows == grid.rows,
           precomputedAxes.cols == grid.cols {
            axes = precomputedAxes
        } else {
            axes = GridAxes(grid: grid, width: width, height: height)
        }

        let lut = layer.colorLUT
        let minVal = lut.minValue
        let maxVal = lut.maxValue
        let invSpan = lut.invSpan
        let maxLutIndex = WeatherColorLUT.entryCount - 1
        let cols = grid.cols
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        pixels.withUnsafeMutableBufferPointer { outBuf in
            lut.rgbaBytes.withUnsafeBufferPointer { lutBuf in
                values.withUnsafeBufferPointer { valBuf in
                    let outPtr = outBuf.baseAddress!
                    let lutPtr = lutBuf.baseAddress!
                    let valPtr = valBuf.baseAddress!
                    var outIdx = 0

                    for py in 0..<height {
                        let rSample = axes.rowSamples[py]
                        let rowOffset0 = rSample.i0 * cols
                        let rowOffset1 = rSample.i1 * cols
                        let ty = rSample.t

                        for px in 0..<width {
                            let cSample = axes.colSamples[px]
                            let c0 = cSample.i0
                            let c1 = cSample.i1
                            let tx = cSample.t

                            let v00 = valPtr[rowOffset0 + c0]
                            let v01 = valPtr[rowOffset0 + c1]
                            let v10 = valPtr[rowOffset1 + c0]
                            let v11 = valPtr[rowOffset1 + c1]
                            let top = v00 + (v01 - v00) * tx
                            let bottom = v10 + (v11 - v10) * tx
                            let interpolated = top + (bottom - top) * ty

                            let lutIdx: Int
                            if !interpolated.isFinite || interpolated <= minVal {
                                lutIdx = 0
                            } else if interpolated >= maxVal {
                                lutIdx = maxLutIndex
                            } else {
                                let raw = Int((interpolated - minVal) * invSpan + 0.5)
                                lutIdx = raw > maxLutIndex ? maxLutIndex : (raw < 0 ? 0 : raw)
                            }
                            let lutBase = lutIdx * 4
                            outPtr[outIdx] = lutPtr[lutBase]
                            outPtr[outIdx + 1] = lutPtr[lutBase + 1]
                            outPtr[outIdx + 2] = lutPtr[lutBase + 2]
                            outPtr[outIdx + 3] = lutPtr[lutBase + 3]
                            outIdx += 4
                        }
                    }
                }
            }
        }

        return Data(pixels)
    }
}

// MARK: - Santa

/// The Santa layer is offered on December 24 and 25 and hidden the rest of the year.
enum SantaSeason {
    static func isActive(at date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == 12 && (parts.day == 24 || parts.day == 25)
    }

    static var isDemoLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-demoSanta")
        #else
        return false
        #endif
    }

    /// Debug builds can pass `-santaDate 2026-12-26T12:00:00Z` to move the clock.
    private static let clockOffset: TimeInterval = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "-santaDate"),
           arguments.indices.contains(flag + 1),
           let date = SantaFeed.date(arguments[flag + 1]) {
            return date.timeIntervalSinceNow
        }
        #endif
        return 0
    }()

    static var now: Date { Date().addingTimeInterval(clockOffset) }
}

struct SantaStop: Equatable, Identifiable, Sendable {
    let id: Int
    let name: String
    let coordinate: GeoCoordinate
    let arrival: Date

    /// "Brasília, Brazil" becomes "Brasília".
    var shortName: String {
        name.split(separator: ",").first.map(String.init) ?? name
    }
}

struct SantaSample: Equatable, Sendable {
    let time: Date
    let position: [Double]
    let velocity: [Double]
}

struct SantaRoute: Equatable, Sendable {
    let takeoff: Date
    let landing: Date
    let stops: [SantaStop]
    let totalGifts: Double
}

struct SantaFlight: Equatable, Sendable {
    enum Phase: Equatable {
        case waiting
        case flying
        case home
    }

    static let northPole = GeoCoordinate(latitude: 90, longitude: 0)

    let route: SantaRoute
    let samples: [SantaSample]
    let refreshAfter: Date

    func phase(at date: Date) -> Phase {
        if date < route.takeoff { return .waiting }
        return date < route.landing ? .flying : .home
    }

    func lastStop(at date: Date) -> SantaStop? {
        route.stops.last { $0.arrival <= date }
    }

    func nextStop(at date: Date) -> SantaStop? {
        route.stops.first { $0.arrival > date }
    }

    /// The stop closest to a place. Skips the launch point and the satellite flyby.
    func closestStop(to place: GeoCoordinate) -> SantaStop? {
        route.stops
            .filter { $0.arrival < route.landing && !$0.name.hasPrefix("North Pole") && !$0.name.contains("Satellite") }
            .min {
                RadarGeoMath.distanceKilometers(from: place, to: $0.coordinate)
                    < RadarGeoMath.distanceKilometers(from: place, to: $1.coordinate)
            }
    }

    func giftsDelivered(at date: Date) -> Double {
        let length = route.landing.timeIntervalSince(route.takeoff)
        guard length > 0 else { return 0 }
        let fraction = date.timeIntervalSince(route.takeoff) / length
        return route.totalGifts * min(1, max(0, fraction))
    }

    /// Nil when the loaded samples do not cover the date, so the map never shows a made-up position.
    func position(at date: Date) -> GeoCoordinate? {
        guard phase(at: date) == .flying else { return Self.northPole }
        guard let upper = samples.firstIndex(where: { $0.time >= date }) else { return nil }
        if samples[upper].time == date { return SantaFeed.geodetic(samples[upper].position) }
        guard upper > 0 else { return nil }
        let a = samples[upper - 1]
        let b = samples[upper]
        let h = b.time.timeIntervalSince(a.time)
        let s = date.timeIntervalSince(a.time) / h
        let s2 = s * s
        let s3 = s2 * s
        let point = (0..<3).map { axis in
            (2 * s3 - 3 * s2 + 1) * a.position[axis]
                + (s3 - 2 * s2 + s) * h * a.velocity[axis]
                + (3 * s2 - 2 * s3) * b.position[axis]
                + (s3 - s2) * h * b.velocity[axis]
        }
        return SantaFeed.geodetic(point)
    }

    /// Stops already visited, in order.
    func visitedPath(at date: Date) -> [GeoCoordinate] {
        route.stops.filter { $0.arrival <= date }.map(\.coordinate)
    }

    /// The hop in progress, following the flight samples where they are loaded.
    func currentLeg(at date: Date) -> [GeoCoordinate] {
        guard phase(at: date) == .flying,
              let last = lastStop(at: date),
              let next = nextStop(at: date) else { return [] }
        let flown = samples
            .filter { $0.time > last.arrival && $0.time < next.arrival }
            .map { SantaFeed.geodetic($0.position) }
        return [last.coordinate] + flown + [next.coordinate]
    }

    /// Cuts a path where it crosses the 180th meridian so it does not draw across the whole map.
    static func splitAtDateLine(_ path: [GeoCoordinate]) -> [[GeoCoordinate]] {
        guard var previous = path.first else { return [] }
        var pieces: [[GeoCoordinate]] = []
        var current = [previous]
        for point in path.dropFirst() {
            let delta = point.longitude - previous.longitude
            if abs(delta) > 180 {
                let edge: Double = previous.longitude >= 0 ? 180 : -180
                let unwrapped = point.longitude + (delta > 0 ? -360 : 360)
                let span = unwrapped - previous.longitude
                let fraction = span == 0 ? 0 : (edge - previous.longitude) / span
                let latitude = previous.latitude + (point.latitude - previous.latitude) * fraction
                current.append(GeoCoordinate(latitude: latitude, longitude: edge))
                pieces.append(current)
                current = [GeoCoordinate(latitude: latitude, longitude: -edge)]
            }
            current.append(point)
            previous = point
        }
        pieces.append(current)
        return pieces.filter { $0.count >= 2 }
    }
}

/// Reads the route files behind NORAD's public Santa map. Each file is CZML inside a script callback.
enum SantaFeed {
    enum FeedError: Error {
        case unreadable
        case notCurrent
    }

    struct FileEntry: Equatable {
        let start: Date
        let end: Date
        let name: String
    }

    private static let host = "https://route.noradsanta.org/"

    /// Pass the loaded route on refresh so only the current 15 minutes are downloaded again.
    static func load(at now: Date, route knownRoute: SantaRoute?) async throws -> SantaFlight {
        let files = try manifest(await fetch("Santa.js"))
        guard let current = files.first(where: { $0.start <= now && now < $0.end }),
              let last = files.last else { throw FeedError.unreadable }

        let currentData = try await fetch(current.name)
        let route: SantaRoute
        if let knownRoute {
            route = knownRoute
        } else {
            // The last file lists every stop of the night.
            route = try self.route(last.name == current.name ? currentData : await fetch(last.name))
        }
        guard abs(route.takeoff.timeIntervalSince(now)) < 3 * 86_400 else { throw FeedError.notCurrent }
        return SantaFlight(route: route, samples: try samples(currentData), refreshAfter: current.end)
    }

    private static func fetch(_ name: String) async throws -> Data {
        guard let url = URL(string: host + name) else { throw FeedError.unreadable }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("SantaMap/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FeedError.unreadable }
        return data
    }

    static func manifest(_ data: Data) throws -> [FileEntry] {
        let files = try elements(data)
            .compactMap { $0["document"] as? [[String: Any]] }
            .joined()
            .compactMap { entry -> FileEntry? in
                guard let name = entry["string"] as? String,
                      name.range(of: "^[A-Za-z0-9_-]+\\.js$", options: .regularExpression) != nil,
                      let span = interval(entry["interval"]) else { return nil }
                return FileEntry(start: span.start, end: span.end, name: name)
            }
        guard !files.isEmpty else { throw FeedError.unreadable }
        return files.sorted { $0.start < $1.start }
    }

    static func route(_ data: Data) throws -> SantaRoute {
        let all = try elements(data)
        guard let flight = interval(all.first { $0["id"] as? String == "Santa" }?["availability"]) else {
            throw FeedError.unreadable
        }

        var stops = all.compactMap { element -> SantaStop? in
            guard let id = (element["id"] as? String).flatMap({ Int($0) }),
                  let name = element["name"] as? String,
                  let position = (element["position"] as? [String: Any])?["cartesian"] as? [Double],
                  position.count == 3,
                  let shows = (element["billboard"] as? [String: Any])?["show"] as? [[String: Any]],
                  let visible = shows.first(where: { $0["boolean"] as? Bool == true }),
                  let arrival = interval(visible["interval"])?.start else { return nil }
            return SantaStop(id: id, name: name, coordinate: geodetic(position), arrival: arrival)
        }
        guard !stops.isEmpty else { throw FeedError.unreadable }
        stops.sort { $0.arrival < $1.arrival }
        stops.append(SantaStop(
            id: (stops.map(\.id).max() ?? 0) + 1,
            name: "North Pole",
            coordinate: SantaFlight.northPole,
            arrival: flight.end
        ))

        let gifts = (all.first { $0["id"] as? String == "route" }?["presents"] as? [[String: Any]] ?? [])
            .compactMap { ($0["number"] as? [Double])?.last ?? $0["number"] as? Double }
            .max() ?? 0
        return SantaRoute(takeoff: flight.start, landing: flight.end, stops: stops, totalGifts: gifts)
    }

    static func samples(_ data: Data) throws -> [SantaSample] {
        guard let position = try elements(data).first(where: { $0["id"] as? String == "Santa" })?["position"] as? [String: Any],
              let epoch = (position["epoch"] as? String).flatMap(date),
              let values = position["cartesianVelocity"] as? [Double],
              !values.isEmpty, values.count % 7 == 0 else { throw FeedError.unreadable }
        return stride(from: 0, to: values.count, by: 7).map { i in
            SantaSample(
                time: epoch.addingTimeInterval(values[i]),
                position: Array(values[(i + 1)...(i + 3)]),
                velocity: Array(values[(i + 4)...(i + 6)])
            )
        }
    }

    private static func elements(_ data: Data) throws -> [[String: Any]] {
        guard let open = data.firstIndex(of: UInt8(ascii: "(")),
              let close = data.lastIndex(of: UInt8(ascii: ")")), open < close,
              let list = try? JSONSerialization.jsonObject(with: data[(open + 1)..<close]) as? [[String: Any]] else {
            throw FeedError.unreadable
        }
        return list
    }

    private static func interval(_ value: Any?) -> (start: Date, end: Date)? {
        guard let parts = (value as? String)?.split(separator: "/"), parts.count == 2,
              let start = date(String(parts[0])), let end = date(String(parts[1])) else { return nil }
        return (start, end)
    }

    /// The feed uses year 0000, hour 24, and up to 13 fractional digits, which ISO8601DateFormatter rejects.
    static func date(_ text: String) -> Date? {
        guard text.hasSuffix("Z") else { return nil }
        let halves = text.dropLast().split(separator: "T")
        guard halves.count == 2 else { return nil }
        let day = halves[0].split(separator: "-").compactMap { Int($0) }
        let clock = halves[1].split(separator: ":").compactMap { Double($0) }
        guard day.count == 3, clock.count == 3,
              (1...12).contains(day[1]), (1...31).contains(day[2]) else { return nil }
        // Days since 1970-01-01 in the Gregorian calendar, counting years from March.
        let year = day[1] <= 2 ? day[0] - 1 : day[0]
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * ((day[1] + 9) % 12) + 2) / 5 + day[2] - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        return Date(timeIntervalSince1970: Double(days) * 86_400 + clock[0] * 3_600 + clock[1] * 60 + clock[2])
    }

    /// Earth-centered meters to WGS84 latitude and longitude.
    static func geodetic(_ point: [Double]) -> GeoCoordinate {
        let a = 6_378_137.0
        let b = 6_356_752.314245
        let p = hypot(point[0], point[1])
        let theta = atan2(point[2] * a, p * b)
        let latitude = atan2(
            point[2] + (a * a - b * b) / b * pow(sin(theta), 3),
            p - (a * a - b * b) / a * pow(cos(theta), 3)
        )
        return GeoCoordinate(
            latitude: latitude * 180 / .pi,
            longitude: atan2(point[1], point[0]) * 180 / .pi
        )
    }
}
