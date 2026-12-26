const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const root = path.resolve(__dirname, '..');
const svgSourcePath = path.join(root, 'ios/Jaccuweather/Views/SVGIconView.swift');
const svgSource = fs.readFileSync(svgSourcePath, 'utf8');

function extractStruct(source, name) {
  const start = source.indexOf(`struct ${name}`);
  assert.ok(start !== -1, `Could not find struct ${name} in SVGIconView.swift`);
  let depth = 0;
  let opened = false;
  for (let i = start; i < source.length; i += 1) {
    const ch = source[i];
    if (ch === '{') {
      depth += 1;
      opened = true;
    } else if (ch === '}') {
      depth -= 1;
      if (opened && depth === 0) {
        return source.slice(start, i + 1);
      }
    }
  }
  throw new Error(`Unclosed struct ${name}`);
}

function runLoadStateHarness() {
  const structCode = extractStruct(svgSource, 'SVGIconLoadState');
  const harness = `
import Foundation

${structCode}

func check(_ cond: @autoclosure () -> Bool, _ msg: String) {
    if !cond() {
        fputs("FAIL: \\(msg)\\n", stderr)
        exit(1)
    }
}

var s = SVGIconLoadState()
check(s.shouldLoad(key: "a", currentGeneration: 0), "initial state should load")
check(!s.canReuse(key: "a", currentGeneration: 0), "initial state cannot reuse")

s.startLoad(key: "a", generation: 0)
check(!s.shouldLoad(key: "a", currentGeneration: 0), "in-flight same key should not reload")
check(!s.canReuse(key: "a", currentGeneration: 0), "in-flight view cannot reuse")
let interrupted = s.prepareForPool()
check(interrupted, "mid-load recycle must signal interrupted")
check(!s.canReuse(key: "a", currentGeneration: 0), "mid-load recycled view cannot reuse")
check(s.shouldLoad(key: "a", currentGeneration: 0), "mid-load recycled view must reload")

s.startLoad(key: "a", generation: 0)
s.didFinish(generation: 0)
check(s.canReuse(key: "a", currentGeneration: 0), "finished view can reuse for same key and generation")
check(!s.shouldLoad(key: "a", currentGeneration: 0), "finished view should not reload")
check(!s.prepareForPool(), "clean recycle should not signal interrupted")
check(s.canReuse(key: "a", currentGeneration: 0), "clean recycled view stays reusable")

s.didFail()
check(!s.canReuse(key: "a", currentGeneration: 0), "failed view cannot reuse")
check(s.shouldLoad(key: "a", currentGeneration: 0), "failed view must reload")
check(!s.prepareForPool(), "failed recycle does not interrupt")
check(!s.canReuse(key: "a", currentGeneration: 0), "failed recycled view clears finished key")

s.startLoad(key: "b", generation: 0)
s.didFinish(generation: 0)
s.didTerminate()
check(!s.canReuse(key: "b", currentGeneration: 0), "terminated view cannot reuse")
check(s.shouldLoad(key: "b", currentGeneration: 0), "terminated view must reload")

s.startLoad(key: "c", generation: 0)
s.didFinish(generation: 0)
check(!s.canReuse(key: "c", currentGeneration: 1), "generation bump prevents reuse")
check(s.shouldLoad(key: "c", currentGeneration: 1), "generation bump forces reload")

s.startLoad(key: "d", generation: 1)
s.didFinish(generation: 2)
check(!s.canReuse(key: "d", currentGeneration: 2), "stale didFinish must not mark ready")
check(s.shouldLoad(key: "d", currentGeneration: 2), "stale didFinish must force reload")

s.startLoad(key: "e", generation: 2)
s.didFinish(generation: 2)
s.startLoad(key: "f", generation: 2)
check(s.prepareForPool(), "recycling during second load must interrupt")
check(!s.canReuse(key: "e", currentGeneration: 2), "old key must not be reusable after interrupted second load")
check(!s.canReuse(key: "f", currentGeneration: 2), "new key must not be reusable after interrupted second load")

print("ok")
`;
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'svg-icon-pool-'));
  try {
    const tmpSwift = path.join(tmpDir, 'check.swift');
    const tmpBin = path.join(tmpDir, 'check');
    fs.writeFileSync(tmpSwift, harness);
    const sdk = execFileSync('xcrun', ['--sdk', 'macosx', '--show-sdk-path'], { encoding: 'utf8' }).trim();
    execFileSync('xcrun', ['swiftc', '-sdk', sdk, '-o', tmpBin, tmpSwift], { stdio: 'pipe' });
    return execFileSync(tmpBin, { encoding: 'utf8' }).trim();
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

test('SVGIconLoadState handles mid-load recycle, failures, termination, and generation bumps', () => {
  assert.equal(runLoadStateHarness(), 'ok');
});

test('SVGIconView implements WebContent recovery and lifecycle invalidation', () => {
  assert.match(svgSource, /func webViewWebContentProcessDidTerminate\(/);
  assert.match(svgSource, /func webView\(_ webView: WKWebView, didFailProvisionalNavigation /);
  assert.match(svgSource, /func webView\(_ webView: WKWebView, didFail navigation:/);
  assert.match(svgSource, /override func didMoveToWindow\(\)/);
  assert.match(svgSource, /UIApplication\.didBecomeActiveNotification/);
  assert.match(svgSource, /UIApplication\.didEnterBackgroundNotification/);
  assert.match(svgSource, /UIApplication\.didReceiveMemoryWarningNotification/);
  assert.match(svgSource, /webView\.stopLoading\(\)/);
  assert.match(svgSource, /SVGWebViewPool\.invalidateAll\(\)/);
  assert.doesNotMatch(svgSource, /suppressesIncrementalRendering\s*=\s*true/);
  assert.doesNotMatch(svgSource, /\bprint\(/);
});

test('StaticSVGRasterizer handles provisional failure and WebContent termination', () => {
  const rasterStart = svgSource.indexOf('private final class StaticSVGRasterizer');
  assert.ok(rasterStart !== -1, 'StaticSVGRasterizer found');
  const poolStart = svgSource.indexOf('private enum SVGWebViewPool', rasterStart);
  assert.ok(poolStart !== -1, 'SVGWebViewPool found');
  const rasterCode = svgSource.slice(rasterStart, poolStart);
  assert.match(rasterCode, /didFailProvisionalNavigation[\s\S]*?navContinuation\?\.resume\(\)/);
  assert.match(rasterCode, /webViewWebContentProcessDidTerminate[\s\S]*?navContinuation\?\.resume\(\)/);
  assert.match(rasterCode, /lastNavigationFailed = true/);
  assert.match(rasterCode, /guard !lastNavigationFailed else \{ return nil \}/);
});
