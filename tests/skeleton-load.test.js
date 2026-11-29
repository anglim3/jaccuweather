const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const policy = path.join(root, 'ios/Jaccuweather/Views/SkeletonPolicy.swift');
const check = path.join(root, 'tests/skeleton-load-check.swift');

test('skeleton policy decides when loading placeholders show', () => {
  assert.ok(fs.existsSync(policy));
  const binary = path.join('/tmp', 'skeleton-load-check');
  const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
  execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', binary, policy, check], { cwd: root, stdio: 'pipe' });
  assert.match(execFileSync(binary, { encoding: 'utf8' }), /ok/);
});

test('ContentView no longer presents a loading spinner', () => {
  const src = fs.readFileSync(path.join(root, 'ios/Jaccuweather/Views/ContentView.swift'), 'utf8');
  assert.ok(!src.includes('ProgressView'));
  assert.ok(src.includes('Location is off'));
});

test('-skeleton 1 launch flag exists', () => {
  const src = fs.readFileSync(path.join(root, 'ios/Jaccuweather/JaccuweatherApp.swift'), 'utf8');
  assert.match(src, /showSkeleton: Bool \{ value\("skeleton"\) == "1" \}/);
});
