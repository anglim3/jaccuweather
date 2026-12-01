const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const root = path.resolve(__dirname, '..');
const mappingSource = path.join(root, 'ios/Shared/WeatherKitMapping.swift');
const check = path.join(root, 'tests/weatherkit-mapping-check.swift');
const logicPath = path.join(root, 'ios/Jaccuweather/Resources/Logic/jaccuweather-logic.js');
const iconDir = path.join(root, 'ios/Jaccuweather/Resources/Icons/weather');

function runCheck() {
  const binary = path.join('/tmp', 'weatherkit-mapping-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, mappingSource, check], { cwd: root, stdio: 'pipe' });
  return execFileSync(binary, { encoding: 'utf8' });
}

function loadLogic() {
  const sandbox = { console, setTimeout, clearTimeout };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(logicPath, 'utf8'), sandbox);
  return sandbox.JaccuweatherLogic;
}

test('weather kit mapping converts units and overlays the current block', () => {
  assert.match(runCheck(), /ok/);
});

test('every mapped condition resolves to a bundled Meteocons file, day and night', () => {
  const lines = runCheck().split('\n').filter((line) => line.startsWith('{'));
  assert.equal(lines.length, 34);
  const logic = loadLogic();
  for (const line of lines) {
    const { condition, wmo } = JSON.parse(line);
    for (const isDay of [true, false]) {
      const file = logic.getWeatherIconFile(wmo, isDay);
      assert.match(file, /^[a-z-]+\.svg$/, `${condition} (${wmo}) day=${isDay}`);
      assert.ok(fs.existsSync(path.join(iconDir, file)), `missing icon ${file} for ${condition} day=${isDay}`);
    }
  }
});

test('new code never uses symbolName or SF Symbols', () => {
  const files = [
    'ios/Shared/WeatherKitMapping.swift',
    'ios/Shared/WeatherKitClient.swift',
    'ios/Shared/PrecipTimingCopy.swift',
    'ios/Jaccuweather/Views/AppleWeatherAttributionView.swift'
  ];
  for (const file of files) {
    const text = fs.readFileSync(path.join(root, file), 'utf8');
    assert.ok(!/symbolName/.test(text), `${file} uses symbolName`);
    assert.ok(!/systemName:/.test(text), `${file} uses systemName:`);
  }
});

test('shared mapping files stay Foundation only', () => {
  for (const file of ['ios/Shared/WeatherKitMapping.swift', 'ios/Shared/PrecipTimingCopy.swift']) {
    const imports = fs.readFileSync(path.join(root, file), 'utf8').match(/^import .*$/gm) || [];
    assert.deepEqual(imports, ['import Foundation'], file);
  }
});

test('entitlements: app and widget have WeatherKit and one app group, watch has none', () => {
  const group = 'group.cloud.janglim.jaccuweather';
  for (const file of ['ios/Jaccuweather/Jaccuweather.entitlements', 'ios/JaccuweatherWidgets/JaccuweatherWidgets.entitlements']) {
    const text = fs.readFileSync(path.join(root, file), 'utf8');
    assert.match(text, /<key>com\.apple\.developer\.weatherkit<\/key>\s*<true\/>/, file);
    assert.equal(text.split(group).length - 1, 1, `${file} keeps one app group`);
    assert.equal(text.split('<string>').length - 1, 1, `${file} has one string entry`);
  }
  for (const dir of ['ios/JaccuweatherWatch', 'ios/JaccuweatherWatchWidgets']) {
    for (const name of fs.readdirSync(path.join(root, dir))) {
      if (!name.endsWith('.entitlements')) continue;
      assert.ok(!/weatherkit/.test(fs.readFileSync(path.join(root, dir, name), 'utf8')), `${dir}/${name}`);
    }
  }
});

test('project: no team id, version unchanged, WeatherKit files only in phone targets', () => {
  const pbx = fs.readFileSync(path.join(root, 'ios/Jaccuweather.xcodeproj/project.pbxproj'), 'utf8');
  const teams = pbx.match(/DEVELOPMENT_TEAM = .*;/g) || [];
  assert.ok(teams.length > 0);
  for (const t of teams) assert.equal(t, 'DEVELOPMENT_TEAM = "";');
  assert.ok(pbx.includes('MARKETING_VERSION = 0.5.3;'));
  assert.ok(!/MARKETING_VERSION = (?!0\.5\.3;)/.test(pbx));
  for (const name of ['WeatherKitMapping.swift', 'WeatherKitClient.swift', 'PrecipTimingCopy.swift']) {
    const builds = pbx.match(new RegExp(`${name} in Sources \\*/ = \\{isa = PBXBuildFile`, 'g')) || [];
    assert.equal(builds.length, 2, `${name} builds into the app and the widget only`);
  }
  assert.equal((pbx.match(/AppleWeatherAttributionView\.swift in Sources \*\/ = \{isa = PBXBuildFile/g) || []).length, 1);
  // Watch source phases must not list the new files.
  const phases = pbx.split('/* Begin PBXSourcesBuildPhase section */')[1].split('/* End PBXSourcesBuildPhase section */')[0];
  const watchPhase = phases.split('isa = PBXSourcesBuildPhase;').filter((p) => /WatchApp\.swift|WatchWidgetsBundle\.swift/.test(p));
  assert.ok(watchPhase.length >= 1);
  for (const p of watchPhase) assert.ok(!/WeatherKit|PrecipTimingCopy|AppleWeather/.test(p));
});
