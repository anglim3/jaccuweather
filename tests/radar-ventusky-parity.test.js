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

func approx(_ a: Double, _ b: Double, tol: Double = 1e-4) -> Bool {
    abs(a - b) <= tol
}

@main
struct RadarVentuskyParityCheck {
    static func main() {
        // 1. 9-variable 48h Open-Meteo URL generation
        let url = WeatherForecastGrid.buildForecastGridURL(
            minLat: 38.0,
            maxLat: 42.0,
            minLon: -76.0,
            maxLon: -72.0
        )!
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        check(comps.host == "api.open-meteo.com", "host")
        check(q["forecast_days"] == "2", "forecast_days=2")
        check(q["temperature_unit"] == "fahrenheit", "temperature_unit=fahrenheit")
        check(q["wind_speed_unit"] == "mph", "wind_speed_unit=mph")
        check(q["precipitation_unit"] == "inch", "precipitation_unit=inch")
        let expectedVars = "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,cloud_cover,precipitation"
        check(q["hourly"] == expectedVars, "hourly variables mismatch: \\(q["hourly"] ?? "")")
        check(q["latitude"]!.split(separator: ",").count == 49, "49 latitudes")
        check(q["longitude"]!.split(separator: ",").count == 49, "49 longitudes")

        // 2. Parse 49-point x 48-hour forecast JSON
        var timestamps: [String] = []
        for h in 0..<48 {
            let day = 20 + (h / 24)
            let hr = h % 24
            timestamps.append(String(format: "2026-12-%02dT%02d:00", day, hr))
        }
        let timeArrayJSON = String(data: try! JSONSerialization.data(withJSONObject: timestamps), encoding: .utf8)!

        var pointObjects: [String] = []
        for r in 0..<7 {
            for c in 0..<7 {
                // Create a clean high-pressure ridge on the west and low-pressure trough on the east
                // plus an interior local High at (r=2, c=2) and local Low at (r=4, c=4) for hour 0
                var temps: [Double] = []
                var feels: [Double] = []
                var hums: [Double] = []
                var wSpds: [Double] = []
                var wDirs: [Double] = []
                var wGusts: [Double] = []
                var press: [Double] = []
                var clouds: [Double] = []
                var precips: [Double] = []

                for h in 0..<48 {
                    let t = 40.0 + Double(r) * 2.0 + Double(c) * 1.0 + Double(h) * 0.25
                    temps.append(t)
                    feels.append(t - 4.0)
                    hums.append(50.0 + Double(c) * 5.0)
                    wSpds.append(10.0 + Double(h % 12))
                    wDirs.append(h == 0 ? 270.0 : 180.0) // W at h=0, S at h>0
                    wGusts.append(18.0 + Double(h % 12))
                    clouds.append(Double(r) * 12.0)
                    precips.append(r == 6 && c == 6 ? 0.25 : 0.0)

                    var p = 1012.0
                    if r == 2 && c == 2 {
                        p = 1024.0
                    } else if r == 4 && c == 4 {
                        p = 996.0
                    } else if c <= 2 {
                        p = 1016.0
                    } else if c >= 4 {
                        p = 1004.0
                    }
                    press.append(p)
                }

                func arr(_ vals: [Double]) -> String {
                    vals.map { String(format: "%.2f", $0) }.joined(separator: ",")
                }
                let obj = """
                {"hourly":{"time":\\(timeArrayJSON),"temperature_2m":[\\(arr(temps))],"apparent_temperature":[\\(arr(feels))],"relative_humidity_2m":[\\(arr(hums))],"wind_speed_10m":[\\(arr(wSpds))],"wind_direction_10m":[\\(arr(wDirs))],"wind_gusts_10m":[\\(arr(wGusts))],"pressure_msl":[\\(arr(press))],"cloud_cover":[\\(arr(clouds))],"precipitation":[\\(arr(precips))]}}
                """
                pointObjects.append(obj)
            }
        }
        let gridData = Data(("[" + pointObjects.joined(separator: ",") + "]").utf8)
        let grid = try! WeatherForecastGrid.parseOpenMeteoForecastGrid(
            data: gridData,
            minLat: 36.0,
            maxLat: 42.0,
            minLon: -78.0,
            maxLon: -72.0
        )
        check(grid.hours.count == 48, "48 hourly slices")
        check(grid.hourTimestamps.count == 48, "48 timestamps")

        // 3. Bilinear sampleWeather accuracy
        let mid = grid.sampleWeather(at: 39.0, lon: -75.0, hourIndex: 0)!
        // At r=3, c=3, h=0: temp = 40 + 3*2 + 3*1 = 49.0
        check(approx(mid.temperatureF, 49.0), "mid temp 49.0 got \\(mid.temperatureF)")
        check(approx(mid.apparentTemperatureF, 45.0), "mid feels 45.0 got \\(mid.apparentTemperatureF)")
        check(approx(mid.humidityPercent, 65.0), "mid humidity 65.0 got \\(mid.humidityPercent)")
        check(approx(mid.windSpeedMph, 10.0), "mid wind speed 10.0 got \\(mid.windSpeedMph)")
        check(mid.windCompass16 == "W", "mid wind compass W got \\(mid.windCompass16)")
        check(approx(mid.windGustsMph, 18.0), "mid gusts 18.0")
        check(approx(mid.pressureHpa, 1012.0), "mid pressure 1012.0 got \\(mid.pressureHpa)")
        check(grid.sampleWeather(at: 35.0, lon: -75.0, hourIndex: 0) == nil, "out of bounds returns nil")

        // 4. windField(forHour:) projection sync
        let windH0 = grid.windField(forHour: 0)!
        let windH5 = grid.windField(forHour: 5)!
        let w0 = windH0.sample(lat: 39.0, lon: -75.0)!
        let w5 = windH5.sample(lat: 39.0, lon: -75.0)!
        check(approx(w0.u, 10.0) && approx(w0.v, 0.0), "hour 0 west wind")
        check(approx(w5.u, 0.0) && approx(w5.v, 15.0), "hour 5 south wind speed 15")

        // 5. Marching squares isobar contour generation + H/L centers
        let isobarSet = grid.isobars(forHour: 0, stepHpa: 4)
        check(!isobarSet.contours.isEmpty, "isobars generated contours")
        check(isobarSet.contours.contains(where: { $0.pressureHpa == 1004 }), "has 1004 hPa contour")
        check(isobarSet.contours.contains(where: { $0.pressureHpa == 1016 }), "has 1016 hPa contour")
        check(isobarSet.contours.contains(where: { $0.pressureHpa == 1020 }), "has 1020 hPa contour")
        check(isobarSet.centers.contains(where: { $0.kind == .high && $0.pressureHpa == 1024 }), "detected High 1024 center")
        check(isobarSet.centers.contains(where: { $0.kind == .low && $0.pressureHpa == 996 }), "detected Low 996 center")

        // 6. Color-ramp interpolation
        let coldRGBA = WeatherMapLayer.temperature.rgba(for: -50)
        check(coldRGBA.r == 109 && coldRGBA.g == 40 && coldRGBA.b == 217, "clamped cold stop")
        let hotRGBA = WeatherMapLayer.temperature.rgba(for: 130)
        check(hotRGBA.r == 190 && hotRGBA.g == 24 && hotRGBA.b == 93, "clamped hot stop")
        let dryPrecip = WeatherMapLayer.forecastPrecip.rgba(for: 0.0)
        check(dryPrecip.a == 0, "0 precip is transparent")
        let clearCloud = WeatherMapLayer.cloudCover.rgba(for: 0.0)
        check(clearCloud.a == 0, "0 cloud cover is transparent")
        let midHum = WeatherMapLayer.humidity.rgba(for: 55.0)
        check(midHum.r == 34 && midHum.g == 197 && midHum.b == 94, "exact humidity stop at 55%")

        print("ok")
    }
}
`;

test('48h multi-variable forecast grid, bilinear sampling, color ramps, and isobars', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-ventusky-'));
  const checkFile = path.join(tmpDir, 'RadarVentuskyCheck.swift');
  const binary = path.join(tmpDir, 'radar-ventusky-check');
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

test('-demoVentusky flag gating, 48h timeline & point inspector wiring, and guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  assert.match(modelSrc, /ProcessInfo\.processInfo\.arguments\.contains\("-demoVentusky"\)/);
  assert.match(viewSrc, /NOAARadarCatalog\.isDemoVentuskyLaunch/);
  assert.match(viewSrc, /struct PointInspectorCard:\s*View/);
  assert.match(overlaySrc, /class WeatherHeatmapOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class WeatherForecastGridController/);
  assert.match(overlaySrc, /class IsobarOverlayController/);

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
