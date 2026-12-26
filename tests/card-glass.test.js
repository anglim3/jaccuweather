const test = require('node:test');
const assert = require('assert/strict');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(root, 'ios/Jaccuweather', p), 'utf8');
const theme = read('Theme.swift');

test('panel shares the hero glass treatment', () => {
  assert.match(theme, /private var isCard: Bool \{ role == \.hero \|\| role == \.panel \}/);
  assert.match(theme, /case \.hero, \.panel: return Color\.white\.opacity\(0\.06\)/);
  assert.match(theme, /if isCard \{\s*shape\.fill\(\.ultraThinMaterial\)\.opacity\(0\.22\)/);
  assert.match(theme, /if isCard \{ heroOverlay\(shape\) \}/);
  assert.doesNotMatch(theme, /if role == \.hero \{ heroOverlay/);
  assert.match(theme, /black\.opacity\(isCard \? 0\.28 : 0\)/);
  assert.match(theme, /radius: isCard \? 30 : 16/);
});

test('card overlay is a flat solid top-color fill', () => {
  const i = theme.indexOf('func heroOverlay');
  assert.ok(i >= 0);
  const body = theme.slice(i).split(/\n    func body/)[0];
  assert.match(body, /shape\.fill\(Self\.skyBlue\.opacity\(0\.26\)\)/);
  assert.doesNotMatch(body, /LinearGradient|Gradient/);
  assert.doesNotMatch(body, /navyDeep/);
  assert.doesNotMatch(theme, /navyDeep/);
});

test('inner tiles do not use card glass', () => {
  for (const name of ['jwMetricTile', 'jwInsetTile']) {
    const i = theme.indexOf(`func ${name}`);
    assert.ok(i >= 0, name);
    const body = theme.slice(i, i + 700).split(/\n    func |\n}/)[0];
    assert.doesNotMatch(body, /jwGlass\(\.(hero|panel)\)/, name);
  }
});

test('inner control buttons use stat glass', () => {
  const s = read('Views/SettingsView.swift');
  const w = read('Views/WhatsNewSheet.swift');
  const near = (src, label) => {
    const i = src.indexOf(label);
    assert.ok(i >= 0, label);
    return src.slice(i, i + 500);
  };
  const a = near(s, 'Post sample notification');
  assert.match(a, /\.jwGlass\(\.stat\)/);
  assert.doesNotMatch(a.split('Post sample precipitation')[0], /\.jwGlass\(\.panel\)/);
  const picker = near(s, 'appearanceChoice(.dark');
  assert.match(picker, /\.jwGlass\(\.stat\)/);
  for (const removed of ['On this device', 'Google Pollen API key', 'Tomorrow.io API key', 'NWS User-Agent', 'Save and refresh', 'Clear stored keys']) {
    assert.equal(s.includes(removed), false, `removed from SettingsView: ${removed}`);
  }
  const b = near(w, '"Continue"');
  assert.match(b, /\.jwGlass\(\.stat\)/);
  assert.doesNotMatch(b, /\.jwGlass\(\.panel\)/);
});
