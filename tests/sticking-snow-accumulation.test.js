const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const endpointsSwift = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Services/APIEndpoints.swift'), 'utf8');
const logicPath = path.join(root, 'ios/Jaccuweather/Resources/Logic/jaccuweather-logic.js');

function loadLogic() {
  const sandbox = { console, setTimeout, clearTimeout };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(logicPath, 'utf8'), sandbox);
  return sandbox.JaccuweatherLogic;
}

function makeHours(datePrefix, count) {
  return Array.from({ length: count }, (_, i) => `${datePrefix}T${String(i).padStart(2, '0')}:00`);
}

test('APIEndpoints requests snow_depth for both ensemble and forecast', () => {
  const match = endpointsSwift.match(/static let hourlyVars = \[([\s\S]*?)\]\.joined/);
  assert.ok(match, 'hourlyVars block found');
  assert.match(match[1], /"snow_depth"/);
  assert.match(endpointsSwift, /URLQueryItem\(name: "hourly", value: hourlyVars\)/);
});

test('unit conversions (ft, m, cm, mm, inch) and skipping all-null icon_seamless_eps members', () => {
  const { derivePositiveSnowDepthChange } = loadLogic();
  const hourly = {
    snow_depth_member01_icon_seamless_eps: [null, null, null],
    snow_depth_member01_ncep_gefs_seamless: [0.0, 0.25, 0.5],     // ft: 0, 3, 6 in -> deltas 0, 3, 3
    snow_depth_member01_ecmwf_ifs025_ensemble: [0.0, 0.0762, 0.1524], // m: 0, 3, 6 in -> deltas 0, 3, 3
    snow_depth_member01_cm: [0, 7.62, 15.24],                     // cm: 0, 3, 6 in -> deltas 0, 3, 3
    snow_depth_member01_mm: [0, 76.2, 152.4],                     // mm: 0, 3, 6 in -> deltas 0, 3, 3
    snow_depth_member01_in: [0, 3, 6],                            // in: 0, 3, 6 in -> deltas 0, 3, 3
    snow_depth_water_equivalent_member01: [0, 10, 20]             // must be ignored
  };
  const units = {
    snow_depth_member01_icon_seamless_eps: 'undefined',
    snow_depth_member01_ncep_gefs_seamless: 'ft',
    snow_depth_member01_ecmwf_ifs025_ensemble: 'm',
    snow_depth_member01_cm: 'cm',
    snow_depth_member01_mm: 'mm',
    snow_depth_member01_in: 'inch',
    snow_depth_water_equivalent_member01: 'mm'
  };
  const derived = derivePositiveSnowDepthChange(hourly, units, 3);
  assert.ok(derived);
  assert.equal(derived[0], 0);
  assert.ok(Math.abs(derived[1] - 3) < 1e-4, `expected ~3 got ${derived[1]}`);
  assert.ok(Math.abs(derived[2] - 3) < 1e-4, `expected ~3 got ${derived[2]}`);
});

test('per-member positive deltas ignore melting and avoid cross-member cancellation', () => {
  const { derivePositiveSnowDepthChange } = loadLogic();
  const hourly = {
    // Member A gains 2 in at hour 1, then melts 1 in at hour 2
    snow_depth_member01_ncep_gefs_seamless: [0, 2 / 12, 1 / 12],
    // Member B melts 1 in at hour 1, then gains 2 in at hour 2
    snow_depth_member02_ncep_gefs_seamless: [2 / 12, 1 / 12, 3 / 12]
  };
  const units = {
    snow_depth_member01_ncep_gefs_seamless: 'ft',
    snow_depth_member02_ncep_gefs_seamless: 'ft'
  };
  const derived = derivePositiveSnowDepthChange(hourly, units, 3);
  assert.deepEqual(
    Array.from(derived).map((v) => Math.round(v * 1000) / 1000),
    [0, 1, 1]
  );
});

test('unclamped hourly deltas sum into daily snowfall_sum with 0.01 hourly and 0.1 daily clamp', () => {
  const { normalizeEnsembleWeatherData } = loadLogic();
  // 11 hours: hour 0 = 0 ft, hours 1..10 each add 0.008 ft (0.096 in) or 0.0005 ft (0.006 in)
  // Test steady light snow below hourly clamp (0.008 in/hr * 10 hr = 0.08 in -> daily clamped to 0)
  // and 0.006 in/hr * 20 hr = 0.12 in -> hourly clamped to 0, daily MUST equal 0.12 in!
  const times = makeHours('2026-12-28', 24);
  const depthFt = Array.from({ length: 24 }, (_, i) => (i * 0.0048) / 12);
  const raw = {
    hourly: {
      time: times,
      snow_depth_member01_ncep_gefs_seamless: depthFt,
      snowfall_member01_ncep_gefs_seamless: new Array(21).fill(0.5)
    },
    hourly_units: {
      precipitation: 'inch',
      snow_depth_member01_ncep_gefs_seamless: 'ft',
      snowfall_member01_ncep_gefs_seamless: 'inch'
    },
    daily: {
      time: ['2026-12-28'],
      snowfall_sum_member01_ncep_gefs_seamless: [10.5]
    },
    daily_units: {
      snowfall_sum_member01_ncep_gefs_seamless: 'inch'
    }
  };
  const out = normalizeEnsembleWeatherData(raw, 44.4759, -73.2121);
  assert.ok(out.hourly.snowfall.every((v) => v === 0), 'hourly 0.0048 in/hr rounds/clamps to 0');
  assert.equal(out.daily.snowfall_sum[0], 0.11, 'daily sum uses unclamped hourly deltas');
  assert.equal(out.hourly_units.snowfall, 'inch');
  assert.equal(out.daily_units.snowfall_sum, 'inch');
});

test('warm ground: raw snowfall > 0 but flat snow_depth produces 0 sticking snow', () => {
  const { normalizeEnsembleWeatherData } = loadLogic();
  const times = makeHours('2026-12-28', 4);
  const raw = {
    hourly: {
      time: times,
      snow_depth_member01_ncep_gefs_seamless: [0, 0, 0, 0],
      snowfall_member01_ncep_gefs_seamless: [1.0, 1.5, 2.0, 1.0]
    },
    hourly_units: {
      snow_depth_member01_ncep_gefs_seamless: 'ft',
      snowfall_member01_ncep_gefs_seamless: 'inch'
    },
    daily: {
      time: ['2026-12-28'],
      snowfall_sum_member01_ncep_gefs_seamless: [5.5]
    },
    daily_units: {
      snowfall_sum_member01_ncep_gefs_seamless: 'inch'
    }
  };
  const out = normalizeEnsembleWeatherData(raw, 44.4759, -73.2121);
  assert.deepEqual(Array.from(out.hourly.snowfall), [0, 0, 0, 0]);
  assert.deepEqual(Array.from(out.daily.snowfall_sum), [0]);
});

test('single-model /v1/forecast snow_depth key works directly', () => {
  const { normalizeEnsembleWeatherData } = loadLogic();
  const times = makeHours('2026-12-28', 4);
  const raw = {
    hourly: {
      time: times,
      snow_depth: [0, 0.1, 0.35, 0.30], // ft: 0, 1.2, 4.2, 3.6 in -> deltas 0, 1.2, 3.0, 0
      snowfall: [0, 2, 4, 1]
    },
    hourly_units: {
      snow_depth: 'ft',
      snowfall: 'inch'
    },
    daily: {
      time: ['2026-12-28'],
      snowfall_sum: [7]
    },
    daily_units: {
      snowfall_sum: 'inch'
    }
  };
  const out = normalizeEnsembleWeatherData(raw, 44.4759, -73.2121);
  assert.deepEqual(Array.from(out.hourly.snowfall), [0, 1.2, 3, 0]);
  assert.deepEqual(Array.from(out.daily.snowfall_sum), [4.2]);
});

test('missing snow_depth falls back cleanly to raw snowfall and snowfall_sum', () => {
  const { normalizeEnsembleWeatherData } = loadLogic();
  const times = makeHours('2026-12-28', 3);
  const raw = {
    hourly: {
      time: times,
      snowfall_member01_ncep_gefs_seamless: [0.5, 1.0, 0.5]
    },
    hourly_units: {
      snowfall_member01_ncep_gefs_seamless: 'inch'
    },
    daily: {
      time: ['2026-12-28'],
      snowfall_sum_member01_ncep_gefs_seamless: [2.0]
    },
    daily_units: {
      snowfall_sum_member01_ncep_gefs_seamless: 'inch'
    }
  };
  const out = normalizeEnsembleWeatherData(raw, 44.4759, -73.2121);
  assert.deepEqual(Array.from(out.hourly.snowfall), [0.5, 1, 0.5]);
  assert.deepEqual(Array.from(out.daily.snowfall_sum), [2]);
});

test('missing unit on non-null snow_depth infers ft when precipitation unit is inch, else m', () => {
  const { derivePositiveSnowDepthChange } = loadLogic();
  const inchResult = derivePositiveSnowDepthChange(
    { snow_depth_member01: [0, 0.5] },
    { precipitation: 'inch', snow_depth_member01: 'undefined' },
    2
  );
  assert.equal(inchResult[1], 6);

  const metricResult = derivePositiveSnowDepthChange(
    { snow_depth_member01: [0, 0.1] },
    { precipitation: 'mm', snow_depth_member01: 'undefined' },
    2
  );
  assert.ok(Math.abs(metricResult[1] - 3.937007874) < 1e-4);
});
