import Foundation

/// One category goal against a day's credit. The Story rail's goal rows and
/// the menu-bar panel's goals card both read these, so they never disagree.
struct CategoryGoalStatus: Equatable, Identifiable {
    let type: WorkType
    let goal: TimeInterval
    let achieved: TimeInterval
    var id: WorkType { type }
    var isMet: Bool { achieved >= goal }
    /// Capped at 1: a bar, not a percentage.
    var share: Double { goal > 0 ? min(1, achieved / goal) : 0 }
}

/// One unified goal row shared by the menu-bar panel (`PopoverGoalsCard`) and
/// Story rail calculations so both surfaces report identical targets and limits.
struct UnifiedGoalRow: Equatable, Identifiable {
    enum Kind: Equatable {
        case categoryTarget(WorkType)
        case activityTarget(AppPurpose)
        case appLimit(bundleID: String)
        case activityLimit(purpose: AppPurpose, unjudged: Bool)
    }

    let id: String
    let name: String
    let symbolName: String?
    let hue: WorkTypeHue?
    let goal: TimeInterval
    let achieved: TimeInterval
    let kind: Kind

    var isTarget: Bool {
        switch kind {
        case .categoryTarget, .activityTarget: return true
        case .appLimit, .activityLimit: return false
        }
    }

    var isMet: Bool {
        if isTarget { return achieved >= goal }
        return !DailyGoalList.limitStatus(used: achieved, limit: goal).isOver
    }

    /// Capped at 1: a bar, not a percentage.
    var share: Double { goal > 0 ? min(1, achieved / goal) : 0 }
}

extension SessionStore {
    /// The goal list as stored, for the card and the settings. Eight at most,
    /// so reading it each redraw is a few microseconds.
    var goalItems: [DailyGoalItem] { engine.store.dailyGoalItems }

    /// Category goals, each against the day's unified focus credit (explicit
    /// sessions unioned with matching apps inside any focus session, capped at
    /// the ring). Empty when no category has a goal.
    func categoryGoals(on day: Date) -> [CategoryGoalStatus] {
        if let past = pastGoals(on: day) {
            // A category retired since still names what its day came to.
            return WorkTypeCatalog.shared.allDefinitions.map(\.workType).compactMap { type in
                let target = DailyGoalTarget.category(type.rawValue)
                if let result = past.results.first(where: { $0.target == target && $0.kind == .target }) {
                    guard result.paused != true else { return nil }
                    return CategoryGoalStatus(type: type, goal: result.amount, achieved: result.counted)
                }
                guard let goal = past.waiting.first(where: { $0.target == target }),
                      type.countsAsFocus(on: day) else { return nil }
                return CategoryGoalStatus(type: type, goal: goal.seconds,
                                          achieved: storyRailDay(on: day).creditByCategory[type.rawValue] ?? 0)
            }
        }
        var cachedCredit: [String: TimeInterval]?
        return WorkType.startable.compactMap { type in
            guard let goal = type.dailyGoal, goal > 0 else { return nil }
            let credit = cachedCredit ?? {
                let value = storyRailDay(on: day).creditByCategory
                cachedCredit = value
                return value
            }()
            return CategoryGoalStatus(type: type, goal: goal, achieved: credit[type.rawValue] ?? 0)
        }
    }

    /// The goals a past day is shown with: what was recorded for them, or, until the day is judged, the goals
    /// that stood on it. Never today's, which may have been added since. Nil for today and later.
    func pastGoals(on day: Date) -> (results: [DailyGoalResult], waiting: [DailyGoalItem])? {
        let calendar = Calendar.current
        guard calendar.startOfDay(for: day) < calendar.startOfDay(for: now()) else { return nil }
        let key = DailyGoalList.dayKey(day, calendar: calendar)
        if let results = engine.store.goalResultsByDay[key] { return (results, []) }
        return ([], DailyGoalList.active(engine.store.goalSnapshotsByDay[key] ?? []))
    }

    /// Reached targets count toward the menu-bar checkmark. Limits are ceilings
    /// for the day, so being below one cannot earn a checkmark.
    func unifiedGoalTargets(on day: Date) -> [UnifiedGoalRow] {
        let cats = categoryGoals(on: day)
        let coveredPurposes = Set(cats.compactMap { AppPurpose.matching(workType: $0.type) })
        var rows: [UnifiedGoalRow] = cats.map { item in
            UnifiedGoalRow(id: "cat-\(item.type.rawValue)",
                           name: item.type.displayName,
                           symbolName: item.type.symbolName,
                           hue: item.type.hue,
                           goal: item.goal,
                           achieved: item.achieved,
                           kind: .categoryTarget(item.type))
        }
        for target in activityTargets(on: day) where !coveredPurposes.contains(target.purpose) {
            rows.append(UnifiedGoalRow(id: "act-\(target.id.uuidString)",
                                       name: target.purpose.displayName,
                                       symbolName: target.purpose.symbolName,
                                       hue: target.purpose.hue,
                                       goal: target.goal,
                                       achieved: target.achieved,
                                       kind: .activityTarget(target.purpose)))
        }
        return rows
    }

    /// The targets and limits shown in the popover and Story rail, in order.
    func unifiedGoalRows(on day: Date) -> [UnifiedGoalRow] {
        var rows = unifiedGoalTargets(on: day)
        if Calendar.current.isDate(day, inSameDayAs: now()) {
            let reading = storyRailDay(on: day)
            for limit in appLimits(ranked: reading.apps) {
                rows.append(UnifiedGoalRow(id: "app-\(limit.bundleID)",
                                           name: limit.name,
                                           symbolName: nil,
                                           hue: nil,
                                           goal: limit.limit,
                                           achieved: limit.used,
                                           kind: .appLimit(bundleID: limit.bundleID)))
            }
            for limit in activityLimits(ranked: reading.apps, on: day) {
                rows.append(UnifiedGoalRow(id: "lim-\(limit.id.uuidString)",
                                           name: limit.purpose.displayName,
                                           symbolName: limit.purpose.symbolName,
                                           hue: nil,
                                           goal: limit.limit,
                                           achieved: limit.used,
                                           kind: .activityLimit(purpose: limit.purpose, unjudged: limit.unjudged)))
            }
        }
        return rows
    }

    /// How recorded beats classified ambiguous browsers on `day`, so activity
    /// limits read real active vs passive browser use instead of marking active
    /// browser hours as unread. Cached per day, beat archive revision, overrides,
    /// and app-category catalogue generation so repeated StoryRail / PopoverGoalsCard
    /// redraws never re-parse thousands of beats.
    func browserBeatClassification(on day: Date) -> BrowserBeatClassification {
        let calendar = Calendar.current
        guard activityEvidence.enabled,
              let bounds = calendar.dateInterval(of: .day, for: day) else { return .empty }
        let key = BrowserBeatCacheKey(
            day: calendar.startOfDay(for: day),
            timeZoneID: calendar.timeZone.identifier,
            beatsRevision: activityEvidence.archive.revision,
            overridesDigest: SessionActivityShape.digest(engine.store.purposeOverrides),
            appPurposeGeneration: AppPurposeCatalog.shared.generation)
        if let cached = activityEvidence.browserBeatCache[key] { return cached }
        let beats = activityEvidence.archive.beats(in: bounds)
        let result: BrowserBeatClassification = beats.isEmpty
            ? .empty
            : BrowserBeatClassification.from(beats: beats, overrides: engine.store.purposeOverrides)
        activityEvidence.browserBeatCache[key] = result
        activityEvidence.browserBeatCacheOrder.removeAll { $0 == key }
        activityEvidence.browserBeatCacheOrder.append(key)
        while activityEvidence.browserBeatCacheOrder.count > 16 {
            activityEvidence.browserBeatCache.removeValue(forKey: activityEvidence.browserBeatCacheOrder.removeFirst())
        }
        return result
    }

    /// What limits count on `day`: `apps`' recorded use, plus what was watched with nobody at the keyboard.
    private func limitUse(_ apps: [AppRank], on day: Date) -> [(bundleID: String, total: TimeInterval)] {
        let recorded = apps.map { (bundleID: $0.bundleID, total: $0.total) }
        let watched = browserBeatClassification(on: day).watched
        guard !watched.isEmpty, let bounds = SessionRecord.dayBounds(day, calendar: Calendar.current) else { return recorded }
        let used = effectiveUsageSnapshot?.restricted(to: day).sessions ?? usage?.sessions ?? []
        return DailyGoalList.adding(watched: watched, to: recorded,
                                    recorded: used.filter { $0.end > $0.start }
                                        .map { DateInterval(start: $0.start, end: $0.end) },
                                    in: DateInterval(start: bounds.start, end: bounds.end))
    }

    /// The app limits that count today, with the day's use of each, in the
    /// person's order. Use is all the time the app was in front or being
    /// watched, in a session or out of one: leisure is never focus.
    func appLimits(ranked apps: [AppRank]) -> [(bundleID: String, name: String,
                                                           limit: TimeInterval, used: TimeInterval)] {
        let limits = DailyGoalList.active(goalItems).compactMap { item -> (bundleID: String, limit: TimeInterval)? in
            guard case .app(let bundleID) = item.target, item.kind == .limit else { return nil }
            return (bundleID, item.seconds)
        }
        guard !limits.isEmpty else { return [] }
        let totals = DailyGoalList.useByApp(limitUse(apps, on: now()))
        let names = namesByAppKey(apps.map { ($0.bundleID, $0.appName) })
        let history = limits.allSatisfy { names[DailyGoalList.appKey($0.bundleID)] != nil }
            ? [:] : namesByAppKey(historyAppNames.map { ($0.key, $0.value) })
        return limits.map { item -> (bundleID: String, name: String, limit: TimeInterval, used: TimeInterval) in
            let (bundleID, limit) = item
            let key = DailyGoalList.appKey(bundleID)
            let name = names[key] ?? history[key] ?? DailyGoalList.fallbackAppName(bundleID)
            return (bundleID, name, limit, totals[key] ?? 0)
        }
    }

    /// App names by the spelling a limit is matched on. An app with no name but its identifier has none here.
    private func namesByAppKey(_ apps: [(String, String)]) -> [String: String] {
        var names: [String: String] = [:]
        for (bundleID, name) in apps where !name.isEmpty && name != bundleID {
            let key = DailyGoalList.appKey(bundleID)
            if names[key] == nil { names[key] = name }
        }
        return names
    }

    /// The activity limits that count today, with the day's use of each, from
    /// the same app totals as `appLimits` plus beat-classified browser activity,
    /// judged as the closed day will be.
    func activityLimits(ranked apps: [AppRank], on day: Date? = nil) -> [(id: UUID, purpose: AppPurpose, limit: TimeInterval,
                                                     used: TimeInterval, unjudged: Bool)] {
        guard !DailyGoalList.activityLimits(goalItems).isEmpty else { return [] }
        let targetDay = day ?? selectedDay
        return DailyGoalList.activityLimitStatus(goalItems, apps: limitUse(apps, on: targetDay),
                                                 overrides: engine.store.purposeOverrides,
                                                 browserBeats: browserBeatClassification(on: targetDay))
    }

    /// Keeps today's goals in the day's snapshot (as they stood at the day's last
    /// edit), and once a day writes the results of the closed days of the last
    /// fortnight that have none, so a Mac off for a long weekend loses none. Today is not judged:
    /// the card shows it live. A day is judged by the goals that stood on it, so
    /// goals added later never reach back, and is never recomputed afterwards, except for
    /// focus a later answer about time away adds (`keepingClosedGoals`) and goals a session filed
    /// under another category moves (`rejudgingClosedGoals`). A
    /// day with no snapshot, or with nothing recorded on it, is left out rather
    /// than judged on no evidence. Called on every refresh and on the day's
    /// rollover, since an app left running across midnight refreshes neither way alone.
    func recordGoalResultsIfNewDay() {
        notifyIfTaxonomyChanged()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        let key = DailyGoalList.dayKey(today, calendar: calendar)
        let items = goalItems
        if goalSnapshotToday?.key != key {
            // Only a day we observed while it was open can earn a celebration
            // when it closes. Catch-up on launch may also close yesterday.
            let lastOpenDay = goalSnapshotToday
                .flatMap { DailyGoalList.date(forKey: $0.key, calendar: calendar) }
                .map(calendar.startOfDay(for:))
            awardClosingGoalDay = lastOpenDay.flatMap { $0 < today ? $0 : nil }
        }
        if goalSnapshotToday?.key != key || goalSnapshotToday?.items != items {
            var snapshots = engine.store.goalSnapshotsByDay
            snapshots[key] = items
            // A fortnight is more than any closing pass reaches back.
            let keep = Set((0..<14).compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
                    .map { DailyGoalList.dayKey($0, calendar: calendar) }
            })
            engine.store.goalSnapshotsByDay = snapshots.filter { keep.contains($0.key) }
            // The goal rows read the new targets directly. Keep category
            // suggestions, app rankings and recorded credit warm on an edit.
            if let previous = goalSnapshotToday, previous.items != items { objectWillChange.send() }
            goalSnapshotToday = (key, items)
        }
        // Not until the new day is five minutes old: quiet time before midnight is
        // counted until the idle cutoff rolls it back, and a closed day is never revisited.
        guard key != goalResultsDayKey, usage != nil,
              now().timeIntervalSince(today) >= Self.idleSettleSeconds else { return }
        // A closed day is judged once and frozen, so it is judged only on
        // evidence that read whole and has no unresolved set-aside copies.
        // Session history or app use that could not be read reads as no focus
        // and no app use, and every target would be frozen as missed at 0m.
        // The day stays open, and today unmarked, so the first launch that
        // reads both whole judges it.
        guard goalEvidenceReadsWhole else { return }
        let snapshots = engine.store.goalSnapshotsByDay
        var recorded = engine.store.goalResultsByDay
        var changed = false
        var deferredAny = false
        var newlyClosedAwardDay: Date?
        if engine.store.goalResultsBeforeCorrection == nil {
            let before = correctAppLimits(in: &recorded, today: today, calendar: calendar)
            engine.store.goalResultsBeforeCorrection = before
            changed = !before.isEmpty
        }
        let rewrotePastResults = changed
        for offset in 1...13 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let dayKey = DailyGoalList.dayKey(day, calendar: calendar)
            guard recorded[dayKey] == nil, let goals = snapshots[dayKey],
                  !DailyGoalList.usable(goals).isEmpty else { continue }
            // Defer closing any past day still overlapped by a live session or
            // an unanswered away decision so discarding/answering later does
            // not leave a permanently frozen wrong verdict.
            if let bounds = SessionRecord.dayBounds(day, calendar: calendar) {
                let liveTouches = engine.runningSpan.map { $0.start < bounds.end && $0.end > bounds.start } ?? false
                let pendingTouches = (engine.pendingAwayRange ?? pendingAwayRange).map {
                    $0.start < bounds.end && $0.end > bounds.start
                } ?? false
                if liveTouches || pendingTouches {
                    deferredAny = true
                    continue
                }
            }
            let reading = storyRailDay(on: day)
            let dayApps = limitUse(reading.apps, on: day)
            let appUse = DailyGoalList.useByApp(dayApps)
            let overrides = engine.store.purposeOverrides
            let browserBeats = browserBeatClassification(on: day)
            let byPurpose = goalFocusByPurpose(on: day, purposes: DailyGoalList.activityTargets(goals).map(\.purpose),
                                               credit: reading.creditByCategory)
            if let results = GoalDayResults.close(goals: goals, credit: reading.creditByCategory, appUse: appUse,
                                                  purposeUse: DailyGoalList.purposeUse(apps: dayApps, overrides: overrides, browserBeats: browserBeats),
                                                  unreadUse: DailyGoalList.unreadUse(apps: dayApps, overrides: overrides, browserBeats: browserBeats),
                                                  focusByPurpose: byPurpose, day: day) {
                recorded[dayKey] = results
                changed = true
                if day == awardClosingGoalDay { newlyClosedAwardDay = day }
            }
        }
        if !deferredAny { goalResultsDayKey = key }
        if changed {
            engine.store.goalResultsByDay = recorded
            yesterdayPerfectCache = nil
            if let newlyClosedAwardDay, !rewrotePastResults,
               engine.store.goalResultsByDay == recorded {
                observeEarnedAwards(force: true, newlyClosedGoalDay: newlyClosedAwardDay)
            }
        }
    }

    /// Whether session history and app use both read whole, with no set-aside copy unresolved.
    private var goalEvidenceReadsWhole: Bool {
        !engine.archive.isHistoryIncomplete && usage?.isDegraded != true && usage?.hasSetAsideCopies != true
    }

    /// Focus on `day` for activity targets on `purposes`: by app, or by the category standing for the activity
    /// when that holds more. `retired`: categories retired since that may have stood for it when the day closed.
    private func goalFocusByPurpose(on day: Date, purposes: [AppPurpose], retired: [WorkType] = [],
                                    credit: [String: TimeInterval]) -> [String: TimeInterval] {
        guard !purposes.isEmpty else { return [:] }
        var byPurpose = focusByPurpose(on: day)
        for purpose in purposes {
            for types in [WorkType.goalable(on: day), retired] {
                if let matched = purpose.matchingWorkType(in: types),
                   let unified = credit[matched.rawValue] {
                    byPurpose[purpose.rawValue] = max(byPurpose[purpose.rawValue] ?? 0, unified)
                }
            }
        }
        return byPurpose
    }

    /// Makes `change`, an answer about the time away in `range` or its Undo, and carries the focus it added or
    /// took back into the closed days it touches. A day closes with the question still open, so a goal the
    /// answer fills would otherwise stay missed. Only the difference moves: nothing else about the day is
    /// judged again.
    func keepingClosedGoals<Value>(over range: DateInterval?, _ change: () -> Value) -> Value {
        movingClosedGoals(on: closedGoalDays(touching: range), judgingAgain: false, change)
    }

    /// Makes `change`, which files `records` or parts of them under another category, and judges again the goals
    /// it moved on the closed days they are on, by what each day holds now. Only focus goals move: a limit counts
    /// the app whatever the session is filed as.
    func rejudgingClosedGoals<Value>(of records: [SessionRecord], _ change: () -> Value) -> Value {
        guard !records.isEmpty else { return change() }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        // Asked of each recorded day, so a session of any length reaches every closed day it is on.
        let days = engine.store.goalResultsByDay.compactMap { key, results -> (day: Date, key: String, results: [DailyGoalResult])? in
            guard let day = DailyGoalList.date(forKey: key, calendar: calendar).map(calendar.startOfDay(for:)), day < today,
                  Self.touches(day, records) else { return nil }
            return (day, key, results)
        }
        // A day whose evidence does not read whole moves by the difference alone.
        return movingClosedGoals(on: days, judgingAgain: goalEvidenceReadsWhole, change)
    }

    private func movingClosedGoals<Value>(on days: [(day: Date, key: String, results: [DailyGoalResult])],
                                          judgingAgain: Bool, _ change: () -> Value) -> Value {
        let before = days.map { goalFocus(on: $0.day, for: $0.results) }
        let value = change()
        var recorded = engine.store.goalResultsByDay
        var moved = false
        for (closed, focus) in zip(days, before) {
            guard let results = GoalDayResults.movingFocus(in: closed.results, from: focus,
                                                           to: goalFocus(on: closed.day, for: closed.results),
                                                           judgingAgain: judgingAgain)
            else { continue }
            recorded[closed.key] = results
            moved = true
        }
        if moved {
            engine.store.goalResultsByDay = recorded
            yesterdayPerfectCache = nil
        }
        return value
    }

    private static func touches(_ day: Date, _ records: [SessionRecord]) -> Bool {
        guard !records.isEmpty, let bounds = SessionRecord.dayBounds(day, calendar: Calendar.current) else { return false }
        return records.contains { $0.end > bounds.start && $0.start < bounds.end }
    }

    /// The closed days `range` touches that recorded a goal, oldest first.
    private func closedGoalDays(touching range: DateInterval?) -> [(day: Date, key: String, results: [DailyGoalResult])] {
        guard let range else { return [] }
        let calendar = Calendar.current
        let recorded = engine.store.goalResultsByDay
        var days: [(day: Date, key: String, results: [DailyGoalResult])] = []
        var day = calendar.startOfDay(for: range.start)
        while day < range.end, days.count < 14 {
            let key = DailyGoalList.dayKey(day, calendar: calendar)
            if let results = recorded[key] { days.append((day: day, key: key, results: results)) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return days
    }

    /// `storyRailDay`'s `creditByCategory` alone: a label merged across many days asks for each of them twice,
    /// and the rest of a day's rail is far more than its credit. `named` count even if retired since.
    private func categoryCredit(on day: Date, including named: [WorkType]) -> [String: TimeInterval] {
        guard let usage else { return [:] }
        return categoryCredit(on: day, usage: effectiveUsageSnapshot?.restricted(to: day).sessions ?? usage.sessions,
                              including: named)
    }

    /// What each focus target in `results` counts on `day` now.
    private func goalFocus(on day: Date, for results: [DailyGoalResult]) -> [DailyGoalTarget: TimeInterval] {
        let targets = results.filter { $0.kind == .target }.map(\.target)
        guard !targets.isEmpty else { return [:] }
        let purposes = targets.compactMap { target -> AppPurpose? in
            guard case .activity(let raw) = target else { return nil }
            return AppPurpose(rawValue: raw)
        }
        // A category retired since still holds what was filed under it, for its own goal and for an activity's.
        let retired = WorkTypeCatalog.shared.allDefinitions
            .filter(\.isRetired).map(\.workType).filter { $0.countsAsFocus(on: day) }
        let named = targets.compactMap { target -> WorkType? in
            guard case .category(let id) = target else { return nil }
            return WorkType(rawValue: id)
        }
        let credit = categoryCredit(on: day, including: named + purposes.compactMap { $0.matchingWorkType(in: retired) })
        let byPurpose = goalFocusByPurpose(on: day, purposes: purposes, retired: retired, credit: credit)
        var focus: [DailyGoalTarget: TimeInterval] = [:]
        for target in targets {
            switch target {
            case .category(let id): focus[target] = credit[id] ?? 0
            case .activity(let raw): focus[target] = byPurpose[raw] ?? 0
            default: break
            }
        }
        return focus
    }

    /// Judges again, once after the update that began matching apps in any spelling, the app limits of the last
    /// closed days that read as unused only because of it, on the app use recorded then. A day the record does
    /// not wholly cover is left alone. Returns what the changed days held before.
    private func correctAppLimits(in recorded: inout [String: [DailyGoalResult]], today: Date,
                                  calendar: Calendar) -> [String: [DailyGoalResult]] {
        guard let accurateFrom = usage?.metadata.accurateFrom else { return [:] }
        var before: [String: [DailyGoalResult]] = [:]
        for offset in 1...13 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today), accurateFrom <= day else { continue }
            let key = DailyGoalList.dayKey(day, calendar: calendar)
            guard let results = recorded[key], results.contains(where: { if case .app = $0.target { return true } else { return false } })
            else { continue }
            let use = Dictionary(storyRailDay(on: day).apps.map { ($0.bundleID, $0.total) }, uniquingKeysWith: +)
            guard let corrected = GoalDayResults.correctingAppLimits(results, appUse: use) else { continue }
            before[key] = results
            recorded[key] = corrected
        }
        return before
    }

    /// How long after midnight before a closed day is judged: past the idle cutoff
    /// that rolls usage back to the last input.
    static let idleSettleSeconds: TimeInterval = 5 * 60

    /// Whether the main daily focus goal was met on `day`, comparing printed
    /// minutes so the ring and the verdict agree. When no daily focus goal is
    /// set (or no usage archive is attached), imposes no extra requirement.
    func meetsDailyFocusGoal(on day: Date) -> Bool {
        guard usage != nil, engine.store.dailyGoal > 0 else { return true }
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        return minutes(focusedActiveSeconds(on: day)) >= minutes(engine.store.dailyGoal)
    }

    /// Whether every goal was met or kept on `day`, including the main daily
    /// focus goal when set.
    func wasPerfectDay(on day: Date) -> Bool {
        let key = DailyGoalList.dayKey(day, calendar: Calendar.current)
        guard GoalDayResults.isPerfect(engine.store.goalResultsByDay[key] ?? []) else { return false }
        return meetsDailyFocusGoal(on: day)
    }

    /// Whether yesterday was a perfect day, for Today's goals when no Yesterday
    /// notice carries it (no focus session, or the on-device model unavailable).
    var yesterdayWasPerfect: Bool {
        let calendar = Calendar.current
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now())) else { return false }
        let key = DailyGoalList.dayKey(yesterday, calendar: calendar)
        let dailyGoal = engine.store.dailyGoal
        let evidence = evidenceRevision
        let agentGoalRule = engine.store.agentGoalRule
        let runningStart = engine.state != .idle ? engine.sessionStartDate : nil
        if let cached = yesterdayPerfectCache,
           cached.day == key, cached.dailyGoal == dailyGoal, cached.evidence == evidence,
           cached.agentGoalRule == agentGoalRule, cached.runningStart == runningStart {
            return cached.perfect
        }
        let perfect = wasPerfectDay(on: yesterday)
        yesterdayPerfectCache = (key, dailyGoal, evidence, agentGoalRule, runningStart, perfect)
        return perfect
    }

    /// Whether every goal was met or kept on the day `place` covers.
    func wasPerfectDay(_ place: HistoryPlace) -> Bool { wasPerfectDay(on: place.start) }

    /// Awards for the goals, from the recorded days.
    var goalAwards: [Award] {
        let calendar = Calendar.current
        let checkDaily: ((Date) -> Bool)? = (usage != nil && engine.store.dailyGoal > 0)
            ? { self.meetsDailyFocusGoal(on: $0) } : nil
        var usageNames: [String: String] = [:]
        if historyAppNames.isEmpty, let sessions = effectiveUsageSnapshot?.sessions ?? usage?.sessions {
            for session in sessions {
                usageNames[session.bundleID] = session.appName
            }
        }
        let focusDays = GoalDayResults.focusDays(engine.archive.records, calendar: calendar)
        return computeGoalAwards(results: engine.store.goalResultsByDay,
                                 items: goalItems,
                                 dailyGoalMet: checkDaily,
                                 isDayOff: { GoalDayResults.isDayOff($0, focusDays: focusDays, calendar: calendar) },
                                 appNames: usageNames,
                                 calendar: calendar)
    }

    func computeGoalAwards(results: [String: [DailyGoalResult]],
                           items: [DailyGoalItem],
                           dailyGoalMet: ((Date) -> Bool)?,
                           isDayOff: (Date) -> Bool = { _ in false },
                           appNames: [String: String] = [:],
                           calendar: Calendar) -> [Award] {
        var recordedNames: [(String, String)] = historyAppNames.map { ($0.key, $0.value) }
        recordedNames += appNames.map { ($0.key, $0.value) }
        recordedNames += rankedApps.map { ($0.bundleID, $0.appName) }
        let known = namesByAppKey(recordedNames)
        return GoalDayResults.awards(results: results, items: items,
                              dailyGoalMet: dailyGoalMet,
                              isDayOff: isDayOff,
                              name: { target in
                                  switch target {
                                  case .category(let id): return WorkType(rawValue: id).displayName
                                  case .app(let id):
                                      return known[DailyGoalList.appKey(id)] ?? DailyGoalList.fallbackAppName(id)
                                  case .site(let raw): return DailyGoalList.siteGoalName(raw)
                                  case .activity(let raw): return AppPurpose(rawValue: raw)?.displayName ?? raw
                                  default: return "Goal"
                                  }
                              }, calendar: calendar)
    }
}
