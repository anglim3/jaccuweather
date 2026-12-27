const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');

test('health tab additions scoring, UV windows, air comfort, and mosquito logic', () => {
  const binary = path.join('/tmp', 'health-additions-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', [
    'swiftc',
    '-parse-as-library',
    '-sdk', sdk,
    '-o', binary,
    path.join(root, 'ios/Jaccuweather/Models/JSONMap.swift'),
    path.join(root, 'ios/Jaccuweather/Models/PollenModels.swift'),
    path.join(root, 'tests/health-additions-check.swift')
  ], { cwd: root, stdio: 'pipe' });
  const output = execFileSync(binary, { encoding: 'utf8' });
  assert.match(output, /ok/);
});

test('APIEndpoints includes dust and hourly air quality series', () => {
  const ep = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Services/APIEndpoints.swift'), 'utf8');
  assert.match(ep, /pollenCurrent = "[^"]*\bdust\b/);
  assert.match(ep, /pollenHourly = "us_aqi,pm2_5,ozone,dust,/);
});

test('Health tab additions keep Meteocons only, plain copy, and no debug logs', () => {
  const view = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/HealthPollenView.swift'), 'utf8');
  const sheets = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/MethodologySheets.swift'), 'utf8');
  const models = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Models/PollenModels.swift'), 'utf8');

  assert.match(view, /title: "UV"/);
  assert.match(view, /title: "Air Comfort"/);
  assert.match(view, /title: "Mosquito"/);
  assert.match(view, /5-Day Air & UV/);
  assert.match(view, /icon: "uv-index"/);
  assert.match(view, /icon: "water",\s*iconFolder: "alerts"/);

  // Zero new SF Symbols in the four new detail sheet cases.
  const newCasesStart = sheets.indexOf('case .airQuality:');
  const sinusCaseStart = sheets.indexOf('case .sinus:');
  assert.ok(newCasesStart > -1 && sinusCaseStart > newCasesStart);
  const newCases = sheets.slice(newCasesStart, sinusCaseStart);
  assert.doesNotMatch(newCases, /Image\(systemName:/);
  assert.doesNotMatch(newCases, /symbol:/);

  for (const [name, content] of [['HealthPollenView.swift', view], ['MethodologySheets.swift', sheets], ['PollenModels.swift', models]]) {
    assert.doesNotMatch(content, /\bprint\(/, `${name} has no print()`);
    assert.doesNotMatch(content, /\b(TODO|FIXME|HACK)\b/, `${name} has no TODO/FIXME/HACK`);
    for (const bad of ['methodology', 'snapshot', 'for the curious', 'Take it easy', 'Plan around it', 'Bundle up', 'Wear sunscreen', 'Boosted by wind', 'Eased by rain']) {
      const cleaned = content.replace(/MethodologySheet/g, '').replace(/PollenSnapshot/g, '').replace(/func snapshot\(/g, 'func (');
      assert.equal(cleaned.toLowerCase().includes(bad.toLowerCase()), false, `${name} avoids "${bad}"`);
    }
  }
});
