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
        // 1. Overscan containment and SpatialGridCache reuse (no refetch on small/medium pan)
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

        // Small pan (0.35 deg east, 0.25 deg north) stays inside 55% overscan -> cache hit
        let smallPanViewport = WindGridField.viewportGridBounds(
            centerLat: 40.75,
            centerLon: -74.35,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: 0
        )
        let panHit = cache.lookup(forViewport: smallPanViewport, now: t0.addingTimeInterval(60))
        check(panHit?.id == stored.id, "small pan must hit spatial cache without network refetch")

        // Large pan (3.0 deg east) leaves overscan -> cache miss
        let largePanViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -71.7,
            latDelta: 1.2,
            lonDelta: 1.2,
            paddingFraction: 0
        )
        check(cache.lookup(forViewport: largePanViewport, now: t0.addingTimeInterval(60)) == nil, "large pan must miss")

        // Deep zoom-in (4x zoom in -> ratio > 3.8) -> cache miss for sharper resolution
        let deepZoomViewport = WindGridField.viewportGridBounds(
            centerLat: 40.5,
            centerLon: -74.7,
            latDelta: 0.30,
            lonDelta: 0.30,
            paddingFraction: 0
        )
        check(cache.lookup(forViewport: deepZoomViewport, now: t0.addingTimeInterval(60)) == nil, "deep zoom-in must miss")

        // Slight zoom-in (1.4x) -> cache hit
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

test('radar performance architecture: caches, concurrency, pre-warming, off-main-thread decode, and guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  // Satellite cloud overlay: custom MKOverlay + dedicated URLSession + URLCache + NSCache
  assert.match(overlaySrc, /class SatelliteCloudOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class SatelliteCloudRenderer:\s*MKOverlayRenderer/);
  assert.match(overlaySrc, /httpMaximumConnectionsPerHost\s*=\s*8/);
  assert.match(overlaySrc, /NSCache<NSString,\s*NSData>/);

  // NOAA radar layer: off-main-thread decodeQueue, CGImage NSCache, high concurrency, overscan reuse, tight debounce
  assert.match(overlaySrc, /com\.jaccuweather\.noaa-decode/);
  assert.match(overlaySrc, /NSCache<NSString,\s*CGImage>/);
  assert.match(overlaySrc, /maxConcurrentPreloads\s*=\s*5/);
  assert.match(overlaySrc, /maxWMSLongestEdge\s*=\s*1500/);
  assert.match(overlaySrc, /overscanRect\(/);
  assert.match(overlaySrc, /deadline:\s*\.now\(\)\s*\+\s*0\.16/);

  // Weather forecast grid controller: spatial cache, heatmap NSCache, +1/+2 pre-render, pre-warm, tight debounce
  assert.match(overlaySrc, /SpatialGridCache<WeatherForecastGrid>/);
  assert.match(overlaySrc, /prerenderAdjacentHours/);
  assert.match(overlaySrc, /deadline:\s*\.now\(\)\s*\+\s*0\.18/);
  assert.equal(/reloadIgnoringLocalCacheData/.test(overlaySrc), false, 'NOAARadarOverlay.swift must not bypass URLCache');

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
