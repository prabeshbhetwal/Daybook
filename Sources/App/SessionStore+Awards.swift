import Foundation

/// A run of days as the awards read them.
struct AwardDays {
    let days: [HistoryDay]
    let creditByDay: [Date: TimeInterval]
    /// Each app's newest name.
    let appNames: [String: (name: String, end: Date)]
}

/// The finished days, which no new session or app use changes.
struct AwardPast {
    struct Key: Equatable {
        let cut: Date
        let archive: Int
        let usageID: ObjectIdentifier?
        let usage: Int
        let catalogue: UInt64
        let rule: AgentGoalRule
        let timeZone: TimeZone
    }
    let key: Key
    let days: AwardDays
    let longest: (seconds: TimeInterval, day: Date)?
}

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
        let evidence = evidenceRevision.withoutBeats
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
        // Everything still moving is in the days from here on: today, and the
        // days the running session or the open app stretch began on.
        let running = storyRunningSpan
        let openStarts = [now(), running?.start].compactMap { $0 }
            + (tracker?.usageOverlaySessions() ?? []).map(\.start)
        let cut = calendar.startOfDay(for: openStarts.min() ?? now())
        let past = awardPast(before: cut, snapshot: snapshot, rule: agentGoalRule, calendar: calendar)
        let open = DateInterval(start: cut, end: .distantFuture)
        let recent = awardDays(records: engine.archive.records.filter { $0.end >= cut },
                               usage: snapshot?.restricted(to: open).sessions ?? [],
                               rule: agentGoalRule, calendar: calendar) { $0 >= cut }

        let days = past.days.days + recent.days
        let creditByDay = past.days.creditByDay.merging(recent.creditByDay) { _, newer in newer }
        let usageAppNames = past.days.appNames.merging(recent.appNames) { $1.end >= $0.end ? $1 : $0 }
        let totalFocused = days.reduce(0) { $0 + $1.focused }

        let facts = AwardFacts(
            goal: dailyGoal,
            goalCreditByDay: creditByDay,
            longestStretch: past.longest,
            activeDays: days.filter { $0.tracked > 0 }.count,
            totalFocused: totalFocused,
            currentStreak: streak,
            bestStreak: streakBest)

        let goalMinutes = (DurationText.wholeSeconds(dailyGoal) ?? 0) / 60
        let resolvedUsageNames = usageAppNames.mapValues(\.name)
        let focusDays = GoalDayResults.focusDays(engine.archive.records, calendar: calendar)
        let computedGoalAwards = computeGoalAwards(
            results: results,
            items: items,
            dailyGoalMet: (usage != nil && dailyGoal > 0) ? { day in
                let key = calendar.startOfDay(for: day)
                let seconds = creditByDay[key] ?? 0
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

    /// What the awards count of the finished days, and the longest session on
    /// record. Held until a session changes or app use reaches back into those
    /// days, so new use today works out today alone.
    private func awardPast(before cut: Date, snapshot: AppUsageSnapshot?, rule: AgentGoalRule,
                           calendar: Calendar) -> AwardPast {
        let key = AwardPast.Key(cut: cut, archive: engine.archive.revision,
                                usageID: usage.map { ObjectIdentifier($0) },
                                usage: usage?.revision(reaching: cut) ?? -1,
                                catalogue: WorkTypeCatalog.shared.generation, rule: rule,
                                timeZone: calendar.timeZone)
        if let held = awardPastCache, held.key == key { return held }
        awardPastComputeCount &+= 1
        var longest: (seconds: TimeInterval, start: Date)?
        for record in engine.archive.records
        where record.countsAsFocus && record.hasPossibleWork && record.workSeconds > (longest?.seconds ?? 0) {
            longest = (record.workSeconds, record.start)
        }
        let past = AwardPast(key: key,
                             days: awardDays(records: engine.archive.records.filter { $0.start < cut },
                                             usage: (snapshot?.sessions ?? []).filter { $0.start < cut },
                                             rule: rule, calendar: calendar) { $0 < cut },
                             longest: longest.map { (seconds: $0.seconds, day: calendar.startOfDay(for: $0.start)) })
        awardPastCache = past
        return past
    }

    /// The days `isIncluded` keeps, each with its goal credit, from the records
    /// and app use that reach them.
    private func awardDays(records: [SessionRecord], usage sessions: [AppUsageSession], rule: AgentGoalRule,
                           calendar: Calendar, where isIncluded: (Date) -> Bool) -> AwardDays {
        let first = HistoryStats.firstDay(calendar: calendar)
        let built = HistoryStats.build(sessionRecords: records, usage: sessions, calendar: calendar).days
        let days = storyHistoryDaysIncludingRunning(built).filter { $0.date >= first && isIncluded($0.date) }

        // One pass over the focus records and the app use, so a day's credit
        // reads its own and never the whole history.
        var bounds = DayBoundsMemo(calendar: calendar)
        func eachDay(from start: Date, to end: Date, _ body: (Date) -> Void) {
            guard var day = bounds.day(holding: start) else { return }
            for _ in 0..<HistoryStats.maximumCalendarDaysPerRecord {
                body(day.start)
                guard day.end < end, let next = bounds.day(holding: day.end) else { return }
                day = next
            }
        }
        var recordsByDay: [Date: [SessionRecord]] = [:]
        for record in records where record.countsAsFocus {
            eachDay(from: record.start, to: record.end) { recordsByDay[$0, default: []].append(record) }
        }
        var usageByDay: [Date: [AppUsageSession]] = [:]
        var appNames: [String: (name: String, end: Date)] = [:]
        for session in sessions {
            if (appNames[session.bundleID]?.end ?? .distantPast) <= session.end {
                appNames[session.bundleID] = (session.appName, session.end)
            }
            eachDay(from: session.start, to: session.end) { usageByDay[$0, default: []].append(session) }
        }

        let running = storyRunningSpan
        let runningPaused = running == nil ? nil : engine.runningPausedSpans
        let runningAgent = running == nil ? nil : engine.runningAgentSpans
        var creditByDay: [Date: TimeInterval] = [:]
        creditByDay.reserveCapacity(days.count)
        for day in days {
            let key = calendar.startOfDay(for: day.date)
            creditByDay[key] = usage == nil ? 0 : FocusedActiveTime.seconds(
                on: key,
                records: recordsByDay[key] ?? [],
                usage: usageByDay[key] ?? [],
                running: running,
                runningWork: running == nil ? nil : storyRunningFocusSeconds(on: key),
                runningPaused: runningPaused,
                runningAgent: runningAgent,
                agent: rule,
                calendar: calendar)
        }
        return AwardDays(days: days, creditByDay: creditByDay, appNames: appNames)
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
