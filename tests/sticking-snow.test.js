const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const root = path.resolve(__dirname, '..');

function loadAppHelpers() {
  const source = fs.readFileSync(path.join(root, 'public', 'app.js'), 'utf8');
  const start = source.indexOf('function averageEnsembleValues(');
  const end = source.indexOf('const currentIndex = nearestTimeIndex(');
  const fnSlice = source.slice(start, end);
  const sandbox = {
    SunCalc: {
      getTimes: () => ({ sunrise: new Date('2026-12-28T12:25:00Z'), sunset: new Date('2026-12-28T21:15:00Z') })
    },
    parseDateString: (dateKey) => new Date(`${dateKey}T12:00:00Z`),
    Date,
    Math,
    Number,
    Array,
    Object,
    Map,
    Set,
    console
  };
  vm.runInNewContext(
    `${fnSlice}\nreturn normalized;\n};\nthis.snowDepthUnitToInchesFactor = snowDepthUnitToInchesFactor;\nthis.derivePositiveSnowDepthChange = derivePositiveSnowDepthChange;\nthis.normalizeEnsembleWeatherData = normalizeEnsembleWeatherData;`,
    sandbox
  );
  return sandbox;
}

function makeHourlyTimes(dateStr, hours) {
  return Array.from({ length: hours }, (_, i) => `${dateStr}T${String(i).padStart(2, '0')}:00`);
}

test('snow depth unit conversions cover ft, m, cm, mm, inch, and unit inference', () => {
  const { snowDepthUnitToInchesFactor, derivePositiveSnowDepthChange } = loadAppHelpers();
  assert.equal(snowDepthUnitToInchesFactor('ft', {}), 12);
  assert.equal(snowDepthUnitToInchesFactor('m', {}), 39.37007874);
  assert.ok(Math.abs(snowDepthUnitToInchesFactor('cm', {}) - 1 / 2.54) < 1e-12);
  assert.ok(Math.abs(snowDepthUnitToInchesFactor('mm', {}) - 1 / 25.4) < 1e-12);
  assert.equal(snowDepthUnitToInchesFactor('inch', {}), 1);
  assert.equal(snowDepthUnitToInchesFactor('in', {}), 1);
  assert.equal(snowDepthUnitToInchesFactor('undefined', { precipitation: 'inch' }), 12);
  assert.equal(snowDepthUnitToInchesFactor(undefined, { precipitation: 'mm' }), 39.37007874);

  const mixed = derivePositiveSnowDepthChange(
    {
      snow_depth_ft: [0, 0.25],
      snow_depth_m: [0, 0.0762],
      snow_depth_cm: [0, 7.62],
      snow_depth_mm: [0, 76.2],
      snow_depth_in: [0, 3]
    },
    {
      snow_depth_ft: 'ft',
      snow_depth_m: 'm',
      snow_depth_cm: 'cm',
      snow_depth_mm: 'mm',
      snow_depth_in: 'in'
    },
    2
  );
  assert.equal(mixed[0], 0);
  assert.ok(Math.abs(mixed[1] - 3) < 1e-6);
});

test('skips all-null icon_seamless_eps members with undefined unit and water equivalent keys', () => {
  const { derivePositiveSnowDepthChange } = loadAppHelpers();
  const derived = derivePositiveSnowDepthChange(
    {
      snow_depth_member01_icon_seamless_eps: [null, null, null],
      snow_depth_water_equivalent_member01_gfs: [0, 5, 10],
      snow_depth_member01_ncep_gefs_seamless: [0, 0.1, 0.2]
    },
    {
      snow_depth_member01_icon_seamless_eps: 'undefined',
      snow_depth_water_equivalent_member01_gfs: 'mm',
      snow_depth_member01_ncep_gefs_seamless: 'ft'
    },
    3
  );
  assert.deepEqual(derived.map((v) => Number(v.toFixed(4))), [0, 1.2, 1.2]);
});

test('per-member positive delta ignores melt and avoids cross-member cancellation', () => {
  const { derivePositiveSnowDepthChange } = loadAppHelpers();
  const derived = derivePositiveSnowDepthChange(
    {
      // Member A gains 2 in then melts 1 in
      snow_depth_member01_gfs: [0, 2, 1],
      // Member B melts 1 in then gains 2 in
      snow_depth_member02_gfs: [3, 2, 4]
    },
    {
      snow_depth_member01_gfs: 'inch',
      snow_depth_member02_gfs: 'inch'
    },
    3
  );
  assert.deepEqual(derived, [0, 1, 1]);
});

test('sums unclamped hourly deltas into daily snowfall_sum with 0.01 hourly and 0.1 daily clamps', () => {
  const { normalizeEnsembleWeatherData } = loadAppHelpers();
  const times = makeHourlyTimes('2026-12-28', 12);
  // 10 steady steps of 0.005 ft = 0.06 in/hr => 0.60 in total
  const snowDepthFt = [0, 0, 0.005, 0.010, 0.015, 0.020, 0.025, 0.030, 0.035, 0.040, 0.045, 0.050];
  const raw = {
    latitude: 44.4759,
    longitude: -73.2121,
    hourly: {
      time: times,
      snowfall_member01: new Array(12).fill(0.06),
      snow_depth_member01_ncep_gefs_seamless: snowDepthFt,
      snow_depth_member01_icon_seamless_eps: new Array(12).fill(null)
    },
    hourly_units: {
      time: 'iso8601',
      snowfall_member01: 'inch',
      snow_depth_member01_ncep_gefs_seamless: 'ft',
      snow_depth_member01_icon_seamless_eps: 'undefined'
    },
    daily: {
      time: ['2026-12-28'],
      snowfall_sum_member01: [0.6]
    },
    daily_units: {
      time: 'iso8601',
      snowfall_sum_member01: 'inch'
    }
  };

  const normalized = normalizeEnsembleWeatherData(raw, raw.latitude, raw.longitude);
  assert.equal(normalized.hourly_units.snowfall, 'inch');
  assert.equal(normalized.daily_units.snowfall_sum, 'inch');
  assert.equal(normalized.hourly.snowfall[2], 0.06);
  assert.equal(normalized.daily.snowfall_sum[0], 0.6);

  // Tiny hourly value below 0.01 clamps to 0; tiny daily total below 0.1 clamps to 0
  const trace = normalizeEnsembleWeatherData(
    {
      ...raw,
      hourly: {
        time: times,
        snow_depth_member01_ncep_gefs_seamless: [0, 0.0003, 0.0006, 0.0009, 0.0012, 0.0015, 0.0018, 0.0021, 0.0024, 0.0027, 0.003, 0.0033]
      }
    },
    raw.latitude,
    raw.longitude
  );
  assert.equal(trace.hourly.snowfall[1], 0);
  assert.equal(trace.daily.snowfall_sum[0], 0);
});

test('warm-ground case with raw snowfall > 0 and flat snow_depth produces 0 sticking snow', () => {
  const { normalizeEnsembleWeatherData } = loadAppHelpers();
  const times = makeHourlyTimes('2026-12-28', 6);
  const normalized = normalizeEnsembleWeatherData(
    {
      latitude: 44.4759,
      longitude: -73.2121,
      hourly: {
        time: times,
        snowfall_member01: [0, 0.5, 0.8, 0.6, 0.4, 0.2],
        snow_depth_member01_ecmwf_ifs025_ensemble: [0, 0, 0, 0, 0, 0]
      },
      hourly_units: {
        snowfall_member01: 'inch',
        snow_depth_member01_ecmwf_ifs025_ensemble: 'ft'
      },
      daily: {
        time: ['2026-12-28'],
        snowfall_sum_member01: [2.5]
      },
      daily_units: {
        snowfall_sum_member01: 'inch'
      }
    },
    44.4759,
    -73.2121
  );
  assert.deepEqual(Array.from(normalized.hourly.snowfall), [0, 0, 0, 0, 0, 0]);
  assert.deepEqual(Array.from(normalized.daily.snowfall_sum), [0]);
});

test('single-model /v1/forecast snow_depth array is supported directly', () => {
  const { normalizeEnsembleWeatherData } = loadAppHelpers();
  const times = makeHourlyTimes('2026-12-29', 4);
  const normalized = normalizeEnsembleWeatherData(
    {
      latitude: 44.4759,
      longitude: -73.2121,
      hourly: {
        time: times,
        snow_depth: [0, 0.1, 0.35, 0.3]
      },
      hourly_units: {
        snow_depth: 'ft'
      },
      daily: {
        time: ['2026-12-29']
      },
      daily_units: {}
    },
    44.4759,
    -73.2121
  );
  assert.deepEqual(Array.from(normalized.hourly.snowfall), [0, 1.2, 3, 0]);
  assert.deepEqual(Array.from(normalized.daily.snowfall_sum), [4.2]);
});

test('falls back cleanly to snowfall and snowfall_sum when snow_depth is absent', () => {
  const { normalizeEnsembleWeatherData } = loadAppHelpers();
  const times = makeHourlyTimes('2026-12-29', 4);
  const normalized = normalizeEnsembleWeatherData(
    {
      latitude: 44.4759,
      longitude: -73.2121,
      hourly: {
        time: times,
        snowfall_member01: [0, 0.5, 1.0, 0]
      },
      hourly_units: {
        snowfall_member01: 'inch'
      },
      daily: {
        time: ['2026-12-29'],
        snowfall_sum_member01: [1.5]
      },
      daily_units: {
        snowfall_sum_member01: 'inch'
      }
    },
    44.4759,
    -73.2121
  );
  assert.deepEqual(normalized.hourly.snowfall, [0, 0.5, 1, 0]);
  assert.deepEqual(normalized.daily.snowfall_sum, [1.5]);
});

test('fetchWeather and built worker JS request hourly snow_depth', () => {
  const appJs = fs.readFileSync(path.join(root, 'public', 'app.js'), 'utf8');
  assert.ok(appJs.includes('precipitation,snowfall,snow_depth,surface_pressure'));

  const workerSrc = fs.readFileSync(path.join(root, 'src', 'index.js'), 'utf8');
  assert.ok(workerSrc.includes('derivePositiveSnowDepthChange'));
  assert.ok(workerSrc.includes('precipitation,snowfall,snow_depth,surface_pressure'));
});
