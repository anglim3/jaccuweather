const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(root, 'ios/Jaccuweather', p), 'utf8');

test('nice score reads as "N out of 10"', () => {
  const scores = read('Services/HealthScores.swift');
  assert.ok(scores.includes('out of 10'));
  assert.ok(scores.includes('niceScoreText'));
  assert.ok(!scores.includes('/10'));

  const sheets = read('Views/MethodologySheets.swift');
  assert.ok(sheets.includes('out of 10'));
  assert.ok(sheets.includes('niceScoreText'));
  assert.ok(!sheets.includes('"\\($0)/10"'));

  const pollen = read('Views/HealthPollenView.swift');
  assert.ok(!pollen.includes('niceParts'));
  assert.ok(!pollen.includes('niceLine'));
  assert.ok(pollen.includes('niceScoreText'));
});
