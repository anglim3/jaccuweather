const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const plan = path.join(root, 'ios/Shared/WidgetTimelinePlan.swift');
const snapshot = path.join(root, 'ios/Shared/WidgetSnapshot.swift');
const loader = path.join(root, 'ios/JaccuweatherWidgets/ConditionsWidget.swift');
const refresh = path.join(root, 'ios/JaccuweatherWidgets/WidgetRefresh.swift');
const check = path.join(root, 'tests/widget-timeline-plan-check.swift');

test('widget timelines keep the chosen place when the app snapshot is somewhere else', () => {
  assert.ok(fs.existsSync(plan));
  const source = fs.readFileSync(loader, 'utf8');
  assert.match(source, /WidgetTimelinePlan\.decideTimeline/);
  assert.match(source, /WidgetTimelinePlan\.samePlace/);
  assert.match(source, /WidgetTimelinePlan\.afterFailedRefresh/);
  assert.match(source, /WidgetTimelinePlan\.steps/);
  assert.match(source, /WidgetTimelinePlan\.reloadDate/);
  // A fresh snapshot must not be returned without a fetch.
  assert.doesNotMatch(source, /WidgetTimelinePlan\.decide\(/);
  assert.doesNotMatch(source, /\.useSnapshot/);
  assert.doesNotMatch(source, /if let stored, stored\.isFresh \{\s*return Loaded\(snapshot: stored/s);
  const binary = path.join('/tmp', 'widget-timeline-plan-check');
  execFileSync('xcrun', [
    'swiftc',
    '-sdk', execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim(),
    '-o', binary,
    plan,
    snapshot,
    check
  ], { cwd: root, stdio: 'pipe' });
  const output = execFileSync(binary, { encoding: 'utf8' });
  assert.match(output, /ok/);
});

test('every timeline reload fetches live; the snapshot is a fast path and a fallback only', () => {
  const source = fs.readFileSync(loader, 'utf8');
  // timeline() calls the loader, which refreshes before it falls back.
  assert.match(source, /func timeline\(for configuration[\s\S]*WidgetTimelineLoader\.load/);
  assert.match(source, /WidgetCurrentRefresh\.refresh\(base\)/);
  assert.match(source, /outcome: \.fallback/);
  // snapshot() stays network free.
  const snapshotFn = source.slice(source.indexOf('func snapshot(for'), source.indexOf('func timeline(for'));
  assert.doesNotMatch(snapshotFn, /WidgetCurrentRefresh|URLSession/);
  // A different place's reading is never written back to the app's snapshot.
  assert.match(source, /refreshLive\(base: shell, writeBack: false, fallback: nil/);
  assert.match(source, /refreshLive\(base: stored, writeBack: true, fallback: stored, place: place\)/);
  // The old single 20-minute entry is gone.
  assert.doesNotMatch(source, /20 \* 60/);
});

test('WeatherKit stays behind iOS in the file the Watch also compiles', () => {
  const source = fs.readFileSync(refresh, 'utf8');
  const kitUses = [...source.matchAll(/WeatherKit(Client|Mapping|Result|HourReading)/g)];
  assert.ok(kitUses.length > 0);
  // Everything that names WeatherKit sits in an #if os(iOS) region.
  let depth = 0;
  let inIos = false;
  for (const line of source.split('\n')) {
    if (/^\s*#if os\(iOS\)/.test(line)) { depth++; inIos = true; continue; }
    if (/^\s*#else/.test(line) && inIos) { inIos = false; continue; }
    if (/^\s*#endif/.test(line) && depth > 0) { depth--; inIos = false; continue; }
    if (/WeatherKit(Client|Mapping|Result|HourReading|DayReading)/.test(line) && !/^\s*\/\//.test(line)) {
      assert.ok(inIos, `WeatherKit outside #if os(iOS): ${line.trim()}`);
    }
  }
});

test('widget Open-Meteo fallback and WeatherKit hourly are both requested', () => {
  const source = fs.readFileSync(refresh, 'utf8');
  assert.match(source, /includeHourly: true/);
  assert.match(source, /refreshFromOpenMeteo/);
  assert.match(source, /weather_code,is_day/);
  const client = fs.readFileSync(path.join(root, 'ios/Shared/WeatherKitClient.swift'), 'utf8');
  assert.match(client, /including: \.current,\s*\.hourly,\s*\.daily/);
});
