const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const path = require('path');

const root = path.resolve(__dirname, '..');

test('precip timing copy: minute line, place-local clocks, and the hourly fallback', () => {
  const binary = path.join('/tmp', 'precip-timing-copy-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary,
    path.join(root, 'ios/Shared/PrecipTimingCopy.swift'),
    path.join(root, 'tests/precip-timing-copy-check.swift')], { cwd: root, stdio: 'pipe' });
  assert.match(execFileSync(binary, { encoding: 'utf8' }), /ok/);
});
