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
struct RadarTropicalSatelliteCheck {
    static func main() {
        // 1. GOES Satellite tile URLs
        check(SatelliteCloudLayer.off.tileURLTemplate == nil, "off has nil template")
        check(
            SatelliteCloudLayer.geoColor.tileURLTemplate(longitude: -75, time: "default")
                == "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/GOES-East_ABI_GeoColor/default/default/GoogleMapsCompatible_Level7/{z}/{y}/{x}.png",
            "geoColor east template"
        )
        check(
            SatelliteCloudLayer.geoColor.tileURLTemplate(longitude: -118, time: "default")
                == "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/GOES-West_ABI_GeoColor/default/default/GoogleMapsCompatible_Level7/{z}/{y}/{x}.png",
            "geoColor west template"
        )
        check(
            SatelliteCloudLayer.infrared.tileURLTemplate
                == "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch13/{z}/{x}/{y}.png",
            "infrared template"
        )
        check(
            SatelliteCloudLayer.visible.tileURLTemplate
                == "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch02/{z}/{x}/{y}.png",
            "visible template"
        )

        // 2. NHC MapServer GeoJSON query URLs
        for (layer, expectedID) in [
            (NHCTropicalEndpoint.LayerID.potentialDevelopment, 3),
            (.forecastPoints, 5),
            (.forecastTrack, 6),
            (.forecastCone, 7),
            (.watchWarning, 8),
            (.pastTrack, 11),
            (.windField, 16)
        ] {
            let url = NHCTropicalEndpoint.queryURL(layer: layer).absoluteString
            check(
                url == "https://mapservices.weather.noaa.gov/tropical/rest/services/tropical/NHC_tropical_weather_summary/MapServer/\\(expectedID)/query?where=1%3D1&outFields=*&f=geojson",
                "unexpected URL for layer \\(expectedID): \\(url)"
            )
        }

        // 3. Empty off-season responses across all 7 layers
        let emptyJSON = Data("{\\"type\\":\\"FeatureCollection\\",\\"features\\":[]}".utf8)
        var offSeason = TropicalWeatherBundle()
        for layer in NHCTropicalEndpoint.LayerID.allCases {
            try! NHCTropicalParser.parseLayer(layer, data: emptyJSON, into: &offSeason)
        }
        check(offSeason.isEmpty, "off-season bundle must be empty")
        check(offSeason.activeSystemCount == 0, "off-season active count 0")
        check(offSeason.statusSummary == "No active tropical systems", "off-season status copy")

        // 4. Demo bundle parses all 7 layers cleanly
        let demo = NHCTropicalParser.demoBundle
        check(!demo.isEmpty, "demo bundle non-empty")
        check(demo.cones.count == 1, "1 forecast cone")
        check(demo.forecastTracks.count == 1, "1 forecast track")
        check(demo.pastTracks.count == 1, "1 past track")
        check(demo.windFields.count == 3, "3 wind field radii polygons")
        check(demo.watchWarnings.count == 2, "2 watch/warning segments")
        check(demo.sevenDayOutlooks.count == 1, "1 seven-day outlook polygon")
        check(demo.forecastPoints.count == 4, "4 forecast points")
        check(demo.activeStormCount == 1, "1 active storm")
        check(demo.activeSystemCount == 2, "2 active systems (1 storm + 1 outlook)")
        check(demo.statusSummary == "2 active", "status summary '2 active'")

        // 5. kt -> mph conversion, category classification, motion, and 12h time
        check(NHCTropicalParser.knotsToMph(105) == 121, "105 kt -> 121 mph, got \\(NHCTropicalParser.knotsToMph(105))")
        check(NHCTropicalParser.knotsToMph(55) == 63, "55 kt -> 63 mph")
        check(NHCTropicalParser.knotsToMph(30) == 35, "30 kt -> 35 mph")

        let currentPoint = demo.forecastPoints[0]
        check(currentPoint.isCurrentCenter, "tau 0 is current center")
        check(currentPoint.category == .hurricane3, "Cat 3 classification")
        check(currentPoint.category.shortBadge == "Cat 3", "Cat 3 badge")
        check(currentPoint.mapBadgeLabel == "Hurricane Elena · Cat 3", "current hurricane pin label got \\(currentPoint.mapBadgeLabel)")
        check(demo.forecastPoints[1].mapBadgeLabel == "+24h Cat 3", "+24h pin label got \\(demo.forecastPoints[1].mapBadgeLabel)")
        check(demo.forecastPoints[2].mapBadgeLabel == "+48h Cat 2", "+48h pin label got \\(demo.forecastPoints[2].mapBadgeLabel)")
        check(demo.forecastPoints[3].mapBadgeLabel == "+72h TS", "+72h pin label got \\(demo.forecastPoints[3].mapBadgeLabel)")
        check(currentPoint.maxWindMph == 121, "121 mph max wind")
        check(currentPoint.gustMph == 150, "150 mph gust")
        check(currentPoint.mslpMb == 954, "954 mb pressure")
        check(currentPoint.motionSummary == "NW at 14 mph", "motion summary got \\(currentPoint.motionSummary ?? "nil")")
        check(currentPoint.timeLabel12h == "Sep 25, 6:00 PM", "12h valid time got \\(currentPoint.timeLabel12h ?? "nil")")

        let tsCenter = TropicalForecastPoint(
            id: "ts-0",
            stormName: "ALBERTO",
            stormNumber: 1,
            basin: "AL",
            stormType: "TS",
            category: .tropicalStorm,
            coordinate: GeoCoordinate(latitude: 24.0, longitude: -90.0),
            tauHours: 0,
            maxWindKt: 45,
            gustKt: 55,
            mslpMb: 998,
            motionDegrees: 270,
            motionSpeedKt: 10,
            advisoryNumber: "3",
            timeLabel12h: nil
        )
        check(tsCenter.mapBadgeLabel == "TS Alberto", "TS current pin label got \\(tsCenter.mapBadgeLabel)")

        let tdCenter = TropicalForecastPoint(
            id: "td-0",
            stormName: "TWO",
            stormNumber: 2,
            basin: "AL",
            stormType: "TD",
            category: .depression,
            coordinate: GeoCoordinate(latitude: 20.0, longitude: -60.0),
            tauHours: 0,
            maxWindKt: 30,
            gustKt: nil,
            mslpMb: 1007,
            motionDegrees: 290,
            motionSpeedKt: 12,
            advisoryNumber: "1",
            timeLabel12h: nil
        )
        check(tdCenter.mapBadgeLabel == "TD Two", "TD current pin label got \\(tdCenter.mapBadgeLabel)")

        check(demo.activeStormSummaries.count == 1, "1 active storm summary")
        check(demo.activeStormSummaries[0].id == currentPoint.id, "summary picks tau 0 point")

        // 6. 7-day outlook centroid & label formatting
        check(demo.sevenDayOutlookItems.count == 1, "1 demo 7-day outlook item")
        let demoOutlook = demo.sevenDayOutlookItems[0]
        check(demoOutlook.mapBadgeLabel == "7-Day Outlook · 60%", "demo outlook label got \\(demoOutlook.mapBadgeLabel)")
        check(demoOutlook.centroid.latitude > 22.0 && demoOutlook.centroid.latitude < 24.8, "centroid lat inside polygon")
        check(demoOutlook.centroid.longitude > -89.5 && demoOutlook.centroid.longitude < -85.4, "centroid lon inside polygon")

        let outlookSquareJSON = Data("""
        {
          "type": "FeatureCollection",
          "features": [
            {
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [[
                  [-80.0, 20.0], [-76.0, 20.0], [-76.0, 24.0], [-80.0, 24.0], [-80.0, 20.0]
                ]]
              },
              "properties": { "basin": "AL", "prob7day": "40", "risk7day": "Medium" }
            },
            {
              "type": "Feature",
              "geometry": {
                "type": "Polygon",
                "coordinates": [[
                  [-70.0, 15.0], [-68.0, 15.0], [-68.0, 17.0], [-70.0, 17.0], [-70.0, 15.0]
                ]]
              },
              "properties": { "basin": "AL", "risk7day": "Low" }
            }
          ]
        }
        """.utf8)
        var outlookBundle = TropicalWeatherBundle()
        try! NHCTropicalParser.parseLayer(.potentialDevelopment, data: outlookSquareJSON, into: &outlookBundle)
        check(outlookBundle.sevenDayOutlookItems.count == 2, "2 outlook items parsed")
        let firstOutlook = outlookBundle.sevenDayOutlookItems[0]
        check(abs(firstOutlook.centroid.latitude - 22.0) < 0.01, "square centroid lat 22.0 got \\(firstOutlook.centroid.latitude)")
        check(abs(firstOutlook.centroid.longitude - (-78.0)) < 0.01, "square centroid lon -78.0 got \\(firstOutlook.centroid.longitude)")
        check(firstOutlook.mapBadgeLabel == "7-Day Outlook · 40%", "numeric prob formatted with % got \\(firstOutlook.mapBadgeLabel)")
        let secondOutlook = outlookBundle.sevenDayOutlookItems[1]
        check(secondOutlook.mapBadgeLabel == "7-Day Outlook", "missing prob falls back to 7-Day Outlook got \\(secondOutlook.mapBadgeLabel)")

        // Category edge cases across TD, TS, Cat 1..Cat 5
        check(TropicalCategory.classify(stormType: "TD", ssnum: 0, maxWindKt: 30) == .depression, "TD")
        check(TropicalCategory.classify(stormType: "TS", ssnum: 0, maxWindKt: 50) == .tropicalStorm, "TS")
        check(TropicalCategory.classify(stormType: "HU", ssnum: 1, maxWindKt: 70) == .hurricane1, "Cat 1")
        check(TropicalCategory.classify(stormType: "HU", ssnum: 2, maxWindKt: 90) == .hurricane2, "Cat 2")
        check(TropicalCategory.classify(stormType: "HU", ssnum: 3, maxWindKt: 105) == .hurricane3, "Cat 3")
        check(TropicalCategory.classify(stormType: "HU", ssnum: 4, maxWindKt: 125) == .hurricane4, "Cat 4")
        check(TropicalCategory.classify(stormType: "HU", ssnum: 5, maxWindKt: 145) == .hurricane5, "Cat 5")
        check(TropicalCategory.classify(stormType: nil, ssnum: nil, maxWindKt: 140) == .hurricane5, "fallback Cat 5")

        // MultiPolygon cone + MultiLineString track parsing
        let multiJSON = Data("""
        {
          "type": "FeatureCollection",
          "features": [
            {
              "type": "Feature",
              "geometry": {
                "type": "MultiPolygon",
                "coordinates": [
                  [[[-75.0, 20.0], [-74.0, 20.0], [-74.0, 21.0], [-75.0, 20.0]]],
                  [[[-73.0, 22.0], [-72.0, 22.0], [-72.0, 23.0], [-73.0, 22.0]]]
                ]
              },
              "properties": { "stormname": "TEST" }
            }
          ]
        }
        """.utf8)
        var multiBundle = TropicalWeatherBundle()
        try! NHCTropicalParser.parseLayer(.forecastCone, data: multiJSON, into: &multiBundle)
        check(multiBundle.cones.count == 1 && multiBundle.cones[0].polygons.count == 2, "MultiPolygon cone parsed")

        let multiLineJSON = Data("""
        {
          "type": "FeatureCollection",
          "features": [
            {
              "type": "Feature",
              "geometry": {
                "type": "MultiLineString",
                "coordinates": [
                  [[-75.0, 20.0], [-76.0, 21.0]],
                  [[-76.0, 21.0], [-77.0, 22.0]]
                ]
              },
              "properties": { "stormname": "TEST" }
            }
          ]
        }
        """.utf8)
        try! NHCTropicalParser.parseLayer(.forecastTrack, data: multiLineJSON, into: &multiBundle)
        check(multiBundle.forecastTracks.count == 1 && multiBundle.forecastTracks[0].coordinates.count == 2, "MultiLineString track parsed")

        print("ok")
    }
}
`;

test('GOES satellite tile templates and NHC tropical GeoJSON parsing', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-tropical-'));
  const checkFile = path.join(tmpDir, 'RadarTropicalCheck.swift');
  const binary = path.join(tmpDir, 'radar-tropical-check');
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

test('satellite z-ordering, -demoTropical flag, and UI/code guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  // Satellite sits below radar overlay (custom tiled MKOverlay/MKOverlayRenderer)
  assert.match(overlaySrc, /class TiledCloudOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /insertOverlay\(overlay,\s*below:\s*radarOverlay\)/);
  assert.match(overlaySrc, /insertOverlay\(overlay,\s*above:\s*sat\)/);

  // -demoTropical flag exists and only triggers on explicit launch arg
  assert.match(modelSrc, /ProcessInfo\.processInfo\.arguments\.contains\("-demoTropical"\)/);
  assert.match(viewSrc, /NOAARadarCatalog\.isDemoTropicalLaunch/);

  // Tappable Tropical summary sheet and 7-day outlook annotations
  assert.match(viewSrc, /struct TropicalSummarySheet:\s*View/);
  assert.match(viewSrc, /TropicalOutlookAnnotation/);
  assert.match(overlaySrc, /class TropicalOutlookAnnotationView:\s*MKAnnotationView/);
  assert.match(overlaySrc, /point\.mapBadgeLabel/);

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
