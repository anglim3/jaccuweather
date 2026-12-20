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

final class WindStreamlineOverlayView: UIView {
    private final class DisplayLinkProxy {
        weak var target: WindStreamlineOverlayView?

        init(target: WindStreamlineOverlayView) {
            self.target = target
        }

        @objc func step(_ link: CADisplayLink) {
            target?.advanceFrame(timestamp: link.timestamp)
        }
    }

    private struct Particle {
        var lat: Double
        var lon: Double
        var trail: [GeoCoordinate]
        var age: Double
        var maxAge: Double
        var speedMph: Double
    }

    private enum SpeedBucket: Int, CaseIterable {
        case calm = 0
        case light = 1
        case moderate = 2
        case strong = 3
        case severe = 4

        static func bucket(for speedMph: Double) -> SpeedBucket {
            if speedMph < 8 { return .calm }
            if speedMph < 16 { return .light }
            if speedMph < 25 { return .moderate }
            if speedMph < 38 { return .strong }
            return .severe
        }

        var color: UIColor {
            switch self {
            case .calm:
                return UIColor(red: 224 / 255, green: 242 / 255, blue: 254 / 255, alpha: 1)
            case .light:
                return UIColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1)
            case .moderate:
                return UIColor(red: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
            case .strong:
                return UIColor(red: 249 / 255, green: 115 / 255, blue: 22 / 255, alpha: 1)
            case .severe:
                return UIColor(red: 239 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1)
            }
        }
    }

    private static let particleCount = 220
    private static let maxTrailPoints = 12

    weak var mapView: MKMapView?

    private var grid: WindGridField?
    private var particles: [Particle] = []
    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    var topSafeInset: CGFloat = 0
    private var isWindEnabled = false
    private var isTabActive = false
    private var isAppForeground = true
    private var isInteracting = false
    private var overlayOpacity: Double = 0.85

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        alpha = CGFloat(overlayOpacity)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopDisplayLink()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayLinkState()
    }

    func configure(enabled: Bool, active: Bool, opacity: Double, map: MKMapView) {
        mapView = map
        let wasEnabled = isWindEnabled
        isWindEnabled = enabled
        isTabActive = active
        overlayOpacity = opacity

        if !isInteracting {
            alpha = CGFloat(opacity)
        }
        if !enabled && wasEnabled {
            grid = nil
            particles.removeAll()
            setNeedsDisplay()
        }
        updateDisplayLinkState()
    }

    func setGrid(_ newGrid: WindGridField?) {
        grid = newGrid
        guard newGrid != nil else {
            particles.removeAll()
            setNeedsDisplay()
            return
        }
        if particles.isEmpty {
            seedParticles(warmStart: true)
        } else {
            reprojectAfterViewportChange()
        }
        setNeedsDisplay()
    }

    func setInteracting(_ interacting: Bool) {
        guard isInteracting != interacting else { return }
        isInteracting = interacting
        let targetAlpha = interacting ? CGFloat(overlayOpacity * 0.22) : CGFloat(overlayOpacity)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = targetAlpha
        }
        if !interacting {
            reprojectAfterViewportChange()
        }
    }

    @objc private func handleWillResignActive() {
        isAppForeground = false
        updateDisplayLinkState()
    }

    @objc private func handleDidBecomeActive() {
        isAppForeground = true
        lastFrameTimestamp = 0
        updateDisplayLinkState()
    }

    private var shouldAnimate: Bool {
        isWindEnabled && isTabActive && isAppForeground && window != nil
    }

    private func updateDisplayLinkState() {
        if shouldAnimate {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrameTimestamp = 0
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTimestamp = 0
    }

    private func currentVisibleSpan() -> (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)? {
        guard let mapView, bounds.width > 2, bounds.height > 2 else { return nil }
        let region = mapView.region
        let latDelta = max(0.02, min(170.0, region.span.latitudeDelta))
        let lonDelta = max(0.02, min(359.0, region.span.longitudeDelta))
        let minLat = max(WindGridField.minAllowedLatitude, region.center.latitude - latDelta * 0.5)
        let maxLat = min(WindGridField.maxAllowedLatitude, region.center.latitude + latDelta * 0.5)
        let minLon = region.center.longitude - lonDelta * 0.5
        let maxLon = region.center.longitude + lonDelta * 0.5
        guard maxLat > minLat, maxLon > minLon else { return nil }
        return (minLat, maxLat, minLon, maxLon)
    }

    private func seedParticles(warmStart: Bool) {
        guard let span = currentVisibleSpan(), let grid else { return }
        particles = (0..<Self.particleCount).map { _ in
            makeParticle(in: span, randomAge: true)
        }
        if warmStart {
            for _ in 0..<6 {
                stepParticles(dt: 0.04, span: span, grid: grid)
            }
        }
    }

    private func reprojectAfterViewportChange() {
        guard let span = currentVisibleSpan(), grid != nil else { return }
        if particles.isEmpty {
            seedParticles(warmStart: true)
            return
        }
        for i in particles.indices {
            let p = particles[i]
            if !isCoordinate(p.lat, p.lon, inside: span) {
                particles[i] = makeParticle(in: span, randomAge: true)
            }
        }
        setNeedsDisplay()
    }

    private func makeParticle(
        in span: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double),
        randomAge: Bool
    ) -> Particle {
        let lat = Double.random(in: span.minLat...span.maxLat)
        let lon = Double.random(in: span.minLon...span.maxLon)
        let maxAge = Double.random(in: 1.5...2.8)
        let age = randomAge ? Double.random(in: 0..<(maxAge * 0.75)) : 0
        let speed = grid?.sample(lat: lat, lon: lon)?.speedMph ?? 0
        let coord = GeoCoordinate(latitude: lat, longitude: lon)
        return Particle(
            lat: lat,
            lon: lon,
            trail: [coord],
            age: age,
            maxAge: maxAge,
            speedMph: speed
        )
    }

    private func isCoordinate(
        _ lat: Double,
        _ lon: Double,
        inside span: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)
    ) -> Bool {
        guard lat >= span.minLat && lat <= span.maxLat else { return false }
        if lon >= span.minLon && lon <= span.maxLon { return true }
        if lon + 360.0 >= span.minLon && lon + 360.0 <= span.maxLon { return true }
        if lon - 360.0 >= span.minLon && lon - 360.0 <= span.maxLon { return true }
        return false
    }

    private func advanceFrame(timestamp: CFTimeInterval) {
        guard shouldAnimate, !isInteracting, let grid, let span = currentVisibleSpan() else {
            lastFrameTimestamp = timestamp
            return
        }
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = timestamp
            return
        }
        let dt = min(0.05, max(0.001, timestamp - lastFrameTimestamp))
        lastFrameTimestamp = timestamp
        if particles.isEmpty {
            seedParticles(warmStart: true)
        } else {
            stepParticles(dt: dt, span: span, grid: grid)
        }
        setNeedsDisplay()
    }

    private func stepParticles(
        dt: Double,
        span: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double),
        grid: WindGridField
    ) {
        let latSpan = max(0.02, span.maxLat - span.minLat)
        let rate = (latSpan / 145.0) * dt
        for i in particles.indices {
            var p = particles[i]
            p.age += dt
            if p.age >= p.maxAge {
                particles[i] = makeParticle(in: span, randomAge: false)
                continue
            }
            guard let vector = grid.sample(lat: p.lat, lon: p.lon), vector.speedMph >= 0.15 else {
                particles[i] = makeParticle(in: span, randomAge: false)
                continue
            }
            let cosLat = max(0.20, cos(p.lat * .pi / 180.0))
            let nextLat = p.lat + vector.v * rate
            let nextLon = p.lon + (vector.u * rate / cosLat)
            if !isCoordinate(nextLat, nextLon, inside: span)
                || nextLat < WindGridField.minAllowedLatitude
                || nextLat > WindGridField.maxAllowedLatitude {
                particles[i] = makeParticle(in: span, randomAge: false)
                continue
            }
            p.lat = nextLat
            p.lon = nextLon
            p.speedMph = vector.speedMph
            p.trail.append(GeoCoordinate(latitude: nextLat, longitude: nextLon))
            if p.trail.count > Self.maxTrailPoints {
                p.trail.removeFirst(p.trail.count - Self.maxTrailPoints)
            }
            particles[i] = p
        }
    }

    override func draw(_ rect: CGRect) {
        guard isWindEnabled, !particles.isEmpty, let mapView, let context = UIGraphicsGetCurrentContext() else {
            return
        }
        let visibleRect = mapView.visibleMapRect
        guard visibleRect.size.width > 1, visibleRect.size.height > 1,
              bounds.width > 2, bounds.height > 2 else {
            return
        }
        let worldWidth = MKMapSize.world.width
        let scaleX = bounds.width / visibleRect.size.width
        let scaleY = bounds.height / visibleRect.size.height

        func screenPoint(for coord: GeoCoordinate) -> CGPoint {
            let normalizedLon = NOAAMosaic.normalizeLongitude(coord.longitude)
            let mp = MKMapPoint(CLLocationCoordinate2D(latitude: coord.latitude, longitude: normalizedLon))
            var mapX = mp.x
            if mapX < visibleRect.origin.x - worldWidth * 0.5 {
                mapX += worldWidth
            } else if mapX > visibleRect.maxX + worldWidth * 0.5 {
                mapX -= worldWidth
            }
            return CGPoint(
                x: (mapX - visibleRect.origin.x) * scaleX,
                y: (mp.y - visibleRect.origin.y) * scaleY
            )
        }

        let clipTop = max(topSafeInset, safeAreaInsets.top, mapView.safeAreaInsets.top)
        context.saveGState()
        defer { context.restoreGState() }
        if clipTop > 0 {
            context.clip(to: CGRect(x: 0, y: clipTop, width: bounds.width, height: max(0, bounds.height - clipTop)))
        }

        context.setLineCap(.round)
        context.setLineJoin(.round)

        let tierWidths: [CGFloat] = [1.05, 1.45, 1.9]
        let tierAlphas: [CGFloat] = [0.22, 0.55, 0.94]

        for particle in particles where particle.trail.count >= 2 {
            let lifeProgress = particle.age / max(0.01, particle.maxAge)
            let fadeIn = min(1.0, particle.age / 0.25)
            let fadeOut = min(1.0, max(0.0, (1.0 - lifeProgress) / 0.25))
            let lifeAlpha = CGFloat(min(fadeIn, fadeOut))
            if lifeAlpha <= 0.02 { continue }

            let baseColor = SpeedBucket.bucket(for: particle.speedMph).color
            let points = particle.trail.map(screenPoint(for:))
            let segCount = points.count - 1
            for s in 0..<segCount {
                let p0 = points[s]
                let p1 = points[s + 1]
                let dx = p1.x - p0.x
                let dy = p1.y - p0.y
                if (dx * dx + dy * dy) > bounds.width * bounds.width * 0.25 { continue }

                let t = Double(s + 1) / Double(segCount)
                let tier = t < 0.34 ? 0 : (t < 0.70 ? 1 : 2)
                context.setStrokeColor(baseColor.withAlphaComponent(tierAlphas[tier] * lifeAlpha).cgColor)
                context.setLineWidth(tierWidths[tier])
                context.beginPath()
                context.move(to: p0)
                context.addLine(to: p1)
                context.strokePath()
            }
        }
    }
}

final class WindStreamlineController {
    private let session: URLSession
    private var activeTask: URLSessionDataTask?
    private var debounceWork: DispatchWorkItem?
    private var lastFetchKey = ""
    private var enabled = false
    private var active = false
    private var usesExternalForecastWind = false

    init() {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
    }

    deinit {
        debounceWork?.cancel()
        activeTask?.cancel()
    }

    func sync(
        enabled: Bool,
        active: Bool,
        opacity: Double,
        externalWindField: WindGridField?,
        map: MKMapView,
        overlayView: WindStreamlineOverlayView
    ) {
        let becameActive = enabled && active && (!self.enabled || !self.active)
        self.enabled = enabled
        self.active = active

        overlayView.configure(enabled: enabled, active: active, opacity: opacity, map: map)

        guard enabled && active else {
            debounceWork?.cancel()
            debounceWork = nil
            activeTask?.cancel()
            activeTask = nil
            usesExternalForecastWind = false
            if !enabled {
                lastFetchKey = ""
            }
            return
        }

        if let externalWindField {
            usesExternalForecastWind = true
            debounceWork?.cancel()
            activeTask?.cancel()
            overlayView.setGrid(externalWindField)
            return
        }

        let switchedFromExternal = usesExternalForecastWind
        usesExternalForecastWind = false

        if becameActive || switchedFromExternal || lastFetchKey.isEmpty {
            if switchedFromExternal {
                lastFetchKey = ""
            }
            fetchNow(map: map, overlayView: overlayView)
        }
    }

    func regionWillChange(overlayView: WindStreamlineOverlayView) {
        debounceWork?.cancel()
        debounceWork = nil
        guard enabled && active else { return }
        overlayView.setInteracting(true)
    }

    func regionDidChange(map: MKMapView, overlayView: WindStreamlineOverlayView) {
        guard enabled && active else { return }
        overlayView.setInteracting(false)
        guard !usesExternalForecastWind else { return }
        debounceWork?.cancel()
        if lastFetchKey.isEmpty {
            fetchNow(map: map, overlayView: overlayView)
            return
        }
        let work = DispatchWorkItem { [weak self, weak map, weak overlayView] in
            guard let self, let map, let overlayView else { return }
            self.fetchNow(map: map, overlayView: overlayView)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func fetchNow(map: MKMapView, overlayView: WindStreamlineOverlayView) {
        guard enabled && active, !usesExternalForecastWind, map.bounds.width > 2, map.bounds.height > 2 else { return }
        let region = map.region
        let bounds = WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: 0.10
        )
        let key = String(
            format: "%.2f,%.2f,%.2f,%.2f",
            bounds.minLat,
            bounds.maxLat,
            bounds.minLon,
            bounds.maxLon
        )
        if key == lastFetchKey { return }

        guard let url = WindGridField.buildGridURL(
            minLat: bounds.minLat,
            maxLat: bounds.maxLat,
            minLon: bounds.minLon,
            maxLon: bounds.maxLon,
            rows: WindGridField.defaultRows,
            cols: WindGridField.defaultCols
        ) else { return }

        activeTask?.cancel()
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { [weak self, weak overlayView] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard !cancelled, error == nil, (200...299).contains(status), let data else { return }
            guard let field = try? WindGridField.parseOpenMeteoGrid(
                data: data,
                minLat: bounds.minLat,
                maxLat: bounds.maxLat,
                minLon: bounds.minLon,
                maxLon: bounds.maxLon,
                rows: WindGridField.defaultRows,
                cols: WindGridField.defaultCols
            ) else { return }
            DispatchQueue.main.async {
                guard let self, self.enabled, self.active, !self.usesExternalForecastWind else { return }
                self.lastFetchKey = key
                overlayView?.setGrid(field)
            }
        }
        activeTask = task
        task.resume()
    }
}

final class WeatherHeatmapOverlay: NSObject, MKOverlay {
    var coordinate: CLLocationCoordinate2D
    var boundingMapRect: MKMapRect
    var image: CGImage?

    override init() {
        coordinate = CLLocationCoordinate2D(latitude: 39, longitude: -98)
        boundingMapRect = .null
        super.init()
    }
}

final class WeatherHeatmapRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? WeatherHeatmapOverlay,
              let image = overlay.image,
              overlay.boundingMapRect.intersects(mapRect) else { return }
        _ = zoomScale
        let rect = self.rect(for: overlay.boundingMapRect)
        guard rect.width > 1, rect.height > 1 else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY + rect.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }
}

enum WeatherHeatmapRasterizer {
    static let defaultSize = 160

    static func mapRect(for grid: WeatherForecastGrid) -> MKMapRect {
        let worldWidth = MKMapSize.world.width
        let nw = MKMapPoint(CLLocationCoordinate2D(
            latitude: grid.maxLat,
            longitude: NOAAMosaic.normalizeLongitude(grid.minLon)
        ))
        let seLonNormalized = NOAAMosaic.normalizeLongitude(grid.maxLon)
        var se = MKMapPoint(CLLocationCoordinate2D(
            latitude: grid.minLat,
            longitude: seLonNormalized
        ))
        if se.x <= nw.x {
            se.x += worldWidth
        }
        return MKMapRect(
            x: nw.x,
            y: nw.y,
            width: max(1, se.x - nw.x),
            height: max(1, se.y - nw.y)
        )
    }

    static func renderImage(
        grid: WeatherForecastGrid,
        layer: WeatherMapLayer,
        hourIndex: Int,
        width: Int = defaultSize,
        height: Int = defaultSize
    ) -> CGImage? {
        guard layer != .none,
              grid.hours.indices.contains(hourIndex),
              let values = grid.hours[hourIndex].values(for: layer),
              values.count == grid.rows * grid.cols,
              width > 1,
              height > 1 else {
            return nil
        }

        let rect = mapRect(for: grid)
        let worldWidth = MKMapSize.world.width
        let radius = WebMercator.radius
        let halfExtent = WebMercator.halfExtent

        var rowLats = [Double](repeating: 0, count: height)
        for py in 0..<height {
            let fracY = (Double(py) + 0.5) / Double(height)
            let mapY = rect.origin.y + fracY * rect.size.height
            let epsgY = halfExtent - (mapY / worldWidth) * (halfExtent * 2)
            let latRad = (2.0 * atan(exp(epsgY / radius))) - (.pi / 2.0)
            let lat = latRad * 180.0 / .pi
            rowLats[py] = min(grid.maxLat, max(grid.minLat, lat))
        }

        var colLons = [Double](repeating: 0, count: width)
        let lonSpan = grid.maxLon - grid.minLon
        for px in 0..<width {
            let fracX = (Double(px) + 0.5) / Double(width)
            colLons[px] = grid.minLon + fracX * lonSpan
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rows = grid.rows
        let cols = grid.cols
        let latSpan = max(1e-6, grid.maxLat - grid.minLat)

        for py in 0..<height {
            let lat = rowLats[py]
            let fy = min(Double(rows - 1), max(0, ((lat - grid.minLat) / latSpan) * Double(rows - 1)))
            let r0 = min(rows - 2, max(0, Int(floor(fy))))
            let r1 = r0 + 1
            let ty = fy - Double(r0)
            let rowOffset0 = r0 * cols
            let rowOffset1 = r1 * cols

            for px in 0..<width {
                let lon = colLons[px]
                let fx = min(Double(cols - 1), max(0, ((lon - grid.minLon) / max(1e-6, lonSpan)) * Double(cols - 1)))
                let c0 = min(cols - 2, max(0, Int(floor(fx))))
                let c1 = c0 + 1
                let tx = fx - Double(c0)

                let v00 = values[rowOffset0 + c0]
                let v01 = values[rowOffset0 + c1]
                let v10 = values[rowOffset1 + c0]
                let v11 = values[rowOffset1 + c1]
                let top = v00 + (v01 - v00) * tx
                let bottom = v10 + (v11 - v10) * tx
                let interpolated = top + (bottom - top) * ty

                let rgba = layer.rgba(for: interpolated)
                let idx = (py * width + px) * 4
                pixels[idx] = rgba.r
                pixels[idx + 1] = rgba.g
                pixels[idx + 2] = rgba.b
                pixels[idx + 3] = rgba.a
            }
        }

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

final class WeatherForecastGridController {
    let heatmapOverlay = WeatherHeatmapOverlay()
    var onGridUpdated: ((WeatherForecastGrid?) -> Void)?

    private let session: URLSession
    private let renderQueue = DispatchQueue(label: "com.jaccuweather.heatmap-render", qos: .userInitiated)
    private var activeTask: URLSessionDataTask?
    private var debounceWork: DispatchWorkItem?
    private var lastFetchKey = ""
    private var lastRenderedKey = ""
    private var currentGrid: WeatherForecastGrid?
    private var needsGrid = false
    private var active = false
    private var layer: WeatherMapLayer = .none
    private var hourIndex = 0
    private var opacity: Double = 0.72
    private var renderGeneration = 0

    init() {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 18
        session = URLSession(configuration: config)
    }

    deinit {
        debounceWork?.cancel()
        activeTask?.cancel()
    }

    var grid: WeatherForecastGrid? { currentGrid }

    func sync(
        needsGrid: Bool,
        active: Bool,
        layer: WeatherMapLayer,
        hourIndex: Int,
        opacity: Double,
        map: MKMapView
    ) {
        let becameNeeded = needsGrid && active && (!self.needsGrid || !self.active)
        let layerChanged = self.layer != layer
        let hourChanged = self.hourIndex != hourIndex
        let opacityChanged = abs(self.opacity - opacity) > 0.001

        self.needsGrid = needsGrid
        self.active = active
        self.layer = layer
        self.hourIndex = hourIndex
        self.opacity = opacity

        if opacityChanged {
            applyOpacity(opacity, on: map)
        }

        guard needsGrid && active else {
            debounceWork?.cancel()
            debounceWork = nil
            activeTask?.cancel()
            activeTask = nil
            removeHeatmap(from: map)
            if !needsGrid {
                lastFetchKey = ""
                lastRenderedKey = ""
            }
            return
        }

        if layer == .none {
            removeHeatmap(from: map)
        } else if layerChanged || hourChanged || lastRenderedKey.isEmpty {
            renderHeatmapIfReady(on: map)
        }

        if becameNeeded || lastFetchKey.isEmpty {
            fetchNow(map: map)
        }
    }

    func fetchForInspector(around coordinate: GeoCoordinate, map: MKMapView) {
        guard currentGrid == nil, activeTask == nil else { return }
        let span = max(1.2, map.region.span.latitudeDelta)
        let bounds = WindGridField.viewportGridBounds(
            centerLat: coordinate.latitude,
            centerLon: coordinate.longitude,
            latDelta: span,
            lonDelta: max(1.2, map.region.span.longitudeDelta),
            paddingFraction: 0.10
        )
        startFetch(bounds: bounds, key: "inspector:\(bounds.minLat),\(bounds.minLon)", map: map)
    }

    func regionDidChange(map: MKMapView) {
        guard needsGrid && active else { return }
        debounceWork?.cancel()
        if lastFetchKey.isEmpty {
            fetchNow(map: map)
            return
        }
        let work = DispatchWorkItem { [weak self, weak map] in
            guard let self, let map else { return }
            self.fetchNow(map: map)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        if let renderer = map.renderer(for: heatmapOverlay) as? WeatherHeatmapRenderer {
            renderer.alpha = CGFloat(opacity)
            renderer.setNeedsDisplay()
        }
    }

    private func removeHeatmap(from map: MKMapView) {
        renderGeneration += 1
        lastRenderedKey = ""
        if map.overlays.contains(where: { ($0 as AnyObject) === heatmapOverlay }) {
            map.removeOverlay(heatmapOverlay)
        }
    }

    private func fetchNow(map: MKMapView) {
        guard needsGrid && active, map.bounds.width > 2, map.bounds.height > 2 else { return }
        let region = map.region
        let bounds = WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: 0.10
        )
        let key = String(
            format: "%.2f,%.2f,%.2f,%.2f",
            bounds.minLat,
            bounds.maxLat,
            bounds.minLon,
            bounds.maxLon
        )
        if key == lastFetchKey { return }
        startFetch(bounds: bounds, key: key, map: map)
    }

    private func startFetch(bounds: RadarBounds, key: String, map: MKMapView) {
        guard let url = WeatherForecastGrid.buildForecastGridURL(
            minLat: bounds.minLat,
            maxLat: bounds.maxLat,
            minLon: bounds.minLon,
            maxLon: bounds.maxLon,
            rows: WindGridField.defaultRows,
            cols: WindGridField.defaultCols
        ) else { return }

        activeTask?.cancel()
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { [weak self, weak map] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard !cancelled, error == nil, (200...299).contains(status), let data else { return }
            guard let parsed = try? WeatherForecastGrid.parseOpenMeteoForecastGrid(
                data: data,
                minLat: bounds.minLat,
                maxLat: bounds.maxLat,
                minLon: bounds.minLon,
                maxLon: bounds.maxLon,
                rows: WindGridField.defaultRows,
                cols: WindGridField.defaultCols
            ) else { return }

            DispatchQueue.main.async {
                guard let self else { return }
                self.activeTask = nil
                self.lastFetchKey = key
                self.currentGrid = parsed
                self.onGridUpdated?(parsed)
                if self.needsGrid && self.active, let map {
                    self.renderHeatmapIfReady(on: map)
                }
            }
        }
        activeTask = task
        task.resume()
    }

    private func renderHeatmapIfReady(on map: MKMapView) {
        guard needsGrid && active, layer != .none, let grid = currentGrid else {
            removeHeatmap(from: map)
            return
        }
        let clampedHour = min(max(0, hourIndex), max(0, grid.hours.count - 1))
        let renderKey = "\(lastFetchKey)|\(layer.rawValue)|\(clampedHour)"
        if renderKey == lastRenderedKey { return }

        renderGeneration += 1
        let gen = renderGeneration
        let activeLayer = layer
        let activeOpacity = opacity

        renderQueue.async { [weak self, weak map] in
            guard let image = WeatherHeatmapRasterizer.renderImage(
                grid: grid,
                layer: activeLayer,
                hourIndex: clampedHour
            ) else { return }
            let rect = WeatherHeatmapRasterizer.mapRect(for: grid)

            DispatchQueue.main.async {
                guard let self, gen == self.renderGeneration,
                      self.needsGrid && self.active, self.layer == activeLayer,
                      let map else { return }
                self.lastRenderedKey = renderKey
                self.applyHeatmap(image: image, rect: rect, opacity: activeOpacity, on: map)
            }
        }
    }

    private func applyHeatmap(image: CGImage, rect: MKMapRect, opacity: Double, on map: MKMapView) {
        let previous = heatmapOverlay.boundingMapRect
        let sameRect = previous.size.width > 1
            && abs(previous.origin.x - rect.origin.x) < 0.5
            && abs(previous.origin.y - rect.origin.y) < 0.5
            && abs(previous.size.width - rect.size.width) < 0.5
            && abs(previous.size.height - rect.size.height) < 0.5
        heatmapOverlay.image = image
        heatmapOverlay.boundingMapRect = rect
        heatmapOverlay.coordinate = MKMapPoint(x: rect.midX, y: rect.midY).coordinate

        let listed = map.overlays.contains { ($0 as AnyObject) === heatmapOverlay }
        if listed && sameRect {
            if let renderer = map.renderer(for: heatmapOverlay) as? WeatherHeatmapRenderer {
                renderer.alpha = CGFloat(opacity)
                renderer.setNeedsDisplay()
            }
            return
        }
        if listed {
            map.removeOverlay(heatmapOverlay)
        }
        map.insertOverlay(heatmapOverlay, at: 0, level: .aboveRoads)
    }
}

final class IsobarLabelAnnotation: MKPointAnnotation {
    enum Style {
        case high(Int)
        case low(Int)
        case contour(Int)
    }

    let style: Style

    init(style: Style, coordinate: GeoCoordinate) {
        self.style = style
        super.init()
        self.coordinate = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
        switch style {
        case .high(let p): title = "H \(p)"
        case .low(let p): title = "L \(p)"
        case .contour(let p): title = "\(p)"
        }
    }
}

final class IsobarLabelAnnotationView: MKAnnotationView {
    static let reuseID = "IsobarLabelAnnotationView"

    private let pill = UIView()
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isUserInteractionEnabled = false

        pill.layer.borderWidth = 1
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.35
        pill.layer.shadowRadius = 4
        pill.layer.shadowOffset = CGSize(width: 0, height: 1)

        label.textAlignment = .center
        pill.addSubview(label)
        addSubview(pill)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(style: IsobarLabelAnnotation.Style) {
        switch style {
        case .high(let hpa):
            pill.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
            pill.layer.borderColor = UIColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 0.90).cgColor
            pill.layer.cornerRadius = 10
            label.font = UIFont.systemFont(ofSize: 11, weight: .heavy)
            label.textColor = UIColor(red: 125 / 255, green: 211 / 255, blue: 252 / 255, alpha: 1)
            label.text = "H \(hpa)"
            let size = label.sizeThatFits(CGSize(width: 90, height: 20))
            let w = ceil(size.width) + 12
            let h: CGFloat = 20
            bounds = CGRect(x: 0, y: 0, width: w, height: h)
            pill.frame = bounds
            label.frame = bounds
            layer.zPosition = 8

        case .low(let hpa):
            pill.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
            pill.layer.borderColor = UIColor(red: 248 / 255, green: 113 / 255, blue: 113 / 255, alpha: 0.90).cgColor
            pill.layer.cornerRadius = 10
            label.font = UIFont.systemFont(ofSize: 11, weight: .heavy)
            label.textColor = UIColor(red: 252 / 255, green: 165 / 255, blue: 165 / 255, alpha: 1)
            label.text = "L \(hpa)"
            let size = label.sizeThatFits(CGSize(width: 90, height: 20))
            let w = ceil(size.width) + 12
            let h: CGFloat = 20
            bounds = CGRect(x: 0, y: 0, width: w, height: h)
            pill.frame = bounds
            label.frame = bounds
            layer.zPosition = 8

        case .contour(let hpa):
            pill.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.80)
            pill.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
            pill.layer.cornerRadius = 7
            label.font = UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            label.textColor = UIColor.white.withAlphaComponent(0.92)
            label.text = "\(hpa)"
            let size = label.sizeThatFits(CGSize(width: 60, height: 16))
            let w = ceil(size.width) + 8
            let h: CGFloat = 15
            bounds = CGRect(x: 0, y: 0, width: w, height: h)
            pill.frame = bounds
            label.frame = bounds
            layer.zPosition = 3
        }
        centerOffset = .zero
    }
}

final class IsobarOverlayController {
    private var polylines: [MKPolyline] = []
    private var pressures: [ObjectIdentifier: Int] = [:]
    private var lastSyncKey = ""

    func pressure(for overlay: MKOverlay) -> Int? {
        pressures[ObjectIdentifier(overlay)]
    }

    func sync(
        enabled: Bool,
        active: Bool,
        grid: WeatherForecastGrid?,
        hourIndex: Int,
        on map: MKMapView
    ) {
        guard enabled && active, let grid else {
            clear(from: map)
            return
        }
        let clampedHour = min(max(0, hourIndex), max(0, grid.hours.count - 1))
        let key = "\(grid.minLat),\(grid.minLon),\(grid.maxLat),\(grid.maxLon)|\(clampedHour)"
        if key == lastSyncKey { return }
        lastSyncKey = key

        clearOverlaysAndAnnotations(from: map)

        let contourSet = grid.isobars(forHour: clampedHour, stepHpa: 4)
        var addedLines: [MKPolyline] = []
        var contourLabels: [IsobarLabelAnnotation] = []
        var centerAnnotations: [IsobarLabelAnnotation] = []

        for center in contourSet.centers {
            let style: IsobarLabelAnnotation.Style = center.kind == .high
                ? .high(center.pressureHpa)
                : .low(center.pressureHpa)
            centerAnnotations.append(IsobarLabelAnnotation(style: style, coordinate: center.coordinate))
        }

        for line in contourSet.contours {
            var longestSegment: [GeoCoordinate]?
            for segment in line.segments where segment.count >= 2 {
                var coords = segment.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                let polyline = MKPolyline(coordinates: &coords, count: coords.count)
                pressures[ObjectIdentifier(polyline)] = line.pressureHpa
                addedLines.append(polyline)
                if longestSegment == nil || segment.count > longestSegment!.count {
                    longestSegment = segment
                }
            }
            if let seg = longestSegment, seg.count >= 3 {
                let mid = seg[seg.count / 2]
                let tooCloseToCenter = contourSet.centers.contains {
                    abs($0.coordinate.latitude - mid.latitude) < (grid.maxLat - grid.minLat) * 0.14
                        && abs($0.coordinate.longitude - mid.longitude) < (grid.maxLon - grid.minLon) * 0.14
                }
                if !tooCloseToCenter {
                    contourLabels.append(IsobarLabelAnnotation(style: .contour(line.pressureHpa), coordinate: mid))
                }
            }
        }

        polylines = addedLines
        if !addedLines.isEmpty {
            map.addOverlays(addedLines, level: .aboveLabels)
        }
        let allAnnotations = contourLabels + centerAnnotations
        if !allAnnotations.isEmpty {
            map.addAnnotations(allAnnotations)
        }
    }

    private func clear(from map: MKMapView) {
        if lastSyncKey.isEmpty && polylines.isEmpty { return }
        lastSyncKey = ""
        clearOverlaysAndAnnotations(from: map)
    }

    private func clearOverlaysAndAnnotations(from map: MKMapView) {
        if !polylines.isEmpty {
            map.removeOverlays(polylines)
            polylines.removeAll()
            pressures.removeAll()
        }
        let oldLabels = map.annotations.filter { $0 is IsobarLabelAnnotation }
        if !oldLabels.isEmpty {
            map.removeAnnotations(oldLabels)
        }
    }
}
