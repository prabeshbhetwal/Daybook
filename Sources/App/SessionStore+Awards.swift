import Foundation

/// The Awards read model. It composes facts the app already holds — the day
/// index History builds, the same goal credit Today shows, and the archive's
/// own streak walks — so an award can never claim more than the record proves.
extension SessionStore {

    /// Rebuilt from the History index rather than from a separate walk, so a
    /// day that counts here counts identically in Review and Today. Cached per
    /// minute while running (and across ticks while idle) so AwardsView does
    /// not rescan multi-year history at 1 Hz.
    var awardFacts: AwardFacts {
        cachedAwards().facts
    }

    private func cachedAwards() -> (facts: AwardFacts, goalAwards: [Award]) {
        let evidence = evidenceRevision
        let dailyGoal = engine.store.dailyGoal
        let agentGoalRule = engine.store.agentGoalRule
        let streakMinimum = engine.store.streakMinimum
        let items = goalItems
        let results = engine.store.goalResultsByDay
        let appPurposeGeneration = AppPurposeCatalog.shared.generation
        let appNamesCount = historyAppNames.count
        let live = liveSessionKey
        let minute = engine.state != .idle ? Int(now().timeIntervalSinceReferenceDate / 60) : 0
        if let cached = awardsCache,
           cached.evidence == evidence,
           cached.dailyGoal == dailyGoal,
           cached.agentGoalRule == agentGoalRule,
           cached.streakMinimum == streakMinimum,
           cached.goalItems == items,
           cached.goalResults == results,
           cached.appPurposeGeneration == appPurposeGeneration,
           cached.historyAppNamesCount == appNamesCount,
           cached.minute == minute,
           cached.live == live {
            return (cached.facts, cached.goalAwards)
        }

        let calendar = Calendar.current
        let snapshot = effectiveUsageSnapshot
        let days = currentAwardDays(snapshot: snapshot, calendar: calendar)

        // Single bucketed pass over focus records & usage so per-day credit
        // never rescans the full multi-year archives or thrashes DayIndex.
        var recordsByDay: [Date: [SessionRecord]] = [:]
        var longest: (seconds: TimeInterval, day: Date)?
        for record in engine.archive.records where record.countsAsFocus {
            if record.hasPossibleWork, record.workSeconds > (longest?.seconds ?? 0) {
                longest = (record.workSeconds, calendar.startOfDay(for: record.start))
            }
            var cursor = calendar.startOfDay(for: record.start)
            var visited = 0
            while cursor < record.end && visited < HistoryStats.maximumCalendarDaysPerRecord {
                visited += 1
                recordsByDay[cursor, default: []].append(record)
                guard let next = SessionRecord.dayBounds(cursor, calendar: calendar)?.end else { break }
                cursor = next
            }
            if visited == 0 {
                recordsByDay[cursor, default: []].append(record)
            }
        }
        var usageByDay: [Date: [AppUsageSession]] = [:]
        var usageAppNames: [String: (name: String, end: Date)] = [:]
        for session in snapshot?.sessions ?? [] {
            if let existing = usageAppNames[session.bundleID] {
                if session.end >= existing.end {
                    usageAppNames[session.bundleID] = (session.appName, session.end)
                }
            } else {
                usageAppNames[session.bundleID] = (session.appName, session.end)
            }
            var cursor = calendar.startOfDay(for: session.start)
            var visited = 0
            while cursor < session.end && visited < HistoryStats.maximumCalendarDaysPerRecord {
                visited += 1
                usageByDay[cursor, default: []].append(session)
                guard let next = SessionRecord.dayBounds(cursor, calendar: calendar)?.end else { break }
                cursor = next
            }
        }

        let running = storyRunningSpan
        let runningPaused = running == nil ? nil : engine.runningPausedSpans
        let runningAgent = running == nil ? nil : engine.runningAgentSpans
        func credit(on key: Date) -> TimeInterval {
            guard usage != nil else { return 0 }
            return FocusedActiveTime.seconds(
                on: key,
                records: recordsByDay[key] ?? [],
                usage: usageByDay[key] ?? [],
                running: running,
                runningWork: running == nil ? nil : storyRunningFocusSeconds(on: key),
                runningPaused: runningPaused,
                runningAgent: runningAgent,
                agent: agentGoalRule,
                calendar: calendar)
        }

        var creditByDay: [Date: TimeInterval] = [:]
        creditByDay.reserveCapacity(days.count)
        var totalFocused: TimeInterval = 0
        for day in days {
            let key = calendar.startOfDay(for: day.date)
            creditByDay[key] = credit(on: key)
            totalFocused += day.focused
        }

        let facts = AwardFacts(
            goal: dailyGoal,
            goalCreditByDay: creditByDay,
            longestStretch: longest,
            activeDays: days.filter { $0.tracked > 0 }.count,
            totalFocused: totalFocused,
            currentStreak: streak,
            bestStreak: streakBest)

        let goalMinutes = (DurationText.wholeSeconds(dailyGoal) ?? 0) / 60
        let resolvedUsageNames = usageAppNames.mapValues(\.name)
        let focusDays = self.focusDays(calendar: calendar)
        let computedGoalAwards = computeGoalAwards(
            results: results,
            items: items,
            dailyGoalMet: (usage != nil && dailyGoal > 0) ? { day in
                let key = calendar.startOfDay(for: day)
                let seconds = creditByDay[key] ?? credit(on: key)
                return ((DurationText.wholeSeconds(seconds) ?? 0) / 60) >= goalMinutes
            } : nil,
            isDayOff: { GoalDayResults.isDayOff($0, focusDays: focusDays, calendar: calendar) },
            appNames: resolvedUsageNames,
            calendar: calendar)

        awardsCache = (evidence, dailyGoal, agentGoalRule, streakMinimum, items, results,
                       appPurposeGeneration, appNamesCount,
                       minute, live, facts, computedGoalAwards)
        return (facts, computedGoalAwards)
    }

    private func currentAwardDays(snapshot: AppUsageSnapshot?, calendar: Calendar) -> [HistoryDay] {
        let revision = evidenceRevision
        let upToDate = !reviewRefreshPending && !reviewLiveTailRefreshPending
            && reviewEvidenceRevision == revision && engine.state == .idle
        if upToDate { return historyDays }
        let rebuilt = HistoryStats.build(sessionRecords: engine.archive.records,
                                         usage: snapshot?.sessions ?? [],
                                         calendar: calendar)
        let first = HistoryStats.firstDay(calendar: calendar)
        return storyHistoryDaysIncludingRunning(rebuilt.days).filter { $0.date >= first }
    }

    var awards: [Award] {
        let cached = cachedAwards()
        return Awards.all(from: cached.facts) + cached.goalAwards
    }

    /// The recent run of days behind the streak figure, oldest first. Each day
    /// says whether it cleared the streak minimum, including any live running
    /// focus clipped to that day, so the row of marks always agrees with `streak`.
    func streakDays(limit: Int = 14) -> [(day: Date, met: Bool)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        return (0..<max(1, limit)).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else {
                return nil
            }
            let focused = engine.archive.workSeconds(on: day) + storyRunningFocusSeconds(on: day)
            return (day, focused >= engine.store.streakMinimum)
        }
    }
}
