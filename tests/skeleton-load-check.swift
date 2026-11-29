import Foundation

@main
struct SkeletonLoadCheck {
    static func main() {
        func show(
            forced: Bool = false, isLoading: Bool = false, isLocating: Bool = false,
            hasWeather: Bool = true, prompt: Bool = false, stale: Bool = false, error: Bool = false
        ) -> Bool {
            SkeletonPolicy.showsWeather(
                forced: forced, isLoading: isLoading, isLocating: isLocating,
                hasWeather: hasWeather, showsPlacePrompt: prompt,
                hidingStalePlace: stale, hasBlockingError: error
            )
        }
        func check(_ condition: Bool, _ message: String) {
            if !condition {
                fputs("FAIL \(message)\n", stderr)
                exit(1)
            }
        }

        check(show(forced: true), "forced shows")
        check(show(isLoading: true, hasWeather: false), "loading shows")
        check(show(isLoading: true), "loading shows with weather present")
        check(show(isLocating: true, hasWeather: false), "locating without weather shows")
        check(!show(isLocating: true, hasWeather: true), "locating with weather stays on content")
        check(show(stale: true), "stale place shows")
        check(show(hasWeather: false), "empty without error shows")
        check(!show(hasWeather: false, error: true), "empty with error keeps error text")
        check(show(isLoading: true, hasWeather: false, error: true), "mid-fetch retry shows")
        check(!show(isLoading: true, prompt: true), "prompt wins over loading")
        check(!show(isLocating: true, hasWeather: false, prompt: true), "prompt wins over locating")
        check(!show(hasWeather: false, prompt: true), "prompt wins over empty")
        check(!show(prompt: true, stale: true), "prompt wins over stale")
        check(!show(), "settled content does not show")
        print("ok")
    }
}
