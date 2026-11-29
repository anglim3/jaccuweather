import Foundation

/// Decides when a tab shows skeleton placeholders. No UI types, so it is
/// covered by a standalone check.
enum SkeletonPolicy {
    /// - Parameters:
    ///   - forced: debug launch flag that always shows the skeleton.
    ///   - hasBlockingError: a hard error is on screen in place of content.
    static func showsWeather(
        forced: Bool,
        isLoading: Bool,
        isLocating: Bool,
        hasWeather: Bool,
        showsPlacePrompt: Bool,
        hidingStalePlace: Bool,
        hasBlockingError: Bool
    ) -> Bool {
        if forced { return true }
        // The "Location is off" card owns the screen.
        if showsPlacePrompt { return false }
        // A switched place must not keep the old readings up.
        if hidingStalePlace { return true }
        if isLoading { return true }
        if isLocating && !hasWeather { return true }
        // Nothing loaded and nothing to say: hold the layout.
        return !hasWeather && !hasBlockingError
    }
}
