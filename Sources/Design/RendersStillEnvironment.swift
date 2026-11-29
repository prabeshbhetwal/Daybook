import SwiftUI

private struct RendersStillKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while `Snapshotter` draws a PNG. A view that changes on a timer
    /// holds one state then: when a still is taken must not change what it
    /// shows. The product never sets it.
    var rendersStill: Bool {
        get { self[RendersStillKey.self] }
        set { self[RendersStillKey.self] = newValue }
    }
}
