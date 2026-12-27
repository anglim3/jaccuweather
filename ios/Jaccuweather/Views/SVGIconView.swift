import Foundation
import CoreGraphics
import QuartzCore

#if canImport(UIKit)
import SwiftUI
import UIKit

struct SVGIconView: View {
    let fileName: String
    let folder: String
    var pointSize: CGFloat = 36
    var contentViewBox: String? = nil

    var body: some View {
        SVGLayerRepresentable(
            fileName: fileName,
            folder: folder,
            contentViewBox: contentViewBox
        )
        .frame(width: pointSize, height: pointSize)
        .accessibilityHidden(true)
    }
}

private struct SVGLayerRepresentable: UIViewRepresentable {
    let fileName: String
    let folder: String
    let contentViewBox: String?

    func makeUIView(context: Context) -> SVGLayerHostView {
        SVGLayerHostView(frame: .zero)
    }

    func updateUIView(_ uiView: SVGLayerHostView, context: Context) {
        uiView.configure(folder: folder, fileName: fileName, contentViewBox: contentViewBox)
    }
}

private final class SVGLayerHostView: UIView {
    private var loadedKey: String?
    private var svgRootLayer: CALayer?
    private var activeViewBox: CGRect = CGRect(x: 0, y: 0, width: 128, height: 128)
    private var lastDisplayScale: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = true
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = true
        isUserInteractionEnabled = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let scale = currentDisplayScale()
        if scale != lastDisplayScale, let loadedKey {
            self.loadedKey = nil
            let parts = loadedKey.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 3 {
                configure(folder: parts[0], fileName: parts[1], contentViewBox: parts[2].isEmpty ? nil : parts[2])
            }
        }
        applyLayoutTransform()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyLayoutTransform()
    }

    func configure(folder: String, fileName: String, contentViewBox: String?) {
        let bare = SVGDocumentCache.bareName(fileName)
        let key = "\(folder)|\(bare)|\(contentViewBox ?? "")"
        guard !folder.isEmpty, !bare.isEmpty else { return }
        guard key != loadedKey else {
            applyLayoutTransform()
            return
        }
        loadedKey = key
        let scale = currentDisplayScale()
        lastDisplayScale = scale

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        svgRootLayer?.removeFromSuperlayer()
        svgRootLayer = nil

        guard let document = SVGDocumentCache.shared.document(folder: folder, fileName: bare) else {
            CATransaction.commit()
            return
        }
        let built = SVGLayerBuilder.build(
            document: document,
            contentViewBox: contentViewBox,
            displayScale: scale
        )
        activeViewBox = built.viewBox
        svgRootLayer = built.root
        layer.addSublayer(built.root)
        applyLayoutTransform()
        CATransaction.commit()
    }

    private func currentDisplayScale() -> CGFloat {
        if let windowScale = window?.screen.scale, windowScale > 0 {
            return windowScale
        }
        if traitCollection.displayScale > 0 {
            return traitCollection.displayScale
        }
        return 2
    }

    private func applyLayoutTransform() {
        guard let root = svgRootLayer else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0, activeViewBox.width > 0, activeViewBox.height > 0 else { return }

        let scale = min(width / activeViewBox.width, height / activeViewBox.height)
        let offsetX = (width - activeViewBox.width * scale) * 0.5 - activeViewBox.minX * scale
        let offsetY = (height - activeViewBox.height * scale) * 0.5 - activeViewBox.minY * scale

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.transform = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: offsetX, ty: offsetY)
        )
        CATransaction.commit()
    }
}

private final class SVGDocumentCache: @unchecked Sendable {
    static let shared = SVGDocumentCache()
    private let lock = NSLock()
    private var cache: [String: SVGDocument] = [:]

    static func bareName(_ fileName: String) -> String {
        fileName.hasSuffix(".svg") ? String(fileName.dropLast(4)) : fileName
    }

    func document(folder: String, fileName: String) -> SVGDocument? {
        let name = Self.bareName(fileName)
        let key = "\(folder)/\(name)"
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let url = locate(folder: folder, fileName: name),
              let data = try? Data(contentsOf: url),
              let parsed = SVGDocumentParser.parse(data: data) else {
            return nil
        }

        lock.lock()
        cache[key] = parsed
        lock.unlock()
        return parsed
    }

    private func locate(folder: String, fileName: String) -> URL? {
        let candidates = [
            Bundle.main.url(forResource: fileName, withExtension: "svg", subdirectory: "Icons/\(folder)"),
            Bundle.main.url(forResource: fileName, withExtension: "svg", subdirectory: "Resources/Icons/\(folder)")
        ]
        return candidates.compactMap { $0 }.first
    }
}
#endif

struct SVGColor: Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])
            ?? CGColor(gray: 0, alpha: a)
    }

    static let black = SVGColor(r: 0, g: 0, b: 0, a: 1)
    static let white = SVGColor(r: 1, g: 1, b: 1, a: 1)
}

enum SVGPaint: Equatable {
    case none
    case color(SVGColor)
    case gradient(String)
}

struct SVGGradientStop: Equatable {
    let offset: CGFloat
    let color: SVGColor
}

struct SVGLinearGradient: Equatable {
    let id: String
    let x1: CGFloat
    let y1: CGFloat
    let x2: CGFloat
    let y2: CGFloat
    let stops: [SVGGradientStop]
}

struct SVGStyle: Equatable {
    var fill: SVGPaint = .color(.black)
    var stroke: SVGPaint = .none
    var strokeWidth: CGFloat = 1
    var strokeLineCap: CAShapeLayerLineCap = .butt
    var strokeLineJoin: CAShapeLayerLineJoin = .miter
    var strokeMiterLimit: CGFloat = 4
    var fillRule: CAShapeLayerFillRule = .nonZero
    var opacity: Float = 1
}

enum SVGGeometry: Equatable {
    case path(String)
    case rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, rx: CGFloat)
    case circle(cx: CGFloat, cy: CGFloat, r: CGFloat)
}

struct SVGAnimation: Equatable {
    enum Kind: Equatable {
        case opacity
        case translate
        case scale
        case rotate
    }

    let kind: Kind
    let duration: CFTimeInterval
    let begin: CFTimeInterval
    let opacityValues: [Float]
    let transformValues: [[CGFloat]]
    let keyTimes: [Double]?
    let keySplines: [(Float, Float, Float, Float)]
    let isSpline: Bool
    let repeatIndefinite: Bool
    let additiveSum: Bool

    static func == (lhs: SVGAnimation, rhs: SVGAnimation) -> Bool {
        lhs.kind == rhs.kind &&
        lhs.duration == rhs.duration &&
        lhs.begin == rhs.begin &&
        lhs.opacityValues == rhs.opacityValues &&
        lhs.transformValues == rhs.transformValues &&
        lhs.keyTimes == rhs.keyTimes &&
        lhs.isSpline == rhs.isSpline &&
        lhs.repeatIndefinite == rhs.repeatIndefinite &&
        lhs.additiveSum == rhs.additiveSum &&
        lhs.keySplines.count == rhs.keySplines.count
    }
}

final class SVGNode: Equatable {
    enum Kind: Equatable {
        case group
        case shape(SVGGeometry)
    }

    let kind: Kind
    let id: String?
    let style: SVGStyle
    let transform: CGAffineTransform
    let clipPathId: String?
    let maskId: String?
    var animations: [SVGAnimation] = []
    var children: [SVGNode] = []

    init(
        kind: Kind,
        id: String?,
        style: SVGStyle,
        transform: CGAffineTransform,
        clipPathId: String?,
        maskId: String?
    ) {
        self.kind = kind
        self.id = id
        self.style = style
        self.transform = transform
        self.clipPathId = clipPathId
        self.maskId = maskId
    }

    static func == (lhs: SVGNode, rhs: SVGNode) -> Bool {
        lhs.kind == rhs.kind &&
        lhs.id == rhs.id &&
        lhs.style == rhs.style &&
        lhs.transform == rhs.transform &&
        lhs.clipPathId == rhs.clipPathId &&
        lhs.maskId == rhs.maskId &&
        lhs.animations == rhs.animations &&
        lhs.children == rhs.children
    }
}

struct SVGDocument {
    let viewBox: CGRect
    let gradients: [String: SVGLinearGradient]
    let clipPaths: [String: [SVGNode]]
    let masks: [String: [SVGNode]]
    let rootChildren: [SVGNode]
}

enum SVGNumberScanner {
    static func parseAll(_ string: String) -> [CGFloat] {
        var result: [CGFloat] = []
        var index = string.startIndex
        let end = string.endIndex

        func skipSeparators() {
            while index < end {
                let c = string[index]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," {
                    index = string.index(after: index)
                } else {
                    break
                }
            }
        }

        while index < end {
            skipSeparators()
            if index >= end { break }
            let start = index
            if string[index] == "+" || string[index] == "-" {
                index = string.index(after: index)
            }
            var hasDigits = false
            while index < end && string[index].isASCII && string[index].isNumber {
                hasDigits = true
                index = string.index(after: index)
            }
            if index < end && string[index] == "." {
                index = string.index(after: index)
                while index < end && string[index].isASCII && string[index].isNumber {
                    hasDigits = true
                    index = string.index(after: index)
                }
            }
            if hasDigits && index < end && (string[index] == "e" || string[index] == "E") {
                let expIndex = string.index(after: index)
                var scan = expIndex
                if scan < end && (string[scan] == "+" || string[scan] == "-") {
                    scan = string.index(after: scan)
                }
                var hasExpDigits = false
                while scan < end && string[scan].isASCII && string[scan].isNumber {
                    hasExpDigits = true
                    scan = string.index(after: scan)
                }
                if hasExpDigits {
                    index = scan
                }
            }
            if !hasDigits {
                break
            }
            if let value = Double(string[start..<index]) {
                result.append(CGFloat(value))
            }
        }
        return result
    }

    static func parseFirst(_ string: String?) -> CGFloat? {
        guard let string else { return nil }
        return parseAll(string).first
    }

    static func parseViewBox(_ string: String?) -> CGRect? {
        guard let string else { return nil }
        let nums = parseAll(string)
        guard nums.count == 4, nums[2] > 0, nums[3] > 0 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    static func parseDuration(_ string: String?) -> CFTimeInterval? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasSuffix("ms"), let val = Double(raw.dropLast(2)) {
            return val / 1000.0
        }
        if raw.hasSuffix("s"), let val = Double(raw.dropLast(1)) {
            return val
        }
        return Double(raw)
    }
}

enum SVGColorParser {
    static func parse(_ string: String?) -> SVGColor? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "none", "transparent":
            return nil
        case "white":
            return .white
        case "black":
            return .black
        default:
            break
        }
        if raw.hasPrefix("#") {
            let hex = String(raw.dropFirst())
            var value: UInt64 = 0
            guard Scanner(string: hex).scanHexInt64(&value) else { return nil }
            switch hex.count {
            case 3:
                let r = CGFloat((value >> 8) & 0xF) / 15.0
                let g = CGFloat((value >> 4) & 0xF) / 15.0
                let b = CGFloat(value & 0xF) / 15.0
                return SVGColor(r: r, g: g, b: b, a: 1)
            case 6:
                let r = CGFloat((value >> 16) & 0xFF) / 255.0
                let g = CGFloat((value >> 8) & 0xFF) / 255.0
                let b = CGFloat(value & 0xFF) / 255.0
                return SVGColor(r: r, g: g, b: b, a: 1)
            case 8:
                let r = CGFloat((value >> 24) & 0xFF) / 255.0
                let g = CGFloat((value >> 16) & 0xFF) / 255.0
                let b = CGFloat((value >> 8) & 0xFF) / 255.0
                let a = CGFloat(value & 0xFF) / 255.0
                return SVGColor(r: r, g: g, b: b, a: a)
            default:
                return nil
            }
        }
        if raw.hasPrefix("rgb(") || raw.hasPrefix("rgba(") {
            let inside = raw.drop(while: { $0 != "(" }).dropFirst().prefix(while: { $0 != ")" })
            let nums = SVGNumberScanner.parseAll(String(inside))
            guard nums.count >= 3 else { return nil }
            let alpha = nums.count >= 4 ? min(max(nums[3], 0), 1) : 1
            return SVGColor(
                r: min(max(nums[0] / 255.0, 0), 1),
                g: min(max(nums[1] / 255.0, 0), 1),
                b: min(max(nums[2] / 255.0, 0), 1),
                a: alpha
            )
        }
        return nil
    }

    static func parsePaint(_ string: String?) -> SVGPaint? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased() == "none" {
            return SVGPaint.none
        }
        if let id = parseURLRef(raw) {
            return .gradient(id)
        }
        if let color = parse(raw) {
            return .color(color)
        }
        return nil
    }

    static func parseURLRef(_ string: String?) -> String? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("url("), raw.hasSuffix(")") else {
            return nil
        }
        var inside = raw.dropFirst(4).dropLast(1).trimmingCharacters(in: .whitespacesAndNewlines)
        if (inside.hasPrefix("\"") && inside.hasSuffix("\"")) || (inside.hasPrefix("'") && inside.hasSuffix("'")) {
            inside = String(inside.dropFirst().dropLast())
        }
        if inside.hasPrefix("#") {
            inside = String(inside.dropFirst())
        }
        return inside.isEmpty ? nil : inside
    }
}

enum SVGTransformParser {
    static func parse(_ string: String?) -> CGAffineTransform {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .identity
        }
        var result: CGAffineTransform = .identity
        var index = raw.startIndex
        let end = raw.endIndex

        while index < end {
            while index < end && (raw[index] == " " || raw[index] == "\t" || raw[index] == "\n" || raw[index] == "\r" || raw[index] == ",") {
                index = raw.index(after: index)
            }
            if index >= end { break }
            let nameStart = index
            while index < end && raw[index] != "(" {
                index = raw.index(after: index)
            }
            let name = raw[nameStart..<index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard index < end, raw[index] == "(" else { break }
            index = raw.index(after: index)
            let argStart = index
            while index < end && raw[index] != ")" {
                index = raw.index(after: index)
            }
            let args = SVGNumberScanner.parseAll(String(raw[argStart..<index]))
            if index < end {
                index = raw.index(after: index)
            }

            switch name {
            case "translate":
                let tx = args.count >= 1 ? args[0] : 0
                let ty = args.count >= 2 ? args[1] : 0
                result = result.translatedBy(x: tx, y: ty)
            case "rotate":
                guard args.count >= 1 else { break }
                let radians = args[0] * .pi / 180.0
                if args.count >= 3 {
                    let cx = args[1]
                    let cy = args[2]
                    result = result
                        .translatedBy(x: cx, y: cy)
                        .rotated(by: radians)
                        .translatedBy(x: -cx, y: -cy)
                } else {
                    result = result.rotated(by: radians)
                }
            case "scale":
                let sx = args.count >= 1 ? args[0] : 1
                let sy = args.count >= 2 ? args[1] : sx
                result = result.scaledBy(x: sx, y: sy)
            default:
                break
            }
        }
        return result
    }
}

enum SVGPathParser {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var index = d.startIndex
        let end = d.endIndex
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var activeCommand: Character = "\0"

        func skipSeparators() {
            while index < end {
                let c = d[index]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," {
                    index = d.index(after: index)
                } else {
                    break
                }
            }
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            if index >= end { return nil }
            let start = index
            if d[index] == "+" || d[index] == "-" {
                index = d.index(after: index)
            }
            var hasDigits = false
            while index < end && d[index].isASCII && d[index].isNumber {
                hasDigits = true
                index = d.index(after: index)
            }
            if index < end && d[index] == "." {
                index = d.index(after: index)
                while index < end && d[index].isASCII && d[index].isNumber {
                    hasDigits = true
                    index = d.index(after: index)
                }
            }
            if hasDigits && index < end && (d[index] == "e" || d[index] == "E") {
                var scan = d.index(after: index)
                if scan < end && (d[scan] == "+" || d[scan] == "-") {
                    scan = d.index(after: scan)
                }
                var hasExp = false
                while scan < end && d[scan].isASCII && d[scan].isNumber {
                    hasExp = true
                    scan = d.index(after: scan)
                }
                if hasExp {
                    index = scan
                }
            }
            if !hasDigits {
                index = start
                return nil
            }
            guard let val = Double(d[start..<index]) else { return nil }
            return CGFloat(val)
        }

        while index < end {
            skipSeparators()
            if index >= end { break }
            let ch = d[index]
            if ch.isASCII && ch.isLetter {
                activeCommand = ch
                index = d.index(after: index)
            }

            switch activeCommand {
            case "M":
                guard let x = readNumber(), let y = readNumber() else { return path }
                current = CGPoint(x: x, y: y)
                subpathStart = current
                path.move(to: current)
                activeCommand = "L"
            case "m":
                guard let dx = readNumber(), let dy = readNumber() else { return path }
                current = CGPoint(x: current.x + dx, y: current.y + dy)
                subpathStart = current
                path.move(to: current)
                activeCommand = "l"
            case "L":
                guard let x = readNumber(), let y = readNumber() else { return path }
                current = CGPoint(x: x, y: y)
                path.addLine(to: current)
            case "l":
                guard let dx = readNumber(), let dy = readNumber() else { return path }
                current = CGPoint(x: current.x + dx, y: current.y + dy)
                path.addLine(to: current)
            case "H":
                guard let x = readNumber() else { return path }
                current = CGPoint(x: x, y: current.y)
                path.addLine(to: current)
            case "h":
                guard let dx = readNumber() else { return path }
                current = CGPoint(x: current.x + dx, y: current.y)
                path.addLine(to: current)
            case "V":
                guard let y = readNumber() else { return path }
                current = CGPoint(x: current.x, y: y)
                path.addLine(to: current)
            case "v":
                guard let dy = readNumber() else { return path }
                current = CGPoint(x: current.x, y: current.y + dy)
                path.addLine(to: current)
            case "C":
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                current = CGPoint(x: x, y: y)
                path.addCurve(
                    to: current,
                    control1: CGPoint(x: x1, y: y1),
                    control2: CGPoint(x: x2, y: y2)
                )
            case "c":
                guard let dx1 = readNumber(), let dy1 = readNumber(),
                      let dx2 = readNumber(), let dy2 = readNumber(),
                      let dx = readNumber(), let dy = readNumber() else { return path }
                let c1 = CGPoint(x: current.x + dx1, y: current.y + dy1)
                let c2 = CGPoint(x: current.x + dx2, y: current.y + dy2)
                current = CGPoint(x: current.x + dx, y: current.y + dy)
                path.addCurve(to: current, control1: c1, control2: c2)
            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                activeCommand = "\0"
            default:
                return path
            }
        }
        return path
    }

    static func cgPath(for geometry: SVGGeometry) -> CGPath {
        switch geometry {
        case .path(let d):
            return parse(d)
        case .rect(let x, let y, let width, let height, let rx):
            let rect = CGRect(x: x, y: y, width: width, height: height)
            if rx > 0 {
                let radius = min(rx, min(width, height) * 0.5)
                return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            }
            return CGPath(rect: rect, transform: nil)
        case .circle(let cx, let cy, let r):
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            return CGPath(ellipseIn: rect, transform: nil)
        }
    }
}

final class SVGDocumentParser: NSObject, XMLParserDelegate {
    static func parse(data: Data) -> SVGDocument? {
        let delegate = SVGDocumentParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        guard parser.parse(), delegate.parseError == nil, delegate.sawSVG else {
            return nil
        }
        return SVGDocument(
            viewBox: delegate.viewBox,
            gradients: delegate.gradients,
            clipPaths: delegate.clipPaths,
            masks: delegate.masks,
            rootChildren: delegate.rootChildren
        )
    }

    private var sawSVG = false
    private var viewBox = CGRect(x: 0, y: 0, width: 128, height: 128)
    private var gradients: [String: SVGLinearGradient] = [:]
    private var clipPaths: [String: [SVGNode]] = [:]
    private var masks: [String: [SVGNode]] = [:]
    private var rootChildren: [SVGNode] = []

    private var styleStack: [SVGStyle] = [SVGStyle()]
    private var nodeStack: [SVGNode] = []
    private var activeGradient: (id: String, x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat, stops: [(offset: CGFloat?, color: SVGColor)])?
    private var activeClipPathId: String?
    private var activeMaskId: String?
    private var activeDefNodes: [SVGNode] = []
    private var parseError: Error?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let tag = elementName.split(separator: ":").last.map(String.init) ?? elementName

        switch tag {
        case "svg":
            sawSVG = true
            if let vb = SVGNumberScanner.parseViewBox(attributeDict["viewBox"]) {
                viewBox = vb
            }
            var style = styleStack.last ?? SVGStyle()
            applyInheritedStyle(attributes: attributeDict, to: &style)
            style.opacity = 1
            styleStack.append(style)

        case "defs":
            break

        case "linearGradient":
            guard let id = attributeDict["id"], !id.isEmpty else { return }
            let x1 = SVGNumberScanner.parseFirst(attributeDict["x1"]) ?? 0
            let y1 = SVGNumberScanner.parseFirst(attributeDict["y1"]) ?? 0
            let x2 = SVGNumberScanner.parseFirst(attributeDict["x2"]) ?? 0
            let y2 = SVGNumberScanner.parseFirst(attributeDict["y2"]) ?? 0
            activeGradient = (id: id, x1: x1, y1: y1, x2: x2, y2: y2, stops: [])

        case "stop":
            guard var grad = activeGradient else { return }
            let rawOffset = attributeDict["offset"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let offset: CGFloat?
            if let rawOffset, !rawOffset.isEmpty {
                if rawOffset.hasSuffix("%"), let pct = Double(rawOffset.dropLast()) {
                    offset = CGFloat(pct / 100.0)
                } else {
                    offset = SVGNumberScanner.parseFirst(rawOffset)
                }
            } else {
                offset = nil
            }
            let color = SVGColorParser.parse(attributeDict["stop-color"]) ?? .black
            grad.stops.append((offset: offset, color: color))
            activeGradient = grad

        case "clipPath":
            activeClipPathId = attributeDict["id"]
            activeDefNodes = []

        case "mask":
            activeMaskId = attributeDict["id"]
            activeDefNodes = []

        case "g":
            var style = styleStack.last ?? SVGStyle()
            style.opacity = 1
            applyInheritedStyle(attributes: attributeDict, to: &style)
            let nodeOpacity = Float(SVGNumberScanner.parseFirst(attributeDict["opacity"]) ?? 1)
            style.opacity = nodeOpacity
            let node = SVGNode(
                kind: .group,
                id: attributeDict["id"],
                style: style,
                transform: SVGTransformParser.parse(attributeDict["transform"]),
                clipPathId: SVGColorParser.parseURLRef(attributeDict["clip-path"]),
                maskId: SVGColorParser.parseURLRef(attributeDict["mask"])
            )
            appendNode(node)
            nodeStack.append(node)
            var childInherited = style
            childInherited.opacity = 1
            styleStack.append(childInherited)

        case "path":
            guard let d = attributeDict["d"], !d.isEmpty else { return }
            var style = styleStack.last ?? SVGStyle()
            style.opacity = 1
            applyInheritedStyle(attributes: attributeDict, to: &style)
            style.opacity = Float(SVGNumberScanner.parseFirst(attributeDict["opacity"]) ?? 1)
            let node = SVGNode(
                kind: .shape(.path(d)),
                id: attributeDict["id"],
                style: style,
                transform: SVGTransformParser.parse(attributeDict["transform"]),
                clipPathId: SVGColorParser.parseURLRef(attributeDict["clip-path"]),
                maskId: SVGColorParser.parseURLRef(attributeDict["mask"])
            )
            appendNode(node)
            nodeStack.append(node)

        case "rect":
            let x = SVGNumberScanner.parseFirst(attributeDict["x"]) ?? 0
            let y = SVGNumberScanner.parseFirst(attributeDict["y"]) ?? 0
            let width = SVGNumberScanner.parseFirst(attributeDict["width"]) ?? 0
            let height = SVGNumberScanner.parseFirst(attributeDict["height"]) ?? 0
            let rx = SVGNumberScanner.parseFirst(attributeDict["rx"]) ?? 0
            var style = styleStack.last ?? SVGStyle()
            style.opacity = 1
            applyInheritedStyle(attributes: attributeDict, to: &style)
            style.opacity = Float(SVGNumberScanner.parseFirst(attributeDict["opacity"]) ?? 1)
            let node = SVGNode(
                kind: .shape(.rect(x: x, y: y, width: width, height: height, rx: rx)),
                id: attributeDict["id"],
                style: style,
                transform: SVGTransformParser.parse(attributeDict["transform"]),
                clipPathId: SVGColorParser.parseURLRef(attributeDict["clip-path"]),
                maskId: SVGColorParser.parseURLRef(attributeDict["mask"])
            )
            appendNode(node)
            nodeStack.append(node)

        case "circle":
            let cx = SVGNumberScanner.parseFirst(attributeDict["cx"]) ?? 0
            let cy = SVGNumberScanner.parseFirst(attributeDict["cy"]) ?? 0
            let r = SVGNumberScanner.parseFirst(attributeDict["r"]) ?? 0
            var style = styleStack.last ?? SVGStyle()
            style.opacity = 1
            applyInheritedStyle(attributes: attributeDict, to: &style)
            style.opacity = Float(SVGNumberScanner.parseFirst(attributeDict["opacity"]) ?? 1)
            let node = SVGNode(
                kind: .shape(.circle(cx: cx, cy: cy, r: r)),
                id: attributeDict["id"],
                style: style,
                transform: SVGTransformParser.parse(attributeDict["transform"]),
                clipPathId: SVGColorParser.parseURLRef(attributeDict["clip-path"]),
                maskId: SVGColorParser.parseURLRef(attributeDict["mask"])
            )
            appendNode(node)
            nodeStack.append(node)

        case "animate":
            guard attributeDict["attributeName"] == "opacity",
                  let parent = nodeStack.last,
                  let anim = parseOpacityAnimation(attributeDict) else { return }
            parent.animations.append(anim)

        case "animateTransform":
            guard attributeDict["attributeName"] == "transform",
                  let parent = nodeStack.last,
                  let anim = parseTransformAnimation(attributeDict) else { return }
            parent.animations.append(anim)

        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.split(separator: ":").last.map(String.init) ?? elementName

        switch tag {
        case "svg":
            if styleStack.count > 1 { styleStack.removeLast() }

        case "linearGradient":
            guard let grad = activeGradient else { return }
            let count = grad.stops.count
            let resolvedStops: [SVGGradientStop] = grad.stops.enumerated().map { idx, stop in
                let fallback: CGFloat = count <= 1 ? 0 : CGFloat(idx) / CGFloat(count - 1)
                return SVGGradientStop(offset: stop.offset ?? fallback, color: stop.color)
            }
            gradients[grad.id] = SVGLinearGradient(
                id: grad.id,
                x1: grad.x1,
                y1: grad.y1,
                x2: grad.x2,
                y2: grad.y2,
                stops: resolvedStops
            )
            activeGradient = nil

        case "clipPath":
            if let id = activeClipPathId {
                clipPaths[id] = activeDefNodes
            }
            activeClipPathId = nil
            activeDefNodes = []

        case "mask":
            if let id = activeMaskId {
                masks[id] = activeDefNodes
            }
            activeMaskId = nil
            activeDefNodes = []

        case "g":
            if !nodeStack.isEmpty { nodeStack.removeLast() }
            if styleStack.count > 1 { styleStack.removeLast() }

        case "path", "rect", "circle":
            if !nodeStack.isEmpty { nodeStack.removeLast() }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred error: Error) {
        parseError = error
    }

    private func appendNode(_ node: SVGNode) {
        if activeClipPathId != nil || activeMaskId != nil {
            activeDefNodes.append(node)
        } else if let parent = nodeStack.last {
            parent.children.append(node)
        } else {
            rootChildren.append(node)
        }
    }

    private func applyInheritedStyle(attributes: [String: String], to style: inout SVGStyle) {
        if let fill = SVGColorParser.parsePaint(attributes["fill"]) {
            style.fill = fill
        }
        if let stroke = SVGColorParser.parsePaint(attributes["stroke"]) {
            style.stroke = stroke
        }
        if let sw = SVGNumberScanner.parseFirst(attributes["stroke-width"]) {
            style.strokeWidth = sw
        }
        if let cap = attributes["stroke-linecap"] {
            switch cap {
            case "round": style.strokeLineCap = .round
            case "square": style.strokeLineCap = .square
            default: style.strokeLineCap = .butt
            }
        }
        if let join = attributes["stroke-linejoin"] {
            switch join {
            case "round": style.strokeLineJoin = .round
            case "bevel": style.strokeLineJoin = .bevel
            default: style.strokeLineJoin = .miter
            }
        }
        if let miter = SVGNumberScanner.parseFirst(attributes["stroke-miterlimit"]) {
            style.strokeMiterLimit = miter
        }
        if let rule = attributes["fill-rule"] {
            style.fillRule = rule == "evenodd" ? .evenOdd : .nonZero
        }
    }

    private func parseOpacityAnimation(_ attrs: [String: String]) -> SVGAnimation? {
        guard let rawValues = attrs["values"],
              let dur = SVGNumberScanner.parseDuration(attrs["dur"]), dur > 0 else {
            return nil
        }
        let values = rawValues
            .split(separator: ";")
            .compactMap { SVGNumberScanner.parseFirst(String($0)) }
            .map { Float($0) }
        guard !values.isEmpty else { return nil }
        let keyTimes = attrs["keyTimes"]?
            .split(separator: ";")
            .compactMap { SVGNumberScanner.parseFirst(String($0)) }
            .map { Double($0) }
        return SVGAnimation(
            kind: .opacity,
            duration: dur,
            begin: SVGNumberScanner.parseDuration(attrs["begin"]) ?? 0,
            opacityValues: values,
            transformValues: [],
            keyTimes: (keyTimes?.count == values.count) ? keyTimes : nil,
            keySplines: [],
            isSpline: attrs["calcMode"] == "spline",
            repeatIndefinite: attrs["repeatCount"] == "indefinite",
            additiveSum: attrs["additive"] == "sum"
        )
    }

    private func parseTransformAnimation(_ attrs: [String: String]) -> SVGAnimation? {
        guard let type = attrs["type"],
              let rawValues = attrs["values"],
              let dur = SVGNumberScanner.parseDuration(attrs["dur"]), dur > 0 else {
            return nil
        }
        let kind: SVGAnimation.Kind
        switch type {
        case "translate": kind = .translate
        case "scale": kind = .scale
        case "rotate": kind = .rotate
        default: return nil
        }
        let values = rawValues
            .split(separator: ";")
            .map { SVGNumberScanner.parseAll(String($0)) }
            .filter { !$0.isEmpty }
        guard !values.isEmpty else { return nil }
        let keySplines: [(Float, Float, Float, Float)] = (attrs["keySplines"] ?? "")
            .split(separator: ";")
            .compactMap { seg in
                let nums = SVGNumberScanner.parseAll(String(seg))
                guard nums.count == 4 else { return nil }
                return (Float(nums[0]), Float(nums[1]), Float(nums[2]), Float(nums[3]))
            }
        let keyTimes = attrs["keyTimes"]?
            .split(separator: ";")
            .compactMap { SVGNumberScanner.parseFirst(String($0)) }
            .map { Double($0) }
        return SVGAnimation(
            kind: kind,
            duration: dur,
            begin: SVGNumberScanner.parseDuration(attrs["begin"]) ?? 0,
            opacityValues: [],
            transformValues: values,
            keyTimes: (keyTimes?.count == values.count) ? keyTimes : nil,
            keySplines: keySplines,
            isSpline: attrs["calcMode"] == "spline",
            repeatIndefinite: attrs["repeatCount"] == "indefinite",
            additiveSum: attrs["additive"] == "sum"
        )
    }
}

enum SVGLayerBuilder {
    static func build(
        document: SVGDocument,
        contentViewBox: String? = nil,
        displayScale: CGFloat = 2
    ) -> (root: CALayer, viewBox: CGRect) {
        let activeViewBox = SVGNumberScanner.parseViewBox(contentViewBox) ?? document.viewBox
        let canvasBounds = CGRect(
            x: 0,
            y: 0,
            width: max(document.viewBox.width, document.viewBox.maxX, 1),
            height: max(document.viewBox.height, document.viewBox.maxY, 1)
        )
        let root = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
        for child in document.rootChildren {
            let layer = buildNode(child, document: document, canvasBounds: canvasBounds, displayScale: displayScale)
            root.addSublayer(layer)
        }
        return (root, activeViewBox)
    }

    private static func buildNode(
        _ node: SVGNode,
        document: SVGDocument,
        canvasBounds: CGRect,
        displayScale: CGFloat
    ) -> CALayer {
        let contentLayer = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
        switch node.kind {
        case .group:
            for child in node.children {
                contentLayer.addSublayer(buildNode(child, document: document, canvasBounds: canvasBounds, displayScale: displayScale))
            }
        case .shape(let geometry):
            let cgPath = SVGPathParser.cgPath(for: geometry)
            addFillAndStroke(for: cgPath, style: node.style, gradients: document.gradients, into: contentLayer, displayScale: displayScale)
        }

        var workingLayer = contentLayer

        if let clipId = node.clipPathId, let clipNodes = document.clipPaths[clipId], let maskLayer = buildMaskLayer(nodes: clipNodes, canvasBounds: canvasBounds, displayScale: displayScale) {
            let masked = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
            masked.mask = maskLayer
            masked.addSublayer(workingLayer)
            workingLayer = masked
        }

        if let maskId = node.maskId, let maskNodes = document.masks[maskId], let maskLayer = buildMaskLayer(nodes: maskNodes, canvasBounds: canvasBounds, displayScale: displayScale) {
            let masked = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
            masked.mask = maskLayer
            masked.addSublayer(workingLayer)
            workingLayer = masked
        }

        let hasOpacityAnimation = node.animations.contains { $0.kind == .opacity }
        if !hasOpacityAnimation && node.style.opacity < 1 {
            workingLayer.opacity = node.style.opacity
        }

        let now = CACurrentMediaTime()
        for anim in node.animations {
            switch anim.kind {
            case .opacity:
                let keyAnim = makeOpacityAnimation(anim, now: now)
                if !anim.repeatIndefinite, anim.begin > 0, let first = anim.opacityValues.first {
                    workingLayer.opacity = first
                }
                workingLayer.add(keyAnim, forKey: "svg-opacity")

            case .rotate:
                if let pivot = sharedRotationPivot(anim.transformValues) {
                    let pivotLayer = CALayer()
                    pivotLayer.bounds = canvasBounds
                    pivotLayer.anchorPoint = CGPoint(x: pivot.x / canvasBounds.width, y: pivot.y / canvasBounds.height)
                    pivotLayer.position = pivot
                    pivotLayer.contentsScale = displayScale
                    pivotLayer.addSublayer(workingLayer)

                    let keyAnim = makeRotationZAnimation(anim, now: now)
                    pivotLayer.add(keyAnim, forKey: "svg-rotate")
                    workingLayer = pivotLayer
                } else {
                    let animLayer = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
                    animLayer.addSublayer(workingLayer)
                    animLayer.add(makeTransformAnimation(anim, now: now), forKey: "svg-transform")
                    workingLayer = animLayer
                }

            case .translate, .scale:
                let animLayer = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
                animLayer.addSublayer(workingLayer)
                animLayer.add(makeTransformAnimation(anim, now: now), forKey: "svg-transform")
                workingLayer = animLayer
            }
        }

        if node.transform != .identity {
            let outer = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
            outer.transform = CATransform3DMakeAffineTransform(node.transform)
            outer.addSublayer(workingLayer)
            return outer
        }
        return workingLayer
    }

    private static func addFillAndStroke(
        for cgPath: CGPath,
        style: SVGStyle,
        gradients: [String: SVGLinearGradient],
        into parent: CALayer,
        displayScale: CGFloat
    ) {
        switch style.fill {
        case .none:
            break
        case .color(let color):
            let shape = CAShapeLayer()
            shape.path = cgPath
            shape.fillColor = color.cgColor
            shape.strokeColor = nil
            shape.fillRule = style.fillRule
            shape.contentsScale = displayScale
            parent.addSublayer(shape)
        case .gradient(let id):
            if let grad = gradients[id] {
                let maskShape = CAShapeLayer()
                maskShape.path = cgPath
                maskShape.fillColor = SVGColor.black.cgColor
                maskShape.strokeColor = nil
                maskShape.fillRule = style.fillRule
                maskShape.contentsScale = displayScale
                parent.addSublayer(makeGradientLayer(grad, pathBounds: cgPath.boundingBoxOfPath, maskShape: maskShape, displayScale: displayScale))
            }
        }

        switch style.stroke {
        case .none:
            break
        case .color(let color):
            let shape = CAShapeLayer()
            shape.path = cgPath
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = style.strokeWidth
            shape.lineCap = style.strokeLineCap
            shape.lineJoin = style.strokeLineJoin
            shape.miterLimit = style.strokeMiterLimit
            shape.contentsScale = displayScale
            parent.addSublayer(shape)
        case .gradient(let id):
            if let grad = gradients[id] {
                let maskShape = CAShapeLayer()
                maskShape.path = cgPath
                maskShape.fillColor = nil
                maskShape.strokeColor = SVGColor.black.cgColor
                maskShape.lineWidth = style.strokeWidth
                maskShape.lineCap = style.strokeLineCap
                maskShape.lineJoin = style.strokeLineJoin
                maskShape.miterLimit = style.strokeMiterLimit
                maskShape.contentsScale = displayScale
                let strokedBounds = cgPath.boundingBoxOfPath.insetBy(dx: -style.strokeWidth, dy: -style.strokeWidth)
                parent.addSublayer(makeGradientLayer(grad, pathBounds: strokedBounds, maskShape: maskShape, displayScale: displayScale))
            }
        }
    }

    private static func makeGradientLayer(
        _ gradient: SVGLinearGradient,
        pathBounds: CGRect,
        maskShape: CAShapeLayer,
        displayScale: CGFloat
    ) -> CAGradientLayer {
        let validBounds = pathBounds.isNull || pathBounds.isEmpty
            ? CGRect(x: min(gradient.x1, gradient.x2), y: min(gradient.y1, gradient.y2), width: 1, height: 1)
            : pathBounds
        let minX = min(validBounds.minX, min(gradient.x1, gradient.x2))
        let minY = min(validBounds.minY, min(gradient.y1, gradient.y2))
        let maxX = max(validBounds.maxX, max(gradient.x1, gradient.x2))
        let maxY = max(validBounds.maxY, max(gradient.y1, gradient.y2))
        let width = max(maxX - minX, 1)
        let height = max(maxY - minY, 1)

        let layer = CAGradientLayer()
        layer.type = .axial
        layer.frame = CGRect(x: minX, y: minY, width: width, height: height)
        layer.startPoint = CGPoint(x: (gradient.x1 - minX) / width, y: (gradient.y1 - minY) / height)
        layer.endPoint = CGPoint(x: (gradient.x2 - minX) / width, y: (gradient.y2 - minY) / height)
        layer.colors = gradient.stops.map { $0.color.cgColor }
        layer.locations = gradient.stops.map { NSNumber(value: Double($0.offset)) }
        layer.contentsScale = displayScale

        maskShape.anchorPoint = .zero
        maskShape.bounds = .zero
        maskShape.position = CGPoint(x: -minX, y: -minY)
        layer.mask = maskShape
        return layer
    }

    private static func buildMaskLayer(nodes: [SVGNode], canvasBounds: CGRect, displayScale: CGFloat) -> CALayer? {
        guard !nodes.isEmpty else { return nil }
        let container = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
        for node in nodes {
            guard case .shape(let geometry) = node.kind else { continue }
            let shape = CAShapeLayer()
            shape.path = SVGPathParser.cgPath(for: geometry)
            let alpha: CGFloat
            if case .color(let c) = node.style.fill {
                alpha = c.a
            } else {
                alpha = 1
            }
            shape.fillColor = SVGColor(r: 1, g: 1, b: 1, a: alpha).cgColor
            shape.fillRule = node.style.fillRule
            shape.contentsScale = displayScale
            if node.transform != .identity {
                let outer = makeCanvasLayer(bounds: canvasBounds, displayScale: displayScale)
                outer.transform = CATransform3DMakeAffineTransform(node.transform)
                outer.addSublayer(shape)
                container.addSublayer(outer)
            } else {
                container.addSublayer(shape)
            }
        }
        return container
    }

    private static func applyTiming(to ca: CAKeyframeAnimation, anim: SVGAnimation, now: CFTimeInterval) {
        ca.duration = anim.duration
        ca.repeatCount = anim.repeatIndefinite ? .infinity : 1
        if anim.repeatIndefinite {
            ca.beginTime = 0
            if anim.begin > 0 {
                let rem = anim.begin.truncatingRemainder(dividingBy: anim.duration)
                ca.timeOffset = (anim.duration - rem).truncatingRemainder(dividingBy: anim.duration)
            }
        } else {
            ca.beginTime = now + anim.begin
        }
        ca.isRemovedOnCompletion = false
        ca.fillMode = .both
    }

    private static func makeOpacityAnimation(_ anim: SVGAnimation, now: CFTimeInterval) -> CAKeyframeAnimation {
        let ca = CAKeyframeAnimation(keyPath: "opacity")
        ca.values = anim.opacityValues.map { NSNumber(value: $0) }
        ca.keyTimes = resolvedKeyTimes(count: anim.opacityValues.count, explicit: anim.keyTimes)
        applyTiming(to: ca, anim: anim, now: now)
        return ca
    }

    private static func makeRotationZAnimation(_ anim: SVGAnimation, now: CFTimeInterval) -> CAKeyframeAnimation {
        let ca = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        let radians = anim.transformValues.map { Double(($0.first ?? 0) * .pi / 180.0) }
        ca.values = radians.map { NSNumber(value: $0) }
        ca.keyTimes = resolvedKeyTimes(count: radians.count, explicit: anim.keyTimes)
        if anim.isSpline && anim.keySplines.count == max(radians.count - 1, 0) {
            ca.timingFunctions = anim.keySplines.map {
                CAMediaTimingFunction(controlPoints: $0.0, $0.1, $0.2, $0.3)
            }
        }
        applyTiming(to: ca, anim: anim, now: now)
        return ca
    }

    private static func makeTransformAnimation(_ anim: SVGAnimation, now: CFTimeInterval) -> CAKeyframeAnimation {
        let ca = CAKeyframeAnimation(keyPath: "transform")
        let matrices: [NSValue] = anim.transformValues.map { vals in
            let matrix: CATransform3D
            switch anim.kind {
            case .translate:
                let tx = vals.count >= 1 ? vals[0] : 0
                let ty = vals.count >= 2 ? vals[1] : 0
                matrix = CATransform3DMakeTranslation(tx, ty, 0)
            case .scale:
                let sx = vals.count >= 1 ? vals[0] : 1
                let sy = vals.count >= 2 ? vals[1] : sx
                matrix = CATransform3DMakeScale(sx, sy, 1)
            case .rotate:
                let deg = vals.count >= 1 ? vals[0] : 0
                let rad = deg * .pi / 180.0
                if vals.count >= 3 {
                    let cx = vals[1]
                    let cy = vals[2]
                    let affine = CGAffineTransform.identity
                        .translatedBy(x: cx, y: cy)
                        .rotated(by: rad)
                        .translatedBy(x: -cx, y: -cy)
                    matrix = CATransform3DMakeAffineTransform(affine)
                } else {
                    matrix = CATransform3DMakeRotation(rad, 0, 0, 1)
                }
            case .opacity:
                matrix = CATransform3DIdentity
            }
            return NSValue(caTransform3D: matrix)
        }
        ca.values = matrices
        ca.keyTimes = resolvedKeyTimes(count: matrices.count, explicit: anim.keyTimes)
        if anim.isSpline && anim.keySplines.count == max(matrices.count - 1, 0) {
            ca.timingFunctions = anim.keySplines.map {
                CAMediaTimingFunction(controlPoints: $0.0, $0.1, $0.2, $0.3)
            }
        }
        applyTiming(to: ca, anim: anim, now: now)
        return ca
    }

    private static func sharedRotationPivot(_ values: [[CGFloat]]) -> CGPoint? {
        guard let first = values.first, first.count >= 3 else { return nil }
        let pivot = CGPoint(x: first[1], y: first[2])
        for v in values.dropFirst() {
            if v.count < 3 || abs(v[1] - pivot.x) > 0.001 || abs(v[2] - pivot.y) > 0.001 {
                return nil
            }
        }
        return pivot
    }

    private static func resolvedKeyTimes(count: Int, explicit: [Double]?) -> [NSNumber] {
        if let explicit, explicit.count == count {
            return explicit.map { NSNumber(value: $0) }
        }
        guard count > 1 else { return [0] }
        return (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    }

    private static func makeCanvasLayer(bounds: CGRect, displayScale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.bounds = bounds
        layer.position = .zero
        layer.contentsScale = displayScale
        return layer
    }
}
