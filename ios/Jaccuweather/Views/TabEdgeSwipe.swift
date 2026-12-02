import Foundation
#if canImport(UIKit)
import UIKit
import MapKit
import SwiftUI
#endif

/// Screen-edge swipe between the phone tabs: Now, Forecast, Health, Radar.
/// A finger that starts on a horizontal strip, the radar map, a slider, or a
/// chart scrub does not change pages. A pushed screen keeps the system back swipe.
enum TabEdgeSwipe {
    static let pageCount = 4
    static let chartScrubIdentifier = "chart-scrub-surface"
    /// How far past a strip or the map we look, so the padding sliver beside them stays theirs.
    static let marginReach: Double = 32
    /// Touches farther in than this never join the edge pan, so the rest of the page scrolls normally.
    static let edgeBand: Double = 30
    /// Release past this distance, or a flick that would cover it, changes the page.
    static let commitDistance: Double = 36
    static let commitSpeed: Double = 420
    static let commitLookAhead: Double = 0.12
    /// Ignore a twitch that never really left the edge.
    static let minimumTravel: Double = 8

    enum Side: Equatable {
        case leading
        case trailing
    }

    struct Hit: Equatable {
        var horizontalScroll = false
        var map = false
        var slider = false
        var chartScrub = false

        var blocksPageSwipe: Bool {
            horizontalScroll || map || slider || chartScrub
        }
    }

    struct Probe: Equatable {
        var hit: Hit
        var inward: Hit
    }

    static func side(physicalLeft: Bool, rightToLeft: Bool) -> Side {
        let leadingIsLeft = !rightToLeft
        return physicalLeft == leadingIsLeft ? .leading : .trailing
    }

    /// `navigationDepth` is the visible navigation stack. 1 is the tab root.
    static func canBegin(page: Int, side: Side, navigationDepth: Int) -> Bool {
        guard navigationDepth <= 1 else { return false }
        switch side {
        case .leading:
            return page > 0
        case .trailing:
            return page < pageCount - 1
        }
    }

    static func blocksPageSwipe(_ probe: Probe) -> Bool {
        if probe.hit.blocksPageSwipe { return true }
        // The hourly strip and the radar map start inside the screen padding.
        // A drag that begins in that sliver still belongs to them.
        return probe.inward.horizontalScroll || probe.inward.map
    }

    /// `inwardTranslationIsPositive` is true for the physical left edge (a finger moving right).
    static func destination(
        from page: Int,
        side: Side,
        translationX: Double,
        velocityX: Double,
        inwardTranslationIsPositive: Bool
    ) -> Int? {
        guard canBegin(page: page, side: side, navigationDepth: 1) else { return nil }
        let inward = inwardTranslationIsPositive ? translationX : -translationX
        let inwardSpeed = inwardTranslationIsPositive ? velocityX : -velocityX
        guard inward >= minimumTravel else { return nil }
        let projected = inward + inwardSpeed * commitLookAhead
        guard projected >= commitDistance || inwardSpeed >= commitSpeed else { return nil }
        switch side {
        case .leading:
            return page - 1
        case .trailing:
            return page + 1
        }
    }

    /// A horizontal strip is wider than the page. A vertical forecast scroll is not.
    static func scrollsHorizontally(contentWidth: Double, boundsWidth: Double, alwaysBounceHorizontal: Bool) -> Bool {
        if contentWidth > boundsWidth + 24 { return true }
        if alwaysBounceHorizontal && contentWidth > boundsWidth + 1 { return true }
        return false
    }
}

#if canImport(UIKit)
extension View {
    func tabEdgeSwipe(tab: Binding<Int>) -> some View {
        background { TabEdgeSwipeInstaller(tab: tab) }
    }
}

private struct TabEdgeSwipeInstaller: UIViewControllerRepresentable {
    @Binding var tab: Int

    func makeUIViewController(context: Context) -> Installer {
        Installer()
    }

    func updateUIViewController(_ controller: Installer, context: Context) {
        controller.targetTab = tab
        controller.onSelect = { [weak controller] newTab in
            guard let controller, newTab != tab else { return }
            controller.targetTab = newTab
            tab = newTab
        }
        controller.installIfNeeded()
    }

    static func dismantleUIViewController(_ controller: Installer, coordinator: ()) {
        controller.removePans()
    }
}

private final class TabEdgePan: UIScreenEdgePanGestureRecognizer {
    var physicalLeft = false
}

private final class Installer: UIViewController, UIGestureRecognizerDelegate {
    var targetTab = 0
    var onSelect: (Int) -> Void = { _ in }
    private var pans: [TabEdgePan] = []
    private var retryQueued = false
    private var installAttempts = 0

    override func loadView() {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        self.view = view
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installIfNeeded()
    }

    func installIfNeeded() {
        guard let host = rootHostView(), host !== view else {
            scheduleRetry()
            return
        }
        if let existing = pans.first, existing.view === host { return }
        removePans()
        let left = makePan(physicalLeft: true, edge: .left, name: "tab-edge-left")
        let right = makePan(physicalLeft: false, edge: .right, name: "tab-edge-right")
        for pan in [left, right] {
            host.addGestureRecognizer(pan)
        }
        pans = [left, right]
    }

    func removePans() {
        for pan in pans {
            pan.view?.removeGestureRecognizer(pan)
        }
        pans = []
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let edge = gestureRecognizer as? TabEdgePan, let host = edge.view else { return false }
        return eligible(edge, at: edge.location(in: host), in: host)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let edge = gestureRecognizer as? TabEdgePan, let host = edge.view else { return false }
        let point = touch.location(in: host)
        // Only the screen edge joins this pan. A drag in the middle of the page
        // stays with the vertical scroll, the hourly strip, or the chart.
        guard inEdgeBand(point, physicalLeft: edge.physicalLeft, in: host) else { return false }
        let side = currentSide(edge, in: host)
        return TabEdgeSwipe.canBegin(page: targetTab, side: side, navigationDepth: navigationDepth(of: touch.view))
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        // A vertical page scroll waits until this edge pan fails, so a sideways
        // flick can change pages. The scroll continues as soon as the flick is vertical.
        // Strips, the map, chart scrubs, and the system back swipe do not wait.
        guard let edge = gestureRecognizer as? TabEdgePan, let host = edge.view else { return false }
        guard let pan = other as? UIPanGestureRecognizer, !(pan is UIScreenEdgePanGestureRecognizer) else { return false }
        guard let scroll = pan.view as? UIScrollView else { return false }
        if TabEdgeSwipe.scrollsHorizontally(
            contentWidth: Double(scroll.contentSize.width),
            boundsWidth: Double(scroll.bounds.width),
            alwaysBounceHorizontal: scroll.alwaysBounceHorizontal
        ) {
            return false
        }
        let point = pan.location(in: host)
        guard inEdgeBand(point, physicalLeft: edge.physicalLeft, in: host) else { return false }
        let side = currentSide(edge, in: host)
        return TabEdgeSwipe.canBegin(page: targetTab, side: side, navigationDepth: navigationDepth(of: pan.view))
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
        // The system back swipe is also a left-edge pan. It fails immediately on a
        // tab root, then this pan can change pages. On a pushed screen this pan
        // does not receive the touch, so Back keeps the edge.
        guard let edge = gestureRecognizer as? TabEdgePan, edge.physicalLeft else { return false }
        return other is UIScreenEdgePanGestureRecognizer && other !== gestureRecognizer
    }

    @objc private func handle(_ gesture: TabEdgePan) {
        guard gesture.state == .ended, let host = gesture.view else { return }
        let side = currentSide(gesture, in: host)
        let translation = gesture.translation(in: host).x
        let velocity = gesture.velocity(in: host).x
        guard let next = TabEdgeSwipe.destination(
            from: targetTab,
            side: side,
            translationX: Double(translation),
            velocityX: Double(velocity),
            inwardTranslationIsPositive: gesture.physicalLeft
        ) else { return }
        onSelect(next)
    }

    private func makePan(physicalLeft: Bool, edge: UIRectEdge, name: String) -> TabEdgePan {
        let pan = TabEdgePan(target: self, action: #selector(handle(_:)))
        pan.physicalLeft = physicalLeft
        pan.edges = edge
        pan.name = name
        pan.delegate = self
        pan.cancelsTouchesInView = true
        return pan
    }

    private func scheduleRetry() {
        guard !retryQueued, installAttempts < 10 else { return }
        retryQueued = true
        installAttempts += 1
        DispatchQueue.main.async { [weak self] in
            self?.retryQueued = false
            self?.installIfNeeded()
        }
    }

    private func rootHostView() -> UIView? {
        var responder: UIResponder? = view
        var host: UIView?
        while let current = responder {
            if let controller = current as? UIViewController, controller.isViewLoaded {
                host = controller.view
            }
            responder = current.next
        }
        return host
    }

    private func currentSide(_ edge: TabEdgePan, in host: UIView) -> TabEdgeSwipe.Side {
        let rightToLeft = host.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return TabEdgeSwipe.side(physicalLeft: edge.physicalLeft, rightToLeft: rightToLeft)
    }

    private func inEdgeBand(_ point: CGPoint, physicalLeft: Bool, in host: UIView) -> Bool {
        let band = CGFloat(TabEdgeSwipe.edgeBand)
        if physicalLeft { return point.x <= band }
        return point.x >= host.bounds.width - band
    }

    private func eligible(_ edge: TabEdgePan, at point: CGPoint, in host: UIView) -> Bool {
        let side = currentSide(edge, in: host)
        let hitView = host.bounds.contains(point) ? host.hitTest(point, with: nil) : nil
        guard TabEdgeSwipe.canBegin(page: targetTab, side: side, navigationDepth: navigationDepth(of: hitView ?? host)) else {
            return false
        }
        let probe = TabEdgeSwipe.Probe(
            hit: classify(hitView, in: host),
            inward: classify(at: inward(from: point, physicalLeft: edge.physicalLeft, in: host), in: host)
        )
        return !TabEdgeSwipe.blocksPageSwipe(probe)
    }

    private func inward(from point: CGPoint, physicalLeft: Bool, in host: UIView) -> CGPoint {
        let dx = CGFloat(TabEdgeSwipe.marginReach) * (physicalLeft ? 1 : -1)
        let maxX = max(host.bounds.width - 1, 0)
        let maxY = max(host.bounds.height - 1, 0)
        return CGPoint(
            x: min(max(point.x + dx, 0), maxX),
            y: min(max(point.y, 0), maxY)
        )
    }

    private func navigationDepth(of responder: UIResponder?) -> Int {
        var current = responder
        while let next = current {
            if let navigation = next as? UINavigationController {
                return navigation.viewControllers.count
            }
            if let controller = next as? UIViewController, let navigation = controller.navigationController {
                return navigation.viewControllers.count
            }
            current = next.next
        }
        return 1
    }

    private func classify(at point: CGPoint, in host: UIView) -> TabEdgeSwipe.Hit {
        guard host.bounds.contains(point) else { return TabEdgeSwipe.Hit() }
        return classify(host.hitTest(point, with: nil), in: host)
    }

    private func classify(_ start: UIView?, in host: UIView) -> TabEdgeSwipe.Hit {
        guard let start, start !== host else { return TabEdgeSwipe.Hit() }
        var hit = TabEdgeSwipe.Hit()
        var view: UIView? = start
        while let current = view, current !== host {
            if current.accessibilityIdentifier == TabEdgeSwipe.chartScrubIdentifier {
                hit.chartScrub = true
            }
            if isSlider(current) {
                hit.slider = true
            }
            if current is MKMapView {
                hit.map = true
            }
            if let scroll = current as? UIScrollView,
               TabEdgeSwipe.scrollsHorizontally(
                   contentWidth: Double(scroll.contentSize.width),
                   boundsWidth: Double(scroll.bounds.width),
                   alwaysBounceHorizontal: scroll.alwaysBounceHorizontal
               ) {
                hit.horizontalScroll = true
            }
            view = current.superview
        }
        return hit
    }

    private func isSlider(_ view: UIView) -> Bool {
        if view is UISlider { return true }
        return NSStringFromClass(type(of: view)).contains("Slider")
    }
}
#endif
