import Foundation

@main
struct TabEdgeSwipeCheck {
    static func main() {
        run()
        print("ok")
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

func run() {
    check(TabEdgeSwipe.pageCount == 4, "Now, Forecast, Health, and Radar")

    check(TabEdgeSwipe.side(physicalLeft: true, rightToLeft: false) == .leading, "left edge is back in left-to-right")
    check(TabEdgeSwipe.side(physicalLeft: false, rightToLeft: false) == .trailing, "right edge moves forward in left-to-right")
    check(TabEdgeSwipe.side(physicalLeft: false, rightToLeft: true) == .leading, "right edge is back in right-to-left")
    check(TabEdgeSwipe.side(physicalLeft: true, rightToLeft: true) == .trailing, "left edge moves forward in right-to-left")

    check(!TabEdgeSwipe.canBegin(page: 0, side: .leading, navigationDepth: 1), "Now has no previous page")
    check(TabEdgeSwipe.canBegin(page: 0, side: .trailing, navigationDepth: 1), "Now can move to Forecast")
    check(TabEdgeSwipe.canBegin(page: 1, side: .leading, navigationDepth: 1), "Forecast can move back to Now")
    check(TabEdgeSwipe.canBegin(page: 1, side: .trailing, navigationDepth: 1), "Forecast can move to Health")
    check(TabEdgeSwipe.canBegin(page: 2, side: .trailing, navigationDepth: 1), "Health can move to Radar")
    check(!TabEdgeSwipe.canBegin(page: 3, side: .trailing, navigationDepth: 1), "Radar has no next page")
    check(TabEdgeSwipe.canBegin(page: 3, side: .leading, navigationDepth: 1), "Radar can move back to Health")
    check(!TabEdgeSwipe.canBegin(page: 2, side: .leading, navigationDepth: 2), "a pushed screen keeps the back swipe")
    check(!TabEdgeSwipe.canBegin(page: 2, side: .trailing, navigationDepth: 2), "a pushed screen does not switch tabs")

    check(TabEdgeSwipe.destination(from: 0, side: .trailing, translationX: -40, velocityX: 0, inwardTranslationIsPositive: false) == 1, "a drag from the right edge opens Forecast")
    check(TabEdgeSwipe.destination(from: 1, side: .leading, translationX: 40, velocityX: 0, inwardTranslationIsPositive: true) == 0, "a drag from the left edge opens Now")
    check(TabEdgeSwipe.destination(from: 2, side: .trailing, translationX: -12, velocityX: -500, inwardTranslationIsPositive: false) == 3, "a flick opens the next page")
    check(TabEdgeSwipe.destination(from: 1, side: .leading, translationX: 10, velocityX: 0, inwardTranslationIsPositive: true) == nil, "a short drag stays on the page")
    check(TabEdgeSwipe.destination(from: 1, side: .leading, translationX: -40, velocityX: -800, inwardTranslationIsPositive: true) == nil, "moving back out of the edge does not change pages")
    check(TabEdgeSwipe.destination(from: 0, side: .leading, translationX: 80, velocityX: 0, inwardTranslationIsPositive: true) == nil, "Now does not move past the first page")
    check(TabEdgeSwipe.destination(from: 3, side: .trailing, translationX: -80, velocityX: -900, inwardTranslationIsPositive: false) == nil, "Radar does not move past the last page")
    check(TabEdgeSwipe.destination(from: 2, side: .trailing, translationX: 40, velocityX: 800, inwardTranslationIsPositive: false) == nil, "the right edge only accepts an inward drag")

    check(!TabEdgeSwipe.scrollsHorizontally(contentWidth: 390, boundsWidth: 390, alwaysBounceHorizontal: false), "a vertical page is not a horizontal strip")
    check(!TabEdgeSwipe.scrollsHorizontally(contentWidth: 400, boundsWidth: 390, alwaysBounceHorizontal: false), "a few extra points of content are still a vertical page")
    check(TabEdgeSwipe.scrollsHorizontally(contentWidth: 2400, boundsWidth: 390, alwaysBounceHorizontal: false), "the hourly strip scrolls sideways")
    check(TabEdgeSwipe.scrollsHorizontally(contentWidth: 420, boundsWidth: 390, alwaysBounceHorizontal: true), "a bouncing horizontal strip still counts")

    let open = TabEdgeSwipe.Hit()
    let strip = TabEdgeSwipe.Hit(horizontalScroll: true)
    let map = TabEdgeSwipe.Hit(map: true)
    let slider = TabEdgeSwipe.Hit(slider: true)
    let chart = TabEdgeSwipe.Hit(chartScrub: true)
    check(!TabEdgeSwipe.blocksPageSwipe(.init(hit: open, inward: open)), "empty margin can change pages")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: strip, inward: open)), "a finger on the hourly strip scrolls it")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: open, inward: strip)), "the padding beside the hourly strip still scrolls it")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: map, inward: open)), "a finger on the radar map pans the map")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: open, inward: map)), "the padding beside the radar map still pans it")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: slider, inward: open)), "the radar time slider keeps its drag")
    check(!TabEdgeSwipe.blocksPageSwipe(.init(hit: open, inward: slider)), "margin beside a slider can still change pages")
    check(TabEdgeSwipe.blocksPageSwipe(.init(hit: chart, inward: open)), "a finger on a chart scrubs the chart")
    check(!TabEdgeSwipe.blocksPageSwipe(.init(hit: open, inward: chart)), "margin beside a chart can still change pages")
}
