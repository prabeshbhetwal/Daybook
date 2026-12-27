import AppKit
import SwiftUI

/// What the keyboard and the quit alert act on is what the person sees.
enum Pro147InterfaceReviewChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Return saves the accomplishment the field is showing", returnSavesTheShownEntry),
        ("The highlighted row is scrolled into view", highlightedRowIsRevealed),
        ("The toolbar can take you to the away question", awayQuestionCanBeRevealed),
        ("A next step that wouldn't save is not called a note", failedNextStepIsNamed),
    ]

    private static func returnSavesTheShownEntry() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .firstRun)
            defer { FixtureFactory.cleanUp() }
            guard let project = store.createProject(named: "Alpha"),
                  store.addProjectAccomplishment(projectID: project.id, date: SelfTest.base, title: "Shipped"),
                  let saved = store.projectHistoryArchive.document.accomplishments.first else {
                return ["no accomplishment"]
            }
            var draft = ProjectHistoryDraft()
            draft.accomplishment = "Half typed"
            draft.accomplishmentDate = SelfTest.base
            var edit = ProjectHistoryEdit(id: saved.id, date: saved.date, title: saved.title)
            edit.title = "Shipped 2.0"
            draft.accomplishmentEdit = edit
            let done = store.submitProjectAccomplishment(draft, projectID: project.id)
            let titles = store.projectHistoryArchive.document.accomplishments.map(\.title)
            expect(done == true && titles == ["Shipped 2.0"],
                   "Return should save the edit on screen and add nothing, got \(titles)", &problems)
            return problems
        }
    }

    private static func highlightedRowIsRevealed() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let probe = RevealProbe()
            let host = NSHostingView(rootView: RevealProbeList(probe: probe))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.3)
            probe.highlighted = 25
            host.layoutSubtreeIfNeeded()
            _ = InstalledAppCatalog.turnRunLoop(until: { false }, timeout: 0.5)
            guard let row = highlightedRow(in: host) else { return ["no highlighted row was built"] }
            expect(!row.visibleRect.isEmpty, "row 25 of 30 should have been scrolled into view", &problems)
            return problems
        }
    }

    private static func highlightedRow(in view: NSView) -> RevealWhenHighlighted.RowView? {
        if let row = view as? RevealWhenHighlighted.RowView, row.isHighlighted { return row }
        for child in view.subviews {
            if let found = highlightedRow(in: child) { return found }
        }
        return nil
    }

    private static func awayQuestionCanBeRevealed() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .needsResolution)
            defer { FixtureFactory.cleanUp() }
            guard let range = store.engine.pendingAwayRange else { return ["the fixture asks nothing"] }
            let id = store.storyAwayCardID(on: range.end)
            expect(id?.hasPrefix("pending-") == true,
                   "the story should name the row holding the question, got \(id ?? "nothing")", &problems)
            let before = store.awayQuestionRevealRequest
            store.revealAwayQuestion()
            expect(store.awayQuestionRevealRequest == before + 1, "the story should be asked to scroll", &problems)
            let first = store.takeAwayQuestionFocus()
            let second = store.takeAwayQuestionFocus()
            expect(first && !second, "the card should take the cursor once for each ask", &problems)
            return problems
        }
    }

    private static func failedNextStepIsNamed() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let clock = TestClock(SelfTest.base)
            let suite = "fc-selftest-pro147-review-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated preferences"] }
            defer { MemoryDefaults.remove(named: suite) }
            let engine = SessionEngine(store: PersistenceStore(defaults: defaults),
                                       archive: SelfTest.makeArchive(clock),
                                       ownBundleID: "fc.pro147.review", schedulesDwell: false,
                                       now: { clock.value })
            let metadata = SessionMetadataArchive(directory: SelfTest.scratchDirectory(),
                                                  writeOverride: { _ in "Disk full" })
            let store = SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                                     now: { clock.value })
            let record = ActivitySnapshotChecks.record(from: clock.value.addingTimeInterval(-3_600), seconds: 600)
            engine.archive.append(record)
            let draft = store.inlineDrafts.nextStep(NextStepPlace(recordID: record.id))
            draft.isOpen = true
            draft.text = "Write the tests"
            var shown: QuitNoteSaveFailure?
            _ = store.prepareForTermination(quit: nil, isInteractive: true, prompt: { failure in
                shown = failure
                return .cancelQuit
            })
            guard let shown else { return ["quitting said nothing about the next step"] }
            let title = QuitTerminationGuard.alertCopy(for: shown).title
            expect(title.contains("next step") && !title.contains("note"),
                   "the alert should name the next step, got “\(title)”", &problems)
            return problems
        }
    }
}

private final class RevealProbe: ObservableObject {
    @Published var highlighted = -1
}

private struct RevealProbeList: View {
    @ObservedObject var probe: RevealProbe

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<30, id: \.self) { row in
                    Color.clear
                        .frame(height: 20) // zoom: fixed
                        .background(RevealWhenHighlighted(highlighted: probe.highlighted == row))
                }
            }
        }
        .frame(width: 200, height: 100) // zoom: fixed
    }
}
