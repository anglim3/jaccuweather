const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const read = (...p) => fs.readFileSync(path.join(root, 'ios', 'Jaccuweather', ...p), 'utf8');
const settings = read('Views', 'SettingsView.swift');
const content = read('Views', 'ContentView.swift');
const theme = read('Theme.swift');
const model = read('ViewModels', 'WeatherViewModel.swift');

test('Settings shows moon for Dark and sun for Light', () => {
  assert.match(settings, /appearanceChoice\(\.dark, title: "Dark", systemImage: "moon\.fill"\)/);
  assert.match(settings, /appearanceChoice\(\.light, title: "Light", systemImage: "sun\.max\.fill"\)/);
  assert.doesNotMatch(settings, /appearanceChoice\(\.dark, title: "Dark", systemImage: "sun\.max\.fill"\)/);
  assert.doesNotMatch(settings, /appearanceChoice\(\.light, title: "Light", systemImage: "moon\.fill"\)/);
});

test('toolbar glyph shows the current mode', () => {
  assert.match(content, /model\.toggleAppearance\(\)/);
  assert.match(content, /model\.appearance == \.light \? "sun\.max\.fill" : "moon\.fill"/);
  assert.doesNotMatch(content, /model\.appearance == \.light \? "moon\.fill" : "sun\.max\.fill"/);
  assert.match(content, /\.accessibilityIdentifier\("appearance-toggle"\)/);
});

test('Dark stores navy and Light stores the forecast sky', () => {
  assert.ok(theme.includes('== JWAppearance.light.rawValue ? .light : .dark'));
  assert.ok(model.includes('guard appearance == .light, let weather else { return .navy }'));
  assert.ok(model.includes('UserDefaults.standard.set(value.rawValue, forKey: JWAppearance.storageKey)'));
  assert.ok(settings.includes('let selected = model.appearance == value'));
  assert.ok(settings.includes('model.setAppearance(value)'));
});
