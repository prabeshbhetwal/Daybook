import SwiftUI

/// SwiftUI draws most session controls without a corresponding NSView.
/// Verification reads their bounds in the same coordinates as the host.
enum SessionControlPart: Hashable {
    case clock, task, detail, primary, stop, more, extraActions, failure
    case later, retry, reason, answer(String), caption(String)
}

#if DAYBOOK_VERIFICATION
struct SessionControlFrameKey: PreferenceKey {
    static let defaultValue: [SessionControlPart: Anchor<CGRect>] = [:]

    static func reduce(value: inout [SessionControlPart: Anchor<CGRect>], nextValue: () -> [SessionControlPart: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}
#endif

extension View {
    func sessionControlFrame(_ part: SessionControlPart) -> some View {
        #if DAYBOOK_VERIFICATION
        // Keep nested controls such as the consequence inside each answer.
        transformAnchorPreference(key: SessionControlFrameKey.self, value: .bounds) { frames, bounds in
            frames[part] = bounds
        }
        #else
        self
        #endif
    }
}
