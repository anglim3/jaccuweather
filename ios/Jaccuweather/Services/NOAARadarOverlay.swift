import Foundation
import MapKit
import UIKit

enum RadarMapStyle: String, CaseIterable, Identifiable, Sendable {
    case dark = "Dark"
    case hybrid = "Hybrid"
    case satellite = "Satellite"
    case standard = "Standard"

    var id: String { rawValue }
}

final class NOAAImageOverlay: NSObject, MKOverlay {
    var coordinate: CLLocationCoordinate2D
    var boundingMapRect: MKMapRect
    var image: CGImage?

    override init() {
        coordinate = CLLocationCoordinate2D(latitude: 39, longitude: -98)
        boundingMapRect = .null
        super.init()
    }
}

final class NOAAImageRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? NOAAImageOverlay,
              let image = overlay.image,
              overlay.boundingMapRect.intersects(mapRect) else { return }
        _ = zoomScale
        let rect = self.rect(for: overlay.boundingMapRect)
        guard rect.width > 1, rect.height > 1 else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY + rect.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }
}

final class SatelliteTileLayer {
    private(set) var overlay: MKTileOverlay?
    private var mode: SatelliteCloudLayer = .off
    private var opacity: Double = 0.60

    func sync(
        mode: SatelliteCloudLayer,
        opacity: Double,
        radarOverlay: MKOverlay,
        on map: MKMapView
    ) {
        self.opacity = opacity
        if mode != self.mode {
            if let existing = overlay {
                map.removeOverlay(existing)
                overlay = nil
            }
            self.mode = mode
            guard let template = mode.tileURLTemplate else { return }
            let tile = MKTileOverlay(urlTemplate: template)
            tile.canReplaceMapContent = false
            tile.minimumZ = 1
            tile.maximumZ = 10
            overlay = tile
            if map.overlays.contains(where: { ($0 as AnyObject) === radarOverlay }) {
                map.insertOverlay(tile, below: radarOverlay)
            } else {
                map.addOverlay(tile, level: .aboveRoads)
            }
            return
        }

        if let tile = overlay {
            applyOpacity(opacity, on: map)
            if let tileIndex = map.overlays.firstIndex(where: { ($0 as AnyObject) === tile }),
               let radarIndex = map.overlays.firstIndex(where: { ($0 as AnyObject) === radarOverlay }),
               tileIndex > radarIndex {
                map.removeOverlay(tile)
                map.insertOverlay(tile, below: radarOverlay)
            }
        }
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        guard let tile = overlay,
              let renderer = map.renderer(for: tile) as? MKTileOverlayRenderer else { return }
        renderer.alpha = CGFloat(opacity)
        renderer.setNeedsDisplay()
    }
}

enum TropicalOverlayStyle: Equatable {
    case forecastCone
    case windField(radiiKt: Int)
    case sevenDayOutlook(risk: String)
    case forecastTrack
    case pastTrack
    case watchWarning(TropicalWatchWarningKind)
}

final class TropicalPointAnnotation: MKPointAnnotation {
    let point: TropicalForecastPoint

    init(point: TropicalForecastPoint) {
        self.point = point
        super.init()
        coordinate = CLLocationCoordinate2D(
            latitude: point.coordinate.latitude,
            longitude: point.coordinate.longitude
        )
        title = point.stormName
    }
}

final class TropicalPointAnnotationView: MKAnnotationView {
    static let reuseID = "TropicalPointAnnotationView"

    private let dot = UIView()
    private let badge = UIView()
    private let badgeLabel = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isUserInteractionEnabled = true

        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 1.75
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.45
        dot.layer.shadowRadius = 4
        dot.layer.shadowOffset = CGSize(width: 0, height: 2)

        badge.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
        badge.layer.cornerRadius = 8
        badge.layer.borderWidth = 1
        badge.layer.shadowColor = UIColor.black.cgColor
        badge.layer.shadowOpacity = 0.35
        badge.layer.shadowRadius = 5
        badge.layer.shadowOffset = CGSize(width: 0, height: 2)

        badgeLabel.font = UIFont.systemFont(ofSize: 10, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center

        badge.addSubview(badgeLabel)
        addSubview(badge)
        addSubview(dot)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(point: TropicalForecastPoint) {
        let rgb = point.category.rgb
        let color = UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        let dotSize: CGFloat = point.isCurrentCenter ? 14 : 10

        dot.backgroundColor = color
        dot.layer.cornerRadius = dotSize / 2
        badge.layer.borderColor = color.withAlphaComponent(0.85).cgColor

        let text = point.mapBadgeLabel
        badgeLabel.text = text
        let textSize = badgeLabel.sizeThatFits(CGSize(width: 240, height: 18))
        let badgeWidth = ceil(textSize.width) + 14
        let badgeHeight: CGFloat = 18
        let spacing: CGFloat = 3
        let totalWidth = max(badgeWidth, dotSize)
        let totalHeight = badgeHeight + spacing + dotSize

        bounds = CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight)
        centerOffset = CGPoint(x: 0, y: -(totalHeight / 2) + (dotSize / 2))

        badge.frame = CGRect(
            x: (totalWidth - badgeWidth) / 2,
            y: 0,
            width: badgeWidth,
            height: badgeHeight
        )
        badgeLabel.frame = badge.bounds
        dot.frame = CGRect(
            x: (totalWidth - dotSize) / 2,
            y: badgeHeight + spacing,
            width: dotSize,
            height: dotSize
        )
        layer.zPosition = point.isCurrentCenter ? 20 : 10
    }
}

final class TropicalOutlookAnnotation: MKPointAnnotation {
    let item: TropicalSevenDayOutlookItem

    init(item: TropicalSevenDayOutlookItem) {
        self.item = item
        super.init()
        coordinate = CLLocationCoordinate2D(
            latitude: item.centroid.latitude,
            longitude: item.centroid.longitude
        )
        title = item.mapBadgeLabel
    }
}

final class TropicalOutlookAnnotationView: MKAnnotationView {
    static let reuseID = "TropicalOutlookAnnotationView"

    private let pill = UIView()
    private let dot = UIView()
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isUserInteractionEnabled = true

        pill.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
        pill.layer.cornerRadius = 10
        pill.layer.borderWidth = 1.25
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.35
        pill.layer.shadowRadius = 5
        pill.layer.shadowOffset = CGSize(width: 0, height: 2)

        dot.layer.cornerRadius = 3.5

        label.font = UIFont.systemFont(ofSize: 10.5, weight: .bold)
        label.textColor = .white
        label.numberOfLines = 1

        pill.addSubview(dot)
        pill.addSubview(label)
        addSubview(pill)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: TropicalSevenDayOutlookItem) {
        let rgb = item.accentRGB
        let accent = UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        pill.layer.borderColor = accent.withAlphaComponent(0.92).cgColor
        dot.backgroundColor = accent

        label.text = item.mapBadgeLabel
        let textSize = label.sizeThatFits(CGSize(width: 220, height: 18))
        let dotSize: CGFloat = 7
        let leftPad: CGFloat = 8
        let gap: CGFloat = 5
        let rightPad: CGFloat = 9
        let pillWidth = leftPad + dotSize + gap + ceil(textSize.width) + rightPad
        let pillHeight: CGFloat = 22

        bounds = CGRect(x: 0, y: 0, width: pillWidth, height: pillHeight)
        centerOffset = .zero
        pill.frame = bounds
        dot.frame = CGRect(x: leftPad, y: (pillHeight - dotSize) / 2, width: dotSize, height: dotSize)
        label.frame = CGRect(
            x: leftPad + dotSize + gap,
            y: 0,
            width: ceil(textSize.width),
            height: pillHeight
        )
        layer.zPosition = 5
    }
}

final class RadarPlaceAnnotation: MKPointAnnotation {}

final class RadarDistanceAnnotation: MKPointAnnotation {
    var calloutText: String = ""
}

final class RadarPlaceAnnotationView: MKAnnotationView {
    static let reuseID = "RadarPlaceAnnotationView"

    private let dot = UIView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        centerOffset = .zero
        canShowCallout = false
        dot.frame = CGRect(x: 2, y: 2, width: 12, height: 12)
        dot.layer.cornerRadius = 6
        dot.backgroundColor = UIColor(red: 125 / 255, green: 211 / 255, blue: 252 / 255, alpha: 1)
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 2
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.45
        dot.layer.shadowRadius = 4
        dot.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(dot)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class RadarDistanceAnnotationView: MKAnnotationView {
    static let reuseID = "RadarDistanceAnnotationView"

    private let pill = UIView()
    private let label = UILabel()
    private let dismissMark = UILabel()
    private let pinDot = UIView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isUserInteractionEnabled = true

        pinDot.backgroundColor = UIColor(red: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
        pinDot.layer.cornerRadius = 6
        pinDot.layer.borderColor = UIColor.white.cgColor
        pinDot.layer.borderWidth = 2
        pinDot.layer.shadowColor = UIColor.black.cgColor
        pinDot.layer.shadowOpacity = 0.45
        pinDot.layer.shadowRadius = 4
        pinDot.layer.shadowOffset = CGSize(width: 0, height: 2)

        pill.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
        pill.layer.cornerRadius = 12
        pill.layer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor
        pill.layer.borderWidth = 1
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.35
        pill.layer.shadowRadius = 10
        pill.layer.shadowOffset = CGSize(width: 0, height: 4)

        label.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.numberOfLines = 1

        dismissMark.font = UIFont.systemFont(ofSize: 11, weight: .bold)
        dismissMark.textColor = UIColor.white.withAlphaComponent(0.72)
        dismissMark.text = "×"
        dismissMark.textAlignment = .center

        pill.addSubview(label)
        pill.addSubview(dismissMark)
        addSubview(pill)
        addSubview(pinDot)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String) {
        label.text = text
        let maxSize = CGSize(width: 240, height: 24)
        let textSize = label.sizeThatFits(maxSize)
        let pillWidth = ceil(textSize.width) + 34
        let pillHeight: CGFloat = 28
        let dotSize: CGFloat = 12
        let spacing: CGFloat = 6
        let totalWidth = max(pillWidth, dotSize)
        let totalHeight = pillHeight + spacing + dotSize

        bounds = CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight)
        centerOffset = CGPoint(x: 0, y: -(totalHeight / 2) + (dotSize / 2))

        pill.frame = CGRect(
            x: (totalWidth - pillWidth) / 2,
            y: 0,
            width: pillWidth,
            height: pillHeight
        )
        label.frame = CGRect(x: 10, y: 0, width: ceil(textSize.width), height: pillHeight)
        dismissMark.frame = CGRect(x: pillWidth - 22, y: 0, width: 16, height: pillHeight)
        pinDot.frame = CGRect(
            x: (totalWidth - dotSize) / 2,
            y: pillHeight + spacing,
            width: dotSize,
            height: dotSize
        )
    }
}

/// Loads NOAA frames for the visible map rect, preloads loop frames in the background,
/// and reapplies opacity on the active renderer without refetching tiles.
final class NOAARadarLayer {
    let overlay = NOAAImageOverlay()
    var onSettled: ((String) -> Void)?
    weak var satelliteOverlayProvider: SatelliteTileLayer?

    private struct ViewportSpec: Equatable {
        let mosaicID: String
        let layerID: String
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double
        let width: Int
        let height: Int
    }

    private static let maxCachedFrames = 48
    private static let maxConcurrentPreloads = 2

    private let session: URLSession
    private var mosaic: NOAAMosaic?
    private var product: NOAARadarProduct = .baseReflectivity
    private var stamp = ""
    private var allStamps: [String] = []
    private var token = ""
    private var active = false
    private var generation = 0
    private var preloadGeneration = 0
    private var task: URLSessionDataTask?
    private var retryWork: DispatchWorkItem?
    private var debounce: DispatchWorkItem?
    private var appliedKey = ""
    private var inFlightKey = ""
    private var inFlightPreloads: [String: URLSessionDataTask] = [:]
    private var preloadQueue: [String] = []
    private var lastViewport: ViewportSpec?
    private var pngCache: [String: Data] = [:]
    private var cacheOrder: [String] = []
    private weak var mapView: MKMapView?
    private var opacity: Double = 0.85

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(
            memoryCapacity: 36 * 1024 * 1024,
            diskCapacity: 120 * 1024 * 1024
        )
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    func activate(
        mosaic: NOAAMosaic,
        product: NOAARadarProduct,
        stamp: String,
        allStamps: [String],
        token: String,
        opacity: Double,
        map: MKMapView
    ) {
        let productOrMosaicChanged = self.mosaic != mosaic || self.product != product
        let stampsChanged = self.allStamps != allStamps
        let frameChanged = !active || productOrMosaicChanged || self.stamp != stamp
        active = true
        self.mosaic = mosaic
        self.product = product
        self.stamp = stamp
        self.allStamps = allStamps
        self.token = token
        self.opacity = opacity
        mapView = map

        if productOrMosaicChanged {
            cancelPreloads()
        }
        if frameChanged {
            appliedKey = ""
            fetchNow()
        } else if stampsChanged {
            schedulePreloadsForCurrentViewport()
        }
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        if let renderer = map.renderer(for: overlay) as? NOAAImageRenderer {
            renderer.alpha = CGFloat(opacity)
            renderer.setNeedsDisplay()
        }
    }

    func deactivate(on map: MKMapView?) {
        active = false
        generation += 1
        task?.cancel()
        task = nil
        debounce?.cancel()
        retryWork?.cancel()
        cancelPreloads()
        inFlightKey = ""
        appliedKey = ""
        if let map, map.overlays.contains(where: { ($0 as AnyObject) === overlay }) {
            map.removeOverlay(overlay)
        }
    }

    /// Call from `regionDidChange`. A pan keeps the previous image geolocked until this fires.
    func regionDidChange() {
        guard active else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fetchNow()
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func currentViewportParameters(on map: MKMapView) -> (
        rect: MKMapRect,
        spec: ViewportSpec,
        endpoint: URL,
        layerID: String
    )? {
        guard let mosaic,
              let layerID = mosaic.layerID(for: product),
              let endpoint = mosaic.endpoint(for: product) else { return nil }
        guard map.bounds.width > 2, map.bounds.height > 2 else { return nil }
        let region = map.region
        guard region.span.latitudeDelta > 0.02, region.span.latitudeDelta < 40,
              region.span.longitudeDelta > 0.02, region.span.longitudeDelta < 40 else { return nil }
        let rect = Self.quantized(map.visibleMapRect)
        guard rect.size.width > 1, rect.size.height > 1 else { return nil }
        let pixels = Self.pixelSize(bounds: map.bounds, scale: map.traitCollection.displayScale)
        let box = WebMercator.box(
            originX: rect.origin.x,
            originY: rect.origin.y,
            width: rect.size.width,
            height: rect.size.height,
            worldWidth: MKMapSize.world.width
        )
        let spec = ViewportSpec(
            mosaicID: mosaic.id,
            layerID: layerID,
            minX: box.minX,
            minY: box.minY,
            maxX: box.maxX,
            maxY: box.maxY,
            width: pixels.width,
            height: pixels.height
        )
        return (rect, spec, endpoint, layerID)
    }

    private func fetchNow() {
        guard active, !stamp.isEmpty, let map = mapView,
              let params = currentViewportParameters(on: map) else { return }

        if lastViewport != params.spec {
            lastViewport = params.spec
            cancelPreloads()
        }

        guard let url = NOAAGetMap.url(
            endpoint: params.endpoint,
            layer: params.layerID,
            minX: params.spec.minX,
            minY: params.spec.minY,
            maxX: params.spec.maxX,
            maxY: params.spec.maxY,
            width: params.spec.width,
            height: params.spec.height,
            time: stamp
        ) else { return }

        let key = url.absoluteString
        let currentToken = token
        if key == appliedKey {
            onSettled?(currentToken)
            schedulePreloads(params: params)
            return
        }
        if key == inFlightKey { return }

        generation += 1
        let activeGen = generation
        task?.cancel()
        retryWork?.cancel()
        inFlightKey = ""

        if let cached = pngCache[key], let image = Self.cgImage(from: cached) {
            apply(image: image, rect: params.rect, on: map)
            appliedKey = key
            onSettled?(currentToken)
            schedulePreloads(params: params)
            return
        }

        if let preloadTask = inFlightPreloads.removeValue(forKey: key) {
            preloadTask.cancel()
        }

        inFlightKey = key
        startRequest(
            url: url,
            key: key,
            rect: params.rect,
            token: currentToken,
            generation: activeGen,
            allowRetry: true
        )
        schedulePreloads(params: params)
    }

    private func startRequest(
        url: URL,
        key: String,
        rect: MKMapRect,
        token: String,
        generation: Int,
        allowRetry: Bool
    ) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        task = session.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let cancelled = (error as? URLError)?.code == .cancelled
            let png = data.flatMap(Self.pngData)
            let ok = !cancelled && error == nil && (200...299).contains(status) && png != nil
            DispatchQueue.main.async {
                guard let self, generation == self.generation, self.active else { return }
                if cancelled { return }
                let retryable = !ok && allowRetry && (error != nil || status == 429 || status >= 500)
                if retryable {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, generation == self.generation, self.active else { return }
                        self.startRequest(
                            url: url,
                            key: key,
                            rect: rect,
                            token: token,
                            generation: generation,
                            allowRetry: false
                        )
                    }
                    self.retryWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
                    return
                }
                self.inFlightKey = ""
                if let png, let image = Self.cgImage(from: png), let map = self.mapView {
                    self.storeCache(key, data: png)
                    self.apply(image: image, rect: rect, on: map)
                    self.appliedKey = key
                }
                self.onSettled?(token)
            }
        }
        task?.resume()
    }

    private func schedulePreloadsForCurrentViewport() {
        guard active, let map = mapView, let params = currentViewportParameters(on: map) else { return }
        schedulePreloads(params: params)
    }

    private func schedulePreloads(params: (rect: MKMapRect, spec: ViewportSpec, endpoint: URL, layerID: String)) {
        guard active, allStamps.count > 1 else { return }
        let currentIndex = allStamps.firstIndex(of: stamp) ?? 0
        var ordered: [String] = []
        for offset in 1..<allStamps.count {
            let candidate = allStamps[(currentIndex + offset) % allStamps.count]
            ordered.append(candidate)
        }
        preloadQueue = ordered
        pumpPreloads(params: params)
    }

    private func pumpPreloads(params: (rect: MKMapRect, spec: ViewportSpec, endpoint: URL, layerID: String)) {
        guard active else { return }
        let activePreloadGen = preloadGeneration
        while inFlightPreloads.count < Self.maxConcurrentPreloads && !preloadQueue.isEmpty {
            let candidateStamp = preloadQueue.removeFirst()
            guard let url = NOAAGetMap.url(
                endpoint: params.endpoint,
                layer: params.layerID,
                minX: params.spec.minX,
                minY: params.spec.minY,
                maxX: params.spec.maxX,
                maxY: params.spec.maxY,
                width: params.spec.width,
                height: params.spec.height,
                time: candidateStamp
            ) else { continue }
            let key = url.absoluteString
            if pngCache[key] != nil || key == inFlightKey || inFlightPreloads[key] != nil {
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.cachePolicy = .returnCacheDataElseLoad
            request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("image/png", forHTTPHeaderField: "Accept")
            let preloadTask = session.dataTask(with: request) { [weak self] data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                let cancelled = (error as? URLError)?.code == .cancelled
                let png = data.flatMap(Self.pngData)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.inFlightPreloads.removeValue(forKey: key)
                    guard self.active, activePreloadGen == self.preloadGeneration, !cancelled else { return }
                    if error == nil, (200...299).contains(status), let png {
                        self.storeCache(key, data: png)
                    }
                    self.pumpPreloads(params: params)
                }
            }
            inFlightPreloads[key] = preloadTask
            preloadTask.resume()
        }
    }

    private func cancelPreloads() {
        preloadGeneration += 1
        preloadQueue.removeAll()
        for task in inFlightPreloads.values {
            task.cancel()
        }
        inFlightPreloads.removeAll()
    }

    private func apply(image: CGImage, rect: MKMapRect, on map: MKMapView) {
        let previous = overlay.boundingMapRect
        let sameRect = previous.size.width > 1
            && abs(previous.origin.x - rect.origin.x) < 0.5
            && abs(previous.origin.y - rect.origin.y) < 0.5
            && abs(previous.size.width - rect.size.width) < 0.5
            && abs(previous.size.height - rect.size.height) < 0.5
        overlay.image = image
        overlay.boundingMapRect = rect
        overlay.coordinate = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        let listed = map.overlays.contains { ($0 as AnyObject) === overlay }
        if listed && sameRect {
            if let renderer = map.renderer(for: overlay) as? NOAAImageRenderer {
                renderer.alpha = CGFloat(opacity)
                renderer.setNeedsDisplay()
            }
            return
        }
        if listed { map.removeOverlay(overlay) }
        if let sat = satelliteOverlayProvider?.overlay,
           map.overlays.contains(where: { ($0 as AnyObject) === sat }) {
            map.insertOverlay(overlay, above: sat)
        } else {
            map.addOverlay(overlay, level: .aboveRoads)
        }
    }

    private func storeCache(_ key: String, data: Data) {
        if pngCache[key] == nil { cacheOrder.append(key) }
        pngCache[key] = data
        while cacheOrder.count > Self.maxCachedFrames {
            let oldest = cacheOrder.removeFirst()
            pngCache.removeValue(forKey: oldest)
        }
    }

    /// Snap the visible rect to a few meters so a second layout pass reuses the image.
    static func quantized(_ rect: MKMapRect) -> MKMapRect {
        let step = 128.0
        let x = floor(rect.origin.x / step) * step
        let y = floor(rect.origin.y / step) * step
        let maxX = ceil(rect.maxX / step) * step
        let maxY = ceil(rect.maxY / step) * step
        return MKMapRect(x: x, y: y, width: max(maxX - x, step), height: max(maxY - y, step))
    }

    static func pixelSize(bounds: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        let screen = scale > 1 ? min(scale, 2) : 1
        var width = Int((bounds.width * screen).rounded())
        var height = Int((bounds.height * screen).rounded())
        let cap = 1024
        let longest = max(width, height, 1)
        if longest > cap {
            let factor = Double(cap) / Double(longest)
            width = Int((Double(width) * factor).rounded())
            height = Int((Double(height) * factor).rounded())
        }
        return (max(width, 64), max(height, 64))
    }

    static func pngData(_ data: Data) -> Data? {
        guard data.count > 8 else { return nil }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(data.prefix(8)) == signature else { return nil }
        return data
    }

    static func cgImage(from data: Data) -> CGImage? {
        UIImage(data: data)?.cgImage
    }
}
