import Observation

/// The one OLED screen-mode flag every window reads. Views that evaluate
/// `Tokens.Colour`, `StoryStyle`, `Tokens.Palette`, `FocusRamp`, or
/// `SettingsIconPalette` while drawing subscribe automatically and redraw
/// together whenever OLED mode turns on or off, mirroring `ZoomModel`.
@Observable final class OLEDAppearanceModel {
    static let shared = OLEDAppearanceModel()

    private(set) var isOLED = false

    func apply(isOLED requested: Bool) {
        guard requested != isOLED else { return }
        isOLED = requested
    }

    /// Runs `body` with OLED mode pinned to `enabled`, restoring the prior
    /// state afterwards so isolated checks never leak global appearance state.
    static func withOLED<T>(_ enabled: Bool, _ body: () -> T) -> T {
        let previous = shared.isOLED
        shared.apply(isOLED: enabled)
        defer { shared.apply(isOLED: previous) }
        return body()
    }
}
