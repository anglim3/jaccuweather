const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const store = path.join(root, 'ios/Jaccuweather/Models/WhatsNewStore.swift');
const check = path.join(root, 'tests/whats-new-check.swift');

test('whats new shows once per version', () => {
  assert.ok(fs.existsSync(store));
  const binary = path.join('/tmp', 'whats-new-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, store, check], { cwd: root, stdio: 'pipe' });
  const output = execFileSync(binary, { encoding: 'utf8' });
  assert.match(output, /ok/);
});

test('every whats new icon exists in the bundle', () => {
  const src = fs.readFileSync(store, 'utf8');
  const re = /icon: "([^"]+)", folder: "([^"]+)"/g;
  let m, n = 0;
  while ((m = re.exec(src))) {
    n++;
    assert.ok(fs.existsSync(path.join(root, 'ios/Jaccuweather/Resources/Icons', m[2], m[1] + '.svg')), m[0]);
  }
  assert.ok(n >= 6);
});
