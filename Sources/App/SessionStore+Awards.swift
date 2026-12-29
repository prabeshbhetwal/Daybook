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
    let longest: SessionRecord?
}

struct AwardObservation: Equatable {
    let minute: Int
    let archive: Int
    let goal: TimeInterval
    let rule: AgentGoalRule
    let workTypes: UInt64
    let results: [String: [DailyGoalResult]]
    let enabled: Bool
    let calendar: Calendar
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

    private func cachedAwards(includingRunning: Bool = true) -> (facts: AwardFacts, goalAwards: [Award]) {
        let reference = now()
        let calendar = Calendar.current
        let evidence = evidenceRevision.withoutBeats
        let dailyGoal = engine.store.dailyGoal
        let agentGoalRule = engine.store.agentGoalRule
        let streakMinimum = engine.store.streakMinimum
        let items = goalItems
        let results = engine.store.goalResultsByDay
        let appPurposeGeneration = AppPurposeCatalog.shared.generation
        let appNamesCount = historyAppNames.count
        let live = liveSessionKey
        let clockKey = engine.state != .idle && includingRunning ? reference : calendar.startOfDay(for: reference)
        let minute = Int(clockKey.timeIntervalSinceReferenceDate / 60)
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
           cached.calendar == calendar,
           cached.includingRunning == includingRunning,
           cached.live == live {
            return (cached.facts, cached.goalAwards)
        }

        let snapshot = effectiveUsageSnapshot
        // Everything still moving is in the days from here on: today, and the
        // days the running session or the open app stretch began on.
        let running = includingRunning ? storyRunningSpan : nil
        let openStarts = [reference, running?.start].compactMap { $0 }
            + (tracker?.usageOverlaySessions() ?? []).map(\.start)
        let cut = calendar.startOfDay(for: openStarts.min() ?? reference)
        let past = awardPast(before: cut, snapshot: snapshot, rule: agentGoalRule, calendar: calendar)
        let open = DateInterval(start: cut, end: .distantFuture)
        let recent = awardDays(records: engine.archive.records.filter { $0.end >= cut },
                               usage: snapshot?.restricted(to: open).sessions ?? [],
                               rule: agentGoalRule, calendar: calendar,
                               includingRunning: includingRunning) { $0 >= cut }

        let days = (past.days.days + recent.days).sorted { $0.date < $1.date }
        let creditByDay = past.days.creditByDay.merging(recent.creditByDay) { _, newer in newer }
        let usageAppNames = past.days.appNames.merging(recent.appNames) { $1.end >= $0.end ? $1 : $0 }
        let totalFocused = days.reduce(0) { $0 + $1.focused }

        let week = calendar.forPeriods.dateInterval(of: .weekOfYear, for: reference)
        let facts = AwardFacts(
            goal: dailyGoal,
            goalCreditByDay: creditByDay,
            longestStretch: past.longest.map { ($0.workSeconds, calendar.startOfDay(for: $0.start)) },
            activeDays: days.filter { $0.tracked > 0 }.count,
            totalFocused: totalFocused,
            currentStreak: streak,
            bestStreak: streakBest,
            days: days,
            focusedThisWeek: days.filter { week?.contains($0.date) == true }.reduce(0) { $0 + $1.focused })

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
                       minute, live, includingRunning, calendar, facts, computedGoalAwards)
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
        var longest: SessionRecord?
        for record in engine.archive.records
        where record.countsAsFocus && record.hasPossibleWork && record.workSeconds > (longest?.workSeconds ?? 0) {
            longest = record
        }
        let past = AwardPast(key: key,
                             days: awardDays(records: engine.archive.records.filter { $0.start < cut },
                                             usage: (snapshot?.sessions ?? []).filter { $0.start < cut },
                                             rule: rule, calendar: calendar) { $0 < cut },
                             longest: longest)
        awardPastCache = past
        return past
    }

    /// The days `isIncluded` keeps, each with its goal credit, from the records
    /// and app use that reach them.
    private func awardDays(records: [SessionRecord], usage sessions: [AppUsageSession], rule: AgentGoalRule,
                           calendar: Calendar, includingRunning: Bool = false,
                           where isIncluded: (Date) -> Bool) -> AwardDays {
        let first = HistoryStats.firstDay(calendar: calendar)
        let built = HistoryStats.build(sessionRecords: records, usage: sessions, calendar: calendar).days
        let days = (includingRunning ? storyHistoryDaysIncludingRunning(built) : built)
            .filter { $0.date >= first && isIncluded($0.date) }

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

        let running = includingRunning ? storyRunningSpan : nil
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
        let current = Awards.all(from: cached.facts) + cached.goalAwards
        let saved = earnedAwardArchive.entries
        let seen = Set(current.map(\.id))
        let medals = current.map { saved[$0.id]?.award ?? withAwardStory($0, days: cached.facts.days) }
            + saved.keys.filter { !seen.contains($0) }.sorted().compactMap { saved[$0]?.award }
        return medals.map(resolveAwardStory)
    }

    /// Evaluate from saved sessions even on launch with a restored running
    /// session. Live totals can fill the path, but only saved work earns a medal.
    func observeEarnedAwards(force: Bool = false, backfill: Bool = false, newlyClosedGoalDay: Date? = nil) {
        let moment = now()
        let calendar = Calendar.current
        let enabled = engine.store.rewardsEnabled
        if !force && engine.state != .idle {
            if !enabled { earnedAwardArchive.silencePending() }
            return
        }
        let observation = AwardObservation(minute: Int(moment.timeIntervalSinceReferenceDate / 60),
            archive: engine.archive.revision, goal: engine.store.dailyGoal, rule: engine.store.agentGoalRule,
            workTypes: WorkTypeCatalog.shared.generation, results: engine.store.goalResultsByDay,
            enabled: enabled, calendar: calendar)
        guard force || observation != awardObservation else { return }
        awardObservation = observation
        let cached = cachedAwards(includingRunning: engine.state == .idle)
        let candidates = Awards.all(from: cached.facts) + cached.goalAwards
        let existing = earnedAwardArchive.entries
        let discovered = candidates.filter { $0.id != "longest-stretch" && $0.isEarned && existing[$0.id] == nil }
            .filter { usage?.isHistoryIncomplete != true || Awards.isFocusTier($0.id) }
            .map { withAwardStory($0, days: cached.facts.days) }
        guard !engine.archive.isHistoryIncomplete else { return }
        let today = calendar.startOfDay(for: moment)
        // A just-saved session may have crossed midnight. Its award can
        // have been earned on that session's first day, before Stop.
        let recentWork = engine.archive.records.last.flatMap { record in
            record.countsAsFocus && calendar.isDate(record.end, inSameDayAs: moment)
                ? calendar.startOfDay(for: record.start) : nil
        }
        earnedAwardArchive.record(discovered, eligibleSince: min(today, recentWork ?? today),
                                  celebrationsEnabled: enabled, backfill: backfill, newlyClosedGoalDay: newlyClosedGoalDay)
        if existing.count != earnedAwardArchive.entries.count { objectWillChange.send() }
    }

    func nextAwardCelebration() -> Award? { earnedAwardArchive.pending.first.map(resolveAwardStory) }

    func settleAwardCelebration(_ award: Award) -> Bool {
        earnedAwardArchive.settleCelebration(for: award)
    }

    private func withAwardStory(_ award: Award, days: [HistoryDay]) -> Award {
        guard var earning = award.earning else { return award }
        let calendar = Calendar.current
        earning.timeZoneID = calendar.timeZone.identifier
        let sessions = engine.archive.records(on: earning.day).filter(\.countsAsFocus).sorted {
            ($0.end, $0.start, $0.id.uuidString) < ($1.end, $1.start, $1.id.uuidString)
        }
        let record: SessionRecord?
        if award.id == "longest-stretch" {
            record = awardPastCache?.longest
        } else if let tier = Awards.tierHours.first(where: { Awards.tierID($0) == award.id }) {
            var remaining = Double(tier) * 3_600 - days.prefix { $0.date < earning.day }.reduce(0) { $0 + $1.focused }
            record = sessions.first {
                remaining -= $0.workSeconds(on: earning.day, calendar: calendar)
                return remaining <= 0
            }
        } else {
            // Day-based awards can be earned from app use or together across
            // sessions. This is a session from that day, without assigning it the whole award.
            record = sessions.last
        }
        if let record {
            earning.session = AwardEarning.Session(recordID: record.id, start: record.start, end: record.end,
                seconds: award.id == "longest-stretch" ? record.workSeconds : record.workSeconds(on: earning.day, calendar: calendar))
        }
        var result = award
        result.earning = earning
        return result
    }

    /// The award keeps the original evidence reference. When a split or merge
    /// changes its span we withhold the story until an Undo restores that exact
    /// record. A rename keeps the span and supplies its new name immediately.
    func resolveAwardStory(_ award: Award) -> Award {
        guard let earning = award.earning, let session = earning.session else { return award }
        // The named day comes from the zone where the medal was earned.
        // Resolve the original record by identity even if that day has moved.
        let record = engine.archive.records.first { $0.id == session.recordID }
        var result = award
        guard let record, record.start == session.start, record.end == session.end, record.countsAsFocus else {
            result.earning?.session = nil
            return result
        }
        let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.earning?.session?.name = name.isEmpty ? "Focus session" : name
        return result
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
