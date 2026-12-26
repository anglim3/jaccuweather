const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const root = path.resolve(__dirname, '..');
const ios = path.join(root, 'ios');
const widgetSource = fs.readFileSync(path.join(ios, 'JaccuweatherWidgets/ConditionsWidget.swift'), 'utf8');
const pbxproj = fs.readFileSync(path.join(ios, 'Jaccuweather.xcodeproj/project.pbxproj'), 'utf8');
const generator = fs.readFileSync(path.join(ios, 'scripts/generate-xcodeproj.js'), 'utf8');
const meteoconDir = path.join(ios, 'JaccuweatherWidgets/Meteocons');
const logicPath = path.join(ios, 'Jaccuweather/Resources/Logic/jaccuweather-logic.js');

function loadLogic() {
  const sandbox = { console, setTimeout, clearTimeout };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(logicPath, 'utf8'), sandbox);
  return sandbox.JaccuweatherLogic;
}

function swiftMapping() {
  const binary = path.join('/tmp', 'widget-meteocon-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', [
    'swiftc', '-sdk', sdk, '-o', binary,
    path.join(ios, 'Shared/WidgetTimelinePlan.swift'),
    path.join(ios, 'Shared/WidgetSnapshot.swift'),
    path.join(root, 'tests/widget-meteocon-check.swift')
  ], { cwd: root, stdio: 'pipe' });
  return execFileSync(binary, { encoding: 'utf8' });
}

test('WMO code and isDay pick the same Meteocon file the app does', () => {
  const output = swiftMapping();
  assert.match(output, /ok/);
  const rows = output.split('\n').filter((line) => line.startsWith('{')).map((line) => JSON.parse(line));
  assert.ok(rows.length >= 60);
  const logic = loadLogic();
  for (const { code, isDay, file } of rows) {
    // The widget skips the optional precip downgrade, so only the code and isDay matter.
    const expected = logic.getWeatherIconFile(code, isDay).replace(/\.svg$/, '');
    assert.equal(file, expected, `code ${code} isDay ${isDay}`);
    assert.ok(fs.existsSync(path.join(meteoconDir, `${file}.png`)), `${file}.png is bundled`);
  }
  const pick = (code, isDay) => rows.find((r) => r.code === code && r.isDay === isDay).file;
  assert.equal(pick(0, true), 'clear-day');
  assert.equal(pick(0, false), 'clear-night');
  assert.equal(pick(2, true), 'partly-cloudy-day');
  assert.equal(pick(2, false), 'partly-cloudy-night');
  assert.equal(pick(61, true), 'partly-cloudy-day-rain');
  assert.equal(pick(63, false), 'overcast-night-rain');
  assert.equal(pick(75, true), 'extreme-day-snow');
  assert.equal(pick(95, false), 'thunderstorms-night-rain');
  assert.equal(pick(45, true), 'fog-day');
  assert.equal(pick(null, true), 'clear-day');
});

test('Meteocon PNGs are 192 by 192 and every one is used by the table', () => {
  const files = fs.readdirSync(meteoconDir).filter((f) => f.endsWith('.png'));
  assert.ok(files.length >= 30);
  for (const file of files) {
    const data = fs.readFileSync(path.join(meteoconDir, file));
    assert.equal(data.readUInt32BE(16), 192, file);
    assert.equal(data.readUInt32BE(20), 192, file);
  }
  const used = new Set(swiftMapping().split('\n').filter((l) => l.startsWith('{')).map((l) => JSON.parse(l).file + '.png'));
  for (const file of files) assert.ok(used.has(file), `${file} is not reachable from the code table`);
});

test('iPhone widget uses Meteocons and navy glass, not SF Symbols, WebKit, or gradients', () => {
  assert.doesNotMatch(widgetSource, /Image\(systemName/);
  assert.doesNotMatch(widgetSource, /systemName:/);
  assert.doesNotMatch(widgetSource, /symbolName\)/);
  assert.doesNotMatch(widgetSource, /SVGIconView|WKWebView|import WebKit/);
  assert.doesNotMatch(widgetSource, /LinearGradient|RadialGradient|AngularGradient|WidgetHorizonBackground/);
  assert.doesNotMatch(widgetSource, /glassEffect|\.regularMaterial|\.ultraThinMaterial/);
  assert.match(widgetSource, /Bundle\.main\.url\(forResource: name, withExtension: "png", subdirectory: "Meteocons"\)/);
  assert.match(widgetSource, /Color\(red: 0\.36, green: 0\.58, blue: 0\.86\)\.opacity\(0\.26\)/);
  assert.match(widgetSource, /Color\.white\.opacity\(0\.07\)/);
  assert.match(widgetSource, /Color\.white\.opacity\(0\.14\)/);
});

test('every widget family is handled, including systemLarge', () => {
  for (const family of ['systemSmall', 'systemMedium', 'systemLarge', 'accessoryCircular', 'accessoryRectangular', 'accessoryInline']) {
    assert.match(widgetSource, new RegExp(`\\.${family}`), family);
  }
  assert.match(widgetSource, /case \.systemLarge:\s*large\(snapshot\)/);
});

test('hourly tiles are equal size and 12-hour', () => {
  assert.match(widgetSource, /\.frame\(width: width, height: height\)/);
  assert.match(widgetSource, /hourlySection\(snapshot, columns: 5, rows: 1/);
  assert.match(widgetSource, /hourlySection\(snapshot, columns: 5, rows: 2/);
  assert.doesNotMatch(widgetSource, /HH:mm|"H:mm|dateFormat/);
  const refresh = fs.readFileSync(path.join(ios, 'JaccuweatherWidgets/WidgetRefresh.swift'), 'utf8');
  for (const match of refresh.matchAll(/dateFormat = "([^"]+)"/g)) {
    // Parsers read Open-Meteo's 24-hour stamp; the one display format is 12-hour.
    if (/yyyy/.test(match[1])) continue;
    assert.match(match[1], /^h(:mm)? a$/);
  }
});

test('widget omits Apple Weather tag and matches widget corner radii', () => {
  assert.doesNotMatch(widgetSource, /Apple Weather/);
  assert.doesNotMatch(widgetSource, /weatherkit\.apple\.com\/legal-attribution\.html/);
  assert.match(widgetSource, /cornerRadius: family == \.systemLarge \? 14 : 16/);
  assert.doesNotMatch(widgetSource, /min\(\(proxy\.size\.height - gap \* CGFloat\(rows - 1\)\) \/ CGFloat\(rows\), 84\)/);
  assert.doesNotMatch(widgetSource, /RoundedRectangle\(cornerRadius: 10/);
});

test('widget declares location support and follows phone current location by default', () => {
  const widgetPlist = fs.readFileSync(path.join(ios, 'JaccuweatherWidgets/Info.plist'), 'utf8');
  assert.match(widgetPlist, /<key>NSWidgetWantsLocation<\/key>\s*<true\/>/);
  assert.match(widgetSource, /import CoreLocation/);
  assert.match(widgetSource, /isAuthorizedForWidgetUpdates/);
  assert.match(widgetSource, /WidgetDeviceLocation\.current\(/);
  assert.match(widgetSource, /WidgetSnapshotStore\.loadDeviceLocation\(\)/);
  assert.match(widgetSource, /WidgetSnapshotStore\.saveDeviceLocation\(/);
  const intentSource = fs.readFileSync(path.join(ios, 'JaccuweatherWidgets/WidgetPlaceIntent.swift'), 'utf8');
  assert.match(intentSource, /currentLocationID = "current-location"/);
  assert.match(intentSource, /Summary\("Show Current Location"\)/);
});

test('copy reads like a weather widget', () => {
  assert.doesNotMatch(widgetSource, /methodology|snapshot for|for the curious|Pro tip|unlock|discover|stay ahead|never miss/i);
  assert.match(widgetSource, /Couldn't load weather/);
  assert.match(widgetSource, /Choose a place/);
});

test('Meteocons folder is in the widget Resources phase only', () => {
  const ref = pbxproj.match(/([0-9A-F]{24}) \/\* Meteocons \*\/ = \{isa = PBXFileReference; lastKnownFileType = folder; path = Meteocons; sourceTree = "<group>"; \};/);
  assert.ok(ref, 'folder reference');
  const build = pbxproj.match(new RegExp(`([0-9A-F]{24}) /\\* Meteocons in Resources \\*/ = \\{isa = PBXBuildFile; fileRef = ${ref[1]} /\\* Meteocons \\*/; \\};`));
  assert.ok(build, 'build file');
  const widgetPhase = pbxproj.match(/EE7B435E4BB4C356C2AB7C18 \/\* Resources \*\/ = \{[\s\S]*?\n\t\t\};/)[0];
  assert.match(widgetPhase, new RegExp(build[1]));
  assert.match(widgetPhase, /PrivacyInfo\.xcprivacy in Resources/);
  // Exactly one build file uses it, so the app and both Watch targets do not.
  assert.equal(pbxproj.split(build[1]).length - 1, 2, 'build id appears in the build file list and the widget phase only');
  assert.equal(pbxproj.split(ref[1]).length - 1, 3, 'ref id appears in the file ref, the group, and the build file');
  // The app keeps its own Icons folder.
  assert.match(pbxproj, /name = Icons; path = Resources\/Icons;/);
  // New ids do not collide with any other object id.
  const ids = [...pbxproj.matchAll(/^\t\t([0-9A-F]{24}) /gm)].map((m) => m[1]);
  assert.equal(ids.filter((id) => id === ref[1]).length, 1);
  assert.equal(ids.filter((id) => id === build[1]).length, 1);
});

test('generate-xcodeproj.js adds the folder to the widget Resources phase only', () => {
  assert.match(generator, /meteoconsFolder: hid\('meteoconsFolder'\)/);
  assert.match(generator, /meteoconsBuild: hid\('meteoconsBuild'\)/);
  const widgetPhase = generator.match(/\$\{ids\.widgetResourcesPhase\} \/\* Resources \*\/ = \{[\s\S]*?\n\t\t\};/)[0];
  assert.match(widgetPhase, /meteoconsBuild/);
  const watchPhases = generator.match(/\$\{ids\.(watchResourcesPhase|watchWidgetResourcesPhase)\} \/\* Resources \*\/ = \{[\s\S]*?\n\t\t\};/g);
  for (const phase of watchPhases) assert.doesNotMatch(phase, /meteocons/i);
  const appPhase = generator.match(/\$\{ids\.resourcesPhase\} \/\* Resources \*\/ = \{[\s\S]*?\n\t\t\};/)[0];
  assert.doesNotMatch(appPhase, /meteocons/i);
  // The ids the generator derives are the ids hand-written into the project.
  const crypto = require('crypto');
  const hid = (name) => crypto.createHash('sha1').update('jaccuweather:' + name).digest('hex').slice(0, 24).toUpperCase();
  assert.ok(pbxproj.includes(`${hid('meteoconsFolder')} /* Meteocons */`));
  assert.ok(pbxproj.includes(`${hid('meteoconsBuild')} /* Meteocons in Resources */`));
});

test('version, build, team, and Watch targets are untouched', () => {
  assert.match(generator, /marketingVersion = '0\.6\.4'/);
  assert.ok(pbxproj.includes('CURRENT_PROJECT_VERSION = 18;'));
  assert.ok(!/CURRENT_PROJECT_VERSION = (?!18;)/.test(pbxproj));
  assert.ok(!/MARKETING_VERSION = (?!0\.6\.4;)/.test(pbxproj));
  assert.ok(!/DEVELOPMENT_TEAM = "[A-Za-z0-9]+"/.test(pbxproj));
  // WeatherKitClient is compiled by the app and the iPhone widget only: two build files.
  const kitBuilds = pbxproj.match(/WeatherKitClient\.swift in Sources \*\/ = \{isa = PBXBuildFile/g);
  assert.equal(kitBuilds.length, 2);
  const watchEntitlement = fs.existsSync(path.join(ios, 'JaccuweatherWatch/JaccuweatherWatch.entitlements'));
  assert.equal(watchEntitlement, false);
  const widgetEntitlements = fs.readFileSync(path.join(ios, 'JaccuweatherWidgets/JaccuweatherWidgets.entitlements'), 'utf8');
  assert.match(widgetEntitlements, /com\.apple\.developer\.weatherkit/);
  assert.equal((widgetEntitlements.match(/<string>group\./g) || []).length, 1);
});
