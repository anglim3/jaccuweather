const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const cards = path.join(root, 'ios/Jaccuweather/Resources/Icons/cards');

test('iPhone humidity drop is a light Meteocon on navy', () => {
  const humidity = fs.readFileSync(path.join(cards, 'humidity.svg'), 'utf8');
  assert.match(humidity, /id="Vector"[^>]*fill="#DCE9F8"/);
  assert.match(humidity, /id="Label"[^>]*fill="#0D2137"/);
  assert.equal(humidity.includes('currentColor'), false);
  assert.equal(humidity.includes('linearGradient'), false);

  const web = fs.readFileSync(path.join(root, 'public/icons/cards/humidity.svg'), 'utf8');
  assert.equal(web.includes('currentColor'), true);

  const nowMonochrome = new Set([
    'thermometer.svg',
    'humidity.svg',
    'wind.svg',
    'uv-index.svg',
    'barometer.svg',
    'smoke.svg',
  ]);
  for (const file of fs.readdirSync(cards).filter((name) => name.endsWith('.svg') && !nowMonochrome.has(name))) {
    const svg = fs.readFileSync(path.join(cards, file), 'utf8');
    assert.equal(svg.includes('#DCE9F8'), false, `${file} stays on its own colors`);
    assert.equal(svg.includes('#7DD3FC'), false, `${file} stays on its own colors`);
  }
});

test('health page keeps scores and does not leave an empty pollen card', () => {
  const view = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/HealthPollenView.swift'), 'utf8');
  assert.match(view, /Pollen is unavailable\./);
  assert.match(view, /accessibilityIdentifier\("pollen-unavailable"\)/);
  assert.match(view, /pollenHasReading/);
  assert.doesNotMatch(view, /Nothing is reported/);
  assert.doesNotMatch(view, /PollenRowsSkeleton/);
  assert.match(view, /Air quality/);
  assert.match(view, /title: "Sinus"/);
  assert.match(view, /title: "Nice Weather"/);

  const model = fs.readFileSync(path.join(root, 'ios/Jaccuweather/ViewModels/WeatherViewModel.swift'), 'utf8');
  assert.doesNotMatch(model, /Blank keys/);
  assert.doesNotMatch(model, /Pollen request failed/);
});
