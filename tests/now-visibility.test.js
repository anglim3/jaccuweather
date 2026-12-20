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

test('JWPalette.dark lifts contrast and tile separation tokens', () => {
  assert.ok(paletteOpacity('faint') >= 0.65, 'faint opacity >= 0.65');
  assert.ok(paletteOpacity('muted') >= 0.80, 'muted opacity >= 0.80');
  assert.ok(paletteOpacity('stat') >= 0.09, 'stat opacity >= 0.09');
  assert.ok(paletteOpacity('statStroke') >= 0.14, 'statStroke opacity >= 0.14');
  assert.ok(paletteOpacity('cardStroke') >= 0.25, 'cardStroke opacity >= 0.25');
  assert.ok(paletteOpacity('divider') >= 0.14, 'divider opacity >= 0.14');
  assert.ok(paletteOpacity('sunStroke') >= 0.30, 'sunStroke opacity >= 0.30');

  const metricTile = theme.slice(
    theme.indexOf('func jwMetricTile'),
    theme.indexOf('func jwGlass')
  );
  assert.match(metricTile, /JWPalette\.dark\.stat/);
  assert.match(metricTile, /JWPalette\.dark\.statStroke/);
  assert.match(metricTile, /maxHeight:\s*\.infinity/);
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
