import Foundation

/// The facts a review note is written from, read from a real store: a day's
/// are the Story's own figures and a week's or month's are History's, and the
/// questions the surfaces ask (is it current, is Yesterday or Wrap up offered)
/// follow the clock. Uses the Ask fixture: sessions on Mon 13 Nov, Tue 14 Nov
/// and Tue 17 Oct 2023, and the clock on Wed 15 Nov at 9:13.
enum ReviewNoteStoreChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A past day's note facts match the day History shows", dayFactsMatchHistory),
        ("A note's day place is the same place History opens", dayPlaceIsHistorysPlace),
        ("A week's note facts carry History's week figures", weekFactsMatchHistory),
        ("An empty day and a year have no note facts", noFactsWhereNoNote),
        ("Yesterday is finished just after midnight", yesterdayFinishedAfterMidnight),
        ("A session running across midnight leaves yesterday's facts as they were and changes today's",
         runningAcrossMidnight),
        ("Today and this week are current, so their notes wait for a request", currentPeriods),
        ("A period still running or cut short is not compared with the whole one before it", partialPeriodsNotCompared),
        ("The Yesterday notice is offered once per day until dismissed", yesterdayOffer),
        ("Yesterday's figures line is right when History has never been open", figuresLineWithoutHistory),
        ("Wrap up today is offered only when today has a session and none is running", wrapUpOffer),
        ("A day's, a week's and the Yesterday line's goal figures use the store's goal and the day's goal credit", goalLines),
        ("Yesterday's factual recap is offered when on-device notes are unusable, and Wrap up today is not",
         recapOfferedWithoutNotes),
        ("Dismissing yesterday's recap, an empty day and a date rollover still hold when notes are unusable",
         recapDismissalEmptyAndRollover),
        ("Changing the Agent at work rule rebuilds yesterday's recap and its goal figures",
         recapFollowsAgentGoalRule),
        ("A usage correction to yesterday rebuilds the recap, and today's live use does not",
         recapFollowsYesterdayUsage),
        ("Renaming an overnight running session rebuilds yesterday's recap with the new name",
         recapFollowsOvernightRename),
        ("Yesterday's offer reuses one projection for the figures, the recap and the prose facts",
         offerReusesOneProjection),
        ("An in-place rename rebuilds Yesterday's prose from the offer's new facts",
         proseFollowsRenamedFacts),
        ("A cross-midnight overlay leaves yesterday's usage stamp still until idle rolls it back",
         yesterdayStampIgnoresAdvancingOverlay),
    ]

    private typealias Fixture = AskLookupChecks.Fixture

    /// A moment on the day `back` days before the clock's day.
    private static func moment(_ f: Fixture, back: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let day = f.calendar.date(byAdding: .day, value: -back, to: f.calendar.startOfDay(for: f.clock.value))!
        return f.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private static func place(_ level: HistoryLevel, containing date: Date, _ f: Fixture) -> HistoryPlace {
        HistoryPlace(level: level, span: HistoryTreeBuilder.period(level, containing: date, calendar: f.calendar))
    }

    private static func dayFactsMatchHistory() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 14))
            let summary = f.store.historySummary(for: tuesday)
            let facts = f.store.noteFacts(for: tuesday)
            expect(facts?.kind == .day, "Tuesday's facts are \(String(describing: facts?.kind))", &problems)
            let lines = facts?.lines ?? []
            expect(lines.first == "Day: Tuesday 14 November 2023", "the heading is “\(lines.first ?? "none")”", &problems)
            expect(lines.contains("Focus: 1h 30m over 1 session"), "Tuesday says \(lines)", &problems)
            expect(lines.contains("Focus: \(DurationText.compact(summary.focused)) over \(summary.sessions) session"),
                   "History shows \(summary.focused)s over \(summary.sessions), the facts say \(lines)", &problems)
            expect(lines.contains { $0.hasPrefix("Top apps: Safari 1h") }, "Safari's hour is missing from \(lines)", &problems)
            expect(!f.store.noteIsCurrent(tuesday), "a finished day reads as current", &problems)
        }
    }

    /// One note per day depends on every surface naming the day by the same id.
    private static func dayPlaceIsHistorysPlace() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let tuesday = moment(f, back: 1, 14)
            var parent: HistoryPlace?
            var row: HistoryRow?
            while let next = f.store.historyRows(under: parent).first(where: { $0.place.span.holds(tuesday) }) {
                row = next
                parent = next.place
                if next.place.level == .day { break }
            }
            let mine = f.store.notePlace(forDayContaining: tuesday)
            expect(row?.place.level == .day, "History's path to Tuesday ended at \(String(describing: row?.place.level))",
                   &problems)
            expect(row?.id == mine.id, "History's day row is \(row?.id ?? "none"), the note's place \(mine.id)", &problems)
            expect(mine.level == .day && mine.span.holds(tuesday), "the note's place is \(mine)", &problems)
        }
    }

    private static func weekFactsMatchHistory() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let week = place(.week, containing: f.clock.value, f)
            let summary = f.store.historySummary(for: week)
            let facts = f.store.noteFacts(for: week)
            let lines = facts?.lines ?? []
            expect(facts?.kind == .period, "the week's facts are \(String(describing: facts?.kind))", &problems)
            expect(lines.first == "Week of Monday 13 November 2023 (so far)", "the heading is “\(lines.first ?? "none")”",
                   &problems)
            expect(lines.contains { $0.hasPrefix("Focus: \(DurationText.compact(summary.focused)) over \(summary.sessions) sessions") },
                   "History shows \(summary.focused)s over \(summary.sessions), the facts say \(lines)", &problems)
            expect(lines.contains("Most time went to: Parser: 1h 30m; Thesis: 1h"), "the week's names are in \(lines)", &problems)
            expect(f.store.noteIsCurrent(week), "this week is not current", &problems)
        }
    }

    private static func noFactsWhereNoNote() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let now = f.clock.value
            let empty = f.store.notePlace(forDayContaining: moment(f, back: 6, 12))
            expect(f.store.noteFacts(for: empty) == nil, "a day with nothing has facts", &problems)
            let year = place(.year, containing: now, f)
            expect(f.store.noteFacts(for: year) == nil, "a year has facts", &problems)
            let september = place(.month, containing: moment(f, back: 60, 12), f)
            expect(f.store.noteFacts(for: september) == nil, "an empty month has facts", &problems)
            let lastWeek = place(.week, containing: moment(f, back: 7, 12), f)
            expect(f.store.noteFacts(for: lastWeek) == nil, "an empty week has facts", &problems)
        }
    }

    private static func yesterdayFinishedAfterMidnight() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let wednesday = f.store.notePlace(forDayContaining: f.clock.value)
            expect(f.store.noteIsCurrent(wednesday), "Wednesday morning is not current", &problems)
            // Exactly midnight is Thursday's: a day ends before its end instant.
            f.clock.value = wednesday.span.end
            expect(!f.store.noteIsCurrent(wednesday), "Wednesday is still current at its own end", &problems)
            f.clock.advance(30 * 60)
            expect(!f.store.noteIsCurrent(wednesday), "Wednesday is current at 00:30 on Thursday", &problems)
            expect(f.store.noteIsCurrent(f.store.notePlace(forDayContaining: f.clock.value)),
                   "Thursday is not current at 00:30", &problems)
        }
    }

    private static func runningAcrossMidnight() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let wednesday = f.store.notePlace(forDayContaining: f.clock.value)
            f.clock.value = f.calendar.date(bySettingHour: 23, minute: 30, second: 0, of: f.clock.value)!
            f.engine.start(workType: .deepWork, intent: "Night shift")
            f.clock.value = wednesday.span.end
            f.clock.advance(30 * 60)
            let thursday = f.store.notePlace(forDayContaining: f.clock.value)
            let yesterdayAt30 = f.store.noteFacts(for: wednesday)?.text
            let todayAt30 = f.store.noteFacts(for: thursday)?.text
            f.clock.advance(15 * 60)
            let yesterdayAt45 = f.store.noteFacts(for: wednesday)?.text
            let todayAt45 = f.store.noteFacts(for: thursday)?.text

            // Only the half hour before midnight is Wednesday's; it stops growing.
            expect(yesterdayAt30?.contains("Most time went to: Night shift: 30m") == true,
                   "yesterday's share is not its 30m: \(yesterdayAt30 ?? "none")", &problems)
            expect(yesterdayAt30 == yesterdayAt45, "yesterday changed as the session grew: “\(yesterdayAt30 ?? "none")” then “\(yesterdayAt45 ?? "none")”", &problems)
            expect(todayAt30?.contains("Most time went to: Night shift: 30m") == true
                   && todayAt45?.contains("Most time went to: Night shift: 45m") == true,
                   "today's share is “\(todayAt30 ?? "none")” then “\(todayAt45 ?? "none")”", &problems)
            expect(todayAt30 != todayAt45, "today's facts did not change as the session grew", &problems)
        }
    }

    private static func currentPeriods() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let now = f.clock.value
            let lastWeek = f.calendar.date(byAdding: .weekOfYear, value: -1, to: now)!
            expect(f.store.noteIsCurrent(f.store.notePlace(forDayContaining: now)), "today is not current", &problems)
            expect(f.store.noteIsCurrent(place(.week, containing: now, f)), "this week is not current", &problems)
            expect(f.store.noteIsCurrent(place(.month, containing: now, f)), "this month is not current", &problems)
            expect(!f.store.noteIsCurrent(place(.week, containing: lastWeek, f)), "last week is current", &problems)
            expect(!f.store.noteIsCurrent(f.store.notePlace(forDayContaining: moment(f, back: 1, 12))),
                   "yesterday is current", &problems)
        }
    }

    private static func partialPeriodsNotCompared() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let november = place(.month, containing: f.clock.value, f)
            let during = f.store.noteFacts(for: november)?.observations ?? []
            expect(!during.contains { $0.contains("than the month before") },
                   "November is compared with October while it runs: \(during)", &problems)

            // November has finished, but the record starts on 17 October: October is only partly recorded.
            f.clock.value = f.calendar.date(from: DateComponents(year: 2023, month: 12, day: 5, hour: 9, minute: 13))!
            let after = f.store.noteFacts(for: november)?.observations ?? []
            expect(!after.contains { $0.contains("than the month before") },
                   "finished November is compared with a partly recorded October: \(after)", &problems)
            let cut = HistoryPlace(level: .month, span: DateInterval(start: november.start, end: moment(f, back: 20, 0)))
            let part = f.store.noteFacts(for: cut)?.observations ?? []
            expect(!part.contains { $0.contains("than the month before") },
                   "part of November is compared with all of October: \(part)", &problems)
        }
    }

    private static func yesterdayOffer() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 12))
            expect(f.store.yesterdayNotePlace() == tuesday, "yesterday's offer is \(String(describing: f.store.yesterdayNotePlace()))",
                   &problems)
            f.store.dismissYesterdayNote(tuesday)
            expect(f.store.yesterdayNotePlace() == nil, "the offer came back after Done", &problems)

            // Wednesday gets a session; on Thursday it is the new yesterday.
            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(30 * 60)
            expect(f.engine.stop(), "the session did not stop", &problems)
            let wednesday = f.store.notePlace(forDayContaining: f.clock.value)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.clock.value)!
            expect(f.store.yesterdayNotePlace() == wednesday, "the next day's offer is \(String(describing: f.store.yesterdayNotePlace()))",
                   &problems)

            // A day with only a recorded break has no note to offer.
            let lunch = f.calendar.date(bySettingHour: 8, minute: 0, second: 0, of: f.clock.value)!
            let rest = SessionRecord(name: "Lunch", workType: .breakTime, start: lunch,
                                     end: lunch.addingTimeInterval(30 * 60), workSeconds: 1_800)
            expect(f.engine.archive.append(rest) == nil, "the break was not saved", &problems)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.clock.value)!
            expect(f.store.yesterdayNotePlace() == nil, "a break-only day is offered", &problems)
        }
    }

    /// The Story is the only thing open, so History has not refreshed: the
    /// line must come from the day itself.
    private static func figuresLineWithoutHistory() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 12))
            let line = f.store.noteFiguresLine(for: tuesday)
            expect(line.hasPrefix("1h 30m focus") && line.hasSuffix("1 session"), "the line says “\(line)”", &problems)
            f.store.setReviewVisible(true)
            let summary = f.store.historySummary(for: tuesday)
            expect(line.hasPrefix("\(DurationText.compact(summary.focused)) focus")
                    && line.hasSuffix(" · \(summary.sessions) session"),
                   "the line “\(line)” differs from History's \(summary.focused)s over \(summary.sessions)", &problems)
        }
    }

    private static func wrapUpOffer() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            expect(!f.store.wrapUpOffered, "Wrap up is offered with no session today", &problems)
            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(10 * 60)
            expect(!f.store.wrapUpOffered, "Wrap up is offered while a session runs", &problems)
            expect(f.engine.stop(), "the session did not stop", &problems)
            expect(f.store.wrapUpOffered, "Wrap up is not offered after today's session", &problems)
            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(10 * 60)
            expect(!f.store.wrapUpOffered, "Wrap up is offered while a second session runs", &problems)
            expect(f.engine.stop(), "the second session did not stop", &problems)
            expect(f.store.wrapUpOffered, "Wrap up is not offered after the second session", &problems)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.clock.value)!
            expect(!f.store.wrapUpOffered, "Wrap up is offered on a day with no session", &problems)
        }
    }

    /// Monday has 1h of Thesis and no app use, so no credit; Tuesday has 1h 30m
    /// of Parser with Safari in front for 1h, so 1h of credit (the goal counts
    /// focus only where the person was at the Mac).
    private static func goalLines() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.store.setReviewVisible(true)
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 14))
            let week = place(.week, containing: f.clock.value, f)

            f.engine.store.dailyGoal = 3_600
            let met = f.store.noteFacts(for: tuesday)?.lines ?? []
            expect(met.contains("Daily goal: 1h; counted towards it: 1h of focus with hands-on app use; met: yes"), "a 1h goal with 1h of credit says \(met)", &problems)
            let weekMet = f.store.noteFacts(for: week)?.observations ?? []
            expect(weekMet.contains("Goal met on 1 of 2 days with focus"),
                   "a 1h goal, met on Tuesday only, says \(weekMet)", &problems)
            let metLine = f.store.noteFiguresLine(for: tuesday)
            expect(metLine == "1h 30m focus · goal met · 1 session", "the Yesterday line at a 1h goal says “\(metLine)”", &problems)

            // 1h 30m is Tuesday's focus, not its credit: a goal set there is missed.
            f.engine.store.dailyGoal = 5_400
            let missed = f.store.noteFacts(for: tuesday)?.lines ?? []
            expect(missed.contains("Daily goal: 1h 30m; counted towards it: 1h of focus with hands-on app use; met: no"), "a 1h 30m goal with 1h of credit says \(missed)", &problems)
            let weekMissed = f.store.noteFacts(for: week)?.observations ?? []
            expect(weekMissed.contains("Goal met on 0 of 2 days with focus"),
                   "a 1h 30m goal, met on no day, says \(weekMissed)", &problems)
            let missedLine = f.store.noteFiguresLine(for: tuesday)
            expect(missedLine == "1h 30m focus · 1h towards 1h 30m goal · 1 session",
                   "the Yesterday line at a 1h 30m goal says “\(missedLine)”", &problems)
        }
    }

    /// The recap's figures are the day's own, so they stay available when the
    /// model cannot write. Wrap up today is still a written note.
    private static func recapOfferedWithoutNotes() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 12))
            let offers = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
            expect(offers.yesterday == tuesday, "unusable notes hid yesterday: \(String(describing: offers.yesterday))",
                   &problems)
            expect(offers.yesterdayFigures.hasPrefix("1h 30m focus") && offers.yesterdayFigures.hasSuffix("1 session"),
                   "the unusable-notes figures line says “\(offers.yesterdayFigures)”", &problems)
            expect(offers.yesterdayRecap != nil, "unusable notes left yesterday without a recap", &problems)
            expect(offers.yesterdayRecap == f.store.noteRecap(for: tuesday),
                   "the offered recap differs from the day's own figures", &problems)
            expect(offers.wrapUp == nil, "Wrap up today was offered while notes were unusable", &problems)

            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(10 * 60)
            expect(f.engine.stop(), "the session did not stop", &problems)
            let afterStop = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
            expect(afterStop.wrapUp == nil, "Wrap up today appeared after a session while notes were unusable",
                   &problems)
            let usable = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: true) }
            expect(usable.yesterday == tuesday, "usable notes dropped yesterday: \(String(describing: usable.yesterday))",
                   &problems)
            expect(usable.wrapUp != nil, "Wrap up today was not offered once notes were usable", &problems)
        }
    }

    /// Dismissal, a day with no focus session, and midnight still decide the
    /// recap when the model cannot write.
    private static func recapDismissalEmptyAndRollover() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            func offers() -> TodayNoteOffers {
                MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
            }
            let tuesday = f.store.notePlace(forDayContaining: moment(f, back: 1, 12))
            expect(offers().yesterday == tuesday, "the recap is for \(String(describing: offers().yesterday))",
                   &problems)
            f.store.dismissYesterdayNote(tuesday)
            expect(offers().yesterday == nil, "the recap came back after Done", &problems)

            f.engine.start(workType: .deepWork, intent: "Review")
            f.clock.advance(30 * 60)
            expect(f.engine.stop(), "the session did not stop", &problems)
            let wednesday = f.store.notePlace(forDayContaining: f.clock.value)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.clock.value)!
            expect(offers().yesterday == wednesday, "the next day's recap is \(String(describing: offers().yesterday))",
                   &problems)

            let lunch = f.calendar.date(bySettingHour: 8, minute: 0, second: 0, of: f.clock.value)!
            let rest = SessionRecord(name: "Lunch", workType: .breakTime, start: lunch,
                                     end: lunch.addingTimeInterval(30 * 60), workSeconds: 1_800)
            expect(f.engine.archive.append(rest) == nil, "the break was not saved", &problems)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.clock.value)!
            expect(offers().yesterday == nil, "a break-only day offered a recap", &problems)
        }
    }

    /// Agent time on yesterday changes goal credit when the rule changes, so
    /// the held offer must move with it.
    private static func recapFollowsAgentGoalRule() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let start = moment(f, back: 1, 16)
            let agent = SessionRecord(name: "Night agent", workType: .deepWork, start: start,
                                      end: start.addingTimeInterval(3_600), workSeconds: 3_600,
                                      agentSpans: [AgentSpan(start: start, end: start.addingTimeInterval(3_600),
                                                             since: start)])
            expect(f.engine.archive.append(agent) == nil, "the agent session was not saved", &problems)
            f.engine.store.dailyGoal = 5_400
            f.engine.store.agentQuietPolicy = .trackSeparately
            func cause() -> TodayNoteOffers.Cause {
                MainActor.assumeIsolated { TodayNoteOffers.cause(store: f.store, usable: false) }
            }
            func offers() -> TodayNoteOffers {
                MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
            }
            let separate = cause()
            let separateLine = offers().yesterdayFigures
            let separateCredit = f.store.storyDayProjection(on: f.store.notePlace(forDayContaining: start).start,
                                                            calendar: f.calendar).goalCredit
            f.engine.store.agentQuietPolicy = .countAsWork
            expect(cause() != separate, "changing Agent at work left the offer cause as it was", &problems)
            let countedLine = offers().yesterdayFigures
            let countedCredit = f.store.storyDayProjection(on: f.store.notePlace(forDayContaining: start).start,
                                                           calendar: f.calendar).goalCredit
            expect(countedCredit != separateCredit,
                   "the fixture's goal credit did not move with the rule: \(separateCredit) then \(countedCredit)",
                   &problems)
            expect(separateLine.contains("towards 1h 30m goal"),
                   "with agent time left out, yesterday's line is “\(separateLine)”", &problems)
            expect(countedLine.contains("goal met"),
                   "with agent time counted, yesterday's line is “\(countedLine)”", &problems)
            expect(countedLine != separateLine,
                   "yesterday's figures stayed “\(countedLine)” after the rule changed", &problems)
            expect(offers().yesterdayFacts == nil, "unusable notes still built prose facts", &problems)
            let prose = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: true) }
            expect(prose.yesterdayFacts == nil,
                   "countAsWork still offered Yesterday prose from hands-on wording", &problems)
        }
    }

    /// Idle cutoff after midnight rewrites yesterday's usage. Today's own
    /// tail must not rebuild the recap.
    private static func recapFollowsYesterdayUsage() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            guard let usage = f.store.usage else { problems.append("the fixture has no app use"); return }
            func cause() -> TodayNoteOffers.Cause {
                MainActor.assumeIsolated { TodayNoteOffers.cause(store: f.store, usable: false) }
            }
            func offers() -> TodayNoteOffers {
                MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
            }
            let before = cause()
            let recorded = AppUsageSession(bundleID: "com.example.editor", appName: "Editor",
                                           start: moment(f, back: 1, 16), end: moment(f, back: 1, 16, 30))
            expect(usage.record(recorded), "yesterday's extra app use was not saved", &problems)
            expect(cause() != before, "a write to yesterday left the offer cause as it was", &problems)
            let withEditor = offers().yesterdayRecap?.apps.map(\.name) ?? []
            expect(withEditor.contains("Editor"), "the recap apps are \(withEditor)", &problems)

            var shortened = recorded
            shortened.end = moment(f, back: 1, 16, 10)
            expect(usage.checkpoint(shortened), "the idle correction was not saved", &problems)
            let corrected = offers()
            let editor = corrected.yesterdayRecap?.apps.first { $0.name == "Editor" }?.worked
            expect(editor == 600, "the recap kept Editor at \(String(describing: editor)) after the cutoff", &problems)

            let afterYesterday = cause()
            let todayUse = AppUsageSession(bundleID: "com.example.editor", appName: "Editor",
                                           start: moment(f, back: 0, 9), end: moment(f, back: 0, 9, 20))
            expect(usage.record(todayUse), "today's app use was not saved", &problems)
            expect(cause() == afterYesterday, "today's app use rebuilt yesterday's offer", &problems)
        }
    }

    /// A running session that crossed midnight is still unarchived, so its
    /// rename does not move the archive revision.
    private static func recapFollowsOvernightRename() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.clock.value = moment(f, back: 0, 23, 30)
            expect(f.engine.start(workType: .deepWork, intent: "Night shift"), "the overnight session did not start",
                   &problems)
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.calendar.startOfDay(for: f.clock.value))!
            f.clock.advance(30 * 60)
            func cause() -> TodayNoteOffers.Cause {
                MainActor.assumeIsolated { TodayNoteOffers.cause(store: f.store, usable: false) }
            }
            let before = cause()
            let archive = f.store.noteEvidence.sessions
            guard let live = f.store.storyDayProjection(on: before.today.span.start, calendar: f.calendar)
                    .sessions.compactMap({ entry -> DaySession? in
                        if case .session(let session) = entry, session.isRunning { return session }
                        return nil
                    }).first else {
                problems.append("the overnight session is missing from today")
                return
            }
            expect(f.store.renameSession(live, to: "Dawn shift"), "the overnight rename was refused", &problems)
            expect(f.store.noteEvidence.sessions == archive,
                   "the overnight rename moved the archive revision, so this proves nothing", &problems)
            expect(cause() != before, "the overnight rename left the offer cause as it was", &problems)
            let names = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: false) }
                .yesterdayRecap?.sessions.map(\.name) ?? []
            expect(names.contains("Dawn shift"), "yesterday's recap still says \(names)", &problems)
        }
    }

    /// The offer's figures, recap and facts come from one yesterday reading.
    private static func offerReusesOneProjection() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let offer = f.store.yesterdayOffer(includeFacts: true)
            expect(offer != nil, "yesterday had no offer", &problems)
            guard let offer else { return }
            expect(offer.figures == f.store.noteFiguresLine(for: offer.place),
                   "the offer figures “\(offer.figures)” differ from the day's line", &problems)
            expect(offer.recap == f.store.noteRecap(for: offer.place),
                   "the offer recap differs from the day's recap", &problems)
            expect(offer.facts == f.store.noteFacts(for: offer.place),
                   "the offer facts differ from the day's facts", &problems)
            let held = MainActor.assumeIsolated { TodayNoteOffers(store: f.store, usable: true) }
            expect(held.yesterdayFacts == offer.facts, "Today's offer dropped the precomputed facts", &problems)
            expect(held.yesterdayEvidence == offer.evidence, "Today's offer dropped the evidence held with those facts",
                   &problems)
        }
    }

    /// Prepared facts must move with the offer. Reusing the previous facts
    /// after a rename would leave the old paragraph beside the new figures.
    private static func proseFollowsRenamedFacts() -> [String] {
        ReviewNoteWriterChecks.withWriter { f, writer, model, problems in
            writer.responder = model.answer(ReviewNoteWriterChecks.plain)
            var offers = TodayNoteOffers(store: f.store, usable: true)
            guard let place = offers.yesterday, let first = offers.yesterdayFacts else {
                problems.append("yesterday had no prose facts")
                return
            }
            writer.request(place, requested: false, facts: first)
            expect(ReviewNoteWriterChecks.settle(writer, place), "the first note never settled", &problems)
            guard let parser = ReviewNoteWriterChecks.session(on: place, f) else {
                problems.append("yesterday has no session to rename")
                return
            }
            expect(f.store.renameSession(parser, to: "Lexer"), "the rename was refused", &problems)
            writer.request(place, requested: false, facts: first)
            expect(model.calls == 1, "reusing the old facts wrote the note again after \(model.calls) calls", &problems)

            offers = TodayNoteOffers(store: f.store, usable: true)
            expect(offers.yesterdayFacts != first, "the rebuilt offer kept the pre-rename facts", &problems)
            expect(offers.yesterdayFacts?.text.contains("Lexer") == true,
                   "the rebuilt facts say \(offers.yesterdayFacts?.text ?? "none")", &problems)
            writer.request(place, requested: false, facts: offers.yesterdayFacts)
            expect(ReviewNoteWriterChecks.settle(writer, place) && model.calls == 2
                   && model.facts.last == offers.yesterdayFacts,
                   "the writer was not given the renamed facts after \(model.calls) calls", &problems)
        }
    }

    /// An app left in front across midnight grows today's tail, not
    /// yesterday's clipped total. Idle rollback then shortens yesterday.
    private static func yesterdayStampIgnoresAdvancingOverlay() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            guard let tracker = f.store.tracker else { problems.append("the fixture has no tracker"); return }
            f.clock.value = moment(f, back: 0, 23, 50)
            tracker.appActivated(bundleID: "com.example.editor", name: "Editor")
            f.clock.value = f.calendar.date(byAdding: .day, value: 1, to: f.calendar.startOfDay(for: f.clock.value))!
            f.clock.advance(10 * 60)
            let afterMidnight = f.store.yesterdayUsageStamp
            f.clock.advance(5)
            expect(f.store.yesterdayUsageStamp == afterMidnight,
                   "yesterday's usage stamp moved while the overlay only grew into today", &problems)
            // 15 minutes idle at 00:10 ends the stretch at 23:55, inside yesterday.
            tracker.observeIdle(seconds: 15 * 60)
            expect(f.store.yesterdayUsageStamp != afterMidnight,
                   "idle rollback left yesterday's usage stamp as it was", &problems)
        }
    }
}
