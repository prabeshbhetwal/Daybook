import SwiftUI

/// Shared interaction metrics for compact desktop controls. Callers use the
/// same value for their visible frame, so the accessibility regression checks
/// the hit area that production actually consumes rather than a test-only
/// constant.
enum AccessibilityMetrics {
    // Never below 24pt, WCAG 2.5.8's target floor, which 28pt at 80% would miss.
    static var minimumTargetSize: CGFloat { max(24, 28.zoomed) }
}

extension AppTab {
    /// Customisable keyboard action mapped to this tab in `MainWindowCommands`.
    var shortcutAction: AppShortcutAction? {
        switch self {
        case .focus: return .showSessionControls
        case .story, .today: return .showStory
        case .review, .insights: return .showHistory
        case .awards: return .showAwards
        case .settings: return .openSettings
        }
    }

    func accessibilityLabel(isSelected: Bool,
                            catalog: AppShortcutCatalog = .shared) -> String {
        let state = isSelected ? "selected" : "not selected"
        guard let action = shortcutAction else {
            return "\(title), \(state), Command \(commandNumber)"
        }
        guard let spoken = catalog.spoken(for: action) else {
            return "\(title), \(state)"
        }
        return "\(title), \(state), \(spoken)"
    }
}

