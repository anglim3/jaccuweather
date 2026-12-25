const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const root = path.resolve(__dirname, '..');
const modelPath = path.join(root, 'ios/Jaccuweather/Services/NOAARadarModel.swift');
const overlayPath = path.join(root, 'ios/Jaccuweather/Services/NOAARadarOverlay.swift');
const viewPath = path.join(root, 'ios/Jaccuweather/Views/RadarView.swift');

const swiftPerfCheckSource = `
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \\(message)\\n", stderr)
        exit(1)
    }
}

@main
struct RadarPerfCheck {
    static func main() {
        // 1. Overscan containment and SpatialGridCache reuse (1.10 overscan, coarse fallback)
        check(abs(SpatialGridCache<String>.defaultOverscanPadding - 1.10) < 0.001, "overscan padding must be 1.10")
        let centerViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: 0
        )
        let paddedBounds = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: SpatialGridCache<String>.defaultOverscanPadding
        )
        let cache = SpatialGridCache<String>()
        let t0 = Date(timeIntervalSince1970: 1_766_180_000)
        let stored = cache.store(bounds: paddedBounds, value: "grid-nj", fetchedAt: t0)

        // Small/medium pan (0.85 deg east, 0.55 deg north) stays inside 110% overscan -> cache hit
        let mediumPanViewport = WindGridField.viewportGridBounds(
            centerLat: 41.05,
            centerLon: -73.85,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: 0
        )
        let panHit = cache.lookup(forViewport: mediumPanViewport, now: t0.addingTimeInterval(60))
        check(panHit?.id == stored.id, "medium pan must hit 110% spatial cache without network refetch")

        // Large pan (3.5 deg east) leaves overscan -> cache miss
        let largePanViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -71.2,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: 0
        )
        check(cache.lookup(forViewport: largePanViewport, now: t0.addingTimeInterval(60)) == nil, "large pan must miss")

        // Coarse fallback cache hit on zoom-out or partial overlap (30-min TTL)
        let coarseCache = SpatialGridCache<String>(
            maxEntries: 4,
            ttl: SpatialGridCache<String>.defaultCoarseTTL,
            maxZoomRatio: SpatialGridCache<String>.defaultFallbackMaxZoomRatio
        )
        let coarseBounds = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: SpatialGridCache<String>.defaultCoarseOverscanMultiplier
        )
        let coarseEntry = coarseCache.store(bounds: coarseBounds, value: "coarse-northeast", fetchedAt: t0)
        let fallbackHit = coarseCache.lookupFallback(forViewport: largePanViewport, now: t0.addingTimeInterval(20 * 60))
        check(fallbackHit?.id == coarseEntry.id, "coarse fallback must remain valid at 20 min for instant pan")
        check(
            coarseCache.lookupFallback(forViewport: largePanViewport, now: t0.addingTimeInterval(31 * 60)) == nil,
            "coarse fallback must expire after 30 min"
        )

        // Deep zoom-in (4x zoom in -> ratio > 6.0) -> cache miss for sharper resolution
        let deepZoomViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 0.30,
            lonDelta: 0.30,
            paddingFraction: 0
        )
        check(cache.lookup(forViewport: deepZoomViewport, now: t0.addingTimeInterval(60)) == nil, "deep zoom-in must miss")

        // Mild zoom-in (1.4x) -> cache hit
        let mildZoomViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 0.85,
            lonDelta: 0.85,
            paddingFraction: 0
        )
        check(cache.lookup(forViewport: mildZoomViewport, now: t0.addingTimeInterval(60))?.id == stored.id, "mild zoom-in must hit")

        // Expired TTL (> 12 min) -> cache miss
        check(
            cache.lookup(forViewport: centerViewport, now: t0.addingTimeInterval(SpatialGridCache<String>.defaultTTL + 1)) == nil,
            "expired TTL must miss"
        )

        // 1b. Slippy tile math, prefetch ring, center-out ordering, and overview tiles
        let njTile = SlippyTileCoord.from(latitude: 40.58, longitude: -74.66, zoom: 6)
        check(njTile.z == 6 && njTile.x == 18 && njTile.y == 24, "NJ z=6 tile expected (18,24), got \\(njTile)")
        let njBox = njTile.epsg3857Box
        check(njBox.minX < njBox.maxX && njBox.minY < njBox.maxY, "EPSG:3857 box valid")
        let njGeo = njTile.geoBounds
        check(njGeo.contains(GeoCoordinate(latitude: 40.58, longitude: -74.66)), "tile geoBounds must contain NJ")

        // Parent sub-rect math across 1 and 2 levels
        let parent1 = njTile.parent(at: 5)!
        check(parent1.coord == SlippyTileCoord(z: 5, x: 9, y: 12), "parent z=5 coord")
        check(abs(parent1.srcX - 0.0) < 1e-6 && abs(parent1.srcY - 0.0) < 1e-6 && abs(parent1.srcSize - 0.5) < 1e-6, "parent z=5 top-left quadrant")
        let parent2 = SlippyTileCoord(z: 6, x: 19, y: 25).parent(at: 4)!
        check(parent2.coord == SlippyTileCoord(z: 4, x: 4, y: 6), "parent z=4 coord")
        check(abs(parent2.srcX - 0.75) < 1e-6 && abs(parent2.srcY - 0.25) < 1e-6 && abs(parent2.srcSize - 0.25) < 1e-6, "parent z=4 sub-rect")

        // Immediate children
        let kids = parent1.coord.children()
        check(kids.count == 4 && kids.contains(njTile), "children include njTile")

        // 1-tile prefetch ring wraps cleanly and expands around visible tiles
        let worldW = 1000.0
        let visNorm = njTile.normalizedRect
        let visTiles = SlippyTileCoord.tileRange(
            minX: visNorm.x * worldW,
            minY: visNorm.y * worldW,
            maxX: (visNorm.x + visNorm.width) * worldW,
            maxY: (visNorm.y + visNorm.height) * worldW,
            worldWidth: worldW,
            zoom: 6,
            ringPadding: 0
        )
        let ringTiles = SlippyTileCoord.tileRange(
            minX: visNorm.x * worldW,
            minY: visNorm.y * worldW,
            maxX: (visNorm.x + visNorm.width) * worldW,
            maxY: (visNorm.y + visNorm.height) * worldW,
            worldWidth: worldW,
            zoom: 6,
            ringPadding: 1
        )
        check(visTiles.count == 1 && visTiles[0] == njTile, "single visible tile")
        check(ringTiles.count == 9, "1-tile ring around 1 tile must yield 3x3=9 tiles, got \\(ringTiles.count)")
        let ordered = SlippyTileCoord.orderedTiles(
            visible: visTiles,
            all: ringTiles,
            centerMapX: (visNorm.x + visNorm.width * 0.5) * worldW,
            centerMapY: (visNorm.y + visNorm.height * 0.5) * worldW,
            worldWidth: worldW
        )
        check(ordered.first == njTile && ordered.count == 9, "orderedTiles puts visible center first")

        // Antimeridian wrap on ring padding
        let edgeTiles = SlippyTileCoord.tileRange(minX: 0, minY: 0, maxX: 1, maxY: 1, worldWidth: 1000, zoom: 4, ringPadding: 1)
        check(edgeTiles.contains(SlippyTileCoord(z: 4, x: 15, y: 0)), "ring wraps across antimeridian x=0 -> x=15")

        // Overview tiles covering CONUS at z=4 stay tiny (<= 12 tiles)
        let conusOverview = SlippyTileCoord.overviewTiles(forBounds: RadarBounds(minLat: 20, maxLat: 55, minLon: -130, maxLon: -60), zoom: 4)
        check(conusOverview.count >= 4 && conusOverview.count <= 12, "CONUS z=4 overview count expected 4...12, got \\(conusOverview.count)")

        // Non-finite inputs must never trap in SlippyTileCoord
        let nonFiniteValues: [Double] = [.nan, .infinity, -.infinity, Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude]
        for v in nonFiniteValues {
            let iz1 = SlippyTileCoord.idealZoom(visibleWorldWidth: v, worldWidth: 1000, viewWidthPoints: 400, minZoom: 2, maxZoom: 8)
            check(iz1 >= 2 && iz1 <= 8, "idealZoom visibleWorldWidth=\\(v) out of range: \\(iz1)")
            let iz2 = SlippyTileCoord.idealZoom(visibleWorldWidth: 100, worldWidth: v, viewWidthPoints: 400, minZoom: 2, maxZoom: 8)
            check(iz2 >= 2 && iz2 <= 8, "idealZoom worldWidth=\\(v) out of range: \\(iz2)")
            let iz3 = SlippyTileCoord.idealZoom(visibleWorldWidth: 100, worldWidth: 1000, viewWidthPoints: v, minZoom: 2, maxZoom: 8)
            check(iz3 >= 2 && iz3 <= 8, "idealZoom viewWidthPoints=\\(v) out of range: \\(iz3)")
            let zScale = SlippyTileCoord.zoom(forZoomScale: v, worldWidth: 1000, minZoom: 2, maxZoom: 8)
            check(zScale >= 2 && zScale <= 8, "zoom(forZoomScale: \\(v)) out of range: \\(zScale)")
            let zWorld = SlippyTileCoord.zoom(forZoomScale: 1.0, worldWidth: v, minZoom: 2, maxZoom: 8)
            check(zWorld >= 2 && zWorld <= 8, "zoom(worldWidth: \\(v)) out of range: \\(zWorld)")
            let coord = SlippyTileCoord.from(latitude: v, longitude: v, zoom: 6)
            check(coord.x >= 0 && coord.x < coord.gridCount && coord.y >= 0 && coord.y < coord.gridCount, "from(\\(v)) out of bounds")
        }
        check(SlippyTileCoord.tileRange(minX: .nan, minY: 0, maxX: 100, maxY: 100, worldWidth: 1000, zoom: 4).isEmpty, "tileRange NaN minX")
        check(SlippyTileCoord.tileRange(minX: 0, minY: -.infinity, maxX: 100, maxY: 100, worldWidth: 1000, zoom: 4).isEmpty, "tileRange -inf minY")
        check(SlippyTileCoord.tileRange(minX: 0, minY: 0, maxX: .infinity, maxY: 100, worldWidth: 1000, zoom: 4).isEmpty, "tileRange +inf maxX")
        check(SlippyTileCoord.tileRange(minX: 0, minY: 0, maxX: 100, maxY: 100, worldWidth: .nan, zoom: 4).isEmpty, "tileRange NaN worldWidth")
        check(SlippyTileCoord.tileRange(minX: 0, minY: 0, maxX: 100, maxY: 100, worldWidth: .infinity, zoom: 4).isEmpty, "tileRange +inf worldWidth")
        let hugeSpan = SlippyTileCoord.tileRange(minX: -1e100, minY: 0, maxX: 1e100, maxY: 100, worldWidth: 1000, zoom: 4)
        check(hugeSpan.count <= 16 * 16 && !hugeSpan.isEmpty, "huge finite X span wraps safely without overflow")
        let offWorldSouth = SlippyTileCoord.tileRange(minX: 0, minY: 1e100, maxX: 100, maxY: 1e100, worldWidth: 1000, zoom: 4)
        check(offWorldSouth.isEmpty, "off-world south returns empty")

        // Tile budget clamp guarantees <= 64 tiles without allocating huge arrays
        let clampedZ = SlippyTileCoord.clampedZoomForTileBudget(
            minX: 0,
            minY: 0,
            maxX: 1000,
            maxY: 1000,
            worldWidth: 1000,
            initialZoom: 10,
            minZoom: 2,
            maxTiles: 64
        )
        check(clampedZ == 3, "full world clamped to 64 tiles expected z=3, got \\(clampedZ)")
        let budgetedTiles = SlippyTileCoord.tileRange(minX: 0, minY: 0, maxX: 1000, maxY: 1000, worldWidth: 1000, zoom: clampedZ)
        check(budgetedTiles.count <= 64, "budgeted tiles must be <= 64, got \\(budgetedTiles.count)")
        check(
            SlippyTileCoord.clampedZoomForTileBudget(
                minX: .nan, minY: 0, maxX: 100, maxY: 100, worldWidth: 1000, initialZoom: 8, minZoom: 2, maxTiles: 64
            ) == 2,
            "clampedZoomForTileBudget NaN returns minZoom"
        )

        // Tile URL uses TILED=true and supports 256x256 and 512x512
        let wmsTileURL = NOAAGetMap.tileURL(
            endpoint: NOAAMosaic.conus.endpoint,
            layer: NOAAMosaic.conus.id,
            tile: njTile,
            time: "2026-12-23T12:00:00Z"
        )!.absoluteString
        check(wmsTileURL.contains("TILED=true") && wmsTileURL.contains("WIDTH=256") && wmsTileURL.contains("HEIGHT=256"), "WMS tile URL flags")
        check(wmsTileURL.contains("CRS=EPSG:3857") && wmsTileURL.contains("TIME=2026-12-23T12:00:00Z"), "WMS tile CRS & TIME")
        let wmsTile512 = NOAAGetMap.tileURL(
            endpoint: NOAAMosaic.conus.endpoint,
            layer: NOAAMosaic.conus.id,
            tile: njTile,
            time: "2026-12-23T12:00:00Z",
            tilePixels: 512
        )!.absoluteString
        check(wmsTile512.contains("TILED=true") && wmsTile512.contains("WIDTH=512") && wmsTile512.contains("HEIGHT=512"), "WMS 512px tile URL flags")

        // 1b2. 2-tier zoom snapping ([4, 6]) and budget-aware tier clamping
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 2, tiers: [4, 6]) == 4, "rawZoom 2 snaps to 4")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 4, tiers: [4, 6]) == 4, "rawZoom 4 snaps to 4")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 5, tiers: [4, 6]) == 6, "rawZoom 5 snaps to 6")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 6, tiers: [4, 6]) == 6, "rawZoom 6 snaps to 6")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 8, tiers: [4, 6]) == 6, "rawZoom 8 snaps to 6")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 5, tiers: [4, 5]) == 5, "rawZoom 5 in [4,5]")
        check(SlippyTileCoord.snappedTierZoom(rawZoom: 2, tiers: [3]) == 3, "single tier [3]")
        let tierClampedMidAtlantic = SlippyTileCoord.clampedTierZoom(
            minX: 250, minY: 350, maxX: 310, maxY: 410,
            worldWidth: 1000, rawZoom: 5, tiers: [4, 6], minZoom: 2, maxTiles: 64
        )
        check(tierClampedMidAtlantic == 6, "Mid-Atlantic rawZoom 5 clamps to tier 6, got \\(tierClampedMidAtlantic)")
        let tierClampedWide = SlippyTileCoord.clampedTierZoom(
            minX: 100, minY: 200, maxX: 400, maxY: 500,
            worldWidth: 1000, rawZoom: 6, tiers: [4, 6], minZoom: 2, maxTiles: 64
        )
        check(tierClampedWide == 4, "Wide region exceeding z=6 64-tile budget snaps down to tier 4 (never 5), got \\(tierClampedWide)")

        // 1c. TileFallbackResolver (exact, children > ancestor, depth-2 z=4->z=6, composite, ancestor, miss)
        let exactRes = TileFallbackResolver.resolve(coord: njTile, minZoom: 2, maxZoom: 6) { c in
            c == njTile ? "exact" : (c == parent1.coord ? "p1" : nil)
        }
        if case .exact(let val) = exactRes { check(val == "exact", "exact resolution") } else { check(false, "expected exact") }

        let ancestorRes = TileFallbackResolver.resolve(coord: njTile, minZoom: 2, maxZoom: 6) { c in
            c == parent2.coord ? "p2" : nil
        }
        if case .ancestor(let val, _, _, let sz) = ancestorRes {
            check(val == "p2" && abs(sz - 0.25) < 1e-6, "ancestor resolution z-2")
        } else { check(false, "expected ancestor") }

        let childTarget = SlippyTileCoord(z: 5, x: 9, y: 12)
        let childHit = SlippyTileCoord(z: 6, x: 19, y: 24)
        let childRes = TileFallbackResolver.resolve(coord: childTarget, minZoom: 2, maxZoom: 6) { c in
            c == childHit ? "c-ne" : nil
        }
        if case .children(let items) = childRes {
            check(items.count == 1 && items[0].image == "c-ne" && abs(items[0].dstX - 0.5) < 1e-6 && abs(items[0].dstY - 0.0) < 1e-6, "child quadrant resolution")
        } else { check(false, "expected children") }

        // Full depth-1 children beat ancestor
        let allDirectKids = Set(childTarget.children())
        let fullDirectRes = TileFallbackResolver.resolve(coord: childTarget, minZoom: 2, maxZoom: 6) { c in
            if allDirectKids.contains(c) { return "kid-\\(c.x)-\\(c.y)" }
            if c == SlippyTileCoord(z: 4, x: 4, y: 6) { return "blurry-z4" }
            return nil
        }
        if case .children(let items) = fullDirectRes {
            check(items.count == 4, "full depth-1 children must beat ancestor")
        } else { check(false, "expected full children over ancestor") }

        // Full depth-2 descendants (16x z=6) satisfy z=4 without ancestor
        let z4Target = SlippyTileCoord(z: 4, x: 4, y: 6)
        let fullDepth2Res = TileFallbackResolver.resolve(coord: z4Target, minZoom: 2, maxZoom: 6) { c in
            if c.z == 6 && c.x >= 16 && c.x < 20 && c.y >= 24 && c.y < 28 {
                return "z6-\\(c.x)-\\(c.y)"
            }
            if c.z == 2 { return "blurry-z2" }
            return nil
        }
        if case .children(let items) = fullDepth2Res {
            check(items.count == 16 && abs(items[0].dstSize - 0.25) < 1e-6, "full depth-2 children must cover z=4 with 16 tiles")
        } else { check(false, "expected full depth-2 children") }

        // Partial depth-2 children + ancestor returns .composite (ancestor base + sharp children on top)
        let partialChildA = SlippyTileCoord(z: 6, x: 18, y: 24)
        let partialChildB = SlippyTileCoord(z: 6, x: 19, y: 25)
        let compositeRes = TileFallbackResolver.resolve(coord: z4Target, minZoom: 2, maxZoom: 6) { c in
            if c == partialChildA || c == partialChildB { return "sharp-z6" }
            if c == SlippyTileCoord(z: 2, x: 1, y: 1) { return "base-z2" }
            return nil
        }
        if case .composite(let base, let items) = compositeRes {
            check(base.image == "base-z2" && items.count == 2 && abs(items[0].dstSize - 0.25) < 1e-6, "partial depth-2 + ancestor must composite")
        } else { check(false, "expected composite fallback") }

        let missRes: TileFallbackResolver.Resolution<String>? = TileFallbackResolver.resolve(coord: njTile, minZoom: 2, maxZoom: 6) { _ in nil }
        check(missRes == nil, "empty cache must resolve nil")

        // 1d. TileCacheTTL (immutable timestamped vs 120s live/default)
        check(TileCacheTTL.isImmutable(stamp: "2026-12-23T12:00:00Z"), "timestamped frame is immutable")
        check(!TileCacheTTL.isImmutable(stamp: "default"), "default frame is mutable")
        check(!TileCacheTTL.isImmutable(stamp: "live"), "live frame is mutable")
        check(TileCacheTTL.isFresh(storedAt: t0, stamp: "2026-12-23T12:00:00Z", now: t0.addingTimeInterval(86_400)), "immutable frame stays fresh 24h+")
        check(TileCacheTTL.isFresh(storedAt: t0, stamp: "default", now: t0.addingTimeInterval(60)), "default frame fresh at 60s")
        check(!TileCacheTTL.isFresh(storedAt: t0, stamp: "default", now: t0.addingTimeInterval(121)), "default frame expires after 120s")

        // 1e. TileFailureBackoff schedule (3s, 8s, 20s, max 30s) and recovery
        var backoff = TileFailureBackoff()
        let failKey = "noaa|conus|bref|live|6|18|24"
        check(!backoff.isBackedOff(forKey: failKey, now: t0), "no backoff before failure")
        check(backoff.recordFailure(forKey: failKey, now: t0) == 3, "1st failure backoff 3s")
        check(backoff.isBackedOff(forKey: failKey, now: t0.addingTimeInterval(2.5)), "backed off inside 3s window")
        check(!backoff.isBackedOff(forKey: failKey, now: t0.addingTimeInterval(3.1)), "recovers after 3s")
        check(backoff.recordFailure(forKey: failKey, now: t0.addingTimeInterval(4)) == 8, "2nd failure backoff 8s")
        check(backoff.recordFailure(forKey: failKey, now: t0.addingTimeInterval(13)) == 20, "3rd failure backoff 20s")
        check(backoff.recordFailure(forKey: failKey, now: t0.addingTimeInterval(35)) == 30, "4th failure backoff capped at 30s")
        check(backoff.recordFailure(forKey: failKey, now: t0.addingTimeInterval(70)) == 30, "5th failure stays capped at 30s")
        backoff.clear(forKey: failKey)
        check(!backoff.isBackedOff(forKey: failKey, now: t0.addingTimeInterval(71)) && backoff.attempts(forKey: failKey) == 0, "clear resets backoff")

        // 1f. PinnedOverviewStore retention and LRU eviction (default 32 entries)
        check(PinnedOverviewStore<String>.defaultMaxEntries == 32, "default pinned overview maxEntries must be 32")
        let pinned = PinnedOverviewStore<String>()
        for i in 0..<32 {
            pinned.set("tile-\\(i)", forKey: "ov|\\(i)", storedAt: t0.addingTimeInterval(Double(i)))
        }
        check(pinned.count == 32, "pinned store holds 32 entries")
        // Touch ov|0 so ov|1 becomes oldest
        check(pinned.get(forKey: "ov|0")?.value == "tile-0", "ov|0 retained and refreshed")
        pinned.set("tile-32", forKey: "ov|32", storedAt: t0.addingTimeInterval(32))
        check(pinned.count == 32, "pinned store stays bounded at 32")
        check(pinned.get(forKey: "ov|0") != nil, "recently read ov|0 survives LRU eviction")
        check(pinned.get(forKey: "ov|1") == nil, "oldest unread ov|1 evicted by LRU")
        pinned.remove(matchingPrefix: "ov|2")
        check(pinned.get(forKey: "ov|2") == nil && pinned.get(forKey: "ov|20") == nil, "prefix removal clears matching entries")
        check(pinned.get(forKey: "ov|0") != nil, "non-matching entry preserved")

        // 1g. keepingZooms retains 2-tier [4, 6] without adding intermediate z=5
        let keepTiers = SlippyTileCoord.keepingZooms(targetZ: 6, minZoom: 2, overviewZoom: 4, rendererZoom: 0, tiers: [4, 6])
        check(keepTiers == Set([4, 6]), "tier keepingZooms expected {4,6}, got \\(keepTiers)")
        let keepTiersOverview = SlippyTileCoord.keepingZooms(targetZ: 4, minZoom: 2, overviewZoom: 4, rendererZoom: 0, tiers: [4, 6])
        check(keepTiersOverview == Set([4, 6]), "overview keepingZooms keeps both 4 and 6")
        let keep = SlippyTileCoord.keepingZooms(targetZ: 7, minZoom: 2, overviewZoom: 4, rendererZoom: 6)
        check(keep == Set([7, 6, 4]), "legacy keepingZooms expected {4,6,7}, got \\(keep)")
        let keepMin = SlippyTileCoord.keepingZooms(targetZ: 2, minZoom: 2, overviewZoom: 4, rendererZoom: 0)
        check(keepMin == Set([2, 4]), "keepingZooms clamps targetZ-1 at minZoom")
        let keepMismatch = SlippyTileCoord.keepingZooms(targetZ: 5, minZoom: 2, overviewZoom: 4, rendererZoom: 7)
        check(keepMismatch.contains(7) && keepMismatch.contains(5) && keepMismatch.contains(4), "keepingZooms includes rendererZoom")

        // 1h. TileRendererOpacityGuard no-op threshold
        check(!TileRendererOpacityGuard.shouldUpdate(current: 0.50, target: 0.50), "identical opacity skips redraw")
        check(!TileRendererOpacityGuard.shouldUpdate(current: 0.50, target: 0.5005), "sub-epsilon opacity skips redraw")
        check(TileRendererOpacityGuard.shouldUpdate(current: 0.50, target: 0.52), "meaningful opacity delta redraws")

        // 2. WMS pixel dimension cap (preserves aspect ratio, caps longest edge at 800, min 64)
        let portrait = NOAAGetMap.clampedPixelSize(boundsWidth: 393, boundsHeight: 852, scale: 3)
        check(portrait.height == 800 && portrait.width == 369, "portrait WMS cap expected 369x800, got \\(portrait)")
        let landscape = NOAAGetMap.clampedPixelSize(boundsWidth: 1024, boundsHeight: 768, scale: 2)
        check(landscape.width == 800 && landscape.height == 600, "landscape WMS cap expected 800x600, got \\(landscape)")
        let tiny = NOAAGetMap.clampedPixelSize(boundsWidth: 10, boundsHeight: 10, scale: 1)
        check(tiny.width == 64 && tiny.height == 64, "min WMS floor 64x64, got \\(tiny)")

        // 3. 256-entry WeatherColorLUT accuracy across all 8 WeatherMapLayer variants
        for layer in WeatherMapLayer.allCases where layer != .none {
            let lut = WeatherColorLUT.lut(for: layer)
            let stops = layer.colorStops
            let minV = stops.first!.value
            let maxV = stops.last!.value

            // Exact endpoint checks
            let startExact = layer.rgba(for: minV)
            let startLUT = lut.rgba(for: minV)
            check(startExact == startLUT, "\\(layer.rawValue) min endpoint LUT mismatch")

            let endExact = layer.rgba(for: maxV)
            let endLUT = lut.rgba(for: maxV)
            check(endExact == endLUT, "\\(layer.rawValue) max endpoint LUT mismatch")

            // Sample 50 points across range; LUT quantization tolerance <= 4 per channel
            for step in 0...50 {
                let val = minV + (Double(step) / 50.0) * (maxV - minV)
                let exact = layer.rgba(for: val)
                let approx = lut.rgba(for: val)
                check(abs(Int(exact.r) - Int(approx.r)) <= 4, "\\(layer.rawValue) R drift at \\(val)")
                check(abs(Int(exact.g) - Int(approx.g)) <= 4, "\\(layer.rawValue) G drift at \\(val)")
                check(abs(Int(exact.b) - Int(approx.b)) <= 4, "\\(layer.rawValue) B drift at \\(val)")
                check(abs(Int(exact.a) - Int(approx.a)) <= 4, "\\(layer.rawValue) A drift at \\(val)")
            }
        }
        check(WeatherColorLUT.lut(for: .forecastPrecip).rgba(for: 0.0).a == 0, "0 precip transparent in LUT")
        check(WeatherColorLUT.lut(for: .cloudCover).rgba(for: 0.0).a == 0, "0 cloud cover transparent in LUT")

        // 4. Optimized WeatherHeatmapPixelBuffer rasterizer correctness & speed (< 2 ms per 160x160 frame)
        var timestamps: [String] = []
        for h in 0..<48 {
            timestamps.append(String(format: "2026-12-%02dT%02d:00", 20 + (h / 24), h % 24))
        }
        let timeJSON = String(data: try! JSONSerialization.data(withJSONObject: timestamps), encoding: .utf8)!
        var pointObjects: [String] = []
        for r in 0..<7 {
            for c in 0..<7 {
                let temps = (0..<48).map { h in String(format: "%.2f", 20.0 + Double(r * 6 + c * 4) + Double(h) * 0.5) }
                let zeros = (0..<48).map { _ in "0.0" }.joined(separator: ",")
                let press = (0..<48).map { _ in "1013.2" }.joined(separator: ",")
                let obj = """
                {"hourly":{"time":\\(timeJSON),"temperature_2m":[\\(temps.joined(separator: ","))],"apparent_temperature":[\\(temps.joined(separator: ","))],"relative_humidity_2m":[\\(zeros)],"wind_speed_10m":[\\(zeros)],"wind_direction_10m":[\\(zeros)],"wind_gusts_10m":[\\(zeros)],"pressure_msl":[\\(press)],"cloud_cover":[\\(zeros)],"precipitation":[\\(zeros)]}}
                """
                pointObjects.append(obj)
            }
        }
        let gridData = Data(("[" + pointObjects.joined(separator: ",") + "]").utf8)
        let grid = try! WeatherForecastGrid.parseOpenMeteoForecastGrid(
            data: gridData,
            minLat: 38.0,
            maxLat: 42.0,
            minLon: -77.0,
            maxLon: -72.0
        )

        let axes = WeatherHeatmapPixelBuffer.GridAxes(grid: grid, width: 160, height: 160)
        // Warmup
        let firstFrame = WeatherHeatmapPixelBuffer.renderRGBA(
            grid: grid,
            layer: .temperature,
            hourIndex: 0,
            width: 160,
            height: 160,
            axes: axes
        )
        check(firstFrame?.count == 160 * 160 * 4, "160x160 RGBA buffer byte count")

        let startNs = DispatchTime.now().uptimeNanoseconds
        for h in 0..<48 {
            let buf = WeatherHeatmapPixelBuffer.renderRGBA(
                grid: grid,
                layer: .temperature,
                hourIndex: h,
                width: 160,
                height: 160,
                axes: axes
            )
            check(buf != nil, "hour \\(h) rendered")
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        let perFrameMs = elapsedMs / 48.0
        check(perFrameMs < 2.0, "expected < 2.0 ms/frame, got \\(String(format: "%.3f", perFrameMs)) ms")
        print("ok perFrameMs=\\(String(format: "%.3f", perFrameMs))")
    }
}
`;

test('spatial overscan cache, WMS cap, 256-entry LUT accuracy, and sub-2ms rasterizer', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-perf-'));
  const checkFile = path.join(tmpDir, 'RadarPerfCheck.swift');
  const binary = path.join(tmpDir, 'radar-perf-check');
  try {
    fs.writeFileSync(checkFile, swiftPerfCheckSource, 'utf8');
    const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
    execFileSync('xcrun', ['swiftc', '-O', '-sdk', sdk, '-o', binary, modelPath, checkFile], {
      cwd: root,
      stdio: 'pipe',
    });
    const output = execFileSync(binary, { encoding: 'utf8' });
    assert.match(output, /^ok perFrameMs=/);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('radar performance architecture: tiled overlays, disk cache, drag prefetch, and guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  // Shared persistent slippy tile disk + memory cache
  assert.match(overlaySrc, /class SlippyTileDiskCache/);
  assert.match(overlaySrc, /JaccuweatherTileCache/);
  assert.match(overlaySrc, /NSCache<NSString,\s*CGImage>/);

  // Satellite cloud overlay: per-tile pyramid renderer, 12 concurrent connections, no composite stitching
  assert.match(overlaySrc, /class TiledCloudOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class TiledCloudRenderer:\s*MKOverlayRenderer/);
  assert.match(overlaySrc, /httpMaximumConnectionsPerHost\s*=\s*12/);
  assert.match(overlaySrc, /NSCache<NSString,\s*NSData>/);
  assert.equal(/compositeCache/.test(overlaySrc), false, 'compositeCache stitching must be deleted');

  // NOAA radar layer: tiled EPSG:3857 256px overlay, off-main-thread decode, no CIContext Gaussian blur
  assert.match(overlaySrc, /class TiledRadarOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class TiledRadarRenderer:\s*MKOverlayRenderer/);
  assert.match(overlaySrc, /com\.jaccuweather\.noaa-decode/);
  assert.match(overlaySrc, /TILED=true/);
  assert.match(overlaySrc, /TileFallbackResolver\.resolve/);
  assert.match(overlaySrc, /overviewTiles\(forBounds:/);
  assert.equal(/CIContext|applyingGaussianBlur|maxWMSLongestEdge/.test(overlaySrc), false, 'full-viewport WMS and CIContext blur must be deleted');

  // Weather forecast grid controller: 1.10 overscan, coarse fallback, heatmap NSCache, +1/+2 pre-render
  assert.match(overlaySrc, /SpatialGridCache<WeatherForecastGrid>/);
  assert.match(overlaySrc, /coarseSpatialCache/);
  assert.match(overlaySrc, /prerenderAdjacentHours/);
  assert.match(overlaySrc, /visibleRegionDidChange/);
  assert.equal(/reloadIgnoringLocalCacheData/.test(overlaySrc), false, 'NOAARadarOverlay.swift must not bypass URLCache');

  // Drag-time prefetch hooked in RadarView.swift
  assert.match(viewSrc, /func mapViewDidChangeVisibleRegion\(_ mapView: MKMapView\)/);
  assert.match(viewSrc, /noaa\.visibleRegionDidChange\(\)/);
  assert.match(viewSrc, /satellite\.visibleRegionDidChange\(map:\s*mapView\)/);
  assert.match(viewSrc, /weatherController\.visibleRegionDidChange\(map:\s*mapView\)/);
  assert.match(viewSrc, /windController\.visibleRegionDidChange\(map:\s*mapView,\s*overlayView:\s*windOverlayView\)/);

  // WindStreamlineController reuses WeatherForecastGrid without double-fetching
  assert.match(viewSrc, /suppressStandaloneFetch:\s*coordinator\.weatherController\.isFetching/);
  assert.match(viewSrc, /coordinator\.weatherController\.grid\?\.windField\(forHour:\s*forecastHourIndex\)/);

  // Guardrails
  for (const [name, src] of [
    ['NOAARadarModel.swift', modelSrc],
    ['NOAARadarOverlay.swift', overlaySrc],
    ['RadarView.swift', viewSrc],
  ]) {
    assert.equal(/systemName|systemImage|symbolName/.test(src), false, `${name} must not use SF Symbols`);
    assert.equal(/(Linear|Radial|Angular)Gradient/.test(src), false, `${name} must not use gradients`);
    assert.equal(/\bprint\s*\(/.test(src), false, `${name} must not contain print()`);
    assert.equal(/\bTODO\b|\bFIXME\b/.test(src), false, `${name} must not contain TODO/FIXME`);
    assert.equal(/[\u{1F300}-\u{1FAFF}\u2600-\u27BF]/u.test(src), false, `${name} must not contain emojis`);
  }

  const imports = modelSrc.match(/^import\s+\w+/gm) || [];
  assert.deepEqual(imports, ['import Foundation']);
});

test('crash, OOM, concurrency, and thread-safety fixes', () => {
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');

  // 1. Safe buffer lifetime in CloudTileProcessor (no dangling inout &input / &output pointers)
  assert.equal(/data:\s*&(input|output)\b/.test(overlaySrc), false, 'CGContext must not receive dangling &input/&output pointers');
  assert.match(overlaySrc, /input\.withUnsafeMutableBytes\s*\{/);
  assert.match(overlaySrc, /output\.withUnsafeMutableBytes\s*\{/);

  // 2. Bounded concurrency, autoreleasepool, memory limits, and memory warning observers
  assert.match(overlaySrc, /com\.jaccuweather\.cloud-tile-process[\s\S]{0,120}maxConcurrentOperationCount\s*=\s*2/);
  assert.match(overlaySrc, /com\.jaccuweather\.noaa-decode[\s\S]{0,120}maxConcurrentOperationCount\s*=\s*4/);
  assert.match(overlaySrc, /autoreleasepool\s*\{/);
  assert.match(overlaySrc, /memoryCountLimit:\s*Int\s*=\s*512/);
  assert.match(overlaySrc, /memoryCostLimit:\s*Int\s*=\s*64\s*\*\s*1024\s*\*\s*1024/);
  assert.match(overlaySrc, /rawCache\.countLimit\s*=\s*128[\s\S]{0,80}rawCache\.totalCostLimit\s*=\s*16\s*\*\s*1024\s*\*\s*1024/);
  assert.match(overlaySrc, /rawImgCache\.countLimit\s*=\s*128[\s\S]{0,80}rawImgCache\.totalCostLimit\s*=\s*24\s*\*\s*1024\s*\*\s*1024/);
  const memWarningMatches = overlaySrc.match(/didReceiveMemoryWarningNotification/g) || [];
  assert.ok(memWarningMatches.length >= 3, 'diskCache, satellite, and weather caches must observe memory warnings');
  assert.match(overlaySrc, /clearRawCaches\(\)/);

  // 3. No prefetchAdjacentStamps or 1-tile ring during active drag; stale zoom cancellation
  assert.match(overlaySrc, /func visibleRegionDidChange\(\)[\s\S]{0,140}includePrefetch:\s*false/);
  assert.match(overlaySrc, /func visibleRegionDidChange\(map:\s*MKMapView\)[\s\S]{0,140}includePrefetch:\s*false/);
  assert.match(overlaySrc, /if includePrefetch\s*\{\s*prefetchAdjacentStamps\(/);
  const staleZoomMatches = overlaySrc.match(/func cancelStaleZoomWork\(/g) || [];
  assert.equal(staleZoomMatches.length, 2, 'both NOAARadarLayer and SatelliteTileLayer must cancel stale zoom work');

  // 4. Renderer tile budget cap and safe crop rect clamping
  const budgetMatches = overlaySrc.match(/clampedTierZoom\(/g) || [];
  assert.ok(budgetMatches.length >= 4, 'both renderers and schedulers must clamp tier zoom for 64-tile budget');
  assert.match(overlaySrc, /rawCrop\.intersection\(bounds\)/);

  // 5. Thread-safe NSLock snapshot in WeatherHeatmapOverlay / WeatherHeatmapRenderer
  assert.match(overlaySrc, /class WeatherHeatmapOverlay[\s\S]*private let stateLock = NSLock\(\)/);
  assert.match(overlaySrc, /func snapshot\(\) -> \(image: CGImage\?, boundingMapRect: MKMapRect\)/);
  assert.match(overlaySrc, /let snap = overlay\.snapshot\(\)/);
});

test('tile reliability: opacity guard, pinned overview, stale-while-revalidate, demand fetching, backoff, split IO queues, and previousStamp', () => {
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');

  // 1. applyOpacity no-op guard across all 3 overlay layers
  const opacityGuards = overlaySrc.match(/TileRendererOpacityGuard\.shouldUpdate\(/g) || [];
  assert.ok(opacityGuards.length >= 4, 'NOAA, satellite, and weather opacity updates must guard setNeedsDisplay()');

  // 2. Pinned z=4 overview store survives clearMemory() and memory warnings self-heal
  assert.match(overlaySrc, /private let pinnedOverview = PinnedOverviewStore<CGImage>\(maxEntries:\s*32\)/);
  const clearMemMatch = overlaySrc.match(/func clearMemory\(\)\s*\{[\s\S]*?\}/);
  assert.ok(clearMemMatch, 'clearMemory() must exist');
  assert.equal(/pinnedOverview/.test(clearMemMatch[0]), false, 'clearMemory() must not wipe pinned overview tiles');
  const warmClears = overlaySrc.match(/self\.warmedOverviewKeys\.removeAll\(\)/g) || [];
  assert.equal(warmClears.length, 2, 'both NOAA and satellite memory warning handlers must clear warmedOverviewKeys and reload');

  // 3. Stale-while-revalidate: draw path uses memoryImageForDrawing and never deletes expired entries
  assert.match(overlaySrc, /func memoryImageForDrawing\(forKey key:\s*String\)\s*->\s*CGImage\?/);
  const memImgMatch = overlaySrc.match(/func memoryImage\(forKey[\s\S]*?\n    \}/);
  assert.ok(memImgMatch, 'memoryImage(forKey:stamp:now:allowStale:) must exist');
  assert.equal(/removeObject\(forKey:/.test(memImgMatch[0]), false, 'memoryImage must never evict cached tiles during read');

  // 4. Renderer-driven demand fetching + expanded dirty rect invalidation
  const demandCalls = overlaySrc.match(/requestTilesFromRenderer\(missingExactTiles\)/g) || [];
  assert.equal(demandCalls.length, 2, 'both TiledRadarRenderer and TiledCloudRenderer must request missing exact tiles');
  assert.match(overlaySrc, /private func expandedTileMapRect\(for tile:\s*SlippyTileCoord\)/);
  const expandedUses = overlaySrc.match(/setNeedsDisplay\(expandedTileMapRect\(for:\s*tile\)\)/g) || [];
  assert.equal(expandedUses.length, 2, 'both layers must invalidate expanded tile rects');

  // 5. Timed failure backoff replaces permanent failedKeys set
  assert.equal(/\bfailedKeys\b/.test(overlaySrc), false, 'permanent failedKeys set must be removed');
  const backoffUses = overlaySrc.match(/TileFailureBackoff\(\)/g) || [];
  assert.equal(backoffUses.length, 2, 'both NOAA and satellite layers must use TileFailureBackoff');

  // 6. Split readQueue (concurrent .userInitiated) and writeQueue (serial .utility), keepDownloads
  assert.match(overlaySrc, /com\.jaccuweather\.tile-disk-read[\s\S]{0,120}attributes:\s*\.concurrent/);
  assert.match(overlaySrc, /com\.jaccuweather\.tile-disk-write/);
  assert.equal(/private let ioQueue\b/.test(overlaySrc), false, 'single serial ioQueue must be split');
  const keepZoomUses = overlaySrc.match(/SlippyTileCoord\.keepingZooms\(/g) || [];
  assert.ok(keepZoomUses.length >= 4, 'both layers must keep targetZ, targetZ-1, overviewZ, and rendererZoom');

  // 7. previousStamp last-resort fallback in NOAARadarLayer / TiledRadarRenderer
  assert.match(overlaySrc, /private var previousStamp = ""/);
  assert.match(overlaySrc, /cachedPreviousStampTileImageForDrawing\(for:/);
});

test('2-tier 512px radar, 2-tier clouds, composite fallback, and center-first demand', () => {
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');

  // 1. NOAA 2-tier [4, 6] at 512x512 with bumped cache key prefix and smaller adjacent stamp cap
  assert.match(overlaySrc, /class NOAARadarLayer[\s\S]{0,600}static let maxTileZoom = 6/);
  assert.match(overlaySrc, /class NOAARadarLayer[\s\S]{0,600}static let tilePixels = 512/);
  assert.match(overlaySrc, /class NOAARadarLayer[\s\S]{0,600}static let overviewZoom = 4/);
  assert.match(overlaySrc, /class NOAARadarLayer[\s\S]{0,600}static let detailZoom = 6/);
  assert.match(overlaySrc, /class NOAARadarLayer[\s\S]{0,600}static let zoomTiers = \[overviewZoom, detailZoom\]/);
  assert.match(overlaySrc, /maxAdjacentPrefetchTiles = 12/);
  assert.match(overlaySrc, /"noaa512\|/);
  assert.equal(/"noaa\|\\\(mosaicID\)/.test(overlaySrc), false, 'old 256px noaa| cache prefix must be replaced with noaa512|');

  // 2. TiledRadarRenderer uses NOAARadarLayer.tilePixels (512)
  assert.match(overlaySrc, /tilePixels:\s*Double\(NOAARadarLayer\.tilePixels\)/);

  // 3. Satellite 2-tier helper
  assert.match(overlaySrc, /static func zoomTiers\(for maxZoom:\s*Int\) -> \[Int\]/);

  // 4. Composite draw path uses .copy blend mode so blurry ancestor never ghosts beneath transparent children
  assert.match(overlaySrc, /case \.composite\(let base, let children\):/);
  assert.match(overlaySrc, /context\.setBlendMode\(\.copy\)/);

  // 5. Both fulfillRendererDemand implementations sort center-first via orderedTiles
  const demandOrdered = overlaySrc.match(/private func fulfillRendererDemand\(_ tiles:\s*\[SlippyTileCoord\]\)[\s\S]{0,600}SlippyTileCoord\.orderedTiles\(/g) || [];
  assert.equal(demandOrdered.length, 2, 'both radar and satellite fulfillRendererDemand must sort center-first');
});
