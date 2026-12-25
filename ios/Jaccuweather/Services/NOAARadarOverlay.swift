import CryptoKit
import Foundation
import ImageIO
import MapKit
import UIKit

final class SlippyTileDiskCache {
    static let shared = SlippyTileDiskCache()

    private let memoryCache: NSCache<NSString, CGImage>
    private let pinnedOverview = PinnedOverviewStore<CGImage>(maxEntries: 32)
    private let stampTimesLock = NSLock()
    private var nonImmutableTimes: [String: Date] = [:]
    private let readQueue = DispatchQueue(
        label: "com.jaccuweather.tile-disk-read",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let writeQueue = DispatchQueue(label: "com.jaccuweather.tile-disk-write", qos: .utility)
    private let cacheDir: URL
    private let maxDiskBytes: Int
    private var writesSincePrune = 0
    private var memoryWarningObserver: NSObjectProtocol?

    init(
        subdirectory: String = "JaccuweatherTileCache",
        maxDiskBytes: Int = TileCacheTTL.maxDiskBytes,
        memoryCountLimit: Int = 512,
        memoryCostLimit: Int = 64 * 1024 * 1024
    ) {
        let mem = NSCache<NSString, CGImage>()
        mem.countLimit = memoryCountLimit
        mem.totalCostLimit = memoryCostLimit
        self.memoryCache = mem
        self.maxDiskBytes = maxDiskBytes

        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = base.appendingPathComponent(subdirectory, isDirectory: true)
        self.cacheDir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearMemory()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func memoryImageForDrawing(forKey key: String) -> CGImage? {
        if let img = memoryCache.object(forKey: key as NSString) {
            return img
        }
        return pinnedOverview.get(forKey: key)?.value
    }

    func memoryImage(forKey key: String, stamp: String, now: Date = Date(), allowStale: Bool = false) -> CGImage? {
        if allowStale {
            return memoryImageForDrawing(forKey: key)
        }
        let img: CGImage?
        let pinnedDate: Date?
        if let mem = memoryCache.object(forKey: key as NSString) {
            img = mem
            pinnedDate = nil
        } else if let pinned = pinnedOverview.get(forKey: key) {
            img = pinned.value
            pinnedDate = pinned.storedAt
        } else {
            return nil
        }
        guard let image = img else { return nil }
        if TileCacheTTL.isImmutable(stamp: stamp) {
            return image
        }
        stampTimesLock.lock()
        let storedAt = nonImmutableTimes[key] ?? pinnedDate
        stampTimesLock.unlock()
        if let storedAt, TileCacheTTL.isFresh(storedAt: storedAt, stamp: stamp, now: now) {
            return image
        }
        return nil
    }

    func hasFreshMemoryImage(forKey key: String, stamp: String, now: Date = Date()) -> Bool {
        memoryImage(forKey: key, stamp: stamp, now: now, allowStale: false) != nil
    }

    func storeMemoryOnly(image: CGImage, forKey key: String, stamp: String, now: Date = Date(), pinAsOverview: Bool = false) {
        let cost = max(1, image.bytesPerRow * image.height)
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
        if pinAsOverview {
            pinnedOverview.set(image, forKey: key, storedAt: now)
        }
        if !TileCacheTTL.isImmutable(stamp: stamp) {
            stampTimesLock.lock()
            nonImmutableTimes[key] = now
            stampTimesLock.unlock()
        }
    }

    func store(image: CGImage, pngData: Data? = nil, forKey key: String, stamp: String, now: Date = Date(), pinAsOverview: Bool = false) {
        storeMemoryOnly(image: image, forKey: key, stamp: stamp, now: now, pinAsOverview: pinAsOverview)
        let fileURL = fileURL(forKey: key)
        writeQueue.async { [weak self] in
            guard let self else { return }
            guard let bytes = pngData ?? Self.encodePNG(image) else { return }
            try? bytes.write(to: fileURL, options: .atomic)
            self.writesSincePrune += 1
            if self.writesSincePrune >= 64 {
                self.writesSincePrune = 0
                self.pruneIfNeeded()
            }
        }
    }

    func loadDiskImage(forKey key: String, stamp: String, pinAsOverview: Bool = false, completion: @escaping (CGImage?) -> Void) {
        if let mem = memoryImage(forKey: key, stamp: stamp, allowStale: false) {
            completion(mem)
            return
        }
        let fileURL = fileURL(forKey: key)
        readQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let fm = FileManager.default
            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  let modDate = attrs[.modificationDate] as? Date else {
                completion(nil)
                return
            }
            guard TileCacheTTL.isFresh(storedAt: modDate, stamp: stamp) else {
                completion(nil)
                return
            }
            guard let data = try? Data(contentsOf: fileURL),
                  let image = Self.decodeImage(data) else {
                try? fm.removeItem(at: fileURL)
                completion(nil)
                return
            }
            self.storeMemoryOnly(image: image, forKey: key, stamp: stamp, now: modDate, pinAsOverview: pinAsOverview)
            completion(image)
        }
    }

    func storeRawData(_ data: Data, forKey key: String) {
        let fileURL = fileURL(forKey: "raw|" + key)
        writeQueue.async { [weak self] in
            guard let self else { return }
            try? data.write(to: fileURL, options: .atomic)
            self.writesSincePrune += 1
            if self.writesSincePrune >= 64 {
                self.writesSincePrune = 0
                self.pruneIfNeeded()
            }
        }
    }

    func loadRawData(forKey key: String, stamp: String, completion: @escaping (Data?) -> Void) {
        let fileURL = fileURL(forKey: "raw|" + key)
        readQueue.async {
            let fm = FileManager.default
            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  let modDate = attrs[.modificationDate] as? Date else {
                completion(nil)
                return
            }
            guard TileCacheTTL.isFresh(storedAt: modDate, stamp: stamp) else {
                completion(nil)
                return
            }
            let data = try? Data(contentsOf: fileURL)
            completion(data)
        }
    }

    func clearPinnedOverview(matchingPrefix prefix: String) {
        pinnedOverview.remove(matchingPrefix: prefix)
    }

    func clearMemory() {
        memoryCache.removeAllObjects()
        stampTimesLock.lock()
        nonImmutableTimes.removeAll()
        stampTimesLock.unlock()
    }

    private func fileURL(forKey key: String) -> URL {
        cacheDir.appendingPathComponent(Self.sha256Hex(key) + ".png", isDirectory: false)
    }

    private func pruneIfNeeded() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return
        }
        var items: [(url: URL, size: Int, date: Date)] = []
        items.reserveCapacity(urls.count)
        var totalBytes = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { continue }
            let date = values.contentModificationDate ?? .distantPast
            items.append((url, size, date))
            totalBytes += size
        }
        guard totalBytes > maxDiskBytes else { return }
        let targetBytes = Int(Double(maxDiskBytes) * 0.80)
        items.sort { $0.date < $1.date }
        for item in items {
            if totalBytes <= targetBytes { break }
            try? fm.removeItem(at: item.url)
            totalBytes -= item.size
        }
    }

    static func sha256Hex(_ key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func decodeImage(_ data: Data) -> CGImage? {
        guard data.count > 8,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

enum RadarMapStyle: String, CaseIterable, Identifiable, Sendable {
    case dark = "Dark"
    case hybrid = "Hybrid"
    case satellite = "Satellite"
    case standard = "Standard"

    var id: String { rawValue }
}

private func tileMapRect(for tile: SlippyTileCoord) -> MKMapRect {
    let norm = tile.normalizedRect
    let world = MKMapSize.world.width
    return MKMapRect(
        x: norm.x * world,
        y: norm.y * world,
        width: norm.width * world,
        height: norm.height * world
    )
}

private func expandedTileMapRect(for tile: SlippyTileCoord) -> MKMapRect {
    let base = tileMapRect(for: tile)
    let padX = max(1.0, base.size.width * 0.01)
    let padY = max(1.0, base.size.height * 0.01)
    return base.insetBy(dx: -padX, dy: -padY)
}

private func drawFlippedImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    guard image.width > 0, image.height > 0, rect.width > 0.25, rect.height > 0.25 else { return }
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.minY + rect.height)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    context.restoreGState()
}

private func drawAncestorCrop(
    _ image: CGImage,
    srcX: Double,
    srcY: Double,
    srcSize: Double,
    in tileRect: CGRect,
    context: CGContext
) {
    guard image.width > 0, image.height > 0,
          srcX.isFinite, srcY.isFinite, srcSize.isFinite, srcSize > 0 else { return }
    let w = Double(image.width)
    let h = Double(image.height)
    let rawCrop = CGRect(
        x: srcX * w,
        y: srcY * h,
        width: max(1.0, srcSize * w),
        height: max(1.0, srcSize * h)
    ).integral
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let cropRect = rawCrop.intersection(bounds)
    guard !cropRect.isNull, cropRect.width >= 1, cropRect.height >= 1 else { return }
    if let cropped = image.cropping(to: cropRect) {
        drawFlippedImage(cropped, in: tileRect, context: context)
    }
}

private func drawResolvedTile(
    _ resolution: TileFallbackResolver.Resolution<CGImage>,
    in tileRect: CGRect,
    context: CGContext
) {
    switch resolution {
    case .exact(let image):
        drawFlippedImage(image, in: tileRect, context: context)
    case .ancestor(let image, let srcX, let srcY, let srcSize):
        drawAncestorCrop(image, srcX: srcX, srcY: srcY, srcSize: srcSize, in: tileRect, context: context)
    case .children(let children):
        for child in children {
            let childRect = CGRect(
                x: tileRect.minX + child.dstX * tileRect.width,
                y: tileRect.minY + child.dstY * tileRect.height,
                width: child.dstSize * tileRect.width,
                height: child.dstSize * tileRect.height
            )
            drawFlippedImage(child.image, in: childRect, context: context)
        }
    case .composite(let base, let children):
        drawAncestorCrop(base.image, srcX: base.srcX, srcY: base.srcY, srcSize: base.srcSize, in: tileRect, context: context)
        context.saveGState()
        context.setBlendMode(.copy)
        for child in children {
            let childRect = CGRect(
                x: tileRect.minX + child.dstX * tileRect.width,
                y: tileRect.minY + child.dstY * tileRect.height,
                width: child.dstSize * tileRect.width,
                height: child.dstSize * tileRect.height
            )
            drawFlippedImage(child.image, in: childRect, context: context)
        }
        context.restoreGState()
    }
}

final class TiledRadarOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 39, longitude: -98)
    let boundingMapRect = MKMapRect.world
    weak var radarLayer: NOAARadarLayer?
}

final class TiledRadarRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? TiledRadarOverlay,
              let radarLayer = overlay.radarLayer,
              radarLayer.isActiveForRendering else { return }
        let clipped = mapRect.intersection(.world)
        guard !clipped.isNull, clipped.size.width > 1, clipped.size.height > 1 else { return }

        let initialZ = SlippyTileCoord.zoom(
            forZoomScale: Double(zoomScale),
            worldWidth: MKMapSize.world.width,
            tilePixels: Double(NOAARadarLayer.tilePixels),
            minZoom: NOAARadarLayer.minTileZoom,
            maxZoom: NOAARadarLayer.detailZoom,
            bias: -0.25
        )
        let targetZ = SlippyTileCoord.clampedTierZoom(
            minX: clipped.minX,
            minY: clipped.minY,
            maxX: clipped.maxX,
            maxY: clipped.maxY,
            worldWidth: MKMapSize.world.width,
            rawZoom: initialZ,
            tiers: NOAARadarLayer.zoomTiers,
            minZoom: NOAARadarLayer.minTileZoom,
            maxTiles: 64
        )
        let tiles = SlippyTileCoord.tileRange(
            minX: clipped.minX,
            minY: clipped.minY,
            maxX: clipped.maxX,
            maxY: clipped.maxY,
            worldWidth: MKMapSize.world.width,
            zoom: targetZ,
            ringPadding: 0
        )
        guard !tiles.isEmpty else { return }

        context.saveGState()
        context.interpolationQuality = .high
        var missingExactTiles: [SlippyTileCoord] = []
        for tile in tiles {
            guard radarLayer.tileIntersectsActiveMosaic(tile) else { continue }
            var resolution = TileFallbackResolver.resolve(
                coord: tile,
                minZoom: NOAARadarLayer.minTileZoom,
                maxZoom: NOAARadarLayer.maxTileZoom,
                lookup: { radarLayer.cachedTileImageForDrawing(for: $0) }
            )
            if case .exact = resolution {
                if !radarLayer.hasFreshTileImage(for: tile) {
                    missingExactTiles.append(tile)
                }
            } else {
                missingExactTiles.append(tile)
            }
            if resolution == nil {
                resolution = TileFallbackResolver.resolve(
                    coord: tile,
                    minZoom: NOAARadarLayer.minTileZoom,
                    maxZoom: NOAARadarLayer.maxTileZoom,
                    lookup: { radarLayer.cachedPreviousStampTileImageForDrawing(for: $0) }
                )
            }
            if let resolution {
                let tileRect = self.rect(for: tileMapRect(for: tile))
                drawResolvedTile(resolution, in: tileRect, context: context)
            }
        }
        context.restoreGState()
        if !missingExactTiles.isEmpty {
            radarLayer.requestTilesFromRenderer(missingExactTiles)
        }
    }
}

enum CloudTileProcessor {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    static func process(
        data: Data,
        mode: SatelliteCloudLayer,
        sunVector: (dx: Double, dy: Double)
    ) -> Data? {
        guard mode != .off,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let outImage = processImage(cgImage, mode: mode, sunVector: sunVector) else {
            return nil
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, outImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return outData as Data
    }

    static func processImage(
        _ cgImage: CGImage,
        mode: SatelliteCloudLayer,
        sunVector: (dx: Double, dy: Double),
        worldRect: MKMapRect? = nil,
        upscaleFactor: Int = 1
    ) -> CGImage? {
        processImageScaled(
            cgImage,
            mode: mode,
            sunVector: sunVector,
            worldRect: worldRect,
            scaleFactor: Double(max(1, upscaleFactor)),
            cropInsetSourcePixels: 0
        )
    }

    static func processImageScaled(
        _ cgImage: CGImage,
        mode: SatelliteCloudLayer,
        sunVector: (dx: Double, dy: Double),
        worldRect: MKMapRect? = nil,
        scaleFactor requestedScale: Double = 1.5,
        cropInsetSourcePixels: Int = 0
    ) -> CGImage? {
        guard mode != .off else { return nil }

        let srcWidth = cgImage.width
        let srcHeight = cgImage.height
        guard srcWidth >= 4, srcHeight >= 4 else {
            return nil
        }

        let maxProcessedEdge = 1536.0
        let maxSrcEdge = Double(max(srcWidth, srcHeight))
        let clampedRequested = max(1.0, requestedScale)
        let scaleFactor = max(1.0, min(clampedRequested, maxProcessedEdge / maxSrcEdge))
        let width = max(4, Int((Double(srcWidth) * scaleFactor).rounded()))
        let height = max(4, Int((Double(srcHeight) * scaleFactor).rounded()))
        let count = width * height
        guard count <= 2048 * 2048 else {
            return nil
        }

        let bytesPerRow = width * 4
        var input = [UInt8](repeating: 0, count: bytesPerRow * height)
        let decodedOK: Bool = input.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let decodeCtx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            decodeCtx.interpolationQuality = .high
            decodeCtx.setShouldAntialias(true)
            decodeCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard decodedOK else {
            return nil
        }

        var baseDensity = [Float](repeating: 0, count: count)
        var baseLum = [Float](repeating: 0, count: count)

        for i in 0..<count {
            let p = i * 4
            let srcA = Float(input[p + 3]) / 255.0
            if srcA <= 0.004 { continue }

            let invA = 1.0 / srcA
            let r = clampF((Float(input[p]) / 255.0) * invA, 0.0, 1.0)
            let g = clampF((Float(input[p + 1]) / 255.0) * invA, 0.0, 1.0)
            let b = clampF((Float(input[p + 2]) / 255.0) * invA, 0.0, 1.0)

            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            baseLum[i] = lum

            if mode == .geoColor {
                let cmax = max(r, max(g, b))
                let cmin = min(r, min(g, b))
                let sat = cmax > 0.001 ? (cmax - cmin) / cmax : 0.0
                let base = smoothstepF(0.20, 0.58, lum)
                let chroma = smoothstepF(0.22, 0.72, sat)
                let brightBoost = smoothstepF(0.68, 0.92, lum)
                let warmth = r - b
                let warmRamp = smoothstepF(0.08, 0.16, warmth)
                let notBrightWhite = 1.0 - smoothstepF(0.70, 0.86, cmin)
                let amberOrder: Float = (r >= g && g >= b) ? 1.0 : smoothstepF(0.0, 0.06, g - b)
                let citySuppress = 1.0 - 0.96 * warmRamp * notBrightWhite * amberOrder
                let suppress = (1.0 - 0.78 * chroma * (1.0 - 0.5 * brightBoost)) * citySuppress
                let keyed = clampF(base * suppress, 0.0, 1.0) * srcA
                baseDensity[i] = keyed < 0.025 ? 0.0 : keyed
            } else {
                let keyed = smoothstepF(0.20, 0.68, lum) * srcA
                baseDensity[i] = keyed < 0.025 ? 0.0 : keyed
            }
        }

        // Smooth out residual satellite grid steps before adding world-locked cloud detail
        let smoothRadius = max(1, Int((Float(scaleFactor) * 1.15).rounded()))
        let smoothedDensity = scaleFactor > 1.05
            ? boxBlurPasses(baseDensity, width: width, height: height, radius: smoothRadius, passes: 2)
            : baseDensity
        let smoothedLum = scaleFactor > 1.05
            ? boxBlurPasses(baseLum, width: width, height: height, radius: max(1, smoothRadius - 1), passes: 1)
            : baseLum

        var rawAlpha = [Float](repeating: 0, count: count)
        var cloudH = [Float](repeating: 0, count: count)
        var cloudDetail = [Float](repeating: 0.5, count: count)

        let world = worldRect ?? MKMapRect(x: 0, y: 0, width: Double(srcWidth) * 1000.0, height: Double(srcHeight) * 1000.0)
        let worldWidth = MKMapSize.world.width
        let noiseFreq: Double = worldRect != nil ? (2800.0 / worldWidth) : 0.000045
        let invW = 1.0 / Double(width)
        let invH = 1.0 / Double(height)

        for y in 0..<height {
            let row = y * width
            let wy = (world.origin.y + (Double(y) + 0.5) * invH * world.size.height) * noiseFreq
            let fy = Float(wy)
            for x in 0..<width {
                let i = row + x
                let base = smoothedDensity[i]
                if base <= 0.04 {
                    continue
                }

                let wx = (world.origin.x + (Double(x) + 0.5) * invW * world.size.width) * noiseFreq
                let fx = Float(wx)
                let fbm = billowyFBM3(x: fx, y: fy)
                cloudDetail[i] = fbm

                let edgeWeight = 4.0 * base * (1.0 - base)
                let density = clampF(base + (fbm - 0.5) * edgeWeight * 0.34, 0.0, 1.0)
                let alpha: Float = density < 0.03 ? 0.0 : density
                if alpha <= 0.0 { continue }

                let lum = smoothedLum[i]
                rawAlpha[i] = alpha
                cloudH[i] = alpha * (0.42 + 0.58 * lum) + (alpha * alpha) * (fbm - 0.45) * 0.34
            }
        }

        let shadowScale = Float(max(1.0, scaleFactor))
        let shadowRadius = max(2, Int((2.2 * shadowScale).rounded()))
        let shadowBlur = boxBlurPasses(rawAlpha, width: width, height: height, radius: shadowRadius, passes: 2)
        let shadowDist = 4.6 * shadowScale
        let offXI = Int((-Float(sunVector.dx) * shadowDist).rounded())
        let offYI = Int((-Float(sunVector.dy) * shadowDist).rounded())

        let sdx = Float(sunVector.dx)
        let sdy = Float(sunVector.dy)
        let lightLen = sqrt((sdx * 0.72) * (sdx * 0.72) + (sdy * 0.72) * (sdy * 0.72) + 0.69 * 0.69)
        let lx = (sdx * 0.72) / lightLen
        let ly = (sdy * 0.72) / lightLen
        let lz: Float = 0.69 / lightLen
        let reliefStrength: Float = 4.8 * (0.45 + 0.55 * shadowScale)

        // Deep navy ground drop shadow (#050C18)
        let shadowR: Float = 5.0 / 255.0
        let shadowG: Float = 12.0 / 255.0
        let shadowB: Float = 24.0 / 255.0

        // Volumetric cloud palette: sunlit white tops vs cool slate-blue undersides
        let coolR: Float = 0.58
        let coolG: Float = 0.66
        let coolB: Float = 0.78
        let warmR: Float = 0.995
        let warmG: Float = 0.988
        let warmB: Float = 0.968

        var output = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            let yUp = max(0, y - 1) * width
            let yMid = y * width
            let yDn = min(height - 1, y + 1) * width
            let sy = min(height - 1, max(0, y - offYI)) * width

            for x in 0..<width {
                let i = yMid + x
                let cA = rawAlpha[i]
                let sx = min(width - 1, max(0, x - offXI))
                let sA = clampF(shadowBlur[sy + sx] * 0.52, 0.0, 0.42)

                if cA <= 0.001 && sA <= 0.001 { continue }

                var r: Float = 0.95
                var g: Float = 0.96
                var b: Float = 0.98

                if cA > 0.01 {
                    let xL = max(0, x - 1)
                    let xR = min(width - 1, x + 1)
                    let gx = (
                        (cloudH[yUp + xR] + 2.0 * cloudH[yMid + xR] + cloudH[yDn + xR])
                        - (cloudH[yUp + xL] + 2.0 * cloudH[yMid + xL] + cloudH[yDn + xL])
                    ) * 0.25
                    let gy = (
                        (cloudH[yDn + xL] + 2.0 * cloudH[yDn + x] + cloudH[yDn + xR])
                        - (cloudH[yUp + xL] + 2.0 * cloudH[yUp + x] + cloudH[yUp + xR])
                    ) * 0.25

                    let nx = -gx * reliefStrength
                    let ny = -gy * reliefStrength
                    let nz: Float = 1.0
                    let nLen = sqrt(nx * nx + ny * ny + nz * nz)
                    let diffuse = (nx * lx + ny * ly + nz * lz) / nLen

                    let billowLift = (cloudDetail[i] - 0.5) * 0.28
                    let lumLift = (smoothedLum[i] - 0.5) * 0.22
                    let shadeT = clampF(0.56 + (diffuse - lz) * 2.25 + billowLift + lumLift, 0.0, 1.0)

                    r = coolR + (warmR - coolR) * shadeT
                    g = coolG + (warmG - coolG) * shadeT
                    b = coolB + (warmB - coolB) * shadeT

                    // Crisp warm solar rim highlight on sun-facing cumulus crests
                    let crest = clampF((diffuse - lz) * 2.4, 0.0, 1.0) * cA
                    r = clampF(r + crest * 0.08, 0.0, 1.0)
                    g = clampF(g + crest * 0.07, 0.0, 1.0)
                    b = clampF(b + crest * 0.03, 0.0, 1.0)
                }

                let invCA = 1.0 - cA
                let outA = cA + sA * invCA
                let outR = r * cA + shadowR * sA * invCA
                let outG = g * cA + shadowG * sA * invCA
                let outB = b * cA + shadowB * sA * invCA

                let p = i * 4
                output[p] = UInt8(clampF(outR * 255.0, 0.0, 255.0).rounded())
                output[p + 1] = UInt8(clampF(outG * 255.0, 0.0, 255.0).rounded())
                output[p + 2] = UInt8(clampF(outB * 255.0, 0.0, 255.0).rounded())
                output[p + 3] = UInt8(clampF(outA * 255.0, 0.0, 255.0).rounded())
            }
        }

        let outImage: CGImage? = output.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let outCtx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            return outCtx.makeImage()
        }
        guard let outImage else {
            return nil
        }
        if cropInsetSourcePixels > 0 {
            let inset = Int((Double(cropInsetSourcePixels) * scaleFactor).rounded())
            let cropW = width - inset * 2
            let cropH = height - inset * 2
            if inset > 0, cropW >= 4, cropH >= 4,
               let cropped = outImage.cropping(to: CGRect(x: inset, y: inset, width: cropW, height: cropH)) {
                return cropped
            }
        }
        return outImage
    }

    private static func clampF(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        min(hi, max(lo, v))
    }

    private static func smoothstepF(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = clampF((x - edge0) / (edge1 - edge0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func hash2D(_ ix: Int32, _ iy: Int32) -> Float {
        var h = ix &* 374761393 &+ iy &* 668265263
        h = (h ^ (h &>> 13)) &* 1274126177
        h = h ^ (h &>> 16)
        return Float(UInt32(bitPattern: h) & 0x00FF_FFFF) / 16777215.0
    }

    private static func valueNoise2D(_ x: Float, _ y: Float) -> Float {
        let x0f = floor(x)
        let y0f = floor(y)
        let ix = Int32(x0f)
        let iy = Int32(y0f)
        let fx = x - x0f
        let fy = y - y0f
        let ux = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0)
        let uy = fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0)

        let a = hash2D(ix, iy)
        let b = hash2D(ix &+ 1, iy)
        let c = hash2D(ix, iy &+ 1)
        let d = hash2D(ix &+ 1, iy &+ 1)
        let ab = a + (b - a) * ux
        let cd = c + (d - c) * ux
        return ab + (cd - ab) * uy
    }

    /// Deterministic 3-octave domain-warped billowy fBm locked to Mercator world coordinates.
    private static func billowyFBM3(x: Float, y: Float) -> Float {
        let warpX = valueNoise2D(x * 0.65 + 1.7, y * 0.65 + 9.2) - 0.5
        let warpY = valueNoise2D(x * 0.65 + 8.3, y * 0.65 + 2.8) - 0.5
        let wx = x + warpX * 0.85
        let wy = y + warpY * 0.85

        let n1 = valueNoise2D(wx, wy)
        let b1 = 1.0 - abs(n1 * 2.0 - 1.0)
        let o1 = n1 * 0.55 + b1 * 0.45

        let n2 = valueNoise2D(wx * 2.07 + 13.1, wy * 2.07 + 7.4)
        let b2 = 1.0 - abs(n2 * 2.0 - 1.0)
        let o2 = n2 * 0.50 + b2 * 0.50

        let n3 = valueNoise2D(wx * 4.19 + 29.3, wy * 4.19 + 19.7)
        let b3 = 1.0 - abs(n3 * 2.0 - 1.0)
        let o3 = n3 * 0.45 + b3 * 0.55

        return o1 * 0.56 + o2 * 0.30 + o3 * 0.14
    }

    private static func boxBlurPasses(_ src: [Float], width: Int, height: Int, radius: Int, passes: Int) -> [Float] {
        var temp = [Float](repeating: 0, count: width * height)
        var dst = src
        let span = Float(radius * 2 + 1)

        for _ in 0..<passes {
            for y in 0..<height {
                let row = y * width
                var sum = dst[row] * Float(radius + 1)
                for x in 1...radius {
                    sum += dst[row + min(width - 1, x)]
                }
                for x in 0..<width {
                    temp[row + x] = sum / span
                    let addX = min(width - 1, x + radius + 1)
                    let remX = max(0, x - radius)
                    sum += dst[row + addX] - dst[row + remX]
                }
            }
            for x in 0..<width {
                var sum = temp[x] * Float(radius + 1)
                for y in 1...radius {
                    sum += temp[min(height - 1, y) * width + x]
                }
                for y in 0..<height {
                    dst[y * width + x] = sum / span
                    let addY = min(height - 1, y + radius + 1)
                    let remY = max(0, y - radius)
                    sum += temp[addY * width + x] - temp[remY * width + x]
                }
            }
        }
        return dst
    }
}

final class TiledCloudOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 39, longitude: -98)
    let boundingMapRect = MKMapRect.world
    weak var tileLayer: SatelliteTileLayer?
}

final class TiledCloudRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? TiledCloudOverlay,
              let tileLayer = overlay.tileLayer,
              let maxZoom = tileLayer.activeMaxZoom else { return }
        let clipped = mapRect.intersection(.world)
        guard !clipped.isNull, clipped.size.width > 1, clipped.size.height > 1 else { return }

        let tiers = SatelliteTileLayer.zoomTiers(for: maxZoom)
        let tierMax = tiers.last ?? maxZoom
        let initialZ = SlippyTileCoord.zoom(
            forZoomScale: Double(zoomScale),
            worldWidth: MKMapSize.world.width,
            tilePixels: Double(SatelliteTileLayer.tilePixels),
            minZoom: SatelliteTileLayer.minTileZoom,
            maxZoom: tierMax,
            bias: -0.35
        )
        let targetZ = SlippyTileCoord.clampedTierZoom(
            minX: clipped.minX,
            minY: clipped.minY,
            maxX: clipped.maxX,
            maxY: clipped.maxY,
            worldWidth: MKMapSize.world.width,
            rawZoom: initialZ,
            tiers: tiers,
            minZoom: SatelliteTileLayer.minTileZoom,
            maxTiles: 64
        )
        let tiles = SlippyTileCoord.tileRange(
            minX: clipped.minX,
            minY: clipped.minY,
            maxX: clipped.maxX,
            maxY: clipped.maxY,
            worldWidth: MKMapSize.world.width,
            zoom: targetZ,
            ringPadding: 0
        )
        guard !tiles.isEmpty else { return }

        context.saveGState()
        context.interpolationQuality = .high
        var missingExactTiles: [SlippyTileCoord] = []
        for tile in tiles {
            let resolution = TileFallbackResolver.resolve(
                coord: tile,
                minZoom: SatelliteTileLayer.minTileZoom,
                maxZoom: tierMax,
                lookup: { tileLayer.cachedTileImageForDrawing(for: $0) }
            )
            if case .exact = resolution {
                if !tileLayer.hasFreshTileImage(for: tile) {
                    missingExactTiles.append(tile)
                }
            } else {
                missingExactTiles.append(tile)
            }
            if let resolution {
                let tileRect = self.rect(for: tileMapRect(for: tile))
                drawResolvedTile(resolution, in: tileRect, context: context)
            }
        }
        context.restoreGState()
        if !missingExactTiles.isEmpty {
            tileLayer.requestTilesFromRenderer(missingExactTiles)
        }
    }
}

final class SatelliteTileLayer {
    fileprivate struct ActiveState: Equatable {
        let mode: SatelliteCloudLayer
        let sector: String
        let stamp: String
        let latitude: Double
        let longitude: Double
        let frameDate: Date?
    }

    static let minTileZoom = 2
    static let tilePixels = 256
    private static let overviewZoom = 4
    private static let detailZoom = 6

    static func zoomTiers(for maxZoom: Int) -> [Int] {
        if maxZoom >= detailZoom {
            return [overviewZoom, detailZoom]
        }
        let low = min(overviewZoom, maxZoom)
        if low == maxZoom {
            return [maxZoom]
        }
        return [low, maxZoom]
    }
    private static let tileApronPixels = 16
    private static let cloudScaleFactor = 1.5
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    private static let conusBounds = RadarBounds(minLat: 20, maxLat: 55, minLon: -130, maxLon: -60)

    let overlay = TiledCloudOverlay()

    private let diskCache: SlippyTileDiskCache
    private let session: URLSession
    private let rawTileCache: NSCache<NSString, NSData>
    private let rawImageCache: NSCache<NSString, CGImage>
    private let processQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.jaccuweather.cloud-tile-process"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    private var activeState: ActiveState?
    private let stateLock = NSLock()
    private var threadSafeState: ActiveState?
    private var threadSafeTargetZoom = 0
    private var threadSafeRendererZoom = 0
    private let demandLock = NSLock()
    private var pendingDemandTiles: Set<SlippyTileCoord> = []
    private var demandFlushScheduled = false
    private var opacity: Double = 0.50
    private var generation = 0
    private var inFlightTasks: [String: (task: URLSessionDataTask, zoom: Int)] = [:]
    private var inFlightOps: [String: (op: Operation, zoom: Int)] = [:]
    private var processingKeys: Set<String> = []
    private var provisionalKeys: Set<String> = []
    private var finalizedKeys: Set<String> = []
    private var failureBackoff = TileFailureBackoff()
    private var warmedOverviewKeys: Set<String> = []
    private var lastVisibleSet: Set<SlippyTileCoord> = []
    private var lastTargetZoom: Int = 0
    private var lastRendererZoom: Int = 0
    private var isActivelyDragging = false
    private var memoryWarningObserver: NSObjectProtocol?
    private weak var mapView: MKMapView?
    private weak var radarOverlayRef: MKOverlay?

    var activeMaxZoom: Int? {
        stateLock.lock()
        let mode = threadSafeState?.mode
        stateLock.unlock()
        return mode?.maximumZoom
    }

    init(diskCache: SlippyTileDiskCache = .shared) {
        self.diskCache = diskCache

        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 12
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 128 * 1024 * 1024
        )
        session = URLSession(configuration: config)

        let rawCache = NSCache<NSString, NSData>()
        rawCache.countLimit = 128
        rawCache.totalCostLimit = 16 * 1024 * 1024
        rawTileCache = rawCache

        let rawImgCache = NSCache<NSString, CGImage>()
        rawImgCache.countLimit = 128
        rawImgCache.totalCostLimit = 24 * 1024 * 1024
        rawImageCache = rawImgCache

        overlay.tileLayer = self

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearRawCaches()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.warmedOverviewKeys.removeAll()
                self.finalizedKeys.removeAll()
                self.provisionalKeys.removeAll()
                guard self.activeState != nil, let map = self.mapView else { return }
                self.scheduleTiles(on: map, includePrefetch: false)
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        processQueue.cancelAllOperations()
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
    }

    func clearRawCaches() {
        rawTileCache.removeAllObjects()
        rawImageCache.removeAllObjects()
    }

    fileprivate func cachedTileImageForDrawing(for tile: SlippyTileCoord) -> CGImage? {
        stateLock.lock()
        let state = threadSafeState
        stateLock.unlock()
        guard let state else { return nil }
        let key = tileCacheKey(state: state, tile: tile)
        return diskCache.memoryImageForDrawing(forKey: key)
    }

    fileprivate func hasFreshTileImage(for tile: SlippyTileCoord) -> Bool {
        stateLock.lock()
        let state = threadSafeState
        stateLock.unlock()
        guard let state else { return false }
        let key = tileCacheKey(state: state, tile: tile)
        return diskCache.hasFreshMemoryImage(forKey: key, stamp: state.stamp)
    }

    fileprivate func requestTilesFromRenderer(_ tiles: [SlippyTileCoord]) {
        guard !tiles.isEmpty else { return }
        demandLock.lock()
        pendingDemandTiles.formUnion(tiles)
        let shouldSchedule = !demandFlushScheduled
        if shouldSchedule {
            demandFlushScheduled = true
        }
        demandLock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.demandLock.lock()
            let batch = Array(self.pendingDemandTiles)
            self.pendingDemandTiles.removeAll()
            self.demandFlushScheduled = false
            self.demandLock.unlock()
            self.fulfillRendererDemand(batch)
        }
    }

    private func fulfillRendererDemand(_ tiles: [SlippyTileCoord]) {
        guard let state = activeState, !tiles.isEmpty else { return }
        let sunVector = CloudSunGeometry.sunVector(
            latitude: state.latitude,
            longitude: state.longitude,
            date: state.frameDate ?? Date()
        )
        let activeGen = generation
        let ordered: [SlippyTileCoord]
        if let visible = mapView?.visibleMapRect, !visible.isNull, visible.size.width > 1, visible.size.height > 1 {
            ordered = SlippyTileCoord.orderedTiles(
                visible: tiles,
                all: tiles,
                centerMapX: visible.midX,
                centerMapY: visible.midY,
                worldWidth: MKMapSize.world.width
            )
        } else {
            ordered = tiles
        }
        let capped = Array(ordered.prefix(64))
        if let maxZ = capped.map(\.z).max() {
            lastRendererZoom = maxZ
            stateLock.lock()
            threadSafeRendererZoom = maxZ
            stateLock.unlock()
        }
        for tile in capped {
            requestTile(tile, state: state, sunVector: sunVector, generation: activeGen, priority: URLSessionTask.highPriority)
        }
    }

    func sync(
        mode: SatelliteCloudLayer,
        opacity: Double,
        latitude: Double,
        longitude: Double,
        timeStamp: String,
        frameDate: Date?,
        radarOverlay: MKOverlay,
        on map: MKMapView
    ) {
        self.opacity = opacity
        mapView = map
        radarOverlayRef = radarOverlay

        if mode == .off {
            cancelAllWork()
            setActiveState(nil)
            lastVisibleSet.removeAll()
            lastTargetZoom = 0
            if map.overlays.contains(where: { ($0 as AnyObject) === overlay }) {
                map.removeOverlay(overlay)
            }
            return
        }

        let sector = mode == .geoColor ? (longitude >= -105 ? "E" : "W") : "C"
        let stamp = mode == .geoColor ? (timeStamp.isEmpty ? "default" : timeStamp) : "live"
        let next = ActiveState(
            mode: mode,
            sector: sector,
            stamp: stamp,
            latitude: latitude,
            longitude: longitude,
            frameDate: frameDate
        )
        let changed = activeState?.mode != next.mode
            || activeState?.sector != next.sector
            || activeState?.stamp != next.stamp
        setActiveState(next)
        ensureAttached(radarOverlay: radarOverlay, on: map)
        applyOpacity(opacity, on: map)

        if changed {
            cancelAllWork()
            failureBackoff.removeAll()
            provisionalKeys.removeAll()
            finalizedKeys.removeAll()
            lastVisibleSet.removeAll()
            lastTargetZoom = 0
            lastRendererZoom = 0
            stateLock.lock()
            threadSafeTargetZoom = 0
            threadSafeRendererZoom = 0
            stateLock.unlock()
            if let renderer = map.renderer(for: overlay) as? TiledCloudRenderer {
                renderer.setNeedsDisplay()
            }
        }

        scheduleTiles(on: map, includePrefetch: true)
    }

    func visibleRegionDidChange(map: MKMapView) {
        guard activeState != nil else { return }
        mapView = map
        scheduleTiles(on: map, includePrefetch: false)
    }

    func regionDidChange(map: MKMapView) {
        guard activeState != nil else { return }
        mapView = map
        scheduleTiles(on: map, includePrefetch: true)
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        guard let renderer = map.renderer(for: overlay) as? TiledCloudRenderer else { return }
        let target = CGFloat(opacity)
        if TileRendererOpacityGuard.shouldUpdate(current: Double(renderer.alpha), target: opacity) {
            renderer.alpha = target
            renderer.setNeedsDisplay()
        }
    }

    private func setActiveState(_ next: ActiveState?) {
        activeState = next
        stateLock.lock()
        threadSafeState = next
        stateLock.unlock()
    }

    private func ensureAttached(radarOverlay: MKOverlay, on map: MKMapView) {
        let satIndex = map.overlays.firstIndex(where: { ($0 as AnyObject) === overlay })
        let radarIndex = map.overlays.firstIndex(where: { ($0 as AnyObject) === radarOverlay })
        if let satIndex {
            if let radarIndex, satIndex > radarIndex {
                map.removeOverlay(overlay)
                map.insertOverlay(overlay, below: radarOverlay)
            }
            return
        }
        if radarIndex != nil {
            map.insertOverlay(overlay, below: radarOverlay)
        } else {
            map.addOverlay(overlay, level: .aboveRoads)
        }
    }

    private func cancelAllWork() {
        generation += 1
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
        inFlightTasks.removeAll()
        for entry in inFlightOps.values {
            entry.op.cancel()
        }
        inFlightOps.removeAll()
        processingKeys.removeAll()
    }

    private func cancelStaleZoomWork(keepingZooms: Set<Int>) {
        let staleTaskKeys = inFlightTasks.compactMap { keepingZooms.contains($0.value.zoom) ? nil : $0.key }
        for key in staleTaskKeys {
            inFlightTasks[key]?.task.cancel()
            inFlightTasks.removeValue(forKey: key)
        }
        let staleOpKeys = inFlightOps.compactMap { keepingZooms.contains($0.value.zoom) ? nil : $0.key }
        for key in staleOpKeys {
            inFlightOps[key]?.op.cancel()
            inFlightOps.removeValue(forKey: key)
            processingKeys.remove(key)
        }
    }

    private func tileCacheKey(state: ActiveState, tile: SlippyTileCoord) -> String {
        "cloud|\(state.mode.rawValue)|\(state.sector)|\(state.stamp)|\(tile.z)|\(tile.wrappedX)|\(tile.y)"
    }

    private func rawTileURL(state: ActiveState, tile: SlippyTileCoord) -> URL? {
        guard let template = state.mode.tileURLTemplate(longitude: state.longitude, time: state.stamp) else {
            return nil
        }
        let urlString = template
            .replacingOccurrences(of: "{z}", with: String(tile.z))
            .replacingOccurrences(of: "{x}", with: String(tile.wrappedX))
            .replacingOccurrences(of: "{y}", with: String(tile.y))
        return URL(string: urlString)
    }

    private func scheduleTiles(on map: MKMapView, includePrefetch: Bool) {
        guard let state = activeState,
              map.bounds.width > 10,
              map.bounds.height > 10 else { return }
        let rawVisible = map.visibleMapRect
        guard !rawVisible.isNull, rawVisible.size.width > 1, rawVisible.size.height > 1 else { return }
        let visible = rawVisible.intersection(.world)
        guard !visible.isNull, visible.size.width > 1, visible.size.height > 1 else { return }

        isActivelyDragging = !includePrefetch
        let tiers = Self.zoomTiers(for: state.mode.maximumZoom)
        let tierMax = tiers.last ?? state.mode.maximumZoom
        let overviewZ = tiers.first ?? min(Self.overviewZoom, state.mode.maximumZoom)

        let rawTargetZ = SlippyTileCoord.idealZoom(
            visibleWorldWidth: visible.size.width,
            worldWidth: MKMapSize.world.width,
            viewWidthPoints: Double(map.bounds.width),
            tilePixels: Double(Self.tilePixels),
            minZoom: Self.minTileZoom,
            maxZoom: tierMax,
            bias: -0.35
        )
        let targetZ = SlippyTileCoord.clampedTierZoom(
            minX: visible.minX,
            minY: visible.minY,
            maxX: visible.maxX,
            maxY: visible.maxY,
            worldWidth: MKMapSize.world.width,
            rawZoom: rawTargetZ,
            tiers: tiers,
            minZoom: Self.minTileZoom,
            maxTiles: 64
        )
        let keepZooms = SlippyTileCoord.keepingZooms(
            targetZ: targetZ,
            minZoom: Self.minTileZoom,
            overviewZoom: overviewZ,
            rendererZoom: lastRendererZoom,
            tiers: tiers
        )
        if lastTargetZoom != 0 && lastTargetZoom != targetZ {
            cancelStaleZoomWork(keepingZooms: keepZooms)
        }
        stateLock.lock()
        threadSafeTargetZoom = targetZ
        stateLock.unlock()

        let visibleTiles = SlippyTileCoord.tileRange(
            minX: visible.minX,
            minY: visible.minY,
            maxX: visible.maxX,
            maxY: visible.maxY,
            worldWidth: MKMapSize.world.width,
            zoom: targetZ,
            ringPadding: 0
        )
        let allTiles: [SlippyTileCoord]
        if includePrefetch {
            allTiles = SlippyTileCoord.tileRange(
                minX: visible.minX,
                minY: visible.minY,
                maxX: visible.maxX,
                maxY: visible.maxY,
                worldWidth: MKMapSize.world.width,
                zoom: targetZ,
                ringPadding: 1
            )
        } else {
            allTiles = visibleTiles
        }
        let ordered = SlippyTileCoord.orderedTiles(
            visible: visibleTiles,
            all: allTiles,
            centerMapX: visible.midX,
            centerMapY: visible.midY,
            worldWidth: MKMapSize.world.width
        )
        let visibleSet = Set(visibleTiles)
        lastVisibleSet = visibleSet
        lastTargetZoom = targetZ

        let sunVector = CloudSunGeometry.sunVector(
            latitude: state.latitude,
            longitude: state.longitude,
            date: state.frameDate ?? Date()
        )
        let activeGen = generation

        // Warm low-zoom z=4 overview tiles once per (mode, sector, stamp)
        let overviewKey = "\(state.mode.rawValue)|\(state.sector)|\(state.stamp)"
        if !warmedOverviewKeys.contains(overviewKey) {
            warmedOverviewKeys.insert(overviewKey)
            let overviewTiles = SlippyTileCoord.overviewTiles(forBounds: Self.conusBounds, zoom: overviewZ)
            for tile in overviewTiles {
                requestTile(tile, state: state, sunVector: sunVector, generation: activeGen, priority: URLSessionTask.defaultPriority)
            }
        }

        let priorityForVisible = URLSessionTask.highPriority
        let priorityForRing = URLSessionTask.defaultPriority
        for tile in ordered {
            let priority = visibleSet.contains(tile) ? priorityForVisible : priorityForRing
            requestTile(tile, state: state, sunVector: sunVector, generation: activeGen, priority: priority)
        }
    }

    private func requestTile(
        _ tile: SlippyTileCoord,
        state: ActiveState,
        sunVector: (dx: Double, dy: Double),
        generation activeGen: Int,
        priority: Float
    ) {
        guard tile.isValidY else { return }
        let key = tileCacheKey(state: state, tile: tile)

        if diskCache.hasFreshMemoryImage(forKey: key, stamp: state.stamp) {
            if finalizedKeys.contains(key) || !provisionalKeys.contains(key) {
                return
            }
        }
        if failureBackoff.isBackedOff(forKey: key) || processingKeys.contains(key) {
            return
        }
        if let existingTask = inFlightTasks[key]?.task {
            if priority > existingTask.priority {
                existingTask.priority = priority
            }
            return
        }

        guard let url = rawTileURL(state: state, tile: tile) else { return }

        // If raw tile is already in memory, process immediately off-main
        if let rawData = rawTileCache.object(forKey: url.absoluteString as NSString) {
            processRawTile(tile, data: rawData as Data, urlKey: url.absoluteString, cacheKey: key, state: state, sunVector: sunVector, generation: activeGen)
            return
        }

        // Check persistent disk cache before hitting NASA GIBS / IEM
        let overviewZ = min(Self.overviewZoom, state.mode.maximumZoom)
        let isOverview = tile.z <= overviewZ
        processingKeys.insert(key)
        diskCache.loadDiskImage(forKey: key, stamp: state.stamp, pinAsOverview: isOverview) { [weak self] diskImage in
            DispatchQueue.main.async {
                guard let self, self.generation == activeGen else { return }
                self.processingKeys.remove(key)
                if diskImage != nil {
                    self.failureBackoff.clear(forKey: key)
                    self.finalizedKeys.insert(key)
                    self.provisionalKeys.remove(key)
                    self.invalidateTile(tile)
                    return
                }
                let tiers = Self.zoomTiers(for: state.mode.maximumZoom)
                let keepZooms = SlippyTileCoord.keepingZooms(
                    targetZ: self.lastTargetZoom,
                    minZoom: Self.minTileZoom,
                    overviewZoom: overviewZ,
                    rendererZoom: self.lastRendererZoom,
                    tiers: tiers
                )
                if self.lastTargetZoom != 0, !keepZooms.contains(tile.z) {
                    return
                }
                self.startNetworkFetch(
                    tile: tile,
                    url: url,
                    cacheKey: key,
                    state: state,
                    sunVector: sunVector,
                    generation: activeGen,
                    priority: priority
                )
            }
        }
    }

    private func startNetworkFetch(
        tile: SlippyTileCoord,
        url: URL,
        cacheKey: String,
        state: ActiveState,
        sunVector: (dx: Double, dy: Double),
        generation activeGen: Int,
        priority: Float
    ) {
        if inFlightTasks[cacheKey] != nil { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.cachePolicy = .returnCacheDataElseLoad
        let urlKey = url.absoluteString
        let overviewZ = min(Self.overviewZoom, state.mode.maximumZoom)

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard !cancelled else { return }
            guard error == nil, (200...299).contains(status), let data, !data.isEmpty else {
                DispatchQueue.main.async {
                    guard let self, self.generation == activeGen else { return }
                    self.inFlightTasks.removeValue(forKey: cacheKey)
                    _ = self.failureBackoff.recordFailure(forKey: cacheKey)
                }
                return
            }

            self?.rawTileCache.setObject(data as NSData, forKey: urlKey as NSString, cost: data.count)
            self?.diskCache.storeRawData(data, forKey: urlKey)
            DispatchQueue.main.async {
                guard let self, self.generation == activeGen else { return }
                self.inFlightTasks.removeValue(forKey: cacheKey)
                self.failureBackoff.clear(forKey: cacheKey)
                let tiers = Self.zoomTiers(for: state.mode.maximumZoom)
                let keepZooms = SlippyTileCoord.keepingZooms(
                    targetZ: self.lastTargetZoom,
                    minZoom: Self.minTileZoom,
                    overviewZoom: overviewZ,
                    rendererZoom: self.lastRendererZoom,
                    tiers: tiers
                )
                let isCurrentZoom = self.lastTargetZoom == 0 || keepZooms.contains(tile.z)
                self.processRawTile(
                    tile,
                    data: data,
                    urlKey: urlKey,
                    cacheKey: cacheKey,
                    state: state,
                    sunVector: sunVector,
                    generation: activeGen,
                    queuePriority: isCurrentZoom ? .normal : .veryLow
                )
            }
        }
        task.priority = priority
        inFlightTasks[cacheKey] = (task: task, zoom: tile.z)
        task.resume()
    }

    private func processRawTile(
        _ tile: SlippyTileCoord,
        data: Data,
        urlKey: String,
        cacheKey: String,
        state: ActiveState,
        sunVector: (dx: Double, dy: Double),
        generation activeGen: Int,
        queuePriority: Operation.QueuePriority = .normal
    ) {
        if processingKeys.contains(cacheKey) { return }
        processingKeys.insert(cacheKey)

        let overviewZ = min(Self.overviewZoom, state.mode.maximumZoom)
        let isOverview = tile.z <= overviewZ
        let op = BlockOperation()
        op.queuePriority = queuePriority
        op.addExecutionBlock { [weak self, weak op] in
            autoreleasepool {
                guard let self, let op, !op.isCancelled else {
                    DispatchQueue.main.async {
                        guard let self, let op, self.generation == activeGen else { return }
                        if self.inFlightOps[cacheKey]?.op === op {
                            self.inFlightOps.removeValue(forKey: cacheKey)
                            self.processingKeys.remove(cacheKey)
                        }
                    }
                    return
                }
                let rawCG: CGImage?
                if let cached = self.rawImageCache.object(forKey: urlKey as NSString) {
                    rawCG = cached
                } else if let decoded = SlippyTileDiskCache.decodeImage(data) {
                    self.rawImageCache.setObject(decoded, forKey: urlKey as NSString, cost: max(1, decoded.bytesPerRow * decoded.height))
                    rawCG = decoded
                } else {
                    rawCG = nil
                }

                guard let centerImage = rawCG, !op.isCancelled else {
                    DispatchQueue.main.async {
                        guard self.generation == activeGen else { return }
                        if self.inFlightOps[cacheKey]?.op === op {
                            self.inFlightOps.removeValue(forKey: cacheKey)
                            self.processingKeys.remove(cacheKey)
                            if rawCG == nil {
                                _ = self.failureBackoff.recordFailure(forKey: cacheKey)
                            }
                        }
                    }
                    return
                }

                let apron = Self.tileApronPixels
                let size = Self.tilePixels
                let paddedSize = size + apron * 2
                var hasAllCardinalNeighbors = true

                let paddedImage: CGImage?
                if let ctx = CGContext(
                    data: nil,
                    width: paddedSize,
                    height: paddedSize,
                    bitsPerComponent: 8,
                    bytesPerRow: paddedSize * 4,
                    space: Self.colorSpace,
                    bitmapInfo: Self.bitmapInfo
                ) {
                    ctx.interpolationQuality = .none
                    let centerRect = CGRect(x: apron, y: apron, width: size, height: size)
                    ctx.draw(centerImage, in: centerRect)

                    // Fill apron from cached raw neighbors; replicate edge strips when missing to avoid dark seams.
                    let n = tile.gridCount
                    let neighborOffsets: [(dx: Int, dy: Int, cardinal: Bool)] = [
                        (-1, 0, true), (1, 0, true), (0, -1, true), (0, 1, true),
                        (-1, -1, false), (1, -1, false), (-1, 1, false), (1, 1, false)
                    ]
                    var drawnCardinals = Set<String>()
                    for item in neighborOffsets {
                        let ny = tile.y + item.dy
                        let nx = (((tile.x + item.dx) % n) + n) % n
                        let neighbor = SlippyTileCoord(z: tile.z, x: nx, y: ny)
                        if ny >= 0 && ny < n,
                           let nURL = self.rawTileURL(state: state, tile: neighbor),
                           let nImg = self.rawImageCache.object(forKey: nURL.absoluteString as NSString) {
                            // CGContext origin is bottom-left: dy = -1 (north) goes above (+size).
                            let drawX = apron + item.dx * size
                            let drawY = apron - item.dy * size
                            ctx.draw(nImg, in: CGRect(x: drawX, y: drawY, width: size, height: size))
                            if item.cardinal {
                                drawnCardinals.insert("\(item.dx),\(item.dy)")
                            }
                        } else if item.cardinal {
                            hasAllCardinalNeighbors = false
                        }
                    }

                    Self.fillMissingCardinalAprons(
                        ctx: ctx,
                        centerImage: centerImage,
                        size: size,
                        apron: apron,
                        drawnCardinals: drawnCardinals
                    )
                    paddedImage = ctx.makeImage()
                } else {
                    paddedImage = nil
                    hasAllCardinalNeighbors = false
                }

                guard !op.isCancelled else {
                    DispatchQueue.main.async {
                        guard self.generation == activeGen else { return }
                        if self.inFlightOps[cacheKey]?.op === op {
                            self.inFlightOps.removeValue(forKey: cacheKey)
                            self.processingKeys.remove(cacheKey)
                        }
                    }
                    return
                }

                let baseRect = tileMapRect(for: tile)
                let tileWorld = baseRect.size.width
                let margin = (Double(apron) / Double(size)) * tileWorld
                let paddedWorldRect = MKMapRect(
                    x: baseRect.origin.x - margin,
                    y: baseRect.origin.y - margin,
                    width: tileWorld + margin * 2.0,
                    height: baseRect.size.height + margin * 2.0
                )

                let processed: CGImage
                if let paddedImage,
                   let out = CloudTileProcessor.processImageScaled(
                       paddedImage,
                       mode: state.mode,
                       sunVector: sunVector,
                       worldRect: paddedWorldRect,
                       scaleFactor: Self.cloudScaleFactor,
                       cropInsetSourcePixels: apron
                   ) {
                    processed = out
                } else if let out = CloudTileProcessor.processImageScaled(
                    centerImage,
                    mode: state.mode,
                    sunVector: sunVector,
                    worldRect: baseRect,
                    scaleFactor: Self.cloudScaleFactor,
                    cropInsetSourcePixels: 0
                ) {
                    processed = out
                } else {
                    processed = centerImage
                }

                if hasAllCardinalNeighbors {
                    self.diskCache.store(image: processed, forKey: cacheKey, stamp: state.stamp, pinAsOverview: isOverview)
                } else {
                    self.diskCache.storeMemoryOnly(image: processed, forKey: cacheKey, stamp: state.stamp, pinAsOverview: isOverview)
                }

                DispatchQueue.main.async {
                    guard self.generation == activeGen else { return }
                    if self.inFlightOps[cacheKey]?.op === op {
                        self.inFlightOps.removeValue(forKey: cacheKey)
                        self.processingKeys.remove(cacheKey)
                    }
                    self.failureBackoff.clear(forKey: cacheKey)
                    if hasAllCardinalNeighbors {
                        self.finalizedKeys.insert(cacheKey)
                        self.provisionalKeys.remove(cacheKey)
                    } else {
                        self.provisionalKeys.insert(cacheKey)
                    }
                    self.invalidateTile(tile)
                    if !self.isActivelyDragging {
                        self.reprocessProvisionalNeighbors(around: tile, state: state, sunVector: sunVector, generation: activeGen)
                    }
                }
            }
        }
        inFlightOps[cacheKey] = (op: op, zoom: tile.z)
        processQueue.addOperation(op)
    }

    private func reprocessProvisionalNeighbors(
        around tile: SlippyTileCoord,
        state: ActiveState,
        sunVector: (dx: Double, dy: Double),
        generation activeGen: Int
    ) {
        guard tile.z == lastTargetZoom else { return }
        let n = tile.gridCount
        for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
            let ny = tile.y + dy
            guard ny >= 0 && ny < n else { continue }
            let nx = (((tile.x + dx) % n) + n) % n
            let neighbor = SlippyTileCoord(z: tile.z, x: nx, y: ny)
            guard lastVisibleSet.contains(neighbor) else { continue }
            let nKey = tileCacheKey(state: state, tile: neighbor)
            guard provisionalKeys.contains(nKey),
                  !finalizedKeys.contains(nKey),
                  !processingKeys.contains(nKey),
                  let nURL = rawTileURL(state: state, tile: neighbor),
                  let rawData = rawTileCache.object(forKey: nURL.absoluteString as NSString) else { continue }
            processRawTile(neighbor, data: rawData as Data, urlKey: nURL.absoluteString, cacheKey: nKey, state: state, sunVector: sunVector, generation: activeGen)
        }
    }

    private static func fillMissingCardinalAprons(
        ctx: CGContext,
        centerImage: CGImage,
        size: Int,
        apron: Int,
        drawnCardinals: Set<String>
    ) {
        let imgW = centerImage.width
        let imgH = centerImage.height
        guard imgW >= 2, imgH >= 2 else { return }
        if !drawnCardinals.contains("-1,0"),
           let strip = centerImage.cropping(to: CGRect(x: 0, y: 0, width: 1, height: imgH)) {
            ctx.draw(strip, in: CGRect(x: 0, y: apron, width: apron, height: size))
        }
        if !drawnCardinals.contains("1,0"),
           let strip = centerImage.cropping(to: CGRect(x: imgW - 1, y: 0, width: 1, height: imgH)) {
            ctx.draw(strip, in: CGRect(x: apron + size, y: apron, width: apron, height: size))
        }
        if !drawnCardinals.contains("0,-1"),
           let strip = centerImage.cropping(to: CGRect(x: 0, y: 0, width: imgW, height: 1)) {
            ctx.draw(strip, in: CGRect(x: apron, y: apron + size, width: size, height: apron))
        }
        if !drawnCardinals.contains("0,1"),
           let strip = centerImage.cropping(to: CGRect(x: 0, y: imgH - 1, width: imgW, height: 1)) {
            ctx.draw(strip, in: CGRect(x: apron, y: 0, width: size, height: apron))
        }
    }

    private func invalidateTile(_ tile: SlippyTileCoord) {
        guard let map = mapView,
              let renderer = map.renderer(for: overlay) as? TiledCloudRenderer else { return }
        renderer.setNeedsDisplay(expandedTileMapRect(for: tile))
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

/// Loads NOAA MRMS radar as 2-tier EPSG:3857 512x512 slippy tiles (`TILED=true`, z=4 overview & z=6 native detail)
/// backed by a shared memory + persistent disk cache, immediate child-first/ancestor fallbacks,
/// z=4 mosaic overview warm-up, a 1-tile prefetch ring, and adjacent loop stamp prefetching.
final class NOAARadarLayer {
    let overlay = TiledRadarOverlay()
    var onSettled: ((String) -> Void)?
    weak var satelliteOverlayProvider: SatelliteTileLayer?

    static let minTileZoom = 2
    static let maxTileZoom = 6
    static let tilePixels = 512
    static let overviewZoom = 4
    static let detailZoom = 6
    static let zoomTiers = [overviewZoom, detailZoom]
    private static let maxAdjacentPrefetchTiles = 12

    private let diskCache: SlippyTileDiskCache
    private let session: URLSession
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.jaccuweather.noaa-decode"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 4
        return q
    }()

    private struct RenderState {
        let active: Bool
        let mosaic: NOAAMosaic?
        let product: NOAARadarProduct
        let stamp: String
        let previousStamp: String
        let targetZoom: Int
        let rendererZoom: Int
    }

    private let stateLock = NSLock()
    private var threadSafeState = RenderState(
        active: false,
        mosaic: nil,
        product: .baseReflectivity,
        stamp: "",
        previousStamp: "",
        targetZoom: 0,
        rendererZoom: 0
    )
    private let demandLock = NSLock()
    private var pendingDemandTiles: Set<SlippyTileCoord> = []
    private var demandFlushScheduled = false

    private var mosaic: NOAAMosaic?
    private var product: NOAARadarProduct = .baseReflectivity
    private var stamp = ""
    private var previousStamp = ""
    private var allStamps: [String] = []
    private var token = ""
    private var active = false
    private var generation = 0
    private var inFlightTasks: [String: (task: URLSessionDataTask, zoom: Int)] = [:]
    private var loadingDiskZooms: [String: Int] = [:]
    private var failureBackoff = TileFailureBackoff()
    private var warmedOverviewKeys: Set<String> = []
    private var lastVisibleTiles: [SlippyTileCoord] = []
    private var lastTargetZoom = 0
    private var lastRendererZoom = 0
    private var settledToken = ""
    private var memoryWarningObserver: NSObjectProtocol?
    private weak var mapView: MKMapView?
    private var opacity: Double = 0.85

    var isActiveForRendering: Bool {
        stateLock.lock()
        let ok = threadSafeState.active && threadSafeState.mosaic != nil && !threadSafeState.stamp.isEmpty
        stateLock.unlock()
        return ok
    }

    init(diskCache: SlippyTileDiskCache = .shared) {
        self.diskCache = diskCache

        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 12
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 160 * 1024 * 1024
        )
        configuration.timeoutIntervalForRequest = 18
        session = URLSession(configuration: configuration)

        overlay.radarLayer = self

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.warmedOverviewKeys.removeAll()
                guard self.active, let map = self.mapView else { return }
                self.scheduleVisibleTiles(on: map, includePrefetch: false)
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        decodeQueue.cancelAllOperations()
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
    }

    fileprivate func cachedTileImageForDrawing(for tile: SlippyTileCoord) -> CGImage? {
        stateLock.lock()
        let state = threadSafeState
        stateLock.unlock()
        guard state.active, let mosaic = state.mosaic, !state.stamp.isEmpty else { return nil }
        let key = tileCacheKey(mosaicID: mosaic.id, product: state.product, stamp: state.stamp, tile: tile)
        return diskCache.memoryImageForDrawing(forKey: key)
    }

    fileprivate func hasFreshTileImage(for tile: SlippyTileCoord) -> Bool {
        stateLock.lock()
        let state = threadSafeState
        stateLock.unlock()
        guard state.active, let mosaic = state.mosaic, !state.stamp.isEmpty else { return false }
        let key = tileCacheKey(mosaicID: mosaic.id, product: state.product, stamp: state.stamp, tile: tile)
        return diskCache.hasFreshMemoryImage(forKey: key, stamp: state.stamp)
    }

    fileprivate func cachedPreviousStampTileImageForDrawing(for tile: SlippyTileCoord) -> CGImage? {
        stateLock.lock()
        let state = threadSafeState
        stateLock.unlock()
        guard state.active,
              let mosaic = state.mosaic,
              !state.previousStamp.isEmpty,
              state.previousStamp != state.stamp else { return nil }
        let key = tileCacheKey(mosaicID: mosaic.id, product: state.product, stamp: state.previousStamp, tile: tile)
        return diskCache.memoryImageForDrawing(forKey: key)
    }

    fileprivate func requestTilesFromRenderer(_ tiles: [SlippyTileCoord]) {
        guard !tiles.isEmpty else { return }
        demandLock.lock()
        pendingDemandTiles.formUnion(tiles)
        let shouldSchedule = !demandFlushScheduled
        if shouldSchedule {
            demandFlushScheduled = true
        }
        demandLock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.demandLock.lock()
            let batch = Array(self.pendingDemandTiles)
            self.pendingDemandTiles.removeAll()
            self.demandFlushScheduled = false
            self.demandLock.unlock()
            self.fulfillRendererDemand(batch)
        }
    }

    private func fulfillRendererDemand(_ tiles: [SlippyTileCoord]) {
        guard active, let mosaic, !stamp.isEmpty, !tiles.isEmpty else { return }
        let ordered: [SlippyTileCoord]
        if let visible = mapView?.visibleMapRect, !visible.isNull, visible.size.width > 1, visible.size.height > 1 {
            ordered = SlippyTileCoord.orderedTiles(
                visible: tiles,
                all: tiles,
                centerMapX: visible.midX,
                centerMapY: visible.midY,
                worldWidth: MKMapSize.world.width
            )
        } else {
            ordered = tiles
        }
        let capped = Array(ordered.prefix(64))
        if let maxZ = capped.map(\.z).max() {
            lastRendererZoom = maxZ
            updateThreadSafeState()
        }
        for tile in capped {
            requestTile(tile, mosaic: mosaic, product: product, targetStamp: stamp, priority: URLSessionTask.highPriority, isActiveStamp: true)
        }
    }

    fileprivate func tileIntersectsActiveMosaic(_ tile: SlippyTileCoord) -> Bool {
        stateLock.lock()
        let mosaic = threadSafeState.mosaic
        stateLock.unlock()
        guard let mosaic else { return false }
        let bounds = RadarBounds(minLat: mosaic.south, maxLat: mosaic.north, minLon: mosaic.west, maxLon: mosaic.east)
        return SlippyTileCoord.intersects(tile: tile, bounds: bounds)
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
        let stampChanged = self.stamp != stamp
        let frameChanged = !active || productOrMosaicChanged || stampChanged

        if productOrMosaicChanged {
            previousStamp = ""
        } else if stampChanged && !self.stamp.isEmpty {
            previousStamp = self.stamp
        }

        active = true
        self.mosaic = mosaic
        self.product = product
        self.stamp = stamp
        self.allStamps = allStamps
        self.token = token
        self.opacity = opacity
        mapView = map
        updateThreadSafeState()
        ensureAttached(on: map)
        applyOpacity(opacity, on: map)

        if productOrMosaicChanged {
            cancelAllWork()
            failureBackoff.removeAll()
            lastRendererZoom = 0
            updateThreadSafeState()
        }
        if frameChanged {
            settledToken = ""
            if let renderer = map.renderer(for: overlay) as? TiledRadarRenderer {
                renderer.setNeedsDisplay()
            }
            scheduleVisibleTiles(on: map, includePrefetch: true)
        } else if stampsChanged {
            prefetchAdjacentStamps(mosaic: mosaic, product: product, visibleTiles: lastVisibleTiles)
        }
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        guard let renderer = map.renderer(for: overlay) as? TiledRadarRenderer else { return }
        let target = CGFloat(opacity)
        if TileRendererOpacityGuard.shouldUpdate(current: Double(renderer.alpha), target: opacity) {
            renderer.alpha = target
            renderer.setNeedsDisplay()
        }
    }

    func deactivate(on map: MKMapView?) {
        active = false
        previousStamp = ""
        lastTargetZoom = 0
        lastRendererZoom = 0
        updateThreadSafeState()
        cancelAllWork()
        lastVisibleTiles.removeAll()
        settledToken = ""
        if let map, map.overlays.contains(where: { ($0 as AnyObject) === overlay }) {
            map.removeOverlay(overlay)
        }
    }

    func visibleRegionDidChange() {
        guard active, let map = mapView else { return }
        scheduleVisibleTiles(on: map, includePrefetch: false)
    }

    func regionDidChange() {
        guard active, let map = mapView else { return }
        scheduleVisibleTiles(on: map, includePrefetch: true)
    }

    private func updateThreadSafeState() {
        stateLock.lock()
        threadSafeState = RenderState(
            active: active,
            mosaic: mosaic,
            product: product,
            stamp: stamp,
            previousStamp: previousStamp,
            targetZoom: lastTargetZoom,
            rendererZoom: lastRendererZoom
        )
        stateLock.unlock()
    }

    private func ensureAttached(on map: MKMapView) {
        if map.overlays.contains(where: { ($0 as AnyObject) === overlay }) {
            return
        }
        if let sat = satelliteOverlayProvider?.overlay,
           map.overlays.contains(where: { ($0 as AnyObject) === sat }) {
            map.insertOverlay(overlay, above: sat)
        } else {
            map.addOverlay(overlay, level: .aboveRoads)
        }
    }

    private func cancelAllWork() {
        generation += 1
        for entry in inFlightTasks.values {
            entry.task.cancel()
        }
        inFlightTasks.removeAll()
        loadingDiskZooms.removeAll()
        decodeQueue.cancelAllOperations()
    }

    private func cancelStaleZoomWork(keepingZooms: Set<Int>) {
        let staleTaskKeys = inFlightTasks.compactMap { keepingZooms.contains($0.value.zoom) ? nil : $0.key }
        for key in staleTaskKeys {
            inFlightTasks[key]?.task.cancel()
            inFlightTasks.removeValue(forKey: key)
        }
        let staleDiskKeys = loadingDiskZooms.compactMap { keepingZooms.contains($0.value) ? nil : $0.key }
        for key in staleDiskKeys {
            loadingDiskZooms.removeValue(forKey: key)
        }
    }

    private func tileCacheKey(mosaicID: String, product: NOAARadarProduct, stamp: String, tile: SlippyTileCoord) -> String {
        "noaa512|\(mosaicID)|\(product.rawValue)|\(stamp)|\(tile.z)|\(tile.wrappedX)|\(tile.y)"
    }

    private func scheduleVisibleTiles(on map: MKMapView, includePrefetch: Bool) {
        guard active,
              let mosaic,
              !stamp.isEmpty,
              mosaic.layerID(for: product) != nil,
              mosaic.endpoint(for: product) != nil,
              map.bounds.width > 10,
              map.bounds.height > 10 else { return }

        let rawVisible = map.visibleMapRect
        guard !rawVisible.isNull, rawVisible.size.width > 1, rawVisible.size.height > 1 else { return }
        let visible = rawVisible.intersection(.world)
        guard !visible.isNull, visible.size.width > 1, visible.size.height > 1 else { return }

        let mosaicBounds = RadarBounds(minLat: mosaic.south, maxLat: mosaic.north, minLon: mosaic.west, maxLon: mosaic.east)
        let rawTargetZ = SlippyTileCoord.idealZoom(
            visibleWorldWidth: visible.size.width,
            worldWidth: MKMapSize.world.width,
            viewWidthPoints: Double(map.bounds.width),
            tilePixels: Double(Self.tilePixels),
            minZoom: Self.minTileZoom,
            maxZoom: Self.detailZoom,
            bias: -0.25
        )
        let targetZ = SlippyTileCoord.clampedTierZoom(
            minX: visible.minX,
            minY: visible.minY,
            maxX: visible.maxX,
            maxY: visible.maxY,
            worldWidth: MKMapSize.world.width,
            rawZoom: rawTargetZ,
            tiers: Self.zoomTiers,
            minZoom: Self.minTileZoom,
            maxTiles: 64
        )
        let keepZooms = SlippyTileCoord.keepingZooms(
            targetZ: targetZ,
            minZoom: Self.minTileZoom,
            overviewZoom: Self.overviewZoom,
            rendererZoom: lastRendererZoom,
            tiers: Self.zoomTiers
        )
        if lastTargetZoom != 0 && lastTargetZoom != targetZ {
            cancelStaleZoomWork(keepingZooms: keepZooms)
        }
        lastTargetZoom = targetZ
        updateThreadSafeState()

        let visibleTiles = SlippyTileCoord.tileRange(
            minX: visible.minX,
            minY: visible.minY,
            maxX: visible.maxX,
            maxY: visible.maxY,
            worldWidth: MKMapSize.world.width,
            zoom: targetZ,
            ringPadding: 0
        ).filter { SlippyTileCoord.intersects(tile: $0, bounds: mosaicBounds) }

        let allTiles: [SlippyTileCoord]
        if includePrefetch {
            allTiles = SlippyTileCoord.tileRange(
                minX: visible.minX,
                minY: visible.minY,
                maxX: visible.maxX,
                maxY: visible.maxY,
                worldWidth: MKMapSize.world.width,
                zoom: targetZ,
                ringPadding: 1
            ).filter { SlippyTileCoord.intersects(tile: $0, bounds: mosaicBounds) }
        } else {
            allTiles = visibleTiles
        }

        let ordered = SlippyTileCoord.orderedTiles(
            visible: visibleTiles,
            all: allTiles,
            centerMapX: visible.midX,
            centerMapY: visible.midY,
            worldWidth: MKMapSize.world.width
        )
        let visibleSet = Set(visibleTiles)
        lastVisibleTiles = visibleTiles

        // Warm z=4 overview tiles covering the active mosaic once per (mosaic, product, stamp)
        let overviewKey = "\(mosaic.id)|\(product.rawValue)|\(stamp)"
        if !warmedOverviewKeys.contains(overviewKey) {
            warmedOverviewKeys.insert(overviewKey)
            let overviewTiles = SlippyTileCoord.overviewTiles(forBounds: mosaicBounds, zoom: Self.overviewZoom)
            for tile in overviewTiles {
                requestTile(tile, mosaic: mosaic, product: product, targetStamp: stamp, priority: URLSessionTask.defaultPriority, isActiveStamp: true)
            }
        }

        for tile in ordered {
            let priority = visibleSet.contains(tile) ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
            requestTile(tile, mosaic: mosaic, product: product, targetStamp: stamp, priority: priority, isActiveStamp: true)
        }

        checkSettled(mosaic: mosaic, product: product, visibleTiles: visibleTiles)
        if includePrefetch {
            prefetchAdjacentStamps(mosaic: mosaic, product: product, visibleTiles: visibleTiles)
        }
    }

    private func prefetchAdjacentStamps(mosaic: NOAAMosaic, product: NOAARadarProduct, visibleTiles: [SlippyTileCoord]) {
        guard active, allStamps.count > 1, !visibleTiles.isEmpty else { return }
        let cappedTiles = Array(visibleTiles.prefix(Self.maxAdjacentPrefetchTiles))
        let currentIndex = allStamps.firstIndex(of: stamp) ?? 0
        let count = allStamps.count
        var seen = Set<String>([stamp])

        for delta in [1, 2, -1] {
            let idx = ((currentIndex + delta) % count + count) % count
            let candidateStamp = allStamps[idx]
            guard seen.insert(candidateStamp).inserted else { continue }
            for tile in cappedTiles {
                requestTile(tile, mosaic: mosaic, product: product, targetStamp: candidateStamp, priority: URLSessionTask.lowPriority, isActiveStamp: false)
            }
        }
    }

    private func requestTile(
        _ tile: SlippyTileCoord,
        mosaic: NOAAMosaic,
        product: NOAARadarProduct,
        targetStamp: String,
        priority: Float,
        isActiveStamp: Bool
    ) {
        guard tile.isValidY,
              let layerID = mosaic.layerID(for: product),
              let endpoint = mosaic.endpoint(for: product) else { return }

        let key = tileCacheKey(mosaicID: mosaic.id, product: product, stamp: targetStamp, tile: tile)
        if diskCache.hasFreshMemoryImage(forKey: key, stamp: targetStamp) {
            return
        }
        if failureBackoff.isBackedOff(forKey: key) || loadingDiskZooms[key] != nil {
            return
        }
        if let existing = inFlightTasks[key]?.task {
            if priority > existing.priority {
                existing.priority = priority
            }
            return
        }

        guard let url = NOAAGetMap.tileURL(
            endpoint: endpoint,
            layer: layerID,
            tile: tile,
            time: targetStamp,
            tilePixels: Self.tilePixels
        ) else { return }

        let activeGen = generation
        let isOverview = tile.z <= Self.overviewZoom
        loadingDiskZooms[key] = tile.z
        diskCache.loadDiskImage(forKey: key, stamp: targetStamp, pinAsOverview: isOverview) { [weak self] diskImage in
            DispatchQueue.main.async {
                guard let self, self.generation == activeGen, self.active else { return }
                self.loadingDiskZooms.removeValue(forKey: key)
                if diskImage != nil {
                    self.failureBackoff.clear(forKey: key)
                    if isActiveStamp && targetStamp == self.stamp {
                        self.invalidateTile(tile)
                        self.checkSettled(mosaic: mosaic, product: product, visibleTiles: self.lastVisibleTiles)
                    }
                    return
                }
                let keepZooms = SlippyTileCoord.keepingZooms(
                    targetZ: self.lastTargetZoom,
                    minZoom: Self.minTileZoom,
                    overviewZoom: Self.overviewZoom,
                    rendererZoom: self.lastRendererZoom,
                    tiers: Self.zoomTiers
                )
                if self.lastTargetZoom != 0, !keepZooms.contains(tile.z) {
                    return
                }
                self.startNetworkTile(
                    tile: tile,
                    url: url,
                    key: key,
                    mosaic: mosaic,
                    product: product,
                    targetStamp: targetStamp,
                    priority: priority,
                    isActiveStamp: isActiveStamp,
                    generation: activeGen
                )
            }
        }
    }

    private func startNetworkTile(
        tile: SlippyTileCoord,
        url: URL,
        key: String,
        mosaic: NOAAMosaic,
        product: NOAARadarProduct,
        targetStamp: String,
        priority: Float,
        isActiveStamp: Bool,
        generation activeGen: Int
    ) {
        if inFlightTasks[key] != nil { return }
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/png", forHTTPHeaderField: "Accept")

        let dataTask = session.dataTask(with: request) { [weak self] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            if cancelled { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard error == nil, (200...299).contains(status), let data, Self.pngData(data) != nil else {
                DispatchQueue.main.async {
                    guard let self, self.generation == activeGen else { return }
                    self.inFlightTasks.removeValue(forKey: key)
                    _ = self.failureBackoff.recordFailure(forKey: key)
                    if isActiveStamp && targetStamp == self.stamp {
                        self.checkSettled(mosaic: mosaic, product: product, visibleTiles: self.lastVisibleTiles)
                    }
                }
                return
            }

            guard let self else { return }
            self.stateLock.lock()
            let currentZ = self.threadSafeState.targetZoom
            let rendererZ = self.threadSafeState.rendererZoom
            self.stateLock.unlock()
            let keepZooms = SlippyTileCoord.keepingZooms(
                targetZ: currentZ,
                minZoom: Self.minTileZoom,
                overviewZoom: Self.overviewZoom,
                rendererZoom: rendererZ,
                tiers: Self.zoomTiers
            )
            let isOnZoom = currentZ == 0 || keepZooms.contains(tile.z)
            let isOverview = tile.z <= Self.overviewZoom

            let op = BlockOperation()
            op.queuePriority = isOnZoom ? .normal : .veryLow
            op.addExecutionBlock { [weak self] in
                autoreleasepool {
                    guard let self else { return }
                    let decoded = Self.decodeCGImage(from: data)
                    if let decoded {
                        self.diskCache.store(
                            image: decoded,
                            pngData: data,
                            forKey: key,
                            stamp: targetStamp,
                            pinAsOverview: isOverview
                        )
                    }
                    DispatchQueue.main.async {
                        guard self.generation == activeGen else { return }
                        self.inFlightTasks.removeValue(forKey: key)
                        if decoded == nil {
                            _ = self.failureBackoff.recordFailure(forKey: key)
                        } else {
                            self.failureBackoff.clear(forKey: key)
                            if self.active && isActiveStamp && targetStamp == self.stamp {
                                self.invalidateTile(tile)
                            }
                        }
                        if self.active && isActiveStamp && targetStamp == self.stamp {
                            self.checkSettled(mosaic: mosaic, product: product, visibleTiles: self.lastVisibleTiles)
                        }
                    }
                }
            }
            self.decodeQueue.addOperation(op)
        }
        dataTask.priority = priority
        inFlightTasks[key] = (task: dataTask, zoom: tile.z)
        dataTask.resume()
    }

    private func checkSettled(mosaic: NOAAMosaic, product: NOAARadarProduct, visibleTiles: [SlippyTileCoord]) {
        guard !token.isEmpty, settledToken != token else { return }
        if visibleTiles.isEmpty {
            settledToken = token
            onSettled?(token)
            return
        }
        let allReady = visibleTiles.allSatisfy { tile in
            let key = tileCacheKey(mosaicID: mosaic.id, product: product, stamp: stamp, tile: tile)
            return diskCache.hasFreshMemoryImage(forKey: key, stamp: stamp) || failureBackoff.isBackedOff(forKey: key)
        }
        if allReady {
            settledToken = token
            onSettled?(token)
        }
    }

    private func invalidateTile(_ tile: SlippyTileCoord) {
        guard let map = mapView,
              let renderer = map.renderer(for: overlay) as? TiledRadarRenderer else { return }
        renderer.setNeedsDisplay(expandedTileMapRect(for: tile))
    }

    static func pngData(_ data: Data) -> Data? {
        guard data.count > 8 else { return nil }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(data.prefix(8)) == signature else { return nil }
        return data
    }

    static func decodeCGImage(from data: Data) -> CGImage? {
        guard let png = pngData(data) else { return nil }
        return SlippyTileDiskCache.decodeImage(png)
    }

    static func cgImage(from data: Data) -> CGImage? {
        decodeCGImage(from: data)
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
    private let spatialCache = SpatialGridCache<WindGridField>()
    private var activeTask: URLSessionDataTask?
    private var debounceWork: DispatchWorkItem?
    private var lastFetchKey = ""
    private var lastShownID = ""
    private var enabled = false
    private var active = false
    private var usesExternalForecastWind = false
    private var suppressStandaloneFetch = false

    init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 12 * 1024 * 1024,
            diskCapacity: 32 * 1024 * 1024
        )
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
        suppressStandaloneFetch: Bool = false,
        map: MKMapView,
        overlayView: WindStreamlineOverlayView
    ) {
        let becameActive = enabled && active && (!self.enabled || !self.active)
        self.enabled = enabled
        self.active = active
        self.suppressStandaloneFetch = suppressStandaloneFetch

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
            activeTask = nil
            overlayView.setGrid(externalWindField)
            return
        }

        let switchedFromExternal = usesExternalForecastWind
        usesExternalForecastWind = false

        if suppressStandaloneFetch {
            debounceWork?.cancel()
            activeTask?.cancel()
            activeTask = nil
            return
        }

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

    func visibleRegionDidChange(map: MKMapView, overlayView: WindStreamlineOverlayView) {
        guard enabled && active, !usesExternalForecastWind, !suppressStandaloneFetch else { return }
        if let viewport = viewportBounds(for: map),
           let cached = spatialCache.lookup(forViewport: viewport) {
            if lastShownID != cached.id {
                lastShownID = cached.id
                overlayView.setGrid(cached.value)
            }
            return
        }
        if let viewport = viewportBounds(for: map),
           let fallback = spatialCache.lookupFallback(forViewport: viewport),
           lastShownID != fallback.id {
            lastShownID = fallback.id
            overlayView.setGrid(fallback.value)
        }
        fetchNow(map: map, overlayView: overlayView)
    }

    func regionDidChange(map: MKMapView, overlayView: WindStreamlineOverlayView) {
        guard enabled && active else { return }
        overlayView.setInteracting(false)
        guard !usesExternalForecastWind, !suppressStandaloneFetch else { return }
        debounceWork?.cancel()
        if let viewport = viewportBounds(for: map),
           let cached = spatialCache.lookup(forViewport: viewport) {
            if lastShownID != cached.id {
                lastShownID = cached.id
                overlayView.setGrid(cached.value)
            }
            return
        }
        if let viewport = viewportBounds(for: map),
           let fallback = spatialCache.lookupFallback(forViewport: viewport),
           lastShownID != fallback.id {
            lastShownID = fallback.id
            overlayView.setGrid(fallback.value)
        }
        if lastFetchKey.isEmpty {
            fetchNow(map: map, overlayView: overlayView)
            return
        }
        let work = DispatchWorkItem { [weak self, weak map, weak overlayView] in
            guard let self, let map, let overlayView else { return }
            self.fetchNow(map: map, overlayView: overlayView)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func viewportBounds(for map: MKMapView) -> RadarBounds? {
        guard map.bounds.width > 2, map.bounds.height > 2 else { return nil }
        let region = map.region
        return WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: 0
        )
    }

    private func fetchNow(map: MKMapView, overlayView: WindStreamlineOverlayView) {
        guard enabled && active,
              !usesExternalForecastWind,
              !suppressStandaloneFetch,
              map.bounds.width > 2,
              map.bounds.height > 2 else { return }

        if let viewport = viewportBounds(for: map),
           let cached = spatialCache.lookup(forViewport: viewport) {
            overlayView.setGrid(cached.value)
            return
        }

        let region = map.region
        let bounds = WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: SpatialGridCache<WindGridField>.defaultOverscanPadding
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
        request.cachePolicy = .returnCacheDataElseLoad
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
                guard let self else { return }
                let entry = self.spatialCache.store(bounds: bounds, value: field)
                guard self.enabled, self.active, !self.usesExternalForecastWind else { return }
                self.lastFetchKey = key
                self.lastShownID = entry.id
                overlayView?.setGrid(field)
            }
        }
        activeTask = task
        task.resume()
    }
}

final class WeatherHeatmapOverlay: NSObject, MKOverlay {
    private let stateLock = NSLock()
    private var storedCoordinate = CLLocationCoordinate2D(latitude: 39, longitude: -98)
    private var storedBoundingMapRect: MKMapRect = .null
    private var storedImage: CGImage?

    var coordinate: CLLocationCoordinate2D {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storedCoordinate
        }
        set {
            stateLock.lock()
            storedCoordinate = newValue
            stateLock.unlock()
        }
    }

    var boundingMapRect: MKMapRect {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storedBoundingMapRect
        }
        set {
            stateLock.lock()
            storedBoundingMapRect = newValue
            stateLock.unlock()
        }
    }

    var image: CGImage? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return storedImage
        }
        set {
            stateLock.lock()
            storedImage = newValue
            stateLock.unlock()
        }
    }

    func snapshot() -> (image: CGImage?, boundingMapRect: MKMapRect) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (storedImage, storedBoundingMapRect)
    }

    func update(image: CGImage?, boundingMapRect: MKMapRect, coordinate: CLLocationCoordinate2D) {
        stateLock.lock()
        storedImage = image
        storedBoundingMapRect = boundingMapRect
        storedCoordinate = coordinate
        stateLock.unlock()
    }
}

final class WeatherHeatmapRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? WeatherHeatmapOverlay else { return }
        let snap = overlay.snapshot()
        guard let image = snap.image,
              !snap.boundingMapRect.isNull,
              snap.boundingMapRect.intersects(mapRect) else { return }
        _ = zoomScale
        let rect = self.rect(for: snap.boundingMapRect)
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
        height: Int = defaultSize,
        axes: WeatherHeatmapPixelBuffer.GridAxes? = nil
    ) -> CGImage? {
        guard let data = WeatherHeatmapPixelBuffer.renderRGBA(
            grid: grid,
            layer: layer,
            hourIndex: hourIndex,
            width: width,
            height: height,
            axes: axes
        ) else {
            return nil
        }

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
    private let spatialCache = SpatialGridCache<WeatherForecastGrid>()
    private let coarseSpatialCache = SpatialGridCache<WeatherForecastGrid>(
        maxEntries: 6,
        ttl: SpatialGridCache<WeatherForecastGrid>.defaultCoarseTTL,
        maxZoomRatio: SpatialGridCache<WeatherForecastGrid>.defaultFallbackMaxZoomRatio
    )
    private let heatmapCache: NSCache<NSString, CGImage>

    private var activeTask: URLSessionDataTask?
    private var coarseTask: URLSessionDataTask?
    private var inFlightKey = ""
    private var inFlightBounds: RadarBounds?
    private var inFlightCoarseKey = ""
    private var debounceWork: DispatchWorkItem?
    private var lastFetchKey = ""
    private var lastRenderedKey = ""
    private var currentGrid: WeatherForecastGrid?
    private var currentGridID = ""
    private var currentGridFetchedAt: Date?
    private var isShowingCoarseFallback = false
    private var needsGrid = false
    private var active = false
    private var layer: WeatherMapLayer = .none
    private var hourIndex = 0
    private var opacity: Double = 0.50
    private var renderGeneration = 0
    private var memoryWarningObserver: NSObjectProtocol?

    private static let fastFirstLoadRows = 5
    private static let fastFirstLoadCols = 5
    private static let fastFirstLoadPadding = 0.55
    private static let coarseGridRows = 5
    private static let coarseGridCols = 5

    init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 24 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024
        )
        config.timeoutIntervalForRequest = 45
        session = URLSession(configuration: config)

        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 16 * 1024 * 1024
        heatmapCache = cache

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.heatmapCache.removeAllObjects()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        debounceWork?.cancel()
        activeTask?.cancel()
        coarseTask?.cancel()
    }

    var grid: WeatherForecastGrid? { currentGrid }
    var isFetching: Bool { activeTask != nil }

    func sync(
        needsGrid: Bool,
        active: Bool,
        layer: WeatherMapLayer,
        hourIndex: Int,
        opacity: Double,
        map: MKMapView
    ) {
        let becameActive = active && !self.active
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

        guard active else {
            debounceWork?.cancel()
            debounceWork = nil
            activeTask?.cancel()
            activeTask = nil
            coarseTask?.cancel()
            coarseTask = nil
            inFlightKey = ""
            inFlightBounds = nil
            inFlightCoarseKey = ""
            removeHeatmap(from: map)
            return
        }

        if !needsGrid || layer == .none {
            removeHeatmap(from: map)
        } else if layerChanged || hourChanged || lastRenderedKey.isEmpty {
            renderHeatmapIfReady(on: map)
        }

        if becameActive || becameNeeded || currentGrid == nil || !isCurrentGridCoveringViewport(map: map) {
            fetchNow(map: map)
        }
    }

    func fetchForInspector(around coordinate: GeoCoordinate, map: MKMapView) {
        let span = max(1.2, map.region.span.latitudeDelta)
        let lonSpan = max(1.2, map.region.span.longitudeDelta)
        let viewport = WindGridField.viewportGridBounds(
            centerLat: coordinate.latitude,
            centerLon: coordinate.longitude,
            latDelta: span,
            lonDelta: lonSpan,
            paddingFraction: 0
        )
        if let cached = spatialCache.lookup(forViewport: viewport) {
            applyCachedEntry(cached, map: map)
            return
        }
        guard activeTask == nil else { return }
        let bounds = WindGridField.viewportGridBounds(
            centerLat: coordinate.latitude,
            centerLon: coordinate.longitude,
            latDelta: span,
            lonDelta: lonSpan,
            paddingFraction: SpatialGridCache<WeatherForecastGrid>.defaultOverscanPadding
        )
        startFetch(bounds: bounds, key: boundsKey(bounds), map: map)
    }

    func visibleRegionDidChange(map: MKMapView) {
        guard active else { return }
        if let viewport = viewportBounds(for: map) {
            if let cached = spatialCache.lookup(forViewport: viewport) {
                applyCachedEntry(cached, map: map, isCoarse: false)
                return
            }
            if !isCurrentGridCoveringViewport(map: map) {
                applyFallbackIfAvailable(for: viewport, map: map)
            }
            if let inFlightBounds, inFlightBounds.containsBounds(viewport) {
                return
            }
        }
        if activeTask != nil { return }
        fetchNow(map: map)
    }

    func regionDidChange(map: MKMapView) {
        guard active else { return }
        debounceWork?.cancel()
        if let viewport = viewportBounds(for: map) {
            if let cached = spatialCache.lookup(forViewport: viewport) {
                applyCachedEntry(cached, map: map, isCoarse: false)
                return
            }
            if !isCurrentGridCoveringViewport(map: map) {
                applyFallbackIfAvailable(for: viewport, map: map)
            }
        }
        if currentGrid == nil {
            fetchNow(map: map)
            return
        }
        let work = DispatchWorkItem { [weak self, weak map] in
            guard let self, let map else { return }
            self.fetchNow(map: map)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func applyOpacity(_ opacity: Double, on map: MKMapView) {
        self.opacity = opacity
        guard let renderer = map.renderer(for: heatmapOverlay) as? WeatherHeatmapRenderer else { return }
        let target = CGFloat(opacity)
        if TileRendererOpacityGuard.shouldUpdate(current: Double(renderer.alpha), target: opacity) {
            renderer.alpha = target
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

    private func viewportBounds(for map: MKMapView) -> RadarBounds? {
        guard map.bounds.width > 2, map.bounds.height > 2 else { return nil }
        let region = map.region
        return WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: 0
        )
    }

    private func isCurrentGridCoveringViewport(map: MKMapView) -> Bool {
        guard !isShowingCoarseFallback,
              let currentGrid, let fetchedAt = currentGridFetchedAt,
              let viewport = viewportBounds(for: map) else { return false }
        return SpatialGridCache<WeatherForecastGrid>.canReuse(
            cachedBounds: currentGrid.bounds,
            fetchedAt: fetchedAt,
            forViewport: viewport
        )
    }

    private func applyFallbackIfAvailable(for viewport: RadarBounds, map: MKMapView) {
        if let fallback = coarseSpatialCache.lookupFallback(forViewport: viewport)
            ?? spatialCache.lookupFallback(forViewport: viewport) {
            applyCachedEntry(fallback, map: map, isCoarse: true)
        }
    }

    private func boundsKey(_ bounds: RadarBounds) -> String {
        String(
            format: "%.2f,%.2f,%.2f,%.2f",
            bounds.minLat,
            bounds.maxLat,
            bounds.minLon,
            bounds.maxLon
        )
    }

    private func applyCachedEntry(
        _ entry: SpatialGridCache<WeatherForecastGrid>.Entry,
        map: MKMapView,
        isCoarse: Bool = false
    ) {
        let changed = currentGridID != entry.id || currentGrid != entry.value
        currentGrid = entry.value
        currentGridID = entry.id
        currentGridFetchedAt = entry.fetchedAt
        isShowingCoarseFallback = isCoarse
        lastFetchKey = boundsKey(entry.bounds)
        if changed {
            onGridUpdated?(entry.value)
        }
        if needsGrid && active && layer != .none {
            renderHeatmapIfReady(on: map)
        }
    }

    private func fetchNow(map: MKMapView) {
        guard active, map.bounds.width > 2, map.bounds.height > 2 else { return }
        if let viewport = viewportBounds(for: map) {
            if let cached = spatialCache.lookup(forViewport: viewport) {
                applyCachedEntry(cached, map: map, isCoarse: false)
                return
            }
            if !isCurrentGridCoveringViewport(map: map) {
                applyFallbackIfAvailable(for: viewport, map: map)
            }
            if currentGrid != nil {
                ensureCoarseGrid(for: viewport, map: map)
            }
            if activeTask != nil, let inFlightBounds, inFlightBounds.containsBounds(viewport) {
                return
            }
        }

        let region = map.region
        let isColdStart = currentGrid == nil
        let padding = isColdStart
            ? Self.fastFirstLoadPadding
            : SpatialGridCache<WeatherForecastGrid>.defaultOverscanPadding
        let rows = isColdStart ? Self.fastFirstLoadRows : Self.coarseGridRows
        let cols = isColdStart ? Self.fastFirstLoadCols : Self.coarseGridCols
        let bounds = WindGridField.viewportGridBounds(
            centerLat: region.center.latitude,
            centerLon: region.center.longitude,
            latDelta: region.span.latitudeDelta,
            lonDelta: region.span.longitudeDelta,
            paddingFraction: padding
        )
        let key = boundsKey(bounds)
        if key == inFlightKey { return }
        startFetch(bounds: bounds, key: key, rows: rows, cols: cols, map: map)
    }

    private func ensureCoarseGrid(for viewport: RadarBounds, map: MKMapView) {
        if coarseSpatialCache.lookup(forViewport: viewport) != nil { return }
        let centerLat = (viewport.minLat + viewport.maxLat) * 0.5
        let centerLon = (viewport.minLon + viewport.maxLon) * 0.5
        let coarsePadding = SpatialGridCache<WeatherForecastGrid>.defaultCoarseOverscanMultiplier
        let coarseBounds = WindGridField.viewportGridBounds(
            centerLat: centerLat,
            centerLon: centerLon,
            latDelta: max(2.0, viewport.latSpan),
            lonDelta: max(2.0, viewport.lonSpan),
            paddingFraction: coarsePadding
        )
        let key = boundsKey(coarseBounds)
        if key == inFlightCoarseKey || coarseTask != nil { return }
        guard let url = WeatherForecastGrid.buildForecastGridURL(
            minLat: coarseBounds.minLat,
            maxLat: coarseBounds.maxLat,
            minLon: coarseBounds.minLon,
            maxLon: coarseBounds.maxLon,
            rows: Self.coarseGridRows,
            cols: Self.coarseGridCols
        ) else { return }

        inFlightCoarseKey = key
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { [weak self, weak map] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard !cancelled, error == nil, (200...299).contains(status), let data,
                  let parsed = try? WeatherForecastGrid.parseOpenMeteoForecastGrid(
                    data: data,
                    minLat: coarseBounds.minLat,
                    maxLat: coarseBounds.maxLat,
                    minLon: coarseBounds.minLon,
                    maxLon: coarseBounds.maxLon,
                    rows: Self.coarseGridRows,
                    cols: Self.coarseGridCols
                  ) else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.inFlightCoarseKey == key {
                        self.coarseTask = nil
                        self.inFlightCoarseKey = ""
                    }
                }
                return
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.coarseTask = nil
                self.inFlightCoarseKey = ""
                let entry = self.coarseSpatialCache.store(bounds: coarseBounds, value: parsed)
                if self.currentGrid == nil, let map {
                    self.applyCachedEntry(entry, map: map, isCoarse: true)
                }
            }
        }
        coarseTask = task
        task.resume()
    }

    private func startFetch(
        bounds: RadarBounds,
        key: String,
        rows: Int = WindGridField.defaultRows,
        cols: Int = WindGridField.defaultCols,
        map: MKMapView
    ) {
        guard let url = WeatherForecastGrid.buildForecastGridURL(
            minLat: bounds.minLat,
            maxLat: bounds.maxLat,
            minLon: bounds.minLon,
            maxLon: bounds.maxLon,
            rows: rows,
            cols: cols
        ) else { return }

        activeTask?.cancel()
        inFlightKey = key
        inFlightBounds = bounds
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue(Secrets.nwsUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { [weak self, weak map] data, response, error in
            let cancelled = (error as? URLError)?.code == .cancelled
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard !cancelled, error == nil, (200...299).contains(status), let data else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.inFlightKey == key {
                        self.activeTask = nil
                        self.inFlightKey = ""
                        self.inFlightBounds = nil
                    }
                }
                return
            }
            guard let parsed = try? WeatherForecastGrid.parseOpenMeteoForecastGrid(
                data: data,
                minLat: bounds.minLat,
                maxLat: bounds.maxLat,
                minLon: bounds.minLon,
                maxLon: bounds.maxLon,
                rows: rows,
                cols: cols
            ) else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.inFlightKey == key {
                        self.activeTask = nil
                        self.inFlightKey = ""
                        self.inFlightBounds = nil
                    }
                }
                return
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.activeTask = nil
                self.inFlightKey = ""
                self.inFlightBounds = nil
                let entry = self.spatialCache.store(bounds: bounds, value: parsed)
                self.lastFetchKey = key
                self.currentGrid = parsed
                self.currentGridID = entry.id
                self.currentGridFetchedAt = entry.fetchedAt
                self.isShowingCoarseFallback = false
                self.onGridUpdated?(parsed)
                if let map {
                    if self.needsGrid && self.active {
                        self.renderHeatmapIfReady(on: map)
                    }
                    if let viewport = self.viewportBounds(for: map) {
                        self.ensureCoarseGrid(for: viewport, map: map)
                    }
                }
            }
        }
        activeTask = task
        task.resume()
    }

    private func heatmapCacheKey(gridID: String, layer: WeatherMapLayer, hourIndex: Int) -> String {
        "\(gridID)|\(layer.rawValue)|\(hourIndex)"
    }

    private func renderHeatmapIfReady(on map: MKMapView) {
        guard needsGrid && active, layer != .none, let grid = currentGrid else {
            removeHeatmap(from: map)
            return
        }
        let gridID = currentGridID.isEmpty ? lastFetchKey : currentGridID
        let clampedHour = min(max(0, hourIndex), max(0, grid.hours.count - 1))
        let renderKey = heatmapCacheKey(gridID: gridID, layer: layer, hourIndex: clampedHour)
        if renderKey == lastRenderedKey { return }

        if let cached = heatmapCache.object(forKey: renderKey as NSString) {
            renderGeneration += 1
            lastRenderedKey = renderKey
            let rect = WeatherHeatmapRasterizer.mapRect(for: grid)
            applyHeatmap(image: cached, rect: rect, opacity: opacity, on: map)
            scheduleAdjacentPrerender(grid: grid, gridID: gridID, layer: layer, hourIndex: clampedHour)
            return
        }

        renderGeneration += 1
        let gen = renderGeneration
        let activeLayer = layer
        let activeOpacity = opacity

        renderQueue.async { [weak self, weak map] in
            guard let self else { return }
            let size = WeatherHeatmapRasterizer.defaultSize
            let axes = WeatherHeatmapPixelBuffer.GridAxes(grid: grid, width: size, height: size)
            guard let image = WeatherHeatmapRasterizer.renderImage(
                grid: grid,
                layer: activeLayer,
                hourIndex: clampedHour,
                width: size,
                height: size,
                axes: axes
            ) else { return }
            self.heatmapCache.setObject(image, forKey: renderKey as NSString, cost: size * size * 4)
            let rect = WeatherHeatmapRasterizer.mapRect(for: grid)

            DispatchQueue.main.async {
                guard gen == self.renderGeneration,
                      self.needsGrid && self.active, self.layer == activeLayer,
                      let map else { return }
                self.lastRenderedKey = renderKey
                self.applyHeatmap(image: image, rect: rect, opacity: activeOpacity, on: map)
            }

            self.prerenderAdjacentHours(
                grid: grid,
                gridID: gridID,
                layer: activeLayer,
                hourIndex: clampedHour,
                axes: axes
            )
        }
    }

    private func scheduleAdjacentPrerender(
        grid: WeatherForecastGrid,
        gridID: String,
        layer: WeatherMapLayer,
        hourIndex: Int
    ) {
        let candidates = [hourIndex + 1, hourIndex + 2].filter { grid.hours.indices.contains($0) }
        guard !candidates.isEmpty else { return }
        let missing = candidates.filter {
            heatmapCache.object(forKey: heatmapCacheKey(gridID: gridID, layer: layer, hourIndex: $0) as NSString) == nil
        }
        guard !missing.isEmpty else { return }
        renderQueue.async { [weak self] in
            guard let self else { return }
            let size = WeatherHeatmapRasterizer.defaultSize
            let axes = WeatherHeatmapPixelBuffer.GridAxes(grid: grid, width: size, height: size)
            self.prerenderAdjacentHours(
                grid: grid,
                gridID: gridID,
                layer: layer,
                hourIndex: hourIndex,
                axes: axes
            )
        }
    }

    private func prerenderAdjacentHours(
        grid: WeatherForecastGrid,
        gridID: String,
        layer: WeatherMapLayer,
        hourIndex: Int,
        axes: WeatherHeatmapPixelBuffer.GridAxes
    ) {
        let size = WeatherHeatmapRasterizer.defaultSize
        for offset in 1...2 {
            let targetHour = hourIndex + offset
            guard grid.hours.indices.contains(targetHour) else { continue }
            let key = heatmapCacheKey(gridID: gridID, layer: layer, hourIndex: targetHour)
            if heatmapCache.object(forKey: key as NSString) != nil { continue }
            if let image = WeatherHeatmapRasterizer.renderImage(
                grid: grid,
                layer: layer,
                hourIndex: targetHour,
                width: size,
                height: size,
                axes: axes
            ) {
                heatmapCache.setObject(image, forKey: key as NSString, cost: size * size * 4)
            }
        }
    }

    private func applyHeatmap(image: CGImage, rect: MKMapRect, opacity: Double, on map: MKMapView) {
        let previousSnap = heatmapOverlay.snapshot()
        let previous = previousSnap.boundingMapRect
        let sameRect = previous.size.width > 1
            && abs(previous.origin.x - rect.origin.x) < 0.5
            && abs(previous.origin.y - rect.origin.y) < 0.5
            && abs(previous.size.width - rect.size.width) < 0.5
            && abs(previous.size.height - rect.size.height) < 0.5
        let sameImage = previousSnap.image === image
        heatmapOverlay.update(
            image: image,
            boundingMapRect: rect,
            coordinate: MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        )

        let listed = map.overlays.contains { ($0 as AnyObject) === heatmapOverlay }
        if listed {
            if sameRect {
                if let renderer = map.renderer(for: heatmapOverlay) as? WeatherHeatmapRenderer {
                    let alphaChanged = TileRendererOpacityGuard.shouldUpdate(current: Double(renderer.alpha), target: opacity)
                    if alphaChanged {
                        renderer.alpha = CGFloat(opacity)
                    }
                    if alphaChanged || !sameImage {
                        renderer.setNeedsDisplay()
                    }
                }
                return
            }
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

// MARK: - Santa

final class SantaAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D

    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
}

final class SantaStopAnnotation: MKPointAnnotation {}

final class SantaTrailOverlay: MKMultiPolyline {}

final class SantaLegOverlay: MKMultiPolyline {}

/// Moves the sleigh on the map itself, so SwiftUI and the radar tiles are not redrawn as he flies.
final class SantaMapController {
    private var flight: SantaFlight?
    private var sleigh: SantaAnnotation?
    private var stopPin: SantaStopAnnotation?
    private var lines: [MKOverlay] = []
    private var drawnStopID: Int?
    private var lastFocusToken = 0
    private var timer: Timer?
    private weak var map: MKMapView?

    deinit { timer?.invalidate() }

    func sync(flight: SantaFlight?, active: Bool, focusToken: Int, on map: MKMapView) {
        self.map = map
        if self.flight != flight {
            self.flight = flight
            drawnStopID = nil
            if flight == nil { clear() }
        }
        guard flight != nil, active else {
            timer?.invalidate()
            timer = nil
            return
        }
        if timer == nil {
            // Default run loop mode pauses the sleigh while a finger is dragging the map.
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        }
        tick()
        if lastFocusToken != focusToken, sleigh != nil, map.bounds.width > 10 {
            lastFocusToken = focusToken
            focus(on: map)
        }
    }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        if let trail = overlay as? SantaTrailOverlay {
            let renderer = MKMultiPolylineRenderer(multiPolyline: trail)
            renderer.strokeColor = UIColor(red: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 0.75)
            renderer.lineWidth = 1.6
            renderer.lineJoin = .round
            return renderer
        }
        if let leg = overlay as? SantaLegOverlay {
            let renderer = MKMultiPolylineRenderer(multiPolyline: leg)
            renderer.strokeColor = .white
            renderer.lineWidth = 2.6
            renderer.lineDashPattern = [2, 6]
            renderer.lineCap = .round
            return renderer
        }
        return nil
    }

    func view(for annotation: MKAnnotation, on map: MKMapView) -> MKAnnotationView? {
        if annotation is SantaAnnotation {
            let view = map.dequeueReusableAnnotationView(withIdentifier: SantaAnnotationView.reuseID)
                ?? SantaAnnotationView(annotation: annotation, reuseIdentifier: SantaAnnotationView.reuseID)
            view.annotation = annotation
            (view as? SantaAnnotationView)?.face(east: true)
            return view
        }
        if annotation is SantaStopAnnotation {
            let view = map.dequeueReusableAnnotationView(withIdentifier: SantaStopAnnotationView.reuseID)
                ?? SantaStopAnnotationView(annotation: annotation, reuseIdentifier: SantaStopAnnotationView.reuseID)
            view.annotation = annotation
            (view as? SantaStopAnnotationView)?.configure()
            return view
        }
        return nil
    }

    private func clear() {
        guard let map else { return }
        map.removeAnnotations([sleigh, stopPin].compactMap { $0 as MKAnnotation? })
        map.removeOverlays(lines)
        sleigh = nil
        stopPin = nil
        lines = []
    }

    private func tick() {
        guard let flight, let map else { return }
        let now = SantaSeason.now
        if let position = flight.position(at: now) {
            let coordinate = Self.mapCoordinate(position)
            if let sleigh {
                let shift = coordinate.longitude - sleigh.coordinate.longitude
                if abs(shift) > 0.0005, abs(shift) < 180 {
                    (map.view(for: sleigh) as? SantaAnnotationView)?.face(east: shift > 0)
                }
                sleigh.coordinate = coordinate
            } else {
                let added = SantaAnnotation(coordinate: coordinate)
                sleigh = added
                map.addAnnotation(added)
            }
        }
        let stop = flight.nextStop(at: now)
        let stopID = stop?.id ?? -1
        guard drawnStopID != stopID else { return }
        drawnStopID = stopID
        drawRoute(flight, next: stop, now: now, on: map)
    }

    private func drawRoute(_ flight: SantaFlight, next: SantaStop?, now: Date, on map: MKMapView) {
        map.removeOverlays(lines)
        lines = [
            SantaTrailOverlay(Self.polylines(flight.visitedPath(at: now))),
            SantaLegOverlay(Self.polylines(flight.currentLeg(at: now)))
        ]
        map.addOverlays(lines, level: .aboveLabels)

        if let stopPin { map.removeAnnotation(stopPin) }
        stopPin = nil
        let flying = flight.phase(at: now) == .flying
        let pin = SantaStopAnnotation()
        pin.coordinate = Self.mapCoordinate((flying ? next?.coordinate : nil) ?? SantaFlight.northPole)
        pin.title = (flying ? next?.shortName : nil) ?? "North Pole"
        stopPin = pin
        map.addAnnotation(pin)
    }

    /// Fits the sleigh and the next stop between the top controls and the card. MapKit adds the safe area.
    private func focus(on map: MKMapView) {
        guard let sleigh else { return }
        let world = MKMapSize.world.width
        let center = MKMapPoint(sleigh.coordinate)
        var rect = MKMapRect(origin: center, size: MKMapSize())
        if let stopPin {
            var stop = MKMapPoint(stopPin.coordinate)
            if stop.x - center.x > world / 2 { stop.x -= world }
            if center.x - stop.x > world / 2 { stop.x += world }
            rect = rect.union(MKMapRect(origin: stop, size: MKMapSize()))
        }
        // The Arctic is mostly open water, so show more of it.
        let minimum = world * (sleigh.coordinate.latitude >= Self.topLatitude ? 0.08 : 0.025)
        rect = rect.insetBy(
            dx: min(0, (rect.width - minimum) / 2),
            dy: min(0, (rect.height - minimum) / 2)
        )
        map.setVisibleMapRect(
            rect,
            edgePadding: UIEdgeInsets(top: 110, left: 70, bottom: 320, right: 70),
            animated: true
        )
    }

    private static func polylines(_ path: [GeoCoordinate]) -> [MKPolyline] {
        SantaFlight.splitAtDateLine(path).map { piece in
            let coordinates = piece.map(mapCoordinate)
            return MKPolyline(coordinates: coordinates, count: coordinates.count)
        }
    }

    /// The flat map stops at 85 degrees. Drawing the North Pole at 80 leaves room for the sleigh.
    private static let topLatitude = 80.0

    private static func mapCoordinate(_ point: GeoCoordinate) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: min(topLatitude, point.latitude), longitude: point.longitude)
    }
}

final class SantaAnnotationView: MKAnnotationView {
    static let reuseID = "SantaAnnotationView"

    private static let sleighImage = UIGraphicsImageRenderer(size: SantaArt.sleighSize).image {
        SantaArt.drawSleigh(in: $0.cgContext)
    }

    private let art = UIView()
    private let bubble = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(origin: .zero, size: SantaArt.sleighSize)
        // The runners sit on his position, which keeps the stop label below them readable.
        centerOffset = CGPoint(x: 0, y: -SantaArt.sleighSize.height / 2)
        canShowCallout = false
        displayPriority = .required
        collisionMode = .none
        zPriority = .max
        isAccessibilityElement = true
        accessibilityLabel = "Santa's sleigh"

        art.frame = bounds
        art.isUserInteractionEnabled = false
        art.layer.shadowColor = UIColor.black.cgColor
        art.layer.shadowOpacity = 0.5
        art.layer.shadowRadius = 4
        art.layer.shadowOffset = CGSize(width: 0, height: 4)
        let image = UIImageView(image: Self.sleighImage)
        image.frame = bounds
        art.addSubview(image)
        let glow = CALayer()
        glow.frame = CGRect(x: SantaArt.nose.x - 5, y: SantaArt.nose.y - 5, width: 10, height: 10)
        glow.cornerRadius = 5
        glow.backgroundColor = UIColor(red: 1, green: 0.3, blue: 0.3, alpha: 0.55).cgColor
        art.layer.addSublayer(glow)
        addSubview(art)

        bubble.text = "Ho ho ho!"
        bubble.font = .systemFont(ofSize: 13, weight: .bold)
        bubble.textColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 1)
        bubble.backgroundColor = .white
        bubble.textAlignment = .center
        bubble.layer.cornerRadius = 13
        bubble.clipsToBounds = true
        bubble.frame = CGRect(x: (bounds.width - 86) / 2, y: -30, width: 86, height: 26)
        bubble.alpha = 0
        addSubview(bubble)

        self.glow = glow
    }

    private var glow: CALayer?

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Animations are dropped when the view leaves the window, so they start here each time.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let bob = CABasicAnimation(keyPath: "position.y")
        bob.byValue = -4
        bob.duration = 0.9
        bob.autoreverses = true
        bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        art.layer.add(bob, forKey: "bob")
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.15
        pulse.toValue = 1
        pulse.duration = 0.6
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        glow?.add(pulse, forKey: "pulse")
    }

    func face(east: Bool) {
        art.transform = east ? .identity : CGAffineTransform(scaleX: -1, y: 1)
    }

    func sayHoHoHo() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        bubble.alpha = 1
        UIView.animate(withDuration: 0.4, delay: 1.8, options: .allowUserInteraction) { self.bubble.alpha = 0 }
    }
}

final class SantaStopAnnotationView: MKAnnotationView {
    static let reuseID = "SantaStopAnnotationView"

    private let dot = UIView()
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        isUserInteractionEnabled = false
        displayPriority = .required
        collisionMode = .none
        dot.backgroundColor = UIColor(red: 229 / 255, green: 72 / 255, blue: 77 / 255, alpha: 1)
        dot.layer.cornerRadius = 7
        dot.layer.borderWidth = 2.5
        dot.layer.borderColor = UIColor.white.cgColor
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.backgroundColor = UIColor(red: 13 / 255, green: 33 / 255, blue: 55 / 255, alpha: 0.92)
        label.layer.cornerRadius = 11
        label.clipsToBounds = true
        addSubview(label)
        addSubview(dot)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        label.text = annotation?.title ?? nil
        accessibilityLabel = "Next stop, \(label.text ?? "")"
        let width = ceil(label.intrinsicContentSize.width) + 18
        bounds = CGRect(x: 0, y: 0, width: width, height: 14)
        dot.frame = CGRect(x: (width - 14) / 2, y: 0, width: 14, height: 14)
        label.frame = CGRect(x: 0, y: 19, width: width, height: 22)
    }
}

// MARK: - Artwork

/// Sleigh artwork, drawn facing right in a y-down space.
enum SantaArt {
    static let sleighSize = CGSize(width: 132, height: 56)
    /// Center of the lead reindeer's nose.
    static let nose = CGPoint(x: 126.5, y: 19)

    private static func color(_ hex: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    private static let red = color(0xE5484D)
    private static let darkRed = color(0xB4232C)
    private static let gold = color(0xFBBF24)
    private static let white = color(0xFFFFFF)
    private static let skin = color(0xFFD3B0)
    private static let fur = color(0xB9824F)
    private static let darkFur = color(0x8A5A33)
    private static let sack = color(0x2F8F5B)

    static func drawSleigh(in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Reins
        line(context, [(47, 30), (76, 25), (112, 25)], gold, 1.2)

        reindeer(context, x: 62, nose: darkFur)
        reindeer(context, x: 98, nose: red)

        // Gift sack
        fill(context, sack) { path in
            path.move(to: CGPoint(x: 9, y: 31))
            path.addCurve(to: CGPoint(x: 17, y: 9), control1: CGPoint(x: 2, y: 20), control2: CGPoint(x: 8, y: 11))
            path.addCurve(to: CGPoint(x: 28, y: 31), control1: CGPoint(x: 29, y: 9), control2: CGPoint(x: 31, y: 21))
        }
        line(context, [(13, 11), (22, 11)], gold, 2)

        // Santa
        fill(context, red) { $0.addEllipse(in: CGRect(x: 25, y: 18, width: 17, height: 19)) }
        line(context, [(37, 26), (46, 30)], red, 5)
        circle(context, 47, 30, 2.4, white)
        circle(context, 34.5, 13.5, 5.6, skin)
        fill(context, white) { path in
            path.move(to: CGPoint(x: 29, y: 14))
            path.addCurve(to: CGPoint(x: 41, y: 15), control1: CGPoint(x: 33, y: 17), control2: CGPoint(x: 37, y: 16))
            path.addCurve(to: CGPoint(x: 29, y: 14), control1: CGPoint(x: 41, y: 27), control2: CGPoint(x: 28, y: 25))
        }
        circle(context, 37, 12.8, 0.9, color(0x1B2A3D))
        fill(context, red) { path in
            path.move(to: CGPoint(x: 29, y: 9))
            path.addCurve(to: CGPoint(x: 22, y: 5), control1: CGPoint(x: 28, y: 4), control2: CGPoint(x: 25, y: 2))
            path.addCurve(to: CGPoint(x: 40, y: 9), control1: CGPoint(x: 28, y: -1), control2: CGPoint(x: 39, y: 0))
        }
        line(context, [(29.5, 9.5), (39.5, 9.5)], white, 3.2)
        circle(context, 21.5, 6, 2.5, white)

        // Sleigh
        fill(context, darkRed) { path in
            path.move(to: CGPoint(x: 3, y: 23))
            path.addCurve(to: CGPoint(x: 14, y: 44), control1: CGPoint(x: 4, y: 34), control2: CGPoint(x: 6, y: 43))
            path.addLine(to: CGPoint(x: 44, y: 44))
            path.addCurve(to: CGPoint(x: 54, y: 27), control1: CGPoint(x: 52, y: 43), control2: CGPoint(x: 55, y: 35))
            path.addCurve(to: CGPoint(x: 42, y: 33), control1: CGPoint(x: 51, y: 32), control2: CGPoint(x: 47, y: 33))
            path.addLine(to: CGPoint(x: 18, y: 33))
            path.addCurve(to: CGPoint(x: 3, y: 23), control1: CGPoint(x: 10, y: 33), control2: CGPoint(x: 7, y: 28))
        }
        curve(context, from: (6, 27), control: (10, 35), to: (19, 35.5), gold, 1.6)
        line(context, [(19, 35.5), (43, 35.5)], gold, 1.6)
        curve(context, from: (43, 35.5), control: (50, 35), to: (53, 30), gold, 1.6)
        line(context, [(17, 44), (15, 50)], gold, 2)
        line(context, [(41, 44), (43, 50)], gold, 2)
        line(context, [(7, 50.5), (50, 50.5)], gold, 2.4)
        curve(context, from: (50, 50.5), control: (60, 50), to: (58, 41.5), gold, 2.4)
    }

    private static func reindeer(_ context: CGContext, x: CGFloat, nose: CGColor) {
        // Legs at a gallop
        line(context, [(x + 4, 31), (x - 2, 38), (x - 5, 43)], darkFur, 2.4)
        line(context, [(x + 7, 32), (x + 4, 39), (x + 1, 45)], darkFur, 2.4)
        line(context, [(x + 17, 31), (x + 23, 36), (x + 20, 42)], darkFur, 2.4)
        line(context, [(x + 15, 32), (x + 19, 38), (x + 24, 41)], darkFur, 2.4)
        // Body, tail, neck, head
        fill(context, fur) { $0.addEllipse(in: CGRect(x: x, y: 21, width: 21, height: 12)) }
        circle(context, x + 0.5, 23.5, 2, white)
        line(context, [(x + 17, 25), (x + 21, 17)], fur, 5.5)
        line(context, [(x + 21, 16), (x + 26, 18.5)], fur, 5.5)
        circle(context, x + 28.5, 19, nose === red ? 2.4 : 1.6, nose)
        circle(context, x + 22.8, 15.6, 0.9, color(0x1B2A3D))
        line(context, [(x + 18.5, 15), (x + 15.5, 14)], fur, 2.4)
        // Harness
        line(context, [(x + 14, 22), (x + 17.5, 31)], red, 1.8)
        // Antlers
        line(context, [(x + 20, 13), (x + 18, 8), (x + 19, 4)], darkFur, 1.5)
        line(context, [(x + 18, 8), (x + 14.5, 5.5)], darkFur, 1.5)
        line(context, [(x + 21.5, 13), (x + 23, 8.5), (x + 26, 5.5)], darkFur, 1.5)
        line(context, [(x + 23, 8.5), (x + 22.5, 5)], darkFur, 1.5)
    }

    /// A Santa hat in a unit square scaled to `size`.
    static func drawHat(in context: CGContext, size: CGFloat) {
        context.scaleBy(x: size / 24, y: size / 24)
        context.setLineCap(.round)
        fill(context, red) { path in
            path.move(to: CGPoint(x: 3.5, y: 17))
            path.addCurve(to: CGPoint(x: 13, y: 3), control1: CGPoint(x: 4, y: 9), control2: CGPoint(x: 7.5, y: 3))
            path.addCurve(to: CGPoint(x: 21, y: 12), control1: CGPoint(x: 18, y: 3), control2: CGPoint(x: 20.5, y: 7))
            path.addCurve(to: CGPoint(x: 15.5, y: 9), control1: CGPoint(x: 19, y: 9.5), control2: CGPoint(x: 17.5, y: 8.5))
            path.addCurve(to: CGPoint(x: 17.5, y: 17), control1: CGPoint(x: 16.8, y: 11.5), control2: CGPoint(x: 17.4, y: 14))
        }
        line(context, [(4, 18.6), (17, 18.6)], white, 4.4)
        circle(context, 21, 13.2, 2.4, white)
    }

    private static func fill(_ context: CGContext, _ color: CGColor, _ build: (CGMutablePath) -> Void) {
        let path = CGMutablePath()
        build(path)
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath()
    }

    private static func circle(_ context: CGContext, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: CGColor) {
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    private static func line(_ context: CGContext, _ points: [(CGFloat, CGFloat)], _ color: CGColor, _ width: CGFloat) {
        context.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }

    private static func curve(
        _ context: CGContext,
        from start: (CGFloat, CGFloat),
        control: (CGFloat, CGFloat),
        to end: (CGFloat, CGFloat),
        _ color: CGColor,
        _ width: CGFloat
    ) {
        context.move(to: CGPoint(x: start.0, y: start.1))
        context.addQuadCurve(to: CGPoint(x: end.0, y: end.1), control: CGPoint(x: control.0, y: control.1))
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }
}
