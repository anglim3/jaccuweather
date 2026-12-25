const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const path = require('path');

const root = path.resolve(__dirname, '..');

test('Santa season, NORAD route parsing, and flight position', () => {
  const binary = path.join('/tmp', 'santa-tracker-check');
  execFileSync('xcrun', [
    'swiftc',
    '-sdk', execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim(),
    '-o', binary,
    path.join(root, 'ios/Jaccuweather/Services/NOAARadarModel.swift'),
    path.join(root, 'tests/santa-tracker-check.swift')
  ], { cwd: root, stdio: 'pipe' });
  assert.match(execFileSync(binary, { encoding: 'utf8' }), /ok/);
});
