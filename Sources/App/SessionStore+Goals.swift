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
        let calendar = Calendar.current
        let isPastDay = calendar.startOfDay(for: day) < calendar.startOfDay(for: now())
        let saved = isPastDay
            ? engine.store.goalResultsByDay[DailyGoalList.dayKey(day, calendar: calendar)] ?? []
            : []
        var cachedCredit: [String: TimeInterval]?
        return WorkType.startable.compactMap { type in
            if let result = saved.first(where: {
                if case .category(let id) = $0.target, $0.kind == .target { return id == type.rawValue }
                return false
            }) {
                guard result.paused != true else { return nil }
                return CategoryGoalStatus(type: type, goal: result.amount, achieved: result.counted)
            }
            guard let goal = type.dailyGoal, goal > 0 else { return nil }
            let credit = cachedCredit ?? {
                let value = storyRailDay(on: day).creditByCategory
                cachedCredit = value
                return value
            }()
            return CategoryGoalStatus(type: type, goal: goal, achieved: credit[type.rawValue] ?? 0)
        }
    }

    /// Every active goal row for `day` (category targets, activity targets,
    /// app limits, and activity limits) in the same order and figures as
    /// `StoryRail`. Deduplicates an activity target when a category target
    /// already represents the same `AppPurpose`.
    func unifiedGoalRows(on day: Date) -> [UnifiedGoalRow] {
        let reading = storyRailDay(on: day)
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
        let isToday = Calendar.current.isDate(day, inSameDayAs: now())
        if isToday {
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

    /// The app limits that count today, with the day's recorded use of each,
    /// in the person's order. Use is all foreground time on the day, in a
    /// session or out of one: leisure is never focus.
    func appLimits(ranked apps: [AppRank]) -> [(bundleID: String, name: String,
                                                           limit: TimeInterval, used: TimeInterval)] {
        let totals = Dictionary(apps.map { ($0.bundleID, $0.total) }, uniquingKeysWith: +)
        let names = Dictionary(apps.map { ($0.bundleID, $0.appName) }, uniquingKeysWith: { first, _ in first })
        return DailyGoalList.active(goalItems).compactMap { item in
            guard case .app(let bundleID) = item.target, item.kind == .limit else { return nil }
            let known = names[bundleID] ?? historyAppName(for: bundleID)
            let name = known == bundleID ? DailyGoalList.fallbackAppName(bundleID) : known
            return (bundleID, name, item.seconds, totals[bundleID] ?? 0)
        }
    }

    /// The activity limits that count today, with the day's use of each, from
    /// the same app totals as `appLimits` plus beat-classified browser activity,
    /// judged as the closed day will be.
    func activityLimits(ranked apps: [AppRank], on day: Date? = nil) -> [(id: UUID, purpose: AppPurpose, limit: TimeInterval,
                                                     used: TimeInterval, unjudged: Bool)] {
        let targetDay = day ?? selectedDay
        return DailyGoalList.activityLimitStatus(goalItems, apps: apps.map { ($0.bundleID, $0.total) },
                                                 overrides: engine.store.purposeOverrides,
                                                 browserBeats: browserBeatClassification(on: targetDay))
    }

    /// Keeps today's goals in the day's snapshot (as they stood at the day's last
    /// edit), and once a day writes the results of the closed days of the last
    /// fortnight that have none, so a Mac off for a long weekend loses none. Today is not judged:
    /// the card shows it live. A day is judged by the goals that stood on it, so
    /// goals added later never reach back, and is never recomputed afterwards. A
    /// day with no snapshot, or with nothing recorded on it, is left out rather
    /// than judged on no evidence. Called on every refresh and on the day's
    /// rollover, since an app left running across midnight refreshes neither way alone.
    func recordGoalResultsIfNewDay() {
        notifyIfTaxonomyChanged()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now())
        let key = DailyGoalList.dayKey(today, calendar: calendar)
        let items = goalItems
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
        guard !engine.archive.isHistoryIncomplete,
              usage?.isDegraded != true,
              usage?.hasSetAsideCopies != true else { return }
        let snapshots = engine.store.goalSnapshotsByDay
        var recorded = engine.store.goalResultsByDay
        var changed = false
        var deferredAny = false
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
            let appUse = Dictionary(reading.apps.map { ($0.bundleID, $0.total) }, uniquingKeysWith: +)
            let dayApps = reading.apps.map { ($0.bundleID, $0.total) }
            let overrides = engine.store.purposeOverrides
            let browserBeats = browserBeatClassification(on: day)
            var byPurpose = DailyGoalList.activityTargets(goals).isEmpty ? [:] : focusByPurpose(on: day)
            for target in DailyGoalList.activityTargets(goals) {
                if let matched = target.purpose.matchingWorkType(in: WorkType.goalable),
                   let unified = reading.creditByCategory[matched.rawValue] {
                    byPurpose[target.purpose.rawValue] = max(byPurpose[target.purpose.rawValue] ?? 0, unified)
                }
            }
            if let results = GoalDayResults.close(goals: goals, credit: reading.creditByCategory, appUse: appUse,
                                                  purposeUse: DailyGoalList.purposeUse(apps: dayApps, overrides: overrides, browserBeats: browserBeats),
                                                  unreadUse: DailyGoalList.unreadUse(apps: dayApps, overrides: overrides, browserBeats: browserBeats),
                                                  focusByPurpose: byPurpose) {
                recorded[dayKey] = results
                changed = true
            }
        }
        if !deferredAny { goalResultsDayKey = key }
        if changed {
            engine.store.goalResultsByDay = recorded
            yesterdayPerfectCache = nil
        }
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
        return computeGoalAwards(results: engine.store.goalResultsByDay,
                                 items: goalItems,
                                 dailyGoalMet: checkDaily,
                                 appNames: usageNames,
                                 calendar: calendar)
    }

    func computeGoalAwards(results: [String: [DailyGoalResult]],
                           items: [DailyGoalItem],
                           dailyGoalMet: ((Date) -> Bool)?,
                           appNames: [String: String] = [:],
                           calendar: Calendar) -> [Award] {
        let rankedNames = Dictionary(rankedApps.map { ($0.bundleID, $0.appName) },
                                     uniquingKeysWith: { first, _ in first })
        return GoalDayResults.awards(results: results, items: items,
                              dailyGoalMet: dailyGoalMet,
                              name: { target in
                                  switch target {
                                  case .category(let id): return WorkType(rawValue: id).displayName
                                  case .app(let id):
                                      if let known = self.historyAppNames[id], !known.isEmpty, known != id {
                                          return known
                                      }
                                      if let known = appNames[id], !known.isEmpty, known != id {
                                          return known
                                      }
                                      if let known = rankedNames[id], !known.isEmpty, known != id {
                                          return known
                                      }
                                      return DailyGoalList.fallbackAppName(id)
                                  case .site(let raw): return DailyGoalList.siteGoalName(raw)
                                  case .activity(let raw): return AppPurpose(rawValue: raw)?.displayName ?? raw
                                  default: return "Goal"
                                  }
                              }, calendar: calendar)
    }
}
