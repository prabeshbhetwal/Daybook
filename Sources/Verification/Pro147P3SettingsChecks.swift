import AppKit
import SwiftUI

/// Settings, the menu-bar panel, the away card and the tour say what state they
/// are in, follow the zoom and keep their words whole.
enum Pro147P3SettingsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A switched-off setting's words step back with its control", disabledRow),
        ("A bordered button's words grow with the interface zoom", zoomedButton),
        ("A switch-to row drops the stretch count, then the app, and never cuts a name", switchToDetail),
        ("The goal settings have one name each", goalNames),
        ("The tour says how to get it back after Skip Tour", skippedTour),
    ]

    private static func disabledRow() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            @MainActor func drawn(disabled: Bool) -> Data? {
                let row = PreferenceRow(title: "Strength", detail: "Gentler or firmer pulses.") {
                    EmptyView()
                }
                let renderer = ImageRenderer(content: row.frame(width: 320).disabled(disabled))
                guard let image = renderer.cgImage else { return nil }
                return NSBitmapImageRep(cgImage: image).tiffRepresentation
            }
            let live = drawn(disabled: false)
            let off = drawn(disabled: true)
            expect(live != nil && off != nil, "the row did not draw", &problems)
            expect(live != off, "a switched-off row's words are drawn as a live row's", &problems)
            return problems
        }
    }

    private static func zoomedButton() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            func width(at percent: Int) -> CGFloat {
                InterfaceZoomChecks.withZoom(percent) {
                    let button = Button("Look for Updates") {}.buttonStyle(.zoomedBordered)
                    return NSHostingView(rootView: button.fixedSize()).fittingSize.width
                }
            }
            let normal = width(at: 100)
            let large = width(at: 160)
            expect(large >= normal * 1.2,
                   "a bordered button is \(normal) wide at 100% and \(large) at 160%", &problems)
            return problems
        }
    }

    private static func switchToDetail() -> [String] {
        var problems: [String] = []
        let full = FocusContinuationDetail.full(category: "Deep work", app: "Chrome", stretches: 2)
        expect(full == "Deep work · Chrome · 2 stretches", "the whole line reads “\(full)”", &problems)
        let shorter = FocusContinuationDetail.shorter(category: "Deep work", app: "Chrome")
        expect(shorter == ["Deep work · Chrome", "Deep work"], "the shorter lines are \(shorter)", &problems)
        let bare = FocusContinuationDetail.shorter(category: "Deep work", app: nil)
        expect(bare == ["Deep work"], "without an app the shorter lines are \(bare)", &problems)
        return problems
    }

    private static func goalNames() -> [String] {
        var problems: [String] = []
        let catalog = SettingsSearchEngine.catalog
        for (id, name) in [("focus.goal", "Daily focus goal"), ("focus.dailygoals", "Category and app goals")] {
            let title = catalog.first { $0.id == id }?.title
            expect(title == name, "\(id) should be called “\(name)”, got “\(title ?? "nothing")”", &problems)
        }
        return problems
    }

    private static func skippedTour() -> [String] {
        var problems: [String] = []
        let notes = FirstRunScript.chapters.flatMap(\.cards).compactMap(\.note)
        expect(notes.contains { $0.contains("Skip Tour ends it; replay it any time in Settings › General.") },
               "no card says how to replay a skipped tour", &problems)
        return problems
    }
}
