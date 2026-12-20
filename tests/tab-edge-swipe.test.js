const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const source = path.join(root, 'ios/Jaccuweather/Views/TabEdgeSwipe.swift');
const content = path.join(root, 'ios/Jaccuweather/Views/ContentView.swift');
const forecast = path.join(root, 'ios/Jaccuweather/Views/ForecastView.swift');
const project = path.join(root, 'ios/Jaccuweather.xcodeproj/project.pbxproj');
const check = path.join(root, 'tests/tab-edge-swipe-check.swift');

test('the phone tabs stay in order and gain a screen-edge swipe', () => {
  const tabs = fs.readFileSync(content, 'utf8');
  const now = tabs.indexOf('Label("Now"');
  const forecastTab = tabs.indexOf('Label("Forecast"');
  const health = tabs.indexOf('Label("Health"');
  const radar = tabs.indexOf('Label("Radar"');
  assert.ok(now >= 0 && forecastTab > now && health > forecastTab && radar > health);
  assert.match(tabs, /\.tag\(0\)/);
  assert.match(tabs, /\.tag\(1\)/);
  assert.match(tabs, /\.tag\(2\)/);
  assert.match(tabs, /\.tag\(3\)/);
  assert.match(tabs, /\.tabEdgeSwipe\(tab: \$tab\)/);

  const swipe = fs.readFileSync(source, 'utf8');
  assert.match(swipe, /UIScreenEdgePanGestureRecognizer/);
  assert.match(swipe, /static let pageCount = 4/);
  assert.match(swipe, /chart-scrub-surface/);
  assert.match(fs.readFileSync(forecast, 'utf8'), /TabEdgeSwipe\.chartScrubIdentifier/);

  const projectText = fs.readFileSync(project, 'utf8');
  assert.match(projectText, /TabEdgeSwipe\.swift in Sources/);
  assert.match(projectText, /MARKETING_VERSION = 0\.6\.3;/);
  assert.match(projectText, /CURRENT_PROJECT_VERSION = 10;/);
  assert.match(projectText, /DEVELOPMENT_TEAM = "";/);
});

test('screen-edge swipe changes pages only from the tab root', () => {
  assert.ok(fs.existsSync(source));
  const binary = path.join('/tmp', 'tab-edge-swipe-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, source, check], { cwd: root, stdio: 'pipe' });
  assert.match(execFileSync(binary, { encoding: 'utf8' }), /ok/);
});
