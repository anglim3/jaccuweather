const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(root, p), 'utf8');

const theme = read('ios/Jaccuweather/Theme.swift');
const currentView = read('ios/Jaccuweather/Views/CurrentConditionsView.swift');
const skeletonView = read('ios/Jaccuweather/Views/SkeletonViews.swift');

function paletteOpacity(token) {
  const darkBlock = theme.slice(
    theme.indexOf('static let dark = JWPalette('),
    theme.indexOf('static func forScheme')
  );
  const re = new RegExp(`${token}:\\s*Color\\.white\\.opacity\\(([0-9.]+)\\)`);
  const match = darkBlock.match(re);
  assert.ok(match, `expected JWPalette.dark.${token} opacity`);
  return Number(match[1]);
}

test('JWPalette.dark keeps readable text contrast with calmed tile chrome', () => {
  assert.ok(paletteOpacity('faint') >= 0.65, 'faint opacity >= 0.65');
  assert.ok(paletteOpacity('muted') >= 0.80, 'muted opacity >= 0.80');
  const stat = paletteOpacity('stat');
  assert.ok(stat >= 0.07 && stat <= 0.09, 'stat softened to calm glass fill');
  const statStroke = paletteOpacity('statStroke');
  assert.ok(statStroke >= 0.11 && statStroke <= 0.14, 'statStroke softened to calm border');
  const cardStroke = paletteOpacity('cardStroke');
  assert.ok(cardStroke >= 0.22 && cardStroke <= 0.26, 'cardStroke softened');
  const divider = paletteOpacity('divider');
  assert.ok(divider >= 0.12 && divider <= 0.15, 'divider softened');
  const sunStroke = paletteOpacity('sunStroke');
  assert.ok(sunStroke >= 0.25 && sunStroke <= 0.30, 'sunStroke softened');

  const metricTile = theme.slice(
    theme.indexOf('func jwMetricTile'),
    theme.indexOf('func jwGlass')
  );
  assert.match(metricTile, /JWPalette\.dark\.stat/);
  assert.match(metricTile, /JWPalette\.dark\.statStroke/);
  assert.match(metricTile, /maxHeight:\s*\.infinity/);
});

test('Now metric card icons use unified Meteocons monochrome #DCE9F8 SVGs', () => {
  const cardsDir = path.join(root, 'ios/Jaccuweather/Resources/Icons/cards');
  const nowCardIcons = [
    'thermometer.svg',
    'humidity.svg',
    'wind.svg',
    'uv-index.svg',
    'barometer.svg',
    'smoke.svg',
  ];
  for (const file of nowCardIcons) {
    const svg = fs.readFileSync(path.join(cardsDir, file), 'utf8');
    assert.equal(svg.includes('#DCE9F8'), true, `${file} uses #DCE9F8 monochrome tint`);
    assert.equal(svg.includes('currentColor'), false, `${file} resolves currentColor explicitly`);
    assert.equal(svg.includes('linearGradient'), false, `${file} has no multi-color gradient`);
    assert.equal(svg.includes('<animate'), false, `${file} stays static`);
    assert.equal(svg.includes('<set'), false, `${file} stays static`);
    assert.doesNotMatch(svg, /#(EF4444|DC2626|F59E0B|FBBF24|EA580C)/i, `${file} has no loud fill`);
  }
  const attribution = fs.readFileSync(path.join(cardsDir, 'ATTRIBUTION.txt'), 'utf8');
  assert.match(attribution, /monochrome/i);
  assert.match(attribution, /#DCE9F8/);
});

test('Now page Meteocons and Moon icons are larger and balanced', () => {
  const heroMatch = currentView.match(/SVGIconView\(fileName:\s*model\.conditionIcon,\s*folder:\s*"weather",\s*pointSize:\s*(\d+)\)/);
  assert.ok(heroMatch, 'hero SVGIconView found');
  assert.ok(Number(heroMatch[1]) >= 64, 'hero icon pointSize >= 64');
  assert.match(currentView, /\.frame\(width:\s*68,\s*height:\s*68\)/);

  const metricMatch = currentView.match(/private static let metricIconSize:\s*CGFloat\s*=\s*(\d+)/);
  assert.ok(metricMatch, 'metricIconSize found');
  assert.ok(Number(metricMatch[1]) >= 34, 'metricIconSize >= 34');

  const precipMatch = currentView.match(/SVGIconView\(fileName:\s*"overcast-day-rain\.svg",\s*folder:\s*"weather",\s*pointSize:\s*(\d+)\)/);
  assert.ok(precipMatch && Number(precipMatch[1]) >= 34, 'precip icon pointSize >= 34');

  const alertRowMatch = currentView.match(/SVGIconView\(fileName:\s*model\.alertIconFiles[^\n]+pointSize:\s*(\d+)\)/);
  assert.ok(alertRowMatch && Number(alertRowMatch[1]) >= 34, 'alert row icon pointSize >= 34');

  const alertDetailMatch = currentView.match(/SVGIconView\(fileName:\s*LogicEngine\.shared\.alertIconFile[^\n]+pointSize:\s*(\d+)\)/);
  assert.ok(alertDetailMatch && Number(alertDetailMatch[1]) >= 44, 'alert detail icon pointSize >= 44');

  const moonBlock = currentView.slice(
    currentView.indexOf('private var moonCard'),
    currentView.indexOf('private func tidesCard')
  );
  assert.match(moonBlock, /Text\(moon\.emoji\)/);
  assert.match(moonBlock, /minWidth:\s*44,\s*minHeight:\s*44/);

  assert.match(currentView, /\.stroke\(theme\.sunStroke,\s*style:\s*StrokeStyle\(lineWidth:\s*2\.5/);
  assert.match(currentView, /Text\("SUNRISE"\)\s*\.font\(\.caption\.weight\(\.medium\)\)/);
  assert.match(currentView, /Text\("SUNSET"\)\s*\.font\(\.caption\.weight\(\.medium\)\)/);

  const aqiBlock = currentView.slice(
    currentView.indexOf('private func airQualityRow'),
    currentView.indexOf('private func severityColor')
  );
  assert.match(aqiBlock, /Text\("\\\(reading\.value\)"\)\s*\.font\(\.title3\.weight\(\.semibold\)\)\s*\.monospacedDigit\(\)/);
});

test('Now loading skeletons stay aligned with enlarged icon sizes', () => {
  assert.match(skeletonView, /SkeletonCircle\(size:\s*68\)/);
  assert.match(skeletonView, /SkeletonCircle\(size:\s*36\)/);
  assert.match(skeletonView, /SkeletonCircle\(size:\s*44\)/);
  assert.match(skeletonView, /StrokeStyle\(lineWidth:\s*2\.5/);
});

test('Now visibility guardrails: zero new SF Symbols, zero card gradients, untouched pbxproj', () => {
  const systemImages = currentView.match(/Image\(systemName:/g) || [];
  assert.equal(systemImages.length, 4, 'no new SF Symbols added to CurrentConditionsView');
  assert.doesNotMatch(currentView, /LinearGradient|RadialGradient|AngularGradient/);

  const glassBlock = theme.slice(
    theme.indexOf('private struct GlassBackground'),
    theme.indexOf('extension View')
  );
  assert.doesNotMatch(glassBlock, /LinearGradient|RadialGradient|AngularGradient/);

  const diff = execFileSync(
    'git',
    ['diff', 'origin/ios/main', '--', 'ios/Jaccuweather.xcodeproj/project.pbxproj'],
    { cwd: root, encoding: 'utf8' }
  );
  assert.equal(diff.trim(), '', 'project.pbxproj must remain untouched');
});
