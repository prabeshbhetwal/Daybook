import SwiftUI

/// The window's one-line toolbar keeps to the activity and its category; the
/// day's total for the activity, which a narrow window cut off there, is on
/// the story's running card, where it wraps instead.
enum ToolbarTitleFitChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("The day's total for the running activity is on its story card, not cut off in the toolbar",
         totalMovesToRunningCard),
    ]

    private static func totalMovesToRunningCard() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            // A second stretch of the same activity today: the summary exists.
            store.threadSegments = 2
            store.threadStartedAt = store.now().addingTimeInterval(-2 * 3600)
            guard let summary = store.threadSummaryLine else {
                return ["a second stretch should give the activity a day's total, got none"]
            }

            let subtitle = FocusHero.liveSubtitle(store: store)
            expect(!subtitle.contains(summary),
                   "the toolbar's one-line subtitle should not carry the day's total, got '\(subtitle)'",
                   &problems)
            expect(subtitle == store.workType.displayName,
                   "the running subtitle should be the category alone, got '\(subtitle)'", &problems)

            let projection = store.storyDayProjection(on: store.now())
            guard let running = projection.sessions.compactMap({ entry -> DaySession? in
                if case .session(let session) = entry, session.isRunning { return session }
                return nil
            }).first else {
                problems.append("the story should hold the running session's card")
                return problems
            }
            let card = DayStorySessionPresentation.make(
                session: running, isCurrentStoryDay: projection.isCurrentDay, store: store)
            expect(card.threadSummary == summary,
                   "the running card should carry '\(summary)', got \(card.threadSummary ?? "nil")",
                   &problems)
            problems += liveControlsFit()
            return problems
        }
    }

    /// The enclosing bar can fit even when its two lines of text have been
    /// crushed. Compare the laid-out words with their actual untruncated sizes.
    @MainActor private static func liveControlsFit() -> [String] {
        var problems: [String] = []
        for (zoom, width) in [(100, 980), (100, 1_160), (160, 1_280)] {
            InterfaceZoomChecks.withZoom(zoom) {
                let longTask = "Refactor the parser and check every imported project before release"
                let cases: [(FixtureState, String?)] = [
                    (.running, "Coding"), (.running, longTask), (.automatic, nil), (.paused, nil)
                ]
                for (state, name) in cases {
                    let store = FixtureFactory.store(for: state)
                    store.isNamingAutomaticSession = state == .automatic
                    if let name { store.engine.sessionName = name }
                    let readableName = name == longTask ? "Refactor the parser" : store.activeIntent
                    let bar = StoryChromeBar(store: store, navigation: MainWindowModel(store: store), showsAsk: true)
                    let size = CGSize(width: CGFloat(width), height: 120.zoomed)
                    let frames = SessionControlLayout(bar.frame(width: size.width), size: size).frames
                    let label = "\(state) '\(store.activeIntent)' at \(width)pt and \(zoom)%"
                    guard let clock = frames[.clock], let task = frames[.task], let detail = frames[.detail],
                          let primary = frames[.primary], let stop = frames[.stop] else {
                        problems.append("\(label) lost a required control, got \(frames)")
                        continue
                    }
                    let nameWidth = NSHostingView(rootView: Text(readableName)
                        .font(Tokens.Typography.rowTitle).fixedSize()).fittingSize.width
                    let categoryWidth = NSHostingView(rootView: Text(FocusHero.liveSubtitle(store: store))
                        .font(Tokens.Typography.body.monospacedDigit()).fixedSize()).fittingSize.width
                    expect(task.width + 1 >= nameWidth && detail.width + 1 >= categoryWidth,
                           "\(label) expected at least \(nameWidth) and \(categoryWidth), got \(task) and \(detail)", &problems)
                    expect(clock.maxX <= task.minX && max(task.maxX, detail.maxX) <= primary.minX
                           && primary.maxX <= stop.minX && stop.maxX <= size.width,
                           "\(label) clipped or overlapped its clock, text or primary controls, got \(frames)", &problems)
                    let minimum = AccessibilityMetrics.minimumTargetSize
                    expect(min(primary.height, stop.height) >= minimum,
                           "\(label) needs at least \(minimum)pt targets, got primary \(primary.height)pt and Stop \(stop.height)pt",
                           &problems)
                    if (state == .automatic || name == longTask) && width == 980 {
                        expect(frames[.more] != nil, "\(label) did not make room with More, got \(frames)", &problems)
                    }
                }
            }
        }
        return problems
    }
}
