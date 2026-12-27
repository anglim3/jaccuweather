import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, '..');
const svgRendererPath = path.join(root, 'ios', 'Jaccuweather', 'Views', 'SVGIconView.swift');
const iconsRoot = path.join(root, 'ios', 'Jaccuweather', 'Resources', 'Icons');

test('SVGIconView.swift has zero WKWebView/WebKit references and zero print calls', () => {
  const src = fs.readFileSync(svgRendererPath, 'utf8');
  assert.doesNotMatch(src, /import\s+WebKit/);
  assert.doesNotMatch(src, /WKWebView/);
  assert.doesNotMatch(src, /WebContent/);
  assert.doesNotMatch(src, /\bprint\s*\(/);
  assert.match(src, /struct SVGIconView: View/);
  assert.match(src, /var contentViewBox: String\? = nil/);
  assert.match(src, /isRemovedOnCompletion = false/);
});

test('native Swift SVG parser parses all 61 bundled SVGs and builds CALayer trees', () => {
  const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jw-svg-native-'));
  try {
    const harnessPath = path.join(tempDir, 'main.swift');
    const binaryPath = path.join(tempDir, 'svg-check');
    const harness = `
import Foundation
import CoreGraphics
import QuartzCore

func require(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \\(msg)\\n", stderr)
        exit(1)
    }
}

func collectNodes(_ nodes: [SVGNode]) -> [SVGNode] {
    var all: [SVGNode] = []
    for n in nodes {
        all.append(n)
        all.append(contentsOf: collectNodes(n.children))
    }
    return all
}

func collectLayers(_ layer: CALayer) -> [CALayer] {
    var all: [CALayer] = [layer]
    if let sublayers = layer.sublayers {
        for s in sublayers {
            all.append(contentsOf: collectLayers(s))
        }
    }
    return all
}

let path1 = SVGPathParser.parse("M10 10H30V30L10 30Z")
require(!path1.isEmpty, "basic path should not be empty")
let b1 = path1.boundingBoxOfPath
require(abs(b1.minX - 10) < 0.01 && abs(b1.maxX - 30) < 0.01, "path X bounds")
require(abs(b1.minY - 10) < 0.01 && abs(b1.maxY - 30) < 0.01, "path Y bounds")

let chained = SVGTransformParser.parse("translate(77.435 43.4939) rotate(45)")
let p0 = CGPoint(x: 0, y: 0).applying(chained)
require(abs(p0.x - 77.435) < 0.001 && abs(p0.y - 43.4939) < 0.001, "chained translate origin")
let p1 = CGPoint(x: 10, y: 0).applying(chained)
require(abs(p1.x - (77.435 + 10 * cos(.pi / 4))) < 0.001, "chained rotate X")
require(abs(p1.y - (43.4939 + 10 * sin(.pi / 4))) < 0.001, "chained rotate Y")

let rotPivot = SVGTransformParser.parse("rotate(-30 54.683 69.683)")
let pivotFixed = CGPoint(x: 54.683, y: 69.683).applying(rotPivot)
require(abs(pivotFixed.x - 54.683) < 0.001 && abs(pivotFixed.y - 69.683) < 0.001, "rotate around pivot keeps pivot fixed")

require(SVGColorParser.parsePaint("none") == SVGPaint.none, "paint none must resolve to SVGPaint.none")

let iconsRoot = CommandLine.arguments[1]
let fm = FileManager.default
var svgFiles: [URL] = []
if let en = fm.enumerator(at: URL(fileURLWithPath: iconsRoot), includingPropertiesForKeys: nil) {
    for case let url as URL in en {
        if url.pathExtension == "svg" {
            svgFiles.append(url)
        }
    }
}
svgFiles.sort { $0.path < $1.path }
require(svgFiles.count == 61, "expected 61 bundled SVGs, got \\(svgFiles.count)")

var gradientCount = 0
var clipPathCount = 0
var maskCount = 0
var transformCount = 0
var animationCount = 0
var animatedFileCount = 0
var shapeLayerCount = 0
var gradientLayerCount = 0
var layerAnimCount = 0

for url in svgFiles {
    let data = try Data(contentsOf: url)
    guard let doc = SVGDocumentParser.parse(data: data) else {
        require(false, "failed to parse \\(url.path)")
        continue
    }
    require(doc.viewBox.width > 0 && doc.viewBox.height > 0, "invalid viewBox in \\(url.lastPathComponent)")
    gradientCount += doc.gradients.count
    clipPathCount += doc.clipPaths.count
    maskCount += doc.masks.count

    let allNodes = collectNodes(doc.rootChildren)
    var fileHasAnim = false
    for n in allNodes {
        if n.transform != .identity { transformCount += 1 }
        if !n.animations.isEmpty {
            fileHasAnim = true
            animationCount += n.animations.count
        }
    }
    if fileHasAnim { animatedFileCount += 1 }

    let built = SVGLayerBuilder.build(document: doc, contentViewBox: nil, displayScale: 3)
    let layers = collectLayers(built.root)
    for l in layers {
        if l is CAShapeLayer { shapeLayerCount += 1 }
        if l is CAGradientLayer { gradientLayerCount += 1 }
        if let keys = l.animationKeys() {
            for k in keys {
                layerAnimCount += 1
                if let a = l.animation(forKey: k) {
                    require(a.isRemovedOnCompletion == false, "animation must persist in \\(url.lastPathComponent)")
                    require(a.beginTime == 0, "repeating animation must use beginTime == 0 in \\(url.lastPathComponent)")
                    if k == "svg-opacity" {
                        require(l.bounds.width >= 128 && l.bounds.height >= 128, "opacity-animated layer must have non-zero canvas bounds in \\(url.lastPathComponent)")
                        require(l.opacity > 0, "opacity-animated layer must not have permanent opacity 0 in \\(url.lastPathComponent)")
                        for child in collectLayers(l) where child !== l {
                            require(child.opacity > 0, "descendant of opacity-animated layer must not have permanent opacity 0 in \\(url.lastPathComponent)")
                        }
                    }
                }
            }
        }
    }

    let cropped = SVGLayerBuilder.build(document: doc, contentViewBox: "16 16 96 96", displayScale: 2)
    require(cropped.viewBox == CGRect(x: 16, y: 16, width: 96, height: 96), "contentViewBox override failed")
}

require(gradientCount == 142, "expected 142 gradients, got \\(gradientCount)")
require(clipPathCount == 53, "expected 53 clipPaths, got \\(clipPathCount)")
require(maskCount == 7, "expected 7 masks, got \\(maskCount)")
require(animatedFileCount == 43, "expected 43 animated SVGs, got \\(animatedFileCount)")
require(animationCount == 291, "expected 291 animations, got \\(animationCount)")
require(layerAnimCount == 291, "expected 291 attached CAAnimations, got \\(layerAnimCount)")
require(shapeLayerCount > 300, "expected >300 CAShapeLayers, got \\(shapeLayerCount)")
require(gradientLayerCount >= 140, "expected >=140 CAGradientLayers, got \\(gradientLayerCount)")
require(transformCount >= 8, "expected >=8 transformed nodes, got \\(transformCount)")

for rainName in ["overcast-day-rain.svg", "partly-cloudy-day-rain.svg"] {
    let rainURL = URL(fileURLWithPath: iconsRoot).appendingPathComponent("weather").appendingPathComponent(rainName)
    let rainData = try Data(contentsOf: rainURL)
    guard let rainDoc = SVGDocumentParser.parse(data: rainData) else {
        require(false, "failed to parse \\(rainName)")
        continue
    }
    let builtRain = SVGLayerBuilder.build(document: rainDoc, contentViewBox: nil, displayScale: 3)
    var opacityOffsets: [CFTimeInterval] = []
    for l in collectLayers(builtRain.root) {
        if let anim = l.animation(forKey: "svg-opacity") {
            require(anim.beginTime == 0, "\\(rainName) opacity anim beginTime must be 0")
            require(l.bounds == CGRect(x: 0, y: 0, width: 128, height: 128), "\\(rainName) opacity anim layer bounds must be 128x128")
            opacityOffsets.append(anim.timeOffset)
        }
    }
    require(opacityOffsets.count >= 3, "\\(rainName) must have >=3 opacity-animated raindrop layers")
    require(Set(opacityOffsets.map { Int(($0 * 1000).rounded()) }).count >= 2, "\\(rainName) raindrops must have staggered timeOffset phases")
}

print("OK files=\\(svgFiles.count) grads=\\(gradientCount) clips=\\(clipPathCount) masks=\\(maskCount) anims=\\(animationCount) shapes=\\(shapeLayerCount) gradLayers=\\(gradientLayerCount)")
`;
    fs.writeFileSync(harnessPath, harness, 'utf8');
    execFileSync(
      'swiftc',
      ['-O', '-framework', 'Foundation', '-framework', 'CoreGraphics', '-framework', 'QuartzCore', svgRendererPath, harnessPath, '-o', binaryPath],
      { stdio: 'pipe' }
    );
    const out = execFileSync(binaryPath, [iconsRoot], { encoding: 'utf8' });
    assert.match(out, /OK files=61 grads=142 clips=53 masks=7 anims=291/);
  } finally {
    fs.rmSync(tempDir, { recursive: true, force: true });
  }
});
