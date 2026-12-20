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

const swiftCheckSource = `
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \\(message)\\n", stderr)
        exit(1)
    }
}

func approx(_ a: Double, _ b: Double, tol: Double = 1e-6) -> Bool {
    abs(a - b) <= tol
}

@main
struct RadarWindStreamlinesCheck {
    static func main() {
        // 1. Meteorological direction -> (u, v) conversion
        // 0 deg (North wind: blows FROM north TO south -> u = 0, v = -speed)
        let north = WindVector(speedMph: 20, directionDeg: 0)
        check(approx(north.u, 0) && approx(north.v, -20) && approx(north.speedMph, 20), "N wind vector failed")

        // 90 deg (East wind: blows FROM east TO west -> u = -speed, v = 0)
        let east = WindVector(speedMph: 15, directionDeg: 90)
        check(approx(east.u, -15) && approx(east.v, 0) && approx(east.speedMph, 15), "E wind vector failed")

        // 180 deg (South wind: blows FROM south TO north -> u = 0, v = +speed)
        let south = WindVector(speedMph: 12, directionDeg: 180)
        check(approx(south.u, 0) && approx(south.v, 12) && approx(south.speedMph, 12), "S wind vector failed")

        // 270 deg (West wind: blows FROM west TO east -> u = +speed, v = 0)
        let west = WindVector(speedMph: 25, directionDeg: 270)
        check(approx(west.u, 25) && approx(west.v, 0) && approx(west.speedMph, 25), "W wind vector failed")

        // 315 deg (NW wind: blows FROM NW TO SE -> u = +s*sqrt(2)/2, v = -s*sqrt(2)/2)
        let nw = WindVector(speedMph: 10, directionDeg: 315)
        let diag = 10.0 * sqrt(0.5)
        check(approx(nw.u, diag) && approx(nw.v, -diag), "NW wind vector failed")

        // 2. Bilinear interpolation accuracy on a 2x2 field
        let field2x2 = WindGridField(
            rows: 2,
            cols: 2,
            minLat: 30.0,
            maxLat: 40.0,
            minLon: -80.0,
            maxLon: -70.0,
            vectors: [
                WindVector(u: 0, v: 0, speedMph: 0),     // (30, -80)
                WindVector(u: 20, v: 0, speedMph: 20),   // (30, -70)
                WindVector(u: 0, v: 40, speedMph: 40),   // (40, -80)
                WindVector(u: 20, v: 40, speedMph: 44.7) // (40, -70)
            ]
        )
        let centerSample = field2x2.sample(lat: 35.0, lon: -75.0)!
        check(approx(centerSample.u, 10.0) && approx(centerSample.v, 20.0), "center bilinear interpolation failed")
        check(approx(centerSample.speedMph, hypot(10.0, 20.0)), "center interpolated speed failed")

        let quarterSample = field2x2.sample(lat: 32.5, lon: -77.5)!
        check(approx(quarterSample.u, 5.0) && approx(quarterSample.v, 10.0), "quarter bilinear interpolation failed")

        check(field2x2.sample(lat: 29.9, lon: -75.0) == nil, "out-of-bounds lat must return nil")
        check(field2x2.sample(lat: 35.0, lon: -80.1) == nil, "out-of-bounds lon must return nil")

        // 3. 7x7 Open-Meteo URL generation & JSON parsing
        let url = WindGridField.buildGridURL(minLat: 38.0, maxLat: 42.0, minLon: -76.0, maxLon: -72.0)!
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        check(comps.host == "api.open-meteo.com", "host must be api.open-meteo.com")
        check(comps.path == "/v1/forecast", "path must be /v1/forecast")

        let queryMap = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        check(queryMap["current"] == "wind_speed_10m,wind_direction_10m", "current query param")
        check(queryMap["wind_speed_unit"] == "mph", "wind_speed_unit=mph")

        let latParts = queryMap["latitude"]!.split(separator: ",").compactMap { Double($0) }
        let lonParts = queryMap["longitude"]!.split(separator: ",").compactMap { Double($0) }
        check(latParts.count == 49, "expected 49 latitudes, got \\(latParts.count)")
        check(lonParts.count == 49, "expected 49 longitudes, got \\(lonParts.count)")
        check(approx(latParts.first!, 38.0, tol: 1e-4) && approx(latParts.last!, 42.0, tol: 1e-4), "lat endpoints")
        check(approx(lonParts.first!, -76.0, tol: 1e-4) && approx(lonParts.last!, -72.0, tol: 1e-4), "lon endpoints")

        var jsonItems: [String] = []
        for idx in 0..<49 {
            let speed = 10.0 + Double(idx % 7) * 2.0
            let dir = 270.0
            jsonItems.append("{\\"current\\":{\\"wind_speed_10m\\":\\(speed),\\"wind_direction_10m\\":\\(dir)}}")
        }
        let jsonData = Data(("[" + jsonItems.joined(separator: ",") + "]").utf8)
        let parsed = try! WindGridField.parseOpenMeteoGrid(
            data: jsonData,
            minLat: 38.0,
            maxLat: 42.0,
            minLon: -76.0,
            maxLon: -72.0
        )
        check(parsed.rows == 7 && parsed.cols == 7 && parsed.vectors.count == 49, "parsed 7x7 vector count")
        let s0 = parsed.sample(lat: 40.0, lon: -74.0)!
        check(approx(s0.u, 16.0, tol: 1e-4) && approx(s0.v, 0.0, tol: 1e-4), "parsed center sample expected u=16, got \\(s0)")

        // 4. Wide-zoom and polar clamping
        let wideURL = WindGridField.buildGridURL(minLat: -95.0, maxLat: 95.0, minLon: -260.0, maxLon: 260.0)!
        let wideComps = URLComponents(url: wideURL, resolvingAgainstBaseURL: false)!
        let wideMap = Dictionary(uniqueKeysWithValues: (wideComps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let wideLats = wideMap["latitude"]!.split(separator: ",").compactMap { Double($0) }
        let wideLons = wideMap["longitude"]!.split(separator: ",").compactMap { Double($0) }
        check(wideLats.allSatisfy { $0 >= -85.0 && $0 <= 85.0 }, "latitudes clamped to -85..85")
        check(wideLons.allSatisfy { $0 >= -180.0 && $0 <= 180.0 }, "longitudes clamped to -180..180")

        let paddedWide = WindGridField.viewportGridBounds(
            centerLat: 84.0,
            centerLon: 175.0,
            latDelta: 40.0,
            lonDelta: 420.0,
            paddingFraction: 0.10
        )
        check(paddedWide.minLat >= -85.0 && paddedWide.maxLat <= 85.0, "padded wide bounds clamped in lat")
        check((paddedWide.maxLon - paddedWide.minLon) <= WindGridField.maxLongitudeSpan, "padded wide bounds clamped in lon span")

        // Antimeridian URL wraps longitudes cleanly while keeping sample continuity
        let antiURL = WindGridField.buildGridURL(minLat: -10.0, maxLat: 10.0, minLon: 170.0, maxLon: 190.0)!
        let antiComps = URLComponents(url: antiURL, resolvingAgainstBaseURL: false)!
        let antiMap = Dictionary(uniqueKeysWithValues: (antiComps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let antiLons = antiMap["longitude"]!.split(separator: ",").compactMap { Double($0) }
        check(antiLons.allSatisfy { $0 >= -180.0 && $0 <= 180.0 }, "antimeridian longitudes normalized to -180..180")

        print("ok")
    }
}
`;

test('WindVector math, bilinear sampling, 7x7 Open-Meteo grid URL/JSON, and wide-zoom clamping', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-wind-'));
  const checkFile = path.join(tmpDir, 'RadarWindCheck.swift');
  const binary = path.join(tmpDir, 'radar-wind-check');
  try {
    fs.writeFileSync(checkFile, swiftCheckSource, 'utf8');
    const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
    execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, modelPath, checkFile], {
      cwd: root,
      stdio: 'pipe',
    });
    const output = execFileSync(binary, { encoding: 'utf8' });
    assert.match(output, /ok/);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('CADisplayLink lifecycle, -demoWind flag, UI controls, and radar guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  // -demoWind launch argument only activates when explicitly passed
  assert.match(modelSrc, /ProcessInfo\.processInfo\.arguments\.contains\("-demoWind"\)/);
  assert.match(viewSrc, /NOAARadarCatalog\.isDemoWindLaunch/);
  assert.match(viewSrc, /Open-Meteo/);
  assert.match(viewSrc, /10m surface wind · mph/);

  // WindStreamlineOverlayView pass-through and CADisplayLink lifecycle cleanup
  assert.match(overlaySrc, /class WindStreamlineOverlayView:\s*UIView/);
  assert.match(overlaySrc, /isUserInteractionEnabled\s*=\s*false/);
  assert.match(overlaySrc, /CADisplayLink/);
  assert.match(overlaySrc, /displayLink\?\.invalidate\(\)/);
  assert.match(overlaySrc, /willResignActiveNotification/);
  assert.match(overlaySrc, /didBecomeActiveNotification/);
  assert.match(overlaySrc, /deinit\s*\{[\s\S]*stopDisplayLink\(\)/);

  // Guardrails across all 3 radar files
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
