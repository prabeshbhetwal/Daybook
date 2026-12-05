import Foundation

/// How a day's goals came out, and the awards that follow from a run of such
/// days. Values in, values out, so a test hands it a history directly, except that whether a category
/// counts toward focus is read from the shared category catalogue (`countsNothing`).
enum GoalDayResults {
    /// Judges the active goals against what the day came to. A target is met at
    /// its amount; an app limit is kept at or under it. Both compare the
    /// minutes as they are printed, so the card and the record agree.
    /// - Parameters:
    ///   - credit: focus with app use recorded, by category id.
    ///   - appUse: all recorded foreground time, by bundle id.
    ///   - purposeUse: the same time by purpose raw value (`DailyGoalList.purposeUse`).
    ///   - unreadUse: time in apps whose purpose is unknown (`DailyGoalList.unreadUse`).
    ///   - focusByPurpose: focus with app use recorded, by purpose raw value, in any focus session
    ///     (`DailyGoalList.focusByPurpose`): what an activity target counts.
    static func judge(_ items: [DailyGoalItem], credit: [String: TimeInterval],
                      appUse: [String: TimeInterval],
                      purposeUse: [String: TimeInterval] = [:],
                      unreadUse: TimeInterval = 0,
                      focusByPurpose: [String: TimeInterval] = [:],
                      hasAppEvidence: Bool = true) -> [DailyGoalResult] {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        return DailyGoalList.usable(items).compactMap { item in
            // A paused goal is recorded as paused, so the day is known to have skipped it. So is one on a category
            // set not to count toward focus: nothing could fill it, and it is judged again once the category counts.
            if item.isPaused || countsNothing(item.target) {
                return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                       amount: item.seconds, counted: 0, met: false, paused: true)
            }
            switch item.target {
            case .category(let id) where item.kind == .target:
                let counted = credit[id] ?? 0
                return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                       amount: item.seconds, counted: counted,
                                       met: minutes(counted) >= minutes(item.seconds))
            case .app(let id) where item.kind == .limit:
                let counted = appUse[id] ?? 0
                if !hasAppEvidence {
                    return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                           amount: item.seconds, counted: 0, met: false, unjudged: true)
                }
                return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                       amount: item.seconds, counted: counted,
                                       met: minutes(counted) <= minutes(item.seconds))
            // Only a purpose this version knows as focused: a label kept from a newer version has no
            // count here, so it is left unjudged rather than recorded as missed.
            case .activity(let raw) where item.kind == .target && AppPurpose(rawValue: raw)?.isFocused == true:
                let counted = focusByPurpose[raw] ?? 0
                return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                       amount: item.seconds, counted: counted,
                                       met: minutes(counted) >= minutes(item.seconds))
            case .activity(let raw) where item.kind == .limit:
                if !hasAppEvidence {
                    return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                           amount: item.seconds, counted: 0, met: false, unjudged: true)
                }
                // Kept only if it holds even were every unread minute this activity,
                // broken once it is over; otherwise recorded as unjudged.
                let counted = purposeUse[raw] ?? 0
                let over = minutes(counted) > minutes(item.seconds)
                let unproven = !over && minutes(counted + unreadUse) > minutes(item.seconds)
                return DailyGoalResult(goalID: item.id, target: item.target, kind: item.kind,
                                       amount: item.seconds, counted: counted, met: !over && !unproven,
                                       unjudged: unproven ? true : nil)
            default: return nil
            }
        }
    }

    /// A category set not to count toward focus: no time can fill a goal on it.
    private static func countsNothing(_ target: DailyGoalTarget) -> Bool {
        if case .category(let id) = target { return !WorkType(rawValue: id).countsAsFocus }
        return false
    }

    /// The results to record for a closed day, from the goals that stood on it.
    /// Nil when nothing about the day was recorded: with no app use at all the
    /// recording may have been off, and a limit would read as kept and a target
    /// as missed on no evidence.
    static func close(goals: [DailyGoalItem], credit: [String: TimeInterval],
                      appUse: [String: TimeInterval],
                      purposeUse: [String: TimeInterval] = [:],
                      unreadUse: TimeInterval = 0,
                      focusByPurpose: [String: TimeInterval] = [:]) -> [DailyGoalResult]? {
        let hasAppEvidence = appUse.values.contains(where: { $0 > 0 })
        guard hasAppEvidence || credit.values.contains(where: { $0 > 0 }) else { return nil }
        let results = judge(goals, credit: credit, appUse: appUse, purposeUse: purposeUse, unreadUse: unreadUse,
                            focusByPurpose: focusByPurpose, hasAppEvidence: hasAppEvidence)
        return results.isEmpty ? nil : results
    }

    /// Every target met and every limit kept, with at least one goal in use. A
    /// paused goal is left out; an unjudged one, or no goals in use, is not perfect.
    static func isPerfect(_ results: [DailyGoalResult]) -> Bool {
        let counted = results.filter { $0.paused != true }
        return !counted.isEmpty && counted.allSatisfy { $0.met && $0.unjudged != true }
    }

    /// The longest run of consecutive calendar days among `days`.
    static func longestRun(_ days: [Date], calendar: Calendar) -> Int {
        let sorted = Set(days.map { calendar.startOfDay(for: $0) }).sorted()
        var best = 0, run = 0
        var previous: Date?
        for day in sorted {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: day) {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = day
        }
        return best
    }

    static let goalRunTarget = 5
    static let perfectWeekTarget = 7

    /// A perfect week, and a run award for each goal. A goal that earned its
    /// award keeps it after it is paused or deleted: awards are read from the
    /// recorded days, with each goal's own recorded target. A goal not yet
    /// earned shows its progress only while it is in use. Never stored: a day with
    /// no record is a gap.
    static func awards(results: [String: [DailyGoalResult]], items: [DailyGoalItem],
                       dailyGoalMet: ((Date) -> Bool)? = nil,
                       name: (DailyGoalTarget) -> String, calendar: Calendar) -> [Award] {
        let perfectDays = results.compactMap { key, value -> Date? in
            guard isPerfect(value),
                  let day = DailyGoalList.date(forKey: key, calendar: calendar),
                  dailyGoalMet?(day) ?? true else { return nil }
            return day
        }
        let perfect = longestRun(perfectDays, calendar: calendar)
        var awards = [Award(id: "perfect-week", title: "Perfect week",
                            detail: perfect >= perfectWeekTarget ? "\(perfect) perfect days in a row"
                                                                 : "\(perfect) of \(perfectWeekTarget) days",
                            method: "Seven days in a row on which every goal was met or kept, from the days "
                                  + "Daybook has recorded goals for.",
                            symbolName: "checkmark.seal", paletteRank: 0, isEarned: perfect >= perfectWeekTarget)]
        // Every goal that has a recorded day, in the order it first appears, plus those in use.
        var known: [UUID: (target: DailyGoalTarget, kind: DailyGoalKind)] = [:]
        var order: [UUID] = []
        for key in results.keys.sorted() {
            for result in results[key] ?? [] where known[result.goalID] == nil {
                known[result.goalID] = (result.target, result.kind)
                order.append(result.goalID)
            }
        }
        let inUse = Set(DailyGoalList.active(items).map(\.id))
        for item in DailyGoalList.active(items) where known[item.id] == nil {
            known[item.id] = (item.target, item.kind)
            order.append(item.id)
        }
        for id in order {
            guard let goal = known[id] else { continue }
            let run = goalRun(id, in: results, calendar: calendar)
            let earned = run >= goalRunTarget
            guard earned || inUse.contains(id) else { continue }
            let isLimit = goal.kind == .limit
            let label = name(goal.target)
            awards.append(Award(
                id: "goal-\(id.uuidString)",
                title: isLimit ? "Kept to \(label) limit, \(goalRunTarget) days" : "\(label) goal, \(goalRunTarget) days",
                detail: earned ? "\(run) days in a row" : "\(run) of \(goalRunTarget) days",
                method: isLimit ? "Days in a row on which the app stayed within its limit."
                                : "Days in a row on which the goal was met, counted with focus that has app use recorded.",
                symbolName: isLimit ? "hourglass" : "target", paletteRank: 1, isEarned: earned))
        }
        return awards
    }

    /// The longest run of days a goal was met, in calendar order. A paused day
    /// neither breaks the run nor adds to it; a missed day, or a day with no
    /// record, breaks it.
    static func goalRun(_ id: UUID, in results: [String: [DailyGoalResult]], calendar: Calendar) -> Int {
        let days = results.compactMap { key, value -> (Date, DailyGoalResult)? in
            guard let date = DailyGoalList.date(forKey: key, calendar: calendar),
                  let result = value.first(where: { $0.goalID == id }) else { return nil }
            return (date, result)
        }.sorted { $0.0 < $1.0 }
        var best = 0, run = 0
        var previous: Date?
        for (date, result) in days {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               !calendar.isDate(next, inSameDayAs: date) { run = 0 }
            if result.paused == true || result.unjudged == true { /* neither */ } else if result.met { run += 1; best = max(best, run) } else { run = 0 }
            previous = date
        }
        return best
    }
}
