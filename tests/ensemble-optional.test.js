const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const ios = path.join(root, 'ios/Jaccuweather');
const read = (rel) => fs.readFileSync(path.join(ios, rel), 'utf8');
const policy = path.join(ios, 'Services/EnsembleBackoff.swift');
const check = path.join(root, 'tests/ensemble-optional-check.swift');

test('ensemble backoff and forecast selection policy', () => {
  const binary = path.join('/tmp', 'ensemble-optional-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, policy, check], { cwd: root, stdio: 'pipe' });
  assert.match(execFileSync(binary, { encoding: 'utf8' }), /ok/);
});

test('core forecast endpoint matches the ensemble variables and units', () => {
  const src = read('Services/APIEndpoints.swift');
  assert.match(src, /forecastHost = "https:\/\/api\.open-meteo\.com\/v1\/forecast"/);
  const fn = src.slice(src.indexOf('static func forecast('), src.indexOf('static func geocoding'));
  for (const piece of ['"current", value: currentVars', 'value: hourlyVars', 'value: dailyVars',
    'value: "14"', 'value: "2"', '"fahrenheit"', '"mph"', '"inch"', '"auto"']) {
    assert.ok(fn.includes(piece), piece);
  }
  for (const v of ['temperature_2m', 'relative_humidity_2m', 'weather_code', 'wind_speed_10m', 'wind_gusts_10m',
    'precipitation', 'surface_pressure', 'cloud_cover', 'is_day', 'apparent_temperature', 'dew_point_2m', 'uv_index']) {
    assert.ok(src.slice(src.indexOf('currentVars'), src.indexOf('static func forecast(')).includes(`"${v}"`), v);
  }
});

test('WeatherService normalizes the core forecast', () => {
  const src = read('Services/WeatherService.swift');
  assert.match(src, /func forecast\(latitude: Double, longitude: Double\) async throws -> WeatherBundle/);
  assert.match(src, /APIEndpoints\.forecast\(/);
  assert.match(src, /normalizeEnsemble/);
  assert.match(src, /func ensemble\(/);
});

test('ForecastWork treats forecast as required and ensemble as optional', () => {
  const src = read('ViewModels/WeatherViewModel.swift');
  const work = src.slice(src.indexOf('private enum ForecastWork'), src.indexOf('struct DerivedForecast'));
  assert.match(work, /async let coreResult = Self\.coreForecast/);
  assert.match(work, /Task\.detached\(priority: \.userInitiated\) \{\s*await Self\.optionalEnsemble/);
  assert.ok(!/async let ensembleResult/.test(work));
  assert.ok(!/ensemble: await ensembleResult/.test(work));
  assert.match(work, /try await ForecastRace\.firstPaint\(core: core, ensemble: ensembleTask, grace: ensembleGrace\)/);
  assert.match(work, /ensembleGrace: TimeInterval = ForecastRace\.defaultGrace/);
  assert.ok(!/ensembleTask\.cancel\(\)/.test(work));
  assert.match(work, /EnsembleBackoff\(\)/);
  assert.match(work, /shouldSkip\(\)/);
  assert.match(work, /LaunchArgs\.ensembleFail/);
  // The optional ensemble helper never throws.
  assert.match(work, /optionalEnsemble\(latitude: Double, longitude: Double\) async -> Result<WeatherBundle, Error>/);
  // WeatherKit overlay still applies to the chosen bundle.
  assert.match(work, /aligned\.current\.raw/);
});

test('refresh sets errorMessage only from the core forecast failure path', () => {
  const src = read('ViewModels/WeatherViewModel.swift');
  const refresh = src.slice(src.indexOf('func refresh() async'), src.indexOf('func select(_ place'));
  assert.equal(refresh.match(/errorMessage = error\.localizedDescription/g).length, 1);
  assert.match(refresh, /ensembleAvailable = loaded\.ensembleStatus == \.available/);
  assert.ok(!/ensemble[^\n]*errorMessage/i.test(refresh.replace(/\/\/[^\n]*/g, '')));
  assert.ok(!src.includes('Fetching ensemble forecast'));
  assert.ok(src.includes('"Fetching forecast…"'));
});

test('refresh paints the first result, then upgrades late without errors or blocking', () => {
  const src = read('ViewModels/WeatherViewModel.swift');
  const refresh = src.slice(src.indexOf('func refresh() async'), src.indexOf('func select(_ place'));
  const first = refresh.indexOf('apply(loaded.derived');
  const loaderOff = refresh.indexOf('isLoading = false', first);
  const late = refresh.indexOf('loaded.lateEnsemble');
  const pollen = refresh.indexOf('await pollenTask.value');
  assert.ok(first > 0 && loaderOff > first && late > loaderOff && pollen > late);
  const block = refresh.slice(late, pollen);
  assert.match(block, /await lateEnsemble\.value/);
  assert.match(block, /serial == self\.refreshSerial/);
  assert.match(block, /ensembleAvailable = true/);
  assert.ok(!/errorMessage/.test(block));
  const work = src.slice(src.indexOf('private enum ForecastWork'), src.indexOf('struct DerivedForecast'));
  assert.match(work, /guard case \.success\(let averaged\) = await ensembleTask\.value else \{ return nil \}/);
});

test('-ensemble hang launch flag is DEBUG only and keeps -ensemble fail', () => {
  const src = read('JaccuweatherApp.swift');
  const debug = src.slice(src.indexOf('#if DEBUG'), src.indexOf('#else'));
  const release = src.slice(src.indexOf('#else'), src.indexOf('#endif'));
  assert.match(debug, /static var ensembleHang: Bool \{ value\("ensemble"\) == "hang" \}/);
  assert.match(debug, /ensembleFail: Bool \{ value\("ensemble"\) == "fail" \}/);
  assert.match(release, /static var ensembleHang: Bool \{ false \}/);
  const work = read('ViewModels/WeatherViewModel.swift');
  const opt = work.slice(work.indexOf('private static func optionalEnsemble'), work.indexOf('private static func appleWeather'));
  const hangAt = opt.indexOf('LaunchArgs.ensembleHang');
  assert.ok(hangAt > 0 && hangAt < opt.indexOf('WeatherService().ensemble'));
  assert.match(opt, /30_000_000_000/);
  assert.match(opt, /EnsembleSkipReason\.debugHang/);
});

test('HTTPClient does not retry ensemble 429s and records a backoff', () => {
  const src = read('Services/HTTPClient.swift');
  assert.match(src, /statusCode == 429, url\.host == EnsembleBackoff\.hostName/);
  assert.match(src, /recordRateLimit\(/);
  // Existing retry path stays for other hosts.
  assert.match(src, /statusCode == 429 && attempt < maxRetries/);
});

test('-ensemble fail launch flag is DEBUG only', () => {
  const src = read('JaccuweatherApp.swift');
  const debug = src.slice(src.indexOf('#if DEBUG'), src.indexOf('#else'));
  const release = src.slice(src.indexOf('#else'), src.indexOf('#endif'));
  assert.match(debug, /static var ensembleFail: Bool \{ value\("ensemble"\) == "fail" \}/);
  assert.match(release, /static var ensembleFail: Bool \{ false \}/);
});

test('TabScreenScroll omits Open-Meteo credit and averaging text while keeping the unavailable note', () => {
  const src = read('Theme.swift');
  const view = src.slice(src.indexOf('struct TabScreenScroll'), src.indexOf('private struct PullRefreshInstaller'));
  assert.equal(src.includes('struct OpenMeteoCreditLine'), false);
  assert.equal(view.includes('Weather data by Open-Meteo.com'), false);
  assert.equal(view.includes('CC BY 4.0'), false);
  assert.equal(view.includes('Ensemble values are averaged for display.'), false);
  assert.match(view, /if !model\.ensembleAvailable \{\s*Text\("Ensemble forecast is temporarily unavailable\."\)/);
  assert.match(read('Views/SettingsView.swift'), /The ensemble is used when it is available/);
});

test('EnsembleBackoff.swift is in the iPhone app target only', () => {
  const pbx = fs.readFileSync(path.join(root, 'ios/Jaccuweather.xcodeproj/project.pbxproj'), 'utf8');
  assert.equal(pbx.split('\n').filter((l) => l.includes('EnsembleBackoff.swift')).length, 4);
  assert.equal(pbx.match(/EnsembleBackoff\.swift in Sources/g).length, 2);
});

test('project settings are unchanged', () => {
  const pbx = fs.readFileSync(path.join(root, 'ios/Jaccuweather.xcodeproj/project.pbxproj'), 'utf8');
  const teams = pbx.match(/DEVELOPMENT_TEAM = [^;]*;/g);
  assert.ok(teams.length > 0);
  assert.ok(teams.every((t) => t === 'DEVELOPMENT_TEAM = "";'));
  assert.ok(pbx.match(/MARKETING_VERSION = [^;]*;/g).every((t) => t === 'MARKETING_VERSION = 0.7.1;'));
  assert.ok(pbx.match(/CURRENT_PROJECT_VERSION = [^;]*;/g).every((t) => t === 'CURRENT_PROJECT_VERSION = 25;'));
});

test('new code has no SF Symbols', () => {
  const files = ['Services/EnsembleBackoff.swift', 'Services/WeatherService.swift'];
  for (const f of files) assert.ok(!/systemName|symbolName|SF Symbol/.test(read(f)), f);
  const diff = execFileSync('git', ['diff', 'HEAD', '-U0', '--', 'ios'], { cwd: root, encoding: 'utf8' })
    .split('\n').filter((l) => l.startsWith('+') && !l.startsWith('+++')).join('\n');
  assert.ok(!/systemName|symbolName/.test(diff));
});
