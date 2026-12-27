import AppKit
import SwiftUI

/// The rules every page shares: one spelling for a time window and a date, one
/// step between a session and a quiet row, one empty mark, and a category's own
/// ink.
enum Pro147P1TodayChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A window of whole hours has one spelling, on the reader's own clock", hourWindows),
        ("A date has no comma after its weekday where the day comes first", shortDays),
        ("Neighbours of one hue are told apart, and no two in a row are both pale", repeatedHues),
        ("Deep work's ink reads on its own chip and is not the focus blue", indigoInk),
        ("A quiet row stands one visible step from a session card in light and dark", quietRowStep),
        ("A place with nothing recorded is drawn strongly enough to see", emptyMarkShows),
        ("The timeline and the toolbar say what a session is doing in the same words", statusWords),
        ("A session without a name is titled by its category in the toolbar, as on its card", unnamedTitle),
        ("Every timeline row's length ends in one column, whether or not the row opens", durationColumn),
        ("A row's dot stands level with its title in both densities", rowLine),
        ("A break says when it was and that it is not focus", breakLines),
        ("The category already chosen is drawn at full strength", chosenChip),
        ("A saved change names what it changed", receipts),
        ("The time of day card names the hours, the app and the value of a full column", timeOfDayWords),
        ("Yesterday's goal has a line of its own", yesterdayLines),
        ("The day the counting changed is told by its hour", olderAppUse),
        ("The session the sidebar describes redraws its card with a mark", pickedCard),
    ]

    private static let australian = Locale(identifier: "en_AU")
    private static let nbsp = "\u{00A0}"

    private static func hourWindows() -> [String] {
        var problems: [String] = []
        let cases: [(Int, Int, String, String)] = [
            (9, 11, "en_AU", "9\(nbsp)am – 11\(nbsp)am"), (5, 12, "en_AU", "5\(nbsp)am – noon"),
            (12, 17, "en_US", "noon – 5\(nbsp)pm"), (21, 24, "en_AU", "9\(nbsp)pm – 12\(nbsp)am"),
            (9, 12, "en_GB", "09:00 – 12:00"),
        ]
        for (start, end, locale, expected) in cases {
            let text = DateFormats.wholeHourRange(start, end, locale: Locale(identifier: locale))
            expect(text == expected, "\(start) to \(end) in \(locale) should read “\(expected)”, got “\(text)”", &problems)
        }
        return problems
    }

    private static func shortDays() -> [String] {
        var problems: [String] = []
        // Midday on Monday 14 December 2026, read in UTC.
        let monday = Date(timeIntervalSince1970: 1_797_249_600)
        let day = DateFormats.shortDay(monday, locale: australian, in: .gmt)
        expect(day == "Mon 14 Dec", "an Australian day should read “Mon 14 Dec”, got “\(day)”", &problems)
        let american = DateFormats.shortDay(monday, locale: Locale(identifier: "en_US"), in: .gmt)
        expect(american == "Mon, Dec 14", "an American day keeps its comma, got “\(american)”", &problems)
        return problems
    }

    private static func repeatedHues() -> [String] {
        var problems: [String] = []
        let muted = HistorySplit.muted([.orange, .orange, .orange, .teal, .orange])
        expect(muted == [false, true, false, false, false], "paler neighbours were \(muted)", &problems)
        return problems
    }

    private static func indigoInk() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let ink = hex(StoryStyle.ink(.indigo), dark: dark)
            expect(ink != hex(StoryStyle.focus, dark: dark), "indigo is the focus blue, dark: \(dark)", &problems)
            let card = hex(StoryStyle.card, dark: dark)
            let chip = hex(Tokens.Palette.hue(.indigo).opacity(0.14), over: card, dark: dark)
            for (name, ground) in [("a card", card), ("its chip", chip), ("the canvas", hex(StoryStyle.canvas, dark: dark))] {
                let ratio = SelfTest.contrastRatio(ink, ground)
                expect(ratio >= 4.5, "indigo ink on \(name), dark: \(dark), is \(ratio):1", &problems)
            }
        }
        return problems
    }

    private static func quietRowStep() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let quiet = hex(StoryStyle.quietCard, over: hex(StoryStyle.canvas, dark: dark), dark: dark)
            let ratio = SelfTest.contrastRatio(quiet, hex(StoryStyle.card, dark: dark))
            expect(ratio >= 1.09, "a quiet row is \(ratio):1 from a card, dark: \(dark)", &problems)
        }
        return problems
    }

    private static func emptyMarkShows() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let card = hex(StoryStyle.card, dark: dark)
            let ratio = SelfTest.contrastRatio(hex(StoryStyle.emptyMark, over: card, dark: dark), card)
            expect(ratio >= 1.6, "the empty mark is \(ratio):1 on a card, dark: \(dark)", &problems)
        }
        return problems
    }

    // MARK: - Timeline, toolbar and sidebar

    private static func statusWords() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            var store = FixtureFactory.store(for: .running, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            func expectBoth(_ words: String, running: Bool = false) {
                let day = store.storyDayProjection(on: store.now())
                guard let session = day.sessions.compactMap({ entry -> DaySession? in
                    if case .session(let session) = entry, session.isRunning { return session }
                    return nil
                }).first else { return problems.append("no running session while it should say \(words)") }
                let card = DayStorySessionPresentation.make(session: session, isCurrentStoryDay: true, store: store)
                expect(card.liveStatus == words, "the card says \(card.liveStatus ?? "nothing"), not \(words)", &problems)
                expect(card.clockRuns == running, "\(words): the halo is \(card.clockRuns)", &problems)
                let category = store.activeWorkType.displayName
                let toolbar = FocusHero.liveSubtitle(store: store)
                expect(toolbar == (running ? category : "\(words) · \(category)"),
                       "the toolbar says \(toolbar) for \(words)", &problems)
            }
            store.catchUpWithEngine()
            expectBoth("Running now", running: true)
            store.isHandedOff = true
            expectBoth("Handed off")
            store.isHandedOff = false
            store.togglePause()
            store.catchUpWithEngine()
            expectBoth("Paused")
            store.togglePause()
            store.catchUpWithEngine()
            store.markAway()
            store.catchUpWithEngine()
            expectBoth("Away")
            store = FixtureFactory.store(for: .needsResolution, accurateUsage: true)
            store.catchUpWithEngine()
            expectBoth("Waiting for your answer")

            let resting = FixtureFactory.store(for: .running, accurateUsage: true)
            resting.catchUpWithEngine()
            resting.startBreak()
            resting.catchUpWithEngine()
            expect(resting.sessionStatus == .onBreak, "a break reads as \(resting.sessionStatus.words)", &problems)
            return problems
        }
    }

    private static func unnamedTitle() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running, accurateUsage: true)
            defer { FixtureFactory.cleanUp() }
            store.engine.sessionName = "  "
            let category = store.activeWorkType.displayName
            expect(store.activeIntent == category, "the title is \(store.activeIntent)", &problems)
            expect(FocusHero.liveSubtitle(store: store) == "No name yet",
                   "the line under it is \(FocusHero.liveSubtitle(store: store))", &problems)
            return problems
        }
    }

    private static func durationColumn() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            func width(_ row: StoryRowDuration) -> CGFloat { NSHostingView(rootView: row).fittingSize.width }
            let closed = width(StoryRowDuration(text: "1h 20m", isOpen: false))
            for (name, row) in [("open", StoryRowDuration(text: "1h 20m", isOpen: true)),
                                ("fixed", StoryRowDuration(text: "1h 20m")),
                                ("session", StoryRowDuration(text: "1h 20m", isSession: true, isOpen: false))] {
                expect(abs(width(row) - closed) < 0.5,
                       "the \(name) row's figure takes \(width(row)) pt, not \(closed)", &problems)
            }
            let slot = width(StoryRowDuration(text: nil, isOpen: false))
            expect(abs(slot - StoryRowDuration.chevronSlot) < 0.5, "the empty slot is \(slot) pt", &problems)
            return problems
        }
    }

    private static func rowLine() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            func height(_ font: Font) -> CGFloat {
                NSHostingView(rootView: Text("Refactor").font(font)).fittingSize.height
            }
            for density in [InterfaceDensity.comfortable, .compact] {
                let centre = StoryStyle.rowCentre(for: density)
                let card = StoryStyle.entryInsets(for: density).top + height(Tokens.Typography.rowTitle) / 2
                let open = StoryStyle.openRowPadding(for: density) + height(Tokens.Typography.body) / 2
                expect(abs(card - centre) <= 1, "\(density.rawValue): a card's title is centred at \(card), "
                       + "its dot at \(centre)", &problems)
                expect(abs(open - centre) <= 1, "\(density.rawValue): an open row's line is centred at \(open), "
                       + "its dot at \(centre)", &problems)
            }
            return problems
        }
    }

    private static func breakLines() -> [String] {
        var problems: [String] = []
        let start = SelfTest.base
        let rest = RestEntry(id: UUID(), name: "Lunch", start: start, end: start.addingTimeInterval(3_000))
        let expected = Tokens.timeRange(start, rest.end) + " · Not counted as focus"
        expect(StoryBreakRow.detail(rest) == expected, "a break's second line is “\(StoryBreakRow.detail(rest))”", &problems)
        return problems
    }

    /// Drawn at 45% its words fell to under 2:1 on the chip.
    private static func chosenChip() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let renderer = ImageRenderer(content: SessionCategoryChip(type: .deepWork, isCurrent: true) {}
                .padding(4)
                .background(Color.white)
                .environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let image = renderer.cgImage else { return ["the chip did not draw"] }
            let bitmap = NSBitmapImageRep(cgImage: image)
            var strongest = 1.0
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    strongest = max(strongest, SelfTest.contrastRatio(SupportingInkChecks.hex(bitmap, x, y), 0xFFFFFF))
                }
            }
            expect(strongest >= 4.5, "the chosen category's words reach \(strongest):1", &problems)
            return problems
        }
    }

    private static func receipts() -> [String] {
        var problems: [String] = []
        for (got, wanted) in [
            (SessionStore.renamedTitle("Spec review"), "Renamed to “Spec review”"),
            (SessionStore.renamedTitle(" "), "Session name removed"),
            (SessionStore.recategorisedTitle("Spec review", to: .meetings),
             "“Spec review” changed to \(WorkType.meetings.displayName)"),
            (SessionStore.recategorisedTitle("", to: .meetings), "Changed to \(WorkType.meetings.displayName)"),
        ] {
            expect(got == wanted, "a receipt reads \(got), not \(wanted)", &problems)
        }
        return problems
    }

    private static func timeOfDayWords() -> [String] {
        var problems: [String] = []
        let midnight = Calendar.current.startOfDay(for: SelfTest.base)
        func block(_ hour: Int, seconds: TimeInterval, app: String?) -> RhythmBlock {
            let calendar = Calendar.current
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: midnight) ?? midnight
            return RhythmBlock(start: start, end: start.addingTimeInterval(3 * 3_600), seconds: seconds,
                               focusSeconds: seconds, topBundleID: nil, topAppName: "Safari", focusAppName: app,
                               isAhead: false)
        }
        let blocks = [block(6, seconds: 9_000, app: "Chrome"), block(9, seconds: 600, app: "Mail")]
        let headline = "Most focus " + DateFormats.wholeHourRange(6, 9)
        expect(TimeOfDayChart.headline(blocks) == headline, "it reads \(TimeOfDayChart.headline(blocks) ?? "nothing")", &problems)
        expect(TimeOfDayChart.topApp(blocks) == "Top app: Chrome", "the app reads \(TimeOfDayChart.topApp(blocks) ?? "nothing")", &problems)
        expect(TimeOfDayChart.scaleLabel(blocks) == "Up to \(Tokens.duration(9_000))",
               "the scale reads \(TimeOfDayChart.scaleLabel(blocks) ?? "nothing")", &problems)
        expect(TimeOfDayChart.scaleLabel([block(6, seconds: 0, app: nil)]) == nil, "an empty chart has a scale", &problems)
        return problems
    }

    private static func yesterdayLines() -> [String] {
        var problems: [String] = []
        for (goal, wanted) in [(14_400.0, "2h 25m focus · 1 session\n1h 20m towards 4h goal"),
                               (3_600.0, "2h 25m focus · 1 session\nGoal met"), (0.0, "2h 25m focus · 1 session")] {
            let line = NoteFacts.figuresLine(focused: 8_700, sessions: 1, goal: goal, goalCredit: 4_800)
            expect(line == wanted, "yesterday reads “\(line)”, not “\(wanted)”", &problems)
        }
        return problems
    }

    private static func olderAppUse() -> [String] {
        var problems: [String] = []
        let moment = SelfTest.base
        let same = SessionStore.olderAppUseNote(before: moment, onSameDay: true)
        expect(same == "App use before \(Tokens.timeOfDayOnly(moment)) may include time when nobody was at the Mac.",
               "the day itself reads “\(same)”", &problems)
        expect(SessionStore.olderAppUseNote(before: moment, onSameDay: false).contains(Tokens.longDate(moment)),
               "an earlier day does not name the date", &problems)
        return problems
    }

    private static func pickedCard() -> [String] {
        let start = SelfTest.base
        let session = DaySession(id: UUID(), threadID: UUID(), name: "Refactor", workType: .deepWork, start: start,
                                 end: start.addingTimeInterval(3_600), worked: 3_600, stretches: 1,
                                 spans: [DateInterval(start: start, duration: 3_600)], isRunning: false)
        func signature(picked: Bool) -> SessionCardSignature {
            SessionCardSignature(session: session, apps: [], canContinue: false, canStartNewSession: false,
                                 isOpen: false, recordIDs: [], notes: [], editorsOpen: [], isHistory: true,
                                 isPicked: picked, canRemove: false, pauseTitle: "Pause", canControl: false,
                                 minimumRecorded: 60)
        }
        return signature(picked: true) == signature(picked: false)
            ? ["picking a session leaves its card as it was drawn"] : []
    }

    /// A colour as drawn in one appearance, laid over an opaque ground.
    private static func hex(_ colour: Color, over ground: UInt32 = 0, dark: Bool) -> UInt32 {
        var result: UInt32 = 0
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let drawn = NSColor(colour).usingColorSpace(.sRGB) else { return }
            let parts = [(drawn.redComponent, 16), (drawn.greenComponent, 8), (drawn.blueComponent, 0)]
            for (part, shift) in parts {
                let under = CGFloat((ground >> UInt32(shift)) & 0xFF) / 255
                let mixed = part * drawn.alphaComponent + under * (1 - drawn.alphaComponent)
                result |= UInt32((min(1, max(0, mixed)) * 255).rounded()) << UInt32(shift)
            }
        }
        return result
    }
}
