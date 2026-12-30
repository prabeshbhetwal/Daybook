import Foundation
import SwiftUI
import AppKit

/// Focused contracts for the compact-control presentation batch. Expectations
/// are derived from the supported 980pt and 1,160pt window widths and from the
/// actual usable display passed to the menu-bar sizing boundary.
enum CompactControlsChecks {
    static let tests: [(String, () -> [String])] = [
        ("Focus routes show the story and hand the activity field the cursor", focusRoute),
        ("The line under the chrome exists only while a question or a note does", underlineOnlyWithContent),
        ("Menu-bar controls remain a clamped single column", popoverBounds),
        ("Popover owns one real overflow region and excludes current continuations", popoverComposition),
        ("Popover stays within 340pt width with Labs Hand Off enabled", popoverHandOffFitsWidth),
        ("Settings keeps one bounded frame across pages and search", settingsFrame),
        ("Settings fixtures retain a real editable search field", settingsSearchField),
        ("Rail ordering is gated, one-step and deliberately dismissible", railArrangement),
        ("One session control is offered at a time", oneSessionControlAtATime),
        ("The chrome is one row that holds the session controls at every width",
         sessionStripIsOneRow),
        ("The type scale stays a scale", typeScaleHoldsItsShape),
        ("Compact Focus consumers retain general save failures and exact Retry", generalFailurePresentation),
        ("Away Return routing is scoped to its own focused controls", awayReturnScope),
        ("Away answers keep their size on a window a manager resized",
         awayAnswersIgnoreWindowHeight),
        ("Compact goal copy stays quiet at the 340pt menu width", compactGoalLine)
    ]

    private static func underlineOnlyWithContent() -> [String] {
        MainActor.assumeIsolated {
            var failures: [String] = []
            defer { FixtureFactory.cleanUp() }
            if SessionUnderline.hasContent(FixtureFactory.store(for: .idleWithHistory)) {
                failures.append("an idle store put a line under the chrome")
            }
            if SessionUnderline.hasContent(FixtureFactory.store(for: .running)) {
                failures.append("a plainly running session put a line under the chrome")
            }
            if !SessionUnderline.hasContent(FixtureFactory.store(for: .needsResolution)) {
                failures.append("an away question had no line under the chrome")
            }
            if !SessionUnderline.hasContent(FixtureFactory.activityRuleStore(ambiguous: true)) {
                failures.append("a quiet activity choice had no line under the chrome")
            }
            return failures
        }
    }

    private static func focusRoute() -> [String] {
        MainActor.assumeIsolated {
            let navigation = MainWindowModel(opening: .review)

            navigation.open(tab: .focus)

            var failures: [String] = []
            if navigation.sheet != nil {
                failures.append("Opening session controls still presents a Focus sheet")
            }
            if navigation.workspace != .story {
                failures.append("Opening session controls did not show the story, where the controls are")
            }
            if navigation.focusRestorationRequest != .sessionControls {
                failures.append("Opening session controls did not ask the activity field for the cursor")
            }
            navigation.consumeFocusRestorationRequest()
            navigation.open(tab: .review)
            navigation.focusSessionControls()
            if navigation.workspace != .story || navigation.focusRestorationRequest != .sessionControls {
                failures.append("The chrome's pill in History did not return to the story's controls")
            }
            navigation.consumeFocusRestorationRequest()
            if navigation.activityFieldEngaged { failures.append("the field read as engaged before anyone touched it") }
            navigation.noteActivityFieldEngaged()
            if !navigation.activityFieldEngaged { failures.append("touching the field was not noted for the tour") }
            navigation.openSettings()
            navigation.closeSheet()
            if navigation.focusRestorationRequest != .settings {
                failures.append("Closing Settings did not request focus for its invoking control")
            }
            return failures
        }
    }

    private static func popoverBounds() -> [String] {
        var failures: [String] = []
        let large = PopoverMetrics.fitting(CGSize(width: 1_440, height: 900))
        if large.width != 340 || large.twoColumn {
            failures.append("A large display produced a \(Int(large.width))pt, "
                            + "\(large.twoColumn ? "two-column" : "single-column") panel")
        }

        let smallSize = CGSize(width: 312, height: 420)
        let small = PopoverMetrics.fitting(smallSize)
        if small.width > smallSize.width || small.maxHeight > smallSize.height {
            failures.append("Small-display metrics escaped the supplied usable geometry")
        }
        if small.twoColumn {
            failures.append("Small-display metrics enabled a second column")
        }
        return failures
    }

    private static func popoverComposition() -> [String] {
        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .running, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            store.refresh()
            let settings = SettingsModel(store: store.engine.store,
                                         isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let metrics = PopoverMetrics.fitting(CGSize(width: 1_000, height: 680))
            let host = NSHostingView(rootView: PopoverView(store: store,
                                                          settings: settings,
                                                          metricsOverride: metrics,
                                                          scrolls: true))
            host.frame = NSRect(x: 0, y: 0, width: metrics.width, height: metrics.maxHeight)
            host.layoutSubtreeIfNeeded()
            let scrollRegions = descendantCount(in: host) { $0 is NSScrollView }
            var failures: [String] = []
            if scrollRegions != 1 {
                failures.append("The compact popover rendered \(scrollRegions) overflow regions instead of one")
            }
            let active = store.engine.activeThreadID
            let rows = FocusContinuationSource.rows(threads: store.continuableThreads,
                                                     quickStarts: store.quickStarts,
                                                     limit: 3)
            if rows.contains(where: { row in
                if case .thread(let thread) = row { return thread.id == active || thread.isRunning }
                return false
            }) {
                failures.append("Continue duplicated the current running session")
            }
            // Running, a quick start for the very activity in progress is not
            // something to switch to.
            let current = (name: store.activeIntent, workType: store.workType)
            let running = FocusContinuationSource.rows(
                threads: [], quickStarts: [QuickStart(id: "same", name: current.name, workType: current.workType),
                                           QuickStart(id: "other", name: "Other", workType: current.workType)],
                limit: 3, excluding: current)
            if running.contains(where: { row in
                if case .quickStart(let quick) = row {
                    return quick.name.caseInsensitiveCompare(current.name) == .orderedSame
                }
                return false
            }) || running.count != 1 {
                failures.append("The switch list offered the activity already running")
            }
            return failures
        }
    }

    private static func popoverHandOffFitsWidth() -> [String] {
        MainActor.assumeIsolated {
            var failures: [String] = []
            let screens: [(String, CGSize, InterfaceDensity)] = [
                ("dense 14\"", CGSize(width: 1_000, height: 680), .compact),
                ("comfortable", CGSize(width: 1_440, height: 1_100), .comfortable),
            ]
            for (label, screen, density) in screens {
                for handedOff in [false, true] {
                    let store = FixtureFactory.store(for: .running, accurateUsage: true)
                    defer { FixtureFactory.cleanUp() }
                    store.engine.store.offersHandOff = true
                    store.refresh()
                    if handedOff {
                        store.handOffToAgent()
                    }
                    let settings = SettingsModel(store: store.engine.store,
                                                 isTrackingEnabled: true,
                                                 onChange: {}, onTrackingChanged: { _ in })
                    settings.interfaceDensity = density
                    let metrics = PopoverMetrics.fitting(screen)
                    let outerPadding = density == .compact
                        ? max(Tokens.Space.m, metrics.outerPadding - 4.zoomed)
                        : metrics.outerPadding
                    let cardBudget = metrics.width - (outerPadding * 2)

                    let heroHost = NSHostingView(rootView: HeroCardProbe(store: store, dense: metrics.dense))
                    let heroWidth = heroHost.fittingSize.width
                    let stateName = handedOff ? "handed off" : "running"
                    if heroWidth > cardBudget + 0.5 {
                        failures.append("HeroCard (\(label), \(stateName)) needed \(Int(ceil(heroWidth)))pt, exceeding its \(Int(cardBudget))pt popover measure")
                    }

                    let popoverHost = NSHostingView(rootView: PopoverView(store: store,
                                                                          settings: settings,
                                                                          metricsOverride: metrics,
                                                                          scrolls: true))
                    popoverHost.frame = NSRect(x: 0, y: 0, width: metrics.width, height: metrics.maxHeight)
                    popoverHost.layoutSubtreeIfNeeded()
                    if let scroll = firstDescendant(in: popoverHost, matching: { $0 is NSScrollView }) as? NSScrollView,
                       let docWidth = scroll.documentView?.frame.width,
                       docWidth > metrics.width + 0.5 {
                        failures.append("Popover scroll document (\(label), \(stateName)) grew to \(Int(ceil(docWidth)))pt inside a \(Int(metrics.width))pt panel")
                    }
                }
            }
            return failures
        }
    }

    private struct HeroCardProbe: View {
        @ObservedObject var store: SessionStore
        @FocusState private var focused: Bool
        let dense: Bool

        var body: some View {
            HeroCard(store: store, intentFocused: $focused, dense: dense)
        }
    }

    @MainActor private static func firstDescendant(in view: NSView,
                                                   matching: (NSView) -> Bool) -> NSView? {
        if matching(view) { return view }
        for subview in view.subviews {
            if let hit = firstDescendant(in: subview, matching: matching) { return hit }
        }
        return nil
    }

    @MainActor private static func descendantCount(in view: NSView,
                                                    matching: (NSView) -> Bool) -> Int {
        (matching(view) ? 1 : 0)
            + view.subviews.reduce(0) { $0 + descendantCount(in: $1, matching: matching) }
    }

    private static func settingsFrame() -> [String] {
        var failures: [String] = []
        let normal = SettingsSection.allCases.map {
            SettingsLayout.sheetHeight(section: $0, query: "")
        }
        let searched = SettingsSection.allCases.map {
            SettingsLayout.sheetHeight(section: $0, query: "privacy")
        }
        let all = normal + searched
        if Set(all).count != 1 {
            failures.append("Settings still changes height between category or search states: \(all)")
        }
        if let height = all.first, height > SettingsLayout.sheetMaximumHeight {
            failures.append("Settings exceeds its \(Int(SettingsLayout.sheetMaximumHeight))pt title-inclusive height bound")
        }
        return failures
    }

    private static func settingsSearchField() -> [String] {
        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let navigation = MainWindowModel(store: store)
            let settings = SettingsModel(store: store.engine.store,
                                         isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let host = NSHostingView(rootView: SettingsView(model: settings,
                                                            navigation: navigation,
                                                            scrolls: false)
                .frame(width: SettingsLayout.sheetWidth, height: 600))
            host.frame = NSRect(x: 0, y: 0, width: SettingsLayout.sheetWidth, height: 600)
            host.layoutSubtreeIfNeeded()
            return containsTextInput(host) ? []
                : ["The non-scrolling Settings fixture replaced Search with static text"]
        }
    }

    @MainActor private static func containsTextInput(_ view: NSView) -> Bool {
        if view is NSTextField { return true }
        return view.subviews.contains(where: containsTextInput)
    }

    private static func railArrangement() -> [String] {
        let original = StoryTileKind.allCases
        let arrangement = StoryRailArrangement(order: original)
        var failures: [String] = []
        if arrangement.allowsDrag || arrangement.move(.apps, by: -1)
            || arrangement.order != original {
            failures.append("Ordinary reading mode accepted a tile reorder")
        }
        arrangement.begin()
        if !arrangement.allowsDrag || !arrangement.move(.apps, by: -1)
            || arrangement.order != [.focus, .pomodoro, .apps, .mac, .rhythm, .streak] {
            failures.append("Arranging mode did not move Apps exactly one position")
        }
        arrangement.finish()
        if arrangement.isArranging || arrangement.move(.apps, by: -1) {
            failures.append("Finish arranging did not gate subsequent movement")
        }
        arrangement.begin()
        arrangement.escape()
        if arrangement.isArranging {
            failures.append("Escape did not finish arranging")
        }
        arrangement.begin()
        arrangement.reset()
        if arrangement.order != StoryTileKind.allCases {
            failures.append("Reset did not restore the shipped tile order")
        }
        let suite = "com.prabesh.daybook.rail-order.\(UUID().uuidString)"
        if let defaults = MemoryDefaults.suite(named: suite) {
            defer { defaults.removePersistentDomain(forName: suite) }
            let persistence = PersistenceStore(defaults: defaults)
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            arrangement.finish()
            arrangement.begin()
            _ = arrangement.move(.apps, by: -1)
            settings.storyTileOrder = arrangement.order
            let reloaded = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            if reloaded.storyTileOrder != arrangement.order {
                failures.append("The production Settings boundary did not persist arranged order")
            }
        } else {
            failures.append("Could not create isolated rail-order defaults")
        }
        return failures
    }

    /// A scale earns its steps. Nineteen ad-hoc sizes, with four doing one
    /// job and five more sitting a point apart, is a list rather than a
    /// hierarchy: sizes that close together do no perceptual work, so the
    /// reader cannot tell what outranks what.
    private static func typeScaleHoldsItsShape() -> [String] {
        var failures: [String] = []
        let steps = Tokens.Typography.Size.all
        if steps != steps.sorted() {
            failures.append("The type scale is not declared in ascending order")
        }
        if Set(steps).count != steps.count {
            failures.append("The type scale repeats a step")
        }
        if steps.count > 12 {
            failures.append("The type scale has grown to \(steps.count) steps")
        }
        // The Mac-sized scale approved on 2026-09-29: rows at 14, not 15.
        // Text had run a step above native apps. Since 2026-10-06 the story
        // headline and the strip clock share one 20pt step; 19 and 20 were
        // two steps a point apart doing one job.
        if steps != [9, 10, 11, 12, 13, 14, 15, 20, 22, 24, 36] {
            failures.append("The type scale is not the approved Mac-sized scale: \(steps)")
        }
        if Tokens.Typography.Size.headline != 20 {
            failures.append("The story headline is \(Tokens.Typography.Size.headline)pt, not 20pt")
        }
        if StoryLayout.railWidth != 300 {
            failures.append("The rail is \(StoryLayout.railWidth)pt wide, not 300pt")
        }
        // Adjacent steps must differ enough to be seen as different. One point
        // at reading size is not a hierarchy, it is noise. The floor is 1.07
        // since the Mac-sized scale: control/row/section run 13, 14, 15, the
        // way native macOS text does (14/13 is 1.077, 15/14 is 1.071).
        for (small, large) in zip(steps, steps.dropFirst()) {
            let ratio = large / small
            if ratio < 1.07 {
                failures.append("Steps \(small) and \(large) are too close to tell apart")
            }
        }
        if steps.first ?? 0 < 9 {
            failures.append("The smallest step fell below legible micro-text")
        }
        return failures
    }

    /// The session controls are the chrome's centre: one row, whether idle or
    /// running, at any window width, with every control at or above the
    /// target floor the rest of the app holds to. The strip they replaced
    /// stood 225pt tall in a 680pt window.
    private static func sessionStripIsOneRow() -> [String] {
        MainActor.assumeIsolated {
            struct Measured {
                var height: CGFloat = 0
                var controls: [(name: String, rect: NSRect)] = []
                var anchors: [CoachAnchor: CGRect] = [:]
            }

            final class AnchorBox {
                var frames: [CoachAnchor: CGRect] = [:]
            }

            @MainActor func measure(_ state: FixtureState,
                                    width: CGFloat,
                                    workspace: MainReadingWorkspace = .story,
                                    showsAsk: Bool = false,
                                    activePomodoro: Bool = false) -> Measured {
                let store = FixtureFactory.store(for: state)
                if activePomodoro {
                    store.offersHandOff = true
                    store.startPomodoro(standaloneOverride: state == .idleWithHistory ? true : nil)
                }
                let navigation = MainWindowModel(store: store)
                if workspace == .history {
                    navigation.open(tab: .review)
                }
                let anchorBox = AnchorBox()
                let host = NSHostingView(rootView:
                    StoryChromeBar(store: store, navigation: navigation, showsAsk: showsAsk)
                        .frame(width: width)
                        .overlayPreferenceValue(CoachAnchorKey.self) { values in
                            GeometryReader { proxy in
                                let frames = values.mapValues { proxy[$0] }
                                Color.clear.onChange(of: frames, initial: true) { _, rects in
                                    anchorBox.frames = rects
                                }
                            }
                        })
                let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 600),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
                window.orderFront(nil)
                defer {
                    window.orderOut(nil)
                    window.contentView = nil
                    window.close()
                }
                host.layoutSubtreeIfNeeded()
                window.layoutIfNeeded()
                _ = InstalledAppCatalog.turnRunLoop(until: { anchorBox.frames[.settings] != nil }, timeout: 0.5)
                host.layoutSubtreeIfNeeded()
                var found = Measured(height: host.fittingSize.height, anchors: anchorBox.frames)
                func walk(_ view: NSView) {
                    let name = String(describing: type(of: view))
                    let rect = view.convert(view.bounds, to: host)
                    // Only the platform-backed controls are visible to an
                    // in-process walk; SwiftUI-drawn text never appears.
                    if rect.width > 0, rect.height > 0,
                       name.contains("_FocusRingView") || name.contains("SwiftUIPopupButton") {
                        found.controls.append((name, rect))
                    }
                    view.subviews.forEach(walk)
                }
                walk(host)
                return found
            }

            var failures: [String] = []
            defer { FixtureFactory.cleanUp() }
            // Two supported widths and both operational shapes. The strip must
            // not grow taller because the window grew wider.
            for state in [FixtureState.idleWithHistory, .running] {
                let narrow = measure(state, width: 980)
                let wide = measure(state, width: 1_600)
                if narrow.height > sessionStripRowHeightLimit {
                    failures.append("The \(state.rawValue) strip stood \(Int(narrow.height))pt tall "
                                    + "at 980pt, over the \(Int(sessionStripRowHeightLimit))pt row limit")
                }
                if abs(narrow.height - wide.height) > 1 {
                    failures.append("The \(state.rawValue) strip changed height with window width: "
                                    + "\(Int(narrow.height))pt at 980pt, \(Int(wide.height))pt at 1,600pt")
                }
                guard narrow.controls.count >= 2 else {
                    failures.append("The \(state.rawValue) strip presented no measurable controls")
                    continue
                }
                for control in narrow.controls
                where control.rect.height < AccessibilityMetrics.minimumTargetSize {
                    failures.append("A \(state.rawValue) strip control was "
                                    + "\(Int(control.rect.height))pt tall, under the "
                                    + "\(Int(AccessibilityMetrics.minimumTargetSize))pt floor")
                }
                // Every control shares one band: nothing sits in a row of its own.
                let centres = narrow.controls.map(\.rect.midY)
                if let lowest = centres.min(), let highest = centres.max(), highest - lowest > 8 {
                    failures.append("The \(state.rawValue) strip spread its controls over "
                                    + "\(Int(highest - lowest))pt of vertical band, so its chrome "
                                    + "is not on the row it governs")
                }
            }

            // Minimum-width anchoring with Ask shown and Pomodoro active in both
            // workspaces: nothing clips or overflows, and Settings keeps its
            // trailing inset from the window edge.
            let anchoredCases: [(String, FixtureState, MainReadingWorkspace)] = [
                ("story idle + active Pomodoro + Ask", .idleWithHistory, .story),
                ("story running + active Pomodoro + Ask", .running, .story),
                ("history + active Pomodoro + Ask", .running, .history),
            ]
            for (label, state, workspace) in anchoredCases {
                let bar = measure(state, width: 980, workspace: workspace,
                                  showsAsk: true, activePomodoro: true)
                // Measure the children. The host frame itself is always 980pt wide.
                for (anchor, frame) in bar.anchors where frame.minX < -0.5 || frame.maxX > 980.5 {
                    failures.append("Chrome bar (\(label)) placed \(anchor) outside [0, 980]: \(frame)")
                }
                if bar.height > sessionStripRowHeightLimit {
                    failures.append("Chrome bar (\(label)) grew to \(Int(ceil(bar.height)))pt tall at 980pt")
                }
                for control in bar.controls where control.rect.minX < -0.5 || control.rect.maxX > 980.5 {
                    failures.append("Chrome bar (\(label)) pushed a control outside [0, 980]: \(control.rect)")
                }
                guard let settingsRect = bar.anchors[.settings] else {
                    failures.append("Chrome bar (\(label)) did not publish a Settings coach anchor")
                    continue
                }
                let trailingInset = 980 - settingsRect.maxX
                if abs(trailingInset - Tokens.Space.xl) > 1.5 {
                    failures.append("Chrome bar (\(label)) placed Settings \(Int(trailingInset.rounded()))pt "
                                    + "from the trailing edge instead of \(Int(Tokens.Space.xl))pt")
                }
                for control in bar.controls where control.rect.maxX > settingsRect.maxX + 1 {
                    failures.append("Chrome bar (\(label)) pushed a control past Settings: \(control.rect)")
                }
                if workspace == .story, let sessionRect = bar.anchors[.sessionControl] {
                    if sessionRect.minX < MainWindowChrome.trafficLightClearance {
                        failures.append("Chrome bar (\(label)) pushed session controls into the traffic-light clearance")
                    }
                    if sessionRect.maxX > settingsRect.minX {
                        failures.append("Chrome bar (\(label)) overlapped session controls with Settings")
                    }
                }
                if workspace == .history, let periodRect = bar.anchors[.periodNav] {
                    if periodRect.minX < MainWindowChrome.trafficLightClearance || periodRect.maxX > settingsRect.minX {
                        failures.append("Chrome bar (\(label)) placed Go to Date outside its workspace span: \(periodRect)")
                    }
                    if periodRect.height > StoryChromeBar.controlRowHeight + 1 {
                        failures.append("Chrome bar (\(label)) wrapped Go to Date to \(Int(periodRect.height))pt tall")
                    }
                }
            }
            return failures
        }
    }

    /// One row of 44pt controls with the chrome's own 8pt vertical padding.
    /// Anything taller is a stack wearing a bar's name.
    private static let sessionStripRowHeightLimit: CGFloat = 72

    private static func oneSessionControlAtATime() -> [String] {
        var failures: [String] = []
        if ChromeSessionControl.isShown(workspace: .story) {
            failures.append("The story's chrome offered the small pill beside the full controls")
        }
        if !ChromeSessionControl.isShown(workspace: .history) {
            failures.append("History's chrome offered no way to the session")
        }
        return failures
    }

    private final class AwayKeyboardRecorder: ObservableObject {
        @Published var search = ""
        var decisions: [UserDecision] = []
        var reasons: [String] = []
    }

    private struct AwayKeyboardHarness: View {
        @ObservedObject var recorder: AwayKeyboardRecorder

        var body: some View {
            VStack {
                TextField("History search", text: $recorder.search)
                AwayAnswerGrid(away: 22 * 60,
                               range: (Date(timeIntervalSince1970: 1_800_000_000),
                                       Date(timeIntervalSince1970: 1_800_001_320)),
                               compact: true,
                               onAnswer: { recorder.decisions.append($0); return false },
                               onReason: { recorder.reasons.append($0); return false })
            }
            .frame(width: 340)
            .padding()
        }
    }

    /// A tiling or window manager can resize the borderless prompt through the
    /// accessibility API. The answers must stay cards when it does — a card
    /// that absorbs offered height spreads the grid down the whole display.
    private static func awayAnswersIgnoreWindowHeight() -> [String] {
        MainActor.assumeIsolated {
            @MainActor func answerHeights(windowHeight: CGFloat) -> [CGFloat] {
                let host = NSHostingView(rootView: AwayAnswerGrid(
                    away: 3_120,
                    range: (start: Date(timeIntervalSince1970: 1_788_598_000),
                            end: Date(timeIntervalSince1970: 1_788_601_120)),
                    onAnswer: { _ in true },
                    onReason: { _ in true })
                    .frame(width: 520))
                let frame = NSRect(x: 0, y: 0, width: 560, height: windowHeight)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                                      backing: .buffered, defer: false)
                window.contentView = host
                host.frame = window.contentView?.bounds ?? .zero
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                host.layoutSubtreeIfNeeded()
                let heights = descendants(in: host, of: AwayAnswerNSButton.self)
                    .map { $0.frame.height }.sorted()
                window.contentView = nil
                return heights
            }

            var failures: [String] = []
            let short = answerHeights(windowHeight: 620)
            let tall = answerHeights(windowHeight: 1_600)
            guard short.count == 4, tall.count == 4 else {
                return ["The hosted away grid did not expose its four native answers"]
            }
            if short != tall {
                failures.append("Answer heights followed the window: \(short) then \(tall)")
            }
            if let tallest = tall.max(), tallest > 200 {
                failures.append("An answer grew to \(tallest)pt, which is a panel not a card")
            }
            return failures
        }
    }

    // The real borderless Away prompts can become key. A plain borderless
    // NSWindow cannot reliably exercise AppKit's keyboard navigation.
    private final class AwayKeyboardWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private static func awayReturnScope() -> [String] {
        MainActor.assumeIsolated {
            let recorder = AwayKeyboardRecorder()
            let host = NSHostingView(rootView: AwayKeyboardHarness(recorder: recorder))
            let window = AwayKeyboardWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 380, height: 520),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
            window.contentView = host
            host.frame = window.contentView?.bounds ?? .zero
            window.makeKeyAndOrderFront(nil)

            func settle() {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            func dispatch(_ keyCode: UInt16, characters: String) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: keyCode == 49 ? [] : [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: keyCode)!
                if let responder = window.firstResponder {
                    responder.keyDown(with: event)
                } else {
                    host.keyDown(with: event)
                }
                settle()
            }
            var failures: [String] = []
            settle()
            let textFields = descendants(in: host, of: NSTextField.self)
            let answerButtons = descendants(in: host, of: AwayAnswerNSButton.self)
            guard textFields.count >= 2, answerButtons.count == 4 else {
                return ["Hosted Away grid did not expose its two editors and four native answers"]
            }
            let search = textFields.first { $0.placeholderString == "History search" } ?? textFields[0]
            let reason = textFields.first { $0.placeholderString?.contains("Name the break") == true }
                ?? textFields[1]
            // Exercise AppKit's Tab command. View traversal alone cannot tell
            // whether the next key view skips an answer or goes down a column.
            window.recalculateKeyViewLoop()
            let order: [UserDecision] = [.tookBreak, .mergeTime, .continueSession, .resetTimer]
            for reverse in [false, true] {
                let key = reverse ? "Shift-Tab" : "Tab"
                let route = reverse ? Array(order.reversed()) : order
                guard let first = answerButtons.first(where: {
                    $0.accessibilityLabel()?.hasPrefix(answerTitle(route[0])) == true
                }), window.makeFirstResponder(first), window.firstResponder === first else {
                    failures.append("Could not focus \(answerTitle(route[0])) to check \(key) order")
                    continue
                }
                for decision in route.dropFirst() {
                    if reverse { window.selectPreviousKeyView(nil) }
                    else { window.selectNextKeyView(nil) }
                    settle()
                    let reached = (window.firstResponder as? AwayAnswerNSButton)?.accessibilityLabel()
                    if reached?.hasPrefix(answerTitle(decision)) != true {
                        let actual = reached ?? String(describing: window.firstResponder)
                        failures.append("\(key) should reach \(answerTitle(decision)), got \(actual)")
                        break
                    }
                }
            }
            window.makeFirstResponder(search)
            dispatch(36, characters: "\r")
            if !recorder.decisions.isEmpty || !recorder.reasons.isEmpty {
                failures.append("Return in unrelated History search answered the away question")
            }

            window.makeFirstResponder(reason)
            if let editor = window.firstResponder as? NSTextView {
                editor.insertText("walk", replacementRange: editor.selectedRange())
            } else {
                failures.append("Reason editor did not expose its hosted field editor")
            }
            dispatch(36, characters: "\r")
            if recorder.reasons != ["walk"] || !recorder.decisions.isEmpty {
                failures.append("Reason-editor Return did not submit only its own reason")
            }

            for decision in [UserDecision.tookBreak, .mergeTime, .continueSession, .resetTimer] {
                guard let button = answerButtons.first(where: {
                    $0.accessibilityLabel()?.hasPrefix(answerTitle(decision)) == true
                }) else {
                    failures.append("Could not find native answer for \(decision.rawValue)")
                    continue
                }
                if !button.acceptsFirstResponder || !button.canBecomeKeyView || button.focusRingType == .none
                    || button.accessibilityRole() != .button {
                    failures.append("Native \(decision.rawValue) answer lost focus ring or Button semantics")
                }
                if button.frame.width < 130 || button.frame.height < AccessibilityMetrics.minimumTargetSize {
                    failures.append("Native \(decision.rawValue) hit target does not cover its answer card")
                }
                let pointerBefore = recorder.decisions.count
                button.performClick(nil)
                if recorder.decisions.count != pointerBefore + 1
                    || recorder.decisions.last != decision {
                    failures.append("Native pointer action for \(decision.rawValue) did not fire exactly once")
                }
                for (keyCode, characters) in [(UInt16(36), "\r"), (UInt16(49), " ")] {
                    let before = recorder.decisions.count
                    if !window.makeFirstResponder(button) || window.firstResponder !== button {
                        failures.append("Native \(decision.rawValue) answer could not become first responder")
                    }
                    dispatch(keyCode, characters: characters)
                    if recorder.decisions.count != before + 1
                        || recorder.decisions.last != decision {
                        failures.append("Focused \(decision.rawValue) did not activate exactly once with key \(keyCode)")
                    }
                }
            }
            return failures
        }
    }

    @MainActor private static func descendants<T: NSView>(in view: NSView,
                                                           of type: T.Type) -> [T] {
        var found = view as? T != nil ? [view as! T] : []
        for child in view.subviews { found.append(contentsOf: descendants(in: child, of: type)) }
        return found
    }

    private static func answerTitle(_ decision: UserDecision) -> String {
        switch decision {
        case .tookBreak: return "It Was a Break"
        case .mergeTime: return "I Was Working"
        case .continueSession: return "I Was Away"
        case .resetTimer: return "Start Fresh"
        }
    }

    private static func generalFailurePresentation() -> [String] {
        MainActor.assumeIsolated {
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let origin = (store.engine.activeThreadID, store.engine.sessionStartDate)
            store.publishCorrectionError("The original Stop could not be saved.")
            store.correctionRetry = .ending(threadID: origin.0, sessionStart: origin.1)
            guard let failure = store.focusOperationFailure else {
                return ["A general finalisation failure disappeared from compact Focus consumers"]
            }
            var failures: [String] = []
            if failure.message != "The original Stop could not be saved."
                || !failure.hasOriginBoundRetry {
                failures.append("Compact Focus did not retain the error and its origin-bound Retry")
            }
            let pending = FixtureFactory.store(for: .needsResolution)
            if let id = pending.engine.pendingDecisionID {
                pending.publishCorrectionError("The answer was not saved.")
                pending.correctionRetry = .awayDecision(.tookBreak, label: "walk",
                                                        reviewing: false, expectedID: id)
            }
            if pending.pendingAwaySaveError == nil || pending.focusOperationFailure != nil {
                failures.append("A pending-away question duplicated its save error as a general failure")
            }
            let bar = StoryChromeBar(store: pending, navigation: MainWindowModel(store: pending), showsAsk: true)
            let frames = SessionControlLayout(bar.frame(width: 980), size: CGSize(width: 980, height: 100)).frames
            if frames[.failure] == nil || frames[.clock] == nil {
                failures.append("A pending-away save failure must appear beside the clock, got \(frames)")
            }
            return failures
        }
    }

    private static func compactGoalLine() -> [String] {
        let unavailable = CompactGoalPresentation(
            GoalProgress(goal: 4 * 3_600, achieved: 31, typical: nil))
        let behind = CompactGoalPresentation(
            GoalProgress(goal: 4 * 3_600, achieved: 31, typical: 4 * 3_600))
        var failures: [String] = []
        // With nothing to compare against, the line states the goal and stops.
        // "Pace unavailable" announced an absence the reader cannot act on,
        // while the explanation stays available to assistive technology.
        if unavailable.visible != "Today · 31s / 4h"
            || unavailable.visible.contains("unavailable")
            || !unavailable.accessibility.contains("No pace yet. It needs more history") {
            failures.append("An uncomparable pace did not fall silent while keeping its explanation")
        }
        if behind.visible != "Today · 31s / 4h · 3h 59m behind"
            // Spoken in words: speech reads "59m" as fifty-nine metres.
            || behind.accessibility
                != "Daily goal. 31 seconds of 4 hours. 3 hours 59 minutes behind your usual pace" {
            failures.append("Behind pace did not keep short visible copy and complete accessibility detail")
        }
        // The roomy hero words the same figures and the same pace, rounded alike.
        if behind.paceLine != "3h 59m behind your usual pace"
            || behind.achieved != "31s" || behind.target != "4h" {
            failures.append("The hero's goal figures and pace differ from the strip's: "
                            + "\(behind.achieved) / \(behind.target), \(behind.paceLine)")
        }
        let width = (behind.visible as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        ]).width
        if width > 292 {
            failures.append("Longest compact goal copy needs \(Int(width))pt at a 292pt content measure")
        }
        return failures
    }
}
