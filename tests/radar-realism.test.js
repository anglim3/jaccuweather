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
struct RadarRealismCheck {
    static func main() {
        // 1. SatelliteCloudLayer order and metadata
        check(SatelliteCloudLayer.allCases == [.off, .geoColor, .visible, .infrared], "layer order")
        check(SatelliteCloudLayer.geoColor.rawValue == "True Color", "geoColor rawValue")
        check(SatelliteCloudLayer.geoColor.shortLabel == "GOES Color", "geoColor shortLabel")
        check(SatelliteCloudLayer.geoColor.subtitle == "Sunlit clouds & night IR", "geoColor subtitle")
        check(SatelliteCloudLayer.geoColor.maximumZoom == 7, "geoColor maxZ 7")
        check(SatelliteCloudLayer.visible.maximumZoom == 10, "visible maxZ 10")
        check(SatelliteCloudLayer.infrared.maximumZoom == 10, "infrared maxZ 10")

        // 2. East / West sector selection + {z}/{y}/{x} order
        check(SatelliteCloudLayer.geoColor.gibsLayerID(longitude: -74.66) == "GOES-East_ABI_GeoColor", "east sector NJ")
        check(SatelliteCloudLayer.geoColor.gibsLayerID(longitude: -105.0) == "GOES-East_ABI_GeoColor", "east sector boundary")
        check(SatelliteCloudLayer.geoColor.gibsLayerID(longitude: -105.01) == "GOES-West_ABI_GeoColor", "west sector")
        check(
            SatelliteCloudLayer.geoColor.tileURLTemplate(longitude: -118.24, time: "2026-12-20T20:00:00Z")
                == "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/GOES-West_ABI_GeoColor/default/2026-12-20T20:00:00Z/GoogleMapsCompatible_Level7/{z}/{y}/{x}.png",
            "west geoColor timestamped URL"
        )
        check(
            SatelliteCloudLayer.visible.tileURLTemplate
                == "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch02/{z}/{x}/{y}.png",
            "ch02 visible URL"
        )
        check(
            SatelliteCloudLayer.infrared.tileURLTemplate
                == "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/goes_east_conus_ch13/{z}/{x}/{y}.png",
            "ch13 infrared URL"
        )

        // 3. GIBS domain XML expansion (PT10M interval + single range)
        let sampleXML = """
        <Domains xmlns:ows='http://www.opengis.net/ows/1.1'>
          <DimensionDomain>
            <ows:Identifier>time</ows:Identifier>
            <Domain>2026-12-20T18:20:00Z/2026-12-20T18:50:00Z/PT10M,2026-12-20T19:10:00Z/2026-12-20T19:10:00Z/PT10M</Domain>
          </DimensionDomain>
        </Domains>
        """
        let frames = GIBSSatelliteCatalog.parseDomainFrames(in: sampleXML)
        check(frames.count == 5, "expected 5 frames, got \\(frames.count)")
        check(frames.first?.stamp == "2026-12-20T18:20:00Z", "first stamp")
        check(frames.last?.stamp == "2026-12-20T19:10:00Z", "last stamp")
        check(GIBSSatelliteCatalog.parseDurationSeconds("PT10M") == 600, "PT10M")
        check(GIBSSatelliteCatalog.parseDurationSeconds("PT1H30M") == 5400, "PT1H30M")
        check(GIBSSatelliteCatalog.parseDomainFrames(in: "<Empty/>").isEmpty, "empty XML")

        // Nearest frame matching
        let target = NOAATime.date(from: "2026-12-20T18:46:00Z")!
        let nearest = GIBSSatelliteCatalog.nearestFrame(to: target, in: frames)
        check(nearest?.stamp == "2026-12-20T18:50:00Z", "nearest frame expected 18:50, got \\(nearest?.stamp ?? "nil")")

        // 4. Domain URL construction
        let s = NOAATime.date(from: "2026-12-20T18:00:00Z")!
        let e = NOAATime.date(from: "2026-12-20T21:00:00Z")!
        let dURL = GIBSSatelliteCatalog.domainURL(layer: "GOES-East_ABI_GeoColor", start: s, end: e)?.absoluteString ?? ""
        check(
            dURL == "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/1.0.0/GOES-East_ABI_GeoColor/default/GoogleMapsCompatible_Level7/all/2026-12-20T18:00:00Z--2026-12-20T21:00:00Z.xml",
            "domain URL got \\(dURL)"
        )

        // 5. Sun vector normalization and daytime direction
        let morningNJ = NOAATime.date(from: "2026-06-21T13:00:00Z")! // ~9 AM EDT
        let mv = CloudSunGeometry.sunVector(latitude: 40.58, longitude: -74.66, date: morningNJ)
        check(abs(hypot(mv.dx, mv.dy) - 1.0) < 0.001, "morning sun vector unit length")
        check(mv.dx > 0.2, "morning sun shines from east (+x), got \\(mv.dx)")

        let afternoonNJ = NOAATime.date(from: "2026-06-21T21:00:00Z")! // ~5 PM EDT
        let av = CloudSunGeometry.sunVector(latitude: 40.58, longitude: -74.66, date: afternoonNJ)
        check(abs(hypot(av.dx, av.dy) - 1.0) < 0.001, "afternoon sun vector unit length")
        check(av.dx < -0.2, "afternoon sun shines from west (-x), got \\(av.dx)")

        print("ok")
    }
}
`;

test('GOES GeoColor templates, GIBS XML parsing, and sun geometry', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-radar-realism-'));
  const checkFile = path.join(tmpDir, 'RadarRealismCheck.swift');
  const binary = path.join(tmpDir, 'radar-realism-check');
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

test('CloudTileProcessor, 3D realistic map, tiled radar, and guardrails', () => {
  const modelSrc = fs.readFileSync(modelPath, 'utf8');
  const overlaySrc = fs.readFileSync(overlayPath, 'utf8');
  const viewSrc = fs.readFileSync(viewPath, 'utf8');

  // 2.5D cloud processor + world-locked fBm + volumetric lighting + city-light suppression + per-tile pyramid
  assert.match(overlaySrc, /enum CloudTileProcessor/);
  assert.match(overlaySrc, /boxBlurPasses/);
  assert.match(overlaySrc, /billowyFBM3/);
  assert.match(overlaySrc, /cloudScaleFactor\s*=\s*1\.5/);
  assert.match(overlaySrc, /citySuppress/);
  assert.match(overlaySrc, /com\.jaccuweather\.cloud-tile-process/);
  assert.match(overlaySrc, /class TiledCloudOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class TiledCloudRenderer:\s*MKOverlayRenderer/);
  assert.match(overlaySrc, /class SlippyTileDiskCache/);
  assert.match(overlaySrc, /zoomTiers\(for:\s*state\.mode\.maximumZoom\)/);
  assert.match(overlaySrc, /maxZoom:\s*tierMax/);

  // Tiled slippy radar with CGContext .high interpolation (no CIContext blur overhead)
  assert.match(overlaySrc, /class TiledRadarOverlay:\s*NSObject,\s*MKOverlay/);
  assert.match(overlaySrc, /class TiledRadarRenderer:\s*MKOverlayRenderer/);
  assert.match(overlaySrc, /context\.interpolationQuality\s*=\s*\.high/);

  // Default satelliteOpacity and weatherMapOpacity set to 0.50
  assert.match(overlaySrc, /private var opacity:\s*Double\s*=\s*0\.50/);
  assert.match(viewSrc, /@State private var satelliteOpacity:\s*Double\s*=\s*0\.50/);
  assert.match(viewSrc, /@State private var weatherMapOpacity:\s*Double\s*=\s*0\.50/);

  // 3D realistic basemap + pitch/rotate + 3D toggle pill (text only, no SF Symbols)
  assert.match(viewSrc, /MKHybridMapConfiguration\(\)[\s\S]*elevationStyle\s*=\s*\.realistic/);
  assert.match(viewSrc, /MKImageryMapConfiguration\(\)[\s\S]*elevationStyle\s*=\s*\.realistic/);
  assert.match(viewSrc, /map\.isPitchEnabled\s*=\s*true/);
  assert.match(viewSrc, /map\.isRotateEnabled\s*=\s*true/);
  assert.match(viewSrc, /is3DPitchEnabled\s*\?\s*"3D"\s*:\s*"2D"/);
  assert.match(viewSrc, /pitch:\s*enabled\s*\?\s*58\s*:\s*0/);

  // DEBUG-only -demoClouds flag
  assert.match(modelSrc, /#if DEBUG[\s\S]*-demoClouds[\s\S]*#else[\s\S]*return false[\s\S]*#endif/);
  assert.match(viewSrc, /NOAARadarCatalog\.isDemoCloudsLaunch/);

  // 2x2 equal-size grid for the 4 satellite cloud layers
  assert.match(viewSrc, /LazyVGrid\(columns:\s*\[GridItem\(\.flexible\(\)/);

  // Untouched project.pbxproj
  const pbxDiff = execFileSync(
    'git',
    ['diff', 'origin/ios/main', '--', 'ios/Jaccuweather.xcodeproj/project.pbxproj'],
    { cwd: root, encoding: 'utf8' }
  );
  assert.equal(pbxDiff.trim(), '', 'project.pbxproj must remain untouched');
});
