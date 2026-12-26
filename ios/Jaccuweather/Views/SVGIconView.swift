import SwiftUI
import UIKit
import WebKit

/// Meteocon weather and alert icons animate with SMIL, which a bitmap snapshot
/// freezes. Animated glyphs use a pooled WKWebView sized to the frame with
/// safe-area insets zeroed; static card SVGs (no SMIL) rasterize once via a
/// single shared offscreen WKWebView and render as cached UIImages.
struct SVGIconView: View {
    let fileName: String
    let folder: String
    var pointSize: CGFloat = 36
    /// When set, replaces the SVG viewBox so a tight glyph can fill the frame.
    var contentViewBox: String? = nil

    var body: some View {
        Group {
            if SVGIconDocument.isStatic(folder: folder, fileName: fileName) {
                StaticSVGIcon(
                    fileName: fileName,
                    folder: folder,
                    pointSize: pointSize,
                    contentViewBox: contentViewBox
                )
            } else {
                SVGWebIcon(
                    fileName: fileName,
                    folder: folder,
                    pointSize: pointSize,
                    contentViewBox: contentViewBox
                )
            }
        }
        .frame(width: pointSize, height: pointSize)
        .accessibilityHidden(true)
    }
}

private struct StaticSVGIcon: View {
    let fileName: String
    let folder: String
    let pointSize: CGFloat
    let contentViewBox: String?
    @State private var image: UIImage?

    init(fileName: String, folder: String, pointSize: CGFloat, contentViewBox: String?) {
        self.fileName = fileName
        self.folder = folder
        self.pointSize = pointSize
        self.contentViewBox = contentViewBox
        let px = max(Int(pointSize.rounded()), 16)
        let key = SVGIconDocument.cacheKey(folder: folder, fileName: fileName, points: px, contentViewBox: contentViewBox)
        _image = State(initialValue: StaticSVGRasterizer.shared.cachedImage(forKey: key))
    }

    var body: some View {
        let px = max(Int(pointSize.rounded()), 16)
        let key = SVGIconDocument.cacheKey(folder: folder, fileName: fileName, points: px, contentViewBox: contentViewBox)
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Color.clear
            }
        }
        .task(id: key) {
            if let cached = StaticSVGRasterizer.shared.cachedImage(forKey: key) {
                if image !== cached { image = cached }
                return
            }
            let rendered = await StaticSVGRasterizer.shared.image(
                folder: folder,
                fileName: fileName,
                points: Int(pointSize.rounded()),
                contentViewBox: contentViewBox
            )
            if !Task.isCancelled, let rendered {
                image = rendered
            }
        }
    }
}

private struct SVGWebIcon: UIViewRepresentable {
    let fileName: String
    let folder: String
    let pointSize: CGFloat
    var contentViewBox: String? = nil

    func makeUIView(context: Context) -> SVGIconHostView {
        let key = SVGIconDocument.cacheKey(
            folder: folder,
            fileName: fileName,
            points: Int(pointSize.rounded()),
            contentViewBox: contentViewBox
        )
        return SVGWebViewPool.take(preferredKey: key)
    }

    func updateUIView(_ uiView: SVGIconHostView, context: Context) {
        uiView.configure(folder: folder, fileName: fileName, contentViewBox: contentViewBox)
    }

    static func dismantleUIView(_ uiView: SVGIconHostView, coordinator: Void) {
        SVGWebViewPool.recycle(uiView)
    }
}

struct SVGIconLoadState: Equatable {
    private(set) var finishedKey = ""
    private(set) var inFlightKey = ""
    private(set) var generation = 0
    private(set) var needsReload = false

    mutating func startLoad(key: String, generation: Int) {
        inFlightKey = key
        finishedKey = ""
        self.generation = generation
        needsReload = false
    }

    mutating func didFinish(generation: Int) {
        guard !inFlightKey.isEmpty else { return }
        guard self.generation == generation else {
            inFlightKey = ""
            finishedKey = ""
            needsReload = true
            return
        }
        finishedKey = inFlightKey
        inFlightKey = ""
        needsReload = false
    }

    mutating func didFail() {
        inFlightKey = ""
        finishedKey = ""
        needsReload = true
    }

    mutating func didTerminate() {
        inFlightKey = ""
        finishedKey = ""
        needsReload = true
    }

    @discardableResult
    mutating func prepareForPool() -> Bool {
        if !inFlightKey.isEmpty {
            inFlightKey = ""
            finishedKey = ""
            needsReload = true
            return true
        }
        if needsReload {
            finishedKey = ""
        }
        return false
    }

    func canReuse(key: String, currentGeneration: Int) -> Bool {
        !needsReload && inFlightKey.isEmpty && finishedKey == key && generation == currentGeneration
    }

    func shouldLoad(key: String, currentGeneration: Int) -> Bool {
        if needsReload || generation != currentGeneration { return true }
        if inFlightKey == key { return false }
        if inFlightKey.isEmpty && finishedKey == key { return false }
        return true
    }
}

/// Ignores the phone safe area. A 28-72pt web view otherwise insets its
/// scroll view and the glyph draws shifted and clipped.
private final class IconWebView: WKWebView {
    override var safeAreaInsets: UIEdgeInsets { .zero }
}

@MainActor
private enum SVGWebConfig {
    static let shared: WKWebViewConfiguration = WKWebViewConfiguration()
}

@MainActor
private func makeConfiguredIconWebView() -> IconWebView {
    let web = IconWebView(frame: .zero, configuration: SVGWebConfig.shared)
    web.isOpaque = false
    web.backgroundColor = .clear
    web.underPageBackgroundColor = .clear
    web.scrollView.isScrollEnabled = false
    web.scrollView.bounces = false
    web.scrollView.backgroundColor = .clear
    web.scrollView.contentInsetAdjustmentBehavior = .never
    web.scrollView.contentInset = .zero
    web.scrollView.scrollIndicatorInsets = .zero
    web.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
    web.isUserInteractionEnabled = false
    web.insetsLayoutMarginsFromSafeArea = false
    web.scrollView.insetsLayoutMarginsFromSafeArea = false
    return web
}

private final class SVGIconHostView: UIView, WKNavigationDelegate {
    private let webView: IconWebView
    private var folder = ""
    private var fileName = ""
    private var contentViewBox: String?
    private var loadState = SVGIconLoadState()
    private var currentNavigation: WKNavigation?
    private var activeObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        let web = makeConfiguredIconWebView()
        webView = web
        super.init(frame: frame)
        insetsLayoutMarginsFromSafeArea = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        web.navigationDelegate = self
        addSubview(web)
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadIfNeededOnActive()
            }
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var safeAreaInsets: UIEdgeInsets { .zero }

    func isReadyForReuse(key: String, generation: Int) -> Bool {
        loadState.canReuse(key: key, currentGeneration: generation)
    }

    func configure(folder: String, fileName: String, contentViewBox: String? = nil) {
        self.folder = folder
        self.fileName = fileName
        self.contentViewBox = contentViewBox
        loadIfReady()
    }

    func prepareForPool() {
        folder = ""
        fileName = ""
        contentViewBox = nil
        if loadState.prepareForPool() {
            currentNavigation = nil
            webView.stopLoading()
        }
    }

    func invalidate() {
        loadState.didTerminate()
        currentNavigation = nil
        webView.stopLoading()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            loadIfReady()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        webView.frame = bounds
        loadIfReady()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let currentNavigation, navigation === currentNavigation else { return }
        self.currentNavigation = nil
        webView.scrollView.contentInset = .zero
        webView.scrollView.contentOffset = .zero
        loadState.didFinish(generation: SVGWebViewPool.generation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let currentNavigation, navigation === currentNavigation else { return }
        self.currentNavigation = nil
        loadState.didFail()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let currentNavigation, navigation === currentNavigation else { return }
        self.currentNavigation = nil
        loadState.didFail()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        currentNavigation = nil
        loadState.didTerminate()
        SVGWebViewPool.invalidateAll()
        if window != nil && UIApplication.shared.applicationState != .background {
            loadIfReady()
        }
    }

    private func reloadIfNeededOnActive() {
        guard window != nil else { return }
        if loadState.generation != SVGWebViewPool.generation || loadState.needsReload {
            loadIfReady()
        }
    }

    private func loadIfReady() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard !folder.isEmpty, !fileName.isEmpty else { return }
        let points = Int(bounds.width.rounded())
        let key = SVGIconDocument.cacheKey(
            folder: folder,
            fileName: fileName,
            points: points,
            contentViewBox: contentViewBox
        )
        let generation = SVGWebViewPool.generation
        guard loadState.shouldLoad(key: key, currentGeneration: generation) else { return }
        guard let html = SVGIconDocument.html(folder: folder, fileName: fileName, points: points, contentViewBox: contentViewBox) else { return }
        loadState.startLoad(key: key, generation: generation)
        webView.scrollView.contentInset = .zero
        currentNavigation = webView.loadHTMLString(html, baseURL: SVGIconDocument.baseURL(folder: folder, fileName: fileName))
    }
}

private enum SVGIconDocument {
    private static var pages: [String: String] = [:]
    private static var staticFlags: [String: Bool] = [:]
    private static var rawCache: [String: String] = [:]

    static func bareName(_ fileName: String) -> String {
        fileName.hasSuffix(".svg") ? String(fileName.dropLast(4)) : fileName
    }

    static func cacheKey(folder: String, fileName: String, points: Int, contentViewBox: String?) -> String {
        "\(folder)/\(bareName(fileName))/\(points)/\(contentViewBox ?? "")"
    }

    static func isStatic(folder: String, fileName: String) -> Bool {
        let name = bareName(fileName)
        let id = "\(folder)/\(name)"
        if let cached = staticFlags[id] { return cached }
        guard let raw = rawSVG(folder: folder, bareName: name) else {
            staticFlags[id] = false
            return false
        }
        let result = !raw.contains("<animate") && !raw.contains("<set")
        staticFlags[id] = result
        return result
    }

    private static func rawSVG(folder: String, bareName: String) -> String? {
        let id = "\(folder)/\(bareName)"
        if let cached = rawCache[id] { return cached }
        guard let url = locate(folder: folder, fileName: bareName),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        rawCache[id] = raw
        return raw
    }

    static func html(folder: String, fileName: String, points: Int, contentViewBox: String? = nil) -> String? {
        let name = bareName(fileName)
        let key = cacheKey(folder: folder, fileName: name, points: points, contentViewBox: contentViewBox)
        if let cached = pages[key] { return cached }
        guard var svg = rawSVG(folder: folder, bareName: name) else { return nil }
        if let contentViewBox, let range = svg.range(of: #"viewBox="[^"]*""#, options: .regularExpression) {
            svg.replaceSubrange(range, with: "viewBox=\"\(contentViewBox)\"")
        }
        let px = points
        let html = """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=\(px), initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
        <style>
          html,body{margin:0;padding:0;background:transparent;overflow:hidden;width:\(px)px;height:\(px)px;}
          svg{width:\(px)px;height:\(px)px;display:block;}
        </style>
        </head><body>\(svg)</body></html>
        """
        pages[key] = html
        return html
    }

    static func baseURL(folder: String, fileName: String) -> URL? {
        locate(folder: folder, fileName: bareName(fileName))?.deletingLastPathComponent()
    }

    private static func locate(folder: String, fileName: String) -> URL? {
        let candidates = [
            Bundle.main.url(forResource: fileName, withExtension: "svg", subdirectory: "Icons/\(folder)"),
            Bundle.main.url(forResource: fileName, withExtension: "svg", subdirectory: "Resources/Icons/\(folder)")
        ]
        return candidates.compactMap { $0 }.first
    }
}

@MainActor
private final class StaticSVGRasterizer: NSObject, WKNavigationDelegate {
    static let shared = StaticSVGRasterizer()

    private var memory: [String: UIImage] = [:]
    private var waiters: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
    private var queue: [(key: String, folder: String, fileName: String, points: Int, contentViewBox: String?)] = []
    private var inFlightKey: String?
    private var window: UIWindow?
    private lazy var webView: IconWebView = {
        let web = makeConfiguredIconWebView()
        web.navigationDelegate = self
        return web
    }()
    private var navContinuation: CheckedContinuation<Void, Never>?
    private var lastNavigationFailed = false

    private static let cacheDir: URL? = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("jaccuweather-static-svg-v1", isDirectory: true)
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }()

    func cachedImage(forKey key: String) -> UIImage? {
        if let hit = memory[key] { return hit }
        if let disk = Self.readDisk(key: key) {
            memory[key] = disk
            return disk
        }
        return nil
    }

    func image(folder: String, fileName: String, points: Int, contentViewBox: String?) async -> UIImage? {
        let px = max(points, 16)
        let key = SVGIconDocument.cacheKey(folder: folder, fileName: fileName, points: px, contentViewBox: contentViewBox)
        if let cached = cachedImage(forKey: key) { return cached }
        return await withCheckedContinuation { cont in
            let alreadyQueued = waiters[key] != nil
            waiters[key, default: []].append(cont)
            if !alreadyQueued {
                queue.append((key, folder, fileName, px, contentViewBox))
                pumpIfNeeded()
            }
        }
    }

    private func pumpIfNeeded() {
        guard inFlightKey == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        inFlightKey = job.key
        Task { @MainActor in
            let rendered = await render(job: job)
            if let rendered {
                memory[job.key] = rendered
                Self.writeDisk(key: job.key, image: rendered)
            }
            let callbacks = waiters.removeValue(forKey: job.key) ?? []
            for cb in callbacks { cb.resume(returning: rendered) }
            inFlightKey = nil
            pumpIfNeeded()
        }
    }

    private func render(job: (key: String, folder: String, fileName: String, points: Int, contentViewBox: String?)) async -> UIImage? {
        attachWindowIfNeeded()
        let size = CGFloat(job.points)
        webView.frame = CGRect(x: 0, y: 0, width: size, height: size)
        guard let html = SVGIconDocument.html(
            folder: job.folder,
            fileName: job.fileName,
            points: job.points,
            contentViewBox: job.contentViewBox
        ) else { return nil }
        lastNavigationFailed = false
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navContinuation = cont
            webView.scrollView.contentInset = .zero
            webView.loadHTMLString(html, baseURL: SVGIconDocument.baseURL(folder: job.folder, fileName: job.fileName))
        }
        guard !lastNavigationFailed else { return nil }
        try? await Task.sleep(for: .milliseconds(20))
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: size, height: size)
        config.snapshotWidth = NSNumber(value: Double(size))
        return try? await webView.takeSnapshot(configuration: config)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.contentInset = .zero
        webView.scrollView.contentOffset = .zero
        navContinuation?.resume()
        navContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastNavigationFailed = true
        navContinuation?.resume()
        navContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        lastNavigationFailed = true
        navContinuation?.resume()
        navContinuation = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        lastNavigationFailed = true
        navContinuation?.resume()
        navContinuation = nil
    }

    private func attachWindowIfNeeded() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let host = UIWindow(windowScene: scene)
        host.frame = CGRect(x: -400, y: -400, width: 128, height: 128)
        host.windowLevel = .init(rawValue: -1000)
        host.alpha = 0.01
        host.isUserInteractionEnabled = false
        let root = UIViewController()
        root.view.backgroundColor = .clear
        root.view.addSubview(webView)
        host.rootViewController = root
        host.isHidden = false
        window = host
    }

    private static func diskURL(forKey key: String) -> URL? {
        let scale = Int(UIScreen.main.scale.rounded())
        let safe = key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "_")
        return cacheDir?.appendingPathComponent("\(safe)@\(scale)x.png")
    }

    private static func readDisk(key: String) -> UIImage? {
        guard let url = diskURL(forKey: key), let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data, scale: UIScreen.main.scale)
    }

    private static func writeDisk(key: String, image: UIImage) {
        guard let url = diskURL(forKey: key), let data = image.pngData() else { return }
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
private enum SVGWebViewPool {
    private static var spare: [SVGIconHostView] = []
    private static let limit = 24
    private(set) static var generation = 0
    private static var observersInstalled = false
    private static var observerTokens: [NSObjectProtocol] = []
    private static let droppedStaleBitmaps: Bool = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("jaccuweather-svg", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        return true
    }()

    private static func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.didReceiveMemoryWarningNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    invalidateAll()
                }
            }
            observerTokens.append(token)
        }
    }

    static func invalidateAll() {
        generation += 1
        for view in spare {
            view.invalidate()
        }
        spare.removeAll()
    }

    static func take(preferredKey: String) -> SVGIconHostView {
        installObserversIfNeeded()
        _ = droppedStaleBitmaps
        if let idx = spare.lastIndex(where: { $0.isReadyForReuse(key: preferredKey, generation: generation) }) {
            return spare.remove(at: idx)
        }
        if let view = spare.popLast() { return view }
        return SVGIconHostView(frame: .zero)
    }

    static func recycle(_ view: SVGIconHostView) {
        installObserversIfNeeded()
        view.prepareForPool()
        guard spare.count < limit else { return }
        spare.append(view)
    }
}
