import AppKit
import Foundation
import SwiftUI

/// Settings' pop-up menus size naturally to their chosen option (hugging short
/// values such as "4h" instead of stretching every menu to 180pt) while staying
/// capped within the maximum menu width and aligned cleanly on the trailing edge.
enum SettingsMenuWidthChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Settings menus hug their own content without stretching short choices to a single wide bar",
         menusSizeNaturallyToContent),
    ]

    private static func menusSizeNaturallyToContent() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-settings-menu-width-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let model = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                      onChange: {}, onTrackingChanged: { _ in })
            let widths = SettingsAlignmentChecks.controlFrames(SettingsGroups(model: model, section: .focus))
                .map(\.width)
            expect(widths.count >= 7, "the Goal panel's seven menus are drawn, found \(widths.count)", &problems)
            if let narrowest = widths.min(), let widest = widths.max() {
                expect(narrowest < Tokens.Control.rowMenuLabelWidth,
                       "short menus should size naturally instead of stretching to \(Tokens.Control.rowMenuLabelWidth)pt, narrowest was \(narrowest)pt",
                       &problems)
                expect(widest <= Tokens.Control.rowMenuLabelWidth + 40,
                       "menus should stay bounded, widest was \(widest)pt",
                       &problems)
            }
            return problems
        }
    }
}
