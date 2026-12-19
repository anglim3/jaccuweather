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

@main
struct RadarProCheck {
    static func main() {
        // 1. Multi-layer NOAA endpoints and Echo Tops CONUS-only guard
        check(
            NOAARadarProduct.baseReflectivity.endpoint(for: .conus)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/conus/conus_bref_qcd/ows",
            "conus bref endpoint"
        )
        check(
            NOAARadarProduct.compositeReflectivity.endpoint(for: .caribbean)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/carib/carib_cref_qcd/ows",
            "carib cref endpoint"
        )
        check(
            NOAARadarProduct.precipType.endpoint(for: .alaska)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/alaska/alaska_pcpn_typ/ows",
            "alaska pcpn endpoint"
        )
        check(
            NOAARadarProduct.precipType.endpoint(for: .hawaii)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/hawaii/hawaii_pcpn_typ/ows",
            "hawaii pcpn endpoint"
        )
        check(
            NOAARadarProduct.precipType.endpoint(for: .guam)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/guam/guam_pcpn_typ/ows",
            "guam pcpn endpoint"
        )
        check(NOAARadarProduct.echoTops.isAvailable(for: .conus), "echo tops available in CONUS")
        check(
            NOAARadarProduct.echoTops.endpoint(for: .conus)?.absoluteString
                == "https://opengeo.ncep.noaa.gov/geoserver/conus/conus_neet_v18/ows",
            "conus echo tops endpoint"
        )
        for outside in [NOAAMosaic.alaska, .hawaii, .caribbean, .guam] {
            check(!NOAARadarProduct.echoTops.isAvailable(for: outside), "echo tops disabled for \\(outside.title)")
            check(NOAARadarProduct.echoTops.layerID(for: outside) == nil, "echo tops nil layer outside CONUS")
            check(NOAARadarProduct.echoTops.endpoint(for: outside) == nil, "echo tops nil endpoint outside CONUS")
            check(NOAARadarProduct.echoTops.capabilitiesURL(for: outside) == nil, "echo tops nil capabilities outside CONUS")
            check(NOAARadarProduct.availableProducts(for: outside).count == 3, "3 products outside CONUS")
        }
        check(NOAARadarProduct.availableProducts(for: .conus).count == 4, "4 products in CONUS")

        // 2. NWS GeoJSON Polygon & MultiPolygon parsing, null geometry handling, and severity styling
        let geoJSON = """
        {
          "type": "FeatureCollection",
          "features": [
            {
              "id": "tor-1",
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [
                  [[-75.0, 40.0], [-74.0, 40.0], [-74.0, 41.0], [-75.0, 41.0], [-75.0, 40.0]],
                  [[-74.6, 40.4], [-74.4, 40.4], [-74.4, 40.6], [-74.6, 40.6], [-74.6, 40.4]]
                ]
              },
              "properties": {
                "id": "urn:oid:tor-1",
                "event": "Tornado Warning",
                "severity": "Extreme",
                "urgency": "Immediate",
                "effective": "2026-12-19T14:30:00-05:00",
                "expires": "2026-12-19T15:15:00-05:00",
                "areaDesc": "Somerset, NJ",
                "headline": "Tornado Warning issued"
              }
            },
            {
              "id": "ffw-1",
              "type": "Feature",
              "geometry": {
                "type": "MultiPolygon",
                "coordinates": [
                  [[[-76.0, 39.0], [-75.5, 39.0], [-75.5, 39.5], [-76.0, 39.5], [-76.0, 39.0]]],
                  [[[-74.8, 40.5], [-74.2, 40.5], [-74.2, 40.9], [-74.8, 40.9], [-74.8, 40.5]]]
                ]
              },
              "properties": {
                "id": "urn:oid:ffw-1",
                "event": "Flash Flood Warning",
                "severity": "Severe",
                "effective": "2026-12-19T08:05:00-05:00",
                "ends": "2026-12-19T18:00:00-05:00",
                "areaDesc": "Hunterdon, NJ"
              }
            },
            {
              "id": "null-geom",
              "type": "Feature",
              "geometry": null,
              "properties": {
                "id": "urn:oid:null-geom",
                "event": "Severe Thunderstorm Watch",
                "severity": "Severe"
              }
            },
            {
              "id": "wsw-1",
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [
                  [[-80.0, 42.0], [-79.0, 42.0], [-79.0, 43.0], [-80.0, 43.0], [-80.0, 42.0]]
                ]
              },
              "properties": {
                "id": "urn:oid:wsw-1",
                "event": "Winter Storm Warning",
                "severity": "Moderate"
              }
            },
            {
              "id": "wind-1",
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [
                  [[-82.0, 35.0], [-81.0, 35.0], [-81.0, 36.0], [-82.0, 36.0], [-82.0, 35.0]]
                ]
              },
              "properties": {
                "id": "urn:oid:wind-1",
                "event": "High Wind Warning",
                "severity": "Moderate"
              }
            },
            {
              "id": "other-1",
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [
                  [[-85.0, 32.0], [-84.0, 32.0], [-84.0, 33.0], [-85.0, 33.0], [-85.0, 32.0]]
                ]
              },
              "properties": {
                "id": "urn:oid:other-1",
                "event": "Special Weather Statement",
                "severity": "Minor"
              }
            }
          ]
        }
        """

        let alerts = try! NWSRadarAlertsParser.parse(data: Data(geoJSON.utf8))
        check(alerts.count == 5, "expected 5 polygon alerts (null geometry skipped), got \\(alerts.count)")

        let tor = alerts[0]
        check(tor.category == .tornado, "tornado category")
        check(tor.category.rgb.r > 0.8 && tor.category.rgb.g < 0.4, "tornado red color")
        check(tor.effectiveClock == "Dec 19, 2:30 PM", "12h effective clock got \\(tor.effectiveClock ?? "nil")")
        check(tor.expiresClock == "Dec 19, 3:15 PM", "12h expires clock got \\(tor.expiresClock ?? "nil")")
        check(tor.contains(GeoCoordinate(latitude: 40.2, longitude: -74.5)), "point inside outer ring")
        check(!tor.contains(GeoCoordinate(latitude: 40.5, longitude: -74.5)), "point inside hole excluded")
        check(!tor.contains(GeoCoordinate(latitude: 42.0, longitude: -74.5)), "point outside excluded")

        let ffw = alerts[1]
        check(ffw.category == .flood, "flood category")
        check(ffw.category.rgb.g > 0.6, "flood green color")
        check(ffw.polygons.count == 2, "multipolygon has 2 polygons")
        check(ffw.contains(GeoCoordinate(latitude: 40.7, longitude: -74.5)), "point in second multipolygon")

        check(RadarAlertCategory.classify(event: "Severe Thunderstorm Warning") == .severeThunderstorm, "svr tstorm")
        check(alerts[2].category == .winter && alerts[2].category.rgb.b > 0.8, "winter cyan/blue")
        check(alerts[3].category == .windHeat, "wind gold")
        check(alerts[4].category == .other, "other purple")

        // Overlapping hit test gives Tornado priority over Flood at (40.7, -74.5)
        let hit = NWSRadarAlertsParser.hitTest(alerts: alerts, at: GeoCoordinate(latitude: 40.7, longitude: -74.5))
        check(hit?.id == "urn:oid:tor-1", "tornado wins overlap priority")

        // Visible region intersection
        let njRegion = RadarBounds(minLat: 39.8, maxLat: 41.2, minLon: -75.2, maxLon: -73.8)
        let inNJ = NWSRadarAlertsParser.visibleAlerts(in: alerts, region: njRegion)
        check(inNJ.count == 2, "2 alerts intersect NJ region, got \\(inNJ.count)")
        check(inNJ.first?.id == "urn:oid:tor-1", "tornado sorted first in visible alerts")

        // 3. Haversine distance & 16-point compass bearing math
        let branchburg = GeoCoordinate(latitude: 40.576, longitude: -74.696)
        check(RadarGeoMath.distanceKilometers(from: branchburg, to: branchburg) < 0.0001, "zero distance")

        let wnwTarget = GeoCoordinate(latitude: 40.653, longitude: -74.940)
        let miles = RadarGeoMath.distanceMiles(from: branchburg, to: wnwTarget)
        check(miles > 12.5 && miles < 15.5, "WNW distance miles expected ~14, got \\(miles)")
        let calloutMi = RadarGeoMath.distanceCallout(from: branchburg, to: wnwTarget, placeName: "Branchburg", useMetric: false)
        check(calloutMi == "14 mi WNW of Branchburg", "expected '14 mi WNW of Branchburg', got '\\(calloutMi)'")
        let calloutKm = RadarGeoMath.distanceCallout(from: branchburg, to: wnwTarget, placeName: "Branchburg", useMetric: true)
        check(calloutKm.hasSuffix(" km WNW of Branchburg"), "expected metric suffix, got '\\(calloutKm)'")

        let expected16 = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        for (idx, label) in expected16.enumerated() {
            let deg = Double(idx) * 22.5
            check(RadarGeoMath.compassBearing16(degrees: deg) == label, "bearing \\(deg) expected \\(label)")
        }
        check(RadarGeoMath.compassBearing16(degrees: 359.0) == "N", "wrap 359 -> N")

        // 4. 1h / 2h / 3h frame windowing
        let anchor = Date(timeIntervalSince1970: 1_766_180_000)
        let frames: [NOAARadarCatalog.Frame] = (0...45).map { step in
            let offsetMinutes = (45 - step) * 4
            let date = anchor.addingTimeInterval(TimeInterval(-offsetMinutes * 60))
            return NOAARadarCatalog.Frame(stamp: "frame-\\(step)", time: date)
        }
        let oneHour = RadarLoopWindow.oneHour.filter(frames)
        let twoHours = RadarLoopWindow.twoHours.filter(frames)
        let threeHours = RadarLoopWindow.threeHours.filter(frames)
        check(oneHour.count == 16, "1h window expected 16 frames, got \\(oneHour.count)")
        check(twoHours.count == 31, "2h window expected 31 frames, got \\(twoHours.count)")
        check(threeHours.count == 46, "3h window expected 46 frames, got \\(threeHours.count)")
        check(oneHour.last?.stamp == "frame-45", "1h keeps newest frame")

        // 5. Relative frame label formatting
        let liveLabel = NOAATime.relativeLabel(for: anchor, latest: anchor, localTime: "6:24 PM")
        check(liveLabel.isLive && liveLabel.text == "LIVE · 6:24 PM", "live label")
        let pastLabel = NOAATime.relativeLabel(
            for: anchor.addingTimeInterval(-20 * 60),
            latest: anchor,
            localTime: "6:04 PM"
        )
        check(!pastLabel.isLive && pastLabel.text == "-20m · 6:04 PM", "past label got \\(pastLabel.text)")

        print("ok")
    }
}
`;

test('radar pro model, NOAA multi-layer, NWS alerts, distance/bearing, and loop windows', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-pro-'));
  const checkFile = path.join(tmpDir, 'RadarProCheck.swift');
  const binary = path.join(tmpDir, 'radar-pro-check');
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

test('radar Swift files use zero SF Symbols, zero gradients, and keep Foundation-only model', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  for (const [name, src] of [
    ['NOAARadarModel.swift', modelSrc],
    ['NOAARadarOverlay.swift', overlaySrc],
    ['RadarView.swift', viewSrc],
  ]) {
    assert.equal(/systemName/.test(src), false, `${name} must not use systemName`);
    assert.equal(/systemImage/.test(src), false, `${name} must not use systemImage`);
    assert.equal(/symbolName/.test(src), false, `${name} must not use symbolName`);
    assert.equal(/(Linear|Radial|Angular)Gradient/.test(src), false, `${name} must not use gradients`);
  }

  // NOAARadarModel.swift must remain Foundation-only so swiftc tests run without UIKit/SwiftUI/MapKit.
  const imports = modelSrc.match(/^import\s+\w+/gm) || [];
  assert.deepEqual(imports, ['import Foundation']);

  // 12-hour clock and credit identifier preserved in RadarView.swift
  assert.match(viewSrc, /dateFormat = "h:mm a"/);
  assert.match(viewSrc, /accessibilityIdentifier\("noaa-radar-credit"\)/);
  assert.match(viewSrc, /NOAA \/ NWS MRMS/);
});
