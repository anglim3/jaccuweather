const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const root = path.resolve(__dirname, '..');
const logicPath = path.join(root, 'ios/Jaccuweather/Resources/Logic/jaccuweather-logic.js');

// USNO principal phases (UTC). The name is the phase at that instant.
const PHASES = [
  { name: 'New Moon', emoji: '🌑', iso: '2026-01-18T19:52:00Z', illum: [0, 2] },
  { name: 'First Quarter', emoji: '🌓', iso: '2026-03-25T19:18:00Z', illum: [45, 55] },
  { name: 'Full Moon', emoji: '🌕', iso: '2026-02-01T22:09:00Z', illum: [98, 100] },
  { name: 'Last Quarter', emoji: '🌗', iso: '2026-12-01T06:08:00Z', illum: [45, 55] }
];

function loadLogic() {
  const sandbox = { console };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(logicPath, 'utf8'), sandbox);
  return sandbox;
}

function loadAppMoon(SunCalc) {
  const app = fs.readFileSync(path.join(root, 'public/app.js'), 'utf8');
  const parseStart = app.indexOf('function parseLocationLocalIso');
  const parseEnd = app.indexOf('function formatIsoLocalClock');
  const moonStart = app.indexOf('function calculateMoonPhase');
  const moonEnd = app.indexOf('function getMoonPhase');
  assert.ok(parseStart > -1 && parseEnd > parseStart, 'parseLocationLocalIso');
  assert.ok(moonStart > -1 && moonEnd > moonStart, 'calculateMoonPhase');
  const sandbox = { SunCalc };
  vm.runInNewContext(
    `${app.slice(parseStart, parseEnd)}\n${app.slice(moonStart, moonEnd)}
     this.calculateMoonPhase = calculateMoonPhase;`,
    sandbox
  );
  return sandbox;
}

function phaseName(logic, ms) {
  return logic.getMoonPhase(logic.calculateMoonPhase(ms));
}

test('principal phases match known new, first quarter, full, and last quarter instants', () => {
  const { JaccuweatherLogic: logic, SunCalc } = loadLogic();
  for (const phase of PHASES) {
    const ms = Date.parse(phase.iso);
    const info = phaseName(logic, ms);
    assert.equal(info.name, phase.name, phase.iso);
    assert.equal(info.emoji, phase.emoji, phase.iso);
    const illum = logic.getMoonIllumination(ms);
    assert.ok(illum >= phase.illum[0] && illum <= phase.illum[1], `${phase.iso} illumination ${illum}`);
    const astro = SunCalc.getMoonIllumination(new Date(ms)).phase;
    assert.ok(Math.abs(logic.calculateMoonPhase(ms) - astro) < 1e-9);
  }
});

test('a drifted mean month no longer names last quarter as waning gibbous', () => {
  const { JaccuweatherLogic: logic } = loadLogic();
  // These instants are last quarter. The old 29.53058867-day count from
  // 2000-01-06T18:14Z returned a phase just under 0.72 (waning gibbous).
  for (const iso of ['2024-09-24T18:50:00Z', '2024-10-24T08:03:00Z', '2025-11-12T05:28:00Z', '2026-12-01T03:48:00Z']) {
    const info = phaseName(logic, Date.parse(iso));
    assert.equal(info.name, 'Last Quarter', iso);
    assert.equal(info.emoji, '🌗', iso);
  }
});

test('a calendar day uses the place local noon, not UTC midnight', () => {
  const { JaccuweatherLogic: logic } = loadLogic();
  const la = -8 * 3600;
  const tokyo = 9 * 3600;

  // Full moon 2026-02-01 22:09 UTC is still Feb 1 in Los Angeles and already
  // Feb 2 in Tokyo. UTC midnight of the UTC date is the previous phase.
  assert.equal(phaseName(logic, Date.parse('2026-02-01T00:00:00Z')).name, 'Waxing Gibbous');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-02-01', la)).name, 'Full Moon');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-02-02', tokyo)).name, 'Full Moon');
  assert.equal(
    logic.moonPhaseOnLocalDate('2026-02-01', la),
    logic.calculateMoonPhase(logic.parseLocationLocalIso('2026-02-01T12:00', la))
  );
  assert.equal(logic.parseLocationLocalIso('2026-02-01T12:00', la), Date.parse('2026-02-01T20:00:00Z'));

  // New moon 2026-01-18 19:52 UTC.
  assert.equal(phaseName(logic, Date.parse('2026-01-18T00:00:00Z')).name, 'Waning Crescent');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-01-18', la)).name, 'New Moon');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-01-19', tokyo)).name, 'New Moon');

  // First quarter 2026-03-25 19:18 UTC. Last quarter 2026-11-01 20:28 UTC.
  assert.equal(phaseName(logic, Date.parse('2026-03-25T00:00:00Z')).name, 'Waxing Crescent');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-03-25', la)).name, 'First Quarter');
  assert.equal(phaseName(logic, Date.parse('2026-11-01T00:00:00Z')).name, 'Waning Gibbous');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-11-01', la)).name, 'Last Quarter');
  assert.equal(logic.getMoonPhase(logic.moonPhaseOnLocalDate('2026-11-02', tokyo)).name, 'Last Quarter');
});

test('phase name does not flip in the southern hemisphere', () => {
  const { JaccuweatherLogic: logic, SunCalc } = loadLogic();
  const ms = Date.parse('2026-02-01T22:09:00Z');
  const when = new Date(ms);
  // Illumination and phase ignore latitude. Limb angle does not: a drawn
  // disc would mirror south of the equator. The card shows the phase glyph.
  assert.equal(logic.getMoonPhase(logic.calculateMoonPhase(ms)).name, 'Full Moon');
  const north = SunCalc.getMoonPosition(when, 40.71, -74.01);
  const south = SunCalc.getMoonPosition(when, -33.87, 151.21);
  assert.notEqual(Math.sign(north.parallacticAngle), Math.sign(south.parallacticAngle));
  assert.equal(SunCalc.getMoonIllumination(when).phase, logic.calculateMoonPhase(ms));
});

test('the iPhone moon card uses the phase glyph, not a Meteocon or an SF Symbol', () => {
  const view = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/CurrentConditionsView.swift'), 'utf8');
  const card = view.slice(view.indexOf('private var moonCard'), view.indexOf('private func tidesCard'));
  assert.ok(card.includes('Text(moon.emoji)'));
  assert.equal(card.includes('moonphase'), false);
  assert.equal(card.includes('systemName: "moon'), false);
  const sheet = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/MethodologySheets.swift'), 'utf8');
  const moonSheet = sheet.slice(sheet.indexOf('struct MoonSheet'), sheet.indexOf('struct ', sheet.indexOf('struct MoonSheet') + 10));
  assert.ok(moonSheet.includes('Text(moon.emoji)'));
  const sun = view.slice(view.indexOf('struct SunArcView'), view.indexOf('struct ', view.indexOf('struct SunArcView') + 10));
  assert.equal(sun.includes('Moonrise'), false);
  assert.equal(sun.includes('moonrise'), false);
  const model = fs.readFileSync(path.join(root, 'ios/Jaccuweather/ViewModels/WeatherViewModel.swift'), 'utf8');
  assert.ok(model.includes('moonPhaseOnLocalDate'));
  assert.ok(model.includes('moonPhase(on: date)'));
});

test('website phase function matches the iPhone astronomical phase', () => {
  const { SunCalc, JaccuweatherLogic: logic } = loadLogic();
  const app = loadAppMoon(SunCalc);
  const la = -8 * 3600;
  for (const phase of PHASES) {
    const ms = Date.parse(phase.iso);
    assert.equal(app.calculateMoonPhase(new Date(ms)), logic.calculateMoonPhase(ms));
  }
  assert.equal(
    app.calculateMoonPhase(new Date(logic.parseLocationLocalIso('2026-02-01T12:00', la))),
    logic.moonPhaseOnLocalDate('2026-02-01', la)
  );
  const source = fs.readFileSync(path.join(root, 'public/app.js'), 'utf8');
  assert.ok(source.includes('SunCalc.getMoonIllumination'));
  assert.equal(source.includes("new Date('2000-01-06T18:14:00Z')"), false);
  assert.ok(source.includes("parseLocationLocalIso(data.daily.time[dayIndex] + 'T12:00', data.utc_offset_seconds || 0)"));
});
