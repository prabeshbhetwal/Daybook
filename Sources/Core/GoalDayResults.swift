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
    ///   - day: a day in the past is judged by the rule each category had on it; nil reads today's.
    ///   - focusByPurpose: focus with app use recorded, by purpose raw value, in any focus session
    ///     (`DailyGoalList.focusByPurpose`): what an activity target counts.
    static func judge(_ items: [DailyGoalItem], credit: [String: TimeInterval],
                      appUse: [String: TimeInterval],
                      purposeUse: [String: TimeInterval] = [:],
                      unreadUse: TimeInterval = 0,
                      focusByPurpose: [String: TimeInterval] = [:],
                      hasAppEvidence: Bool = true, day: Date? = nil) -> [DailyGoalResult] {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        let appUse = DailyGoalList.useByApp(appUse.map { ($0.key, $0.value) })
        return DailyGoalList.usable(items).compactMap { item in
            // A paused goal is recorded as paused, so the day is known to have skipped it. So is one on a category
            // set not to count toward focus: nothing could fill it, and it is judged again once the category counts.
            if item.isPaused || countsNothing(item.target, on: day) {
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
                let counted = appUse[DailyGoalList.appKey(id)] ?? 0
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
    private static func countsNothing(_ target: DailyGoalTarget, on day: Date?) -> Bool {
        guard case .category(let id) = target else { return false }
        let type = WorkType(rawValue: id)
        return !(day.map(type.countsAsFocus(on:)) ?? type.countsAsFocus)
    }

    /// `results` with every app limit that was read as unused, because the app's name was spelled in another
    /// case than the limit's, judged on what was recorded. Nil when none was. Only those limits change.
    static func correctingAppLimits(_ results: [DailyGoalResult],
                                    appUse: [String: TimeInterval]) -> [DailyGoalResult]? {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        let used = DailyGoalList.useByApp(appUse.map { ($0.key, $0.value) })
        let corrected = results.map { result -> DailyGoalResult in
            guard case .app(let id) = result.target, result.kind == .limit,
                  result.paused != true, result.unjudged != true else { return result }
            let counted = used[DailyGoalList.appKey(id)] ?? 0
            guard counted > (appUse[id] ?? 0), counted > result.counted else { return result }
            return DailyGoalResult(goalID: result.goalID, target: result.target, kind: result.kind,
                                   amount: result.amount, counted: counted,
                                   met: minutes(counted) <= minutes(result.amount))
        }
        return corrected == results ? nil : corrected
    }

    /// `results` after an answer about time away, or a session filed under another category, added focus to the
    /// day or took it back: each focus target it moved, counted and judged again at its own amount. Nil when it
    /// moved none. Limits, paused goals and unjudged ones stay as they were. `judgingAgain`: a target that moved
    /// counts what the day holds now, unless the day already read less than was recorded. Then what it was judged
    /// on is no longer all there (its evidence expired, or a rule that filled it is off), and only the difference
    /// moves, so filing more work never takes a goal's credit away. A difference larger than what was counted
    /// leaves the rest owed, so the same difference given back counts what stood before.
    static func movingFocus(in results: [DailyGoalResult], from before: [DailyGoalTarget: TimeInterval],
                            to after: [DailyGoalTarget: TimeInterval],
                            judgingAgain: Bool = false) -> [DailyGoalResult]? {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        let moved = results.map { result -> DailyGoalResult in
            let change = (after[result.target] ?? 0) - (before[result.target] ?? 0)
            guard result.kind == .target, result.paused != true, result.unjudged != true,
                  abs(change) >= 1 else { return result }
            let readsWhole = (before[result.target] ?? 0) >= result.counted - 1
            let balance = judgingAgain && readsWhole ? after[result.target] ?? 0
                                                     : result.counted - (result.owed ?? 0) + change
            let counted = max(0, balance)
            return DailyGoalResult(goalID: result.goalID, target: result.target, kind: result.kind,
                                   amount: result.amount, counted: counted,
                                   met: minutes(counted) >= minutes(result.amount),
                                   owed: balance <= -1 ? -balance : nil)
        }
        return moved == results ? nil : moved
    }

    /// The results to record for a closed day, from the goals that stood on it.
    /// Nil when nothing about the day was recorded: with no app use at all the
    /// recording may have been off, and a limit would read as kept and a target
    /// as missed on no evidence.
    static func close(goals: [DailyGoalItem], credit: [String: TimeInterval],
                      appUse: [String: TimeInterval],
                      purposeUse: [String: TimeInterval] = [:],
                      unreadUse: TimeInterval = 0,
                      focusByPurpose: [String: TimeInterval] = [:],
                      day: Date? = nil) -> [DailyGoalResult]? {
        let hasAppEvidence = appUse.values.contains(where: { $0 > 0 })
        guard hasAppEvidence || credit.values.contains(where: { $0 > 0 }) else { return nil }
        let results = judge(goals, credit: credit, appUse: appUse, purposeUse: purposeUse, unreadUse: unreadUse,
                            focusByPurpose: focusByPurpose, hasAppEvidence: hasAppEvidence, day: day)
        return results.isEmpty ? nil : results
    }

    /// Every target met and every limit kept, with at least one goal in use. A
    /// paused goal is left out; an unjudged one, or no goals in use, is not perfect.
    static func isPerfect(_ results: [DailyGoalResult]) -> Bool {
        let counted = results.filter { $0.paused != true }
        return !counted.isEmpty && counted.allSatisfy { $0.met && $0.unjudged != true }
    }

    /// The longest run of consecutive calendar days among `days`. A day between
    /// two of them that `passes` neither adds to the run nor breaks it.
    static func longestRun(_ days: [Date], calendar: Calendar,
                           passes: (Date) -> Bool = { _ in false }) -> Int {
        runEvidence(days, target: .max, calendar: calendar, passes: passes).best
    }

    static func runEvidence(_ days: [Date], target: Int, calendar: Calendar,
                            passes: (Date) -> Bool = { _ in false }) -> (best: Int, earning: AwardEarning?) {
        let sorted = Set(days.map { calendar.startOfDay(for: $0) }).sorted()
        var best = 0, run = 0
        var previous: Date?
        var first: Date?
        var earning: AwardEarning?
        for day in sorted {
            var expected = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
            while let gap = expected, gap < day, !calendar.isDate(gap, inSameDayAs: day), passes(gap) {
                expected = calendar.date(byAdding: .day, value: 1, to: gap)
            }
            if expected.map({ calendar.isDate($0, inSameDayAs: day) }) == true {
                run += 1
            } else {
                run = 1
                first = day
            }
            if run == target && earning == nil { earning = AwardEarning(day: day, firstDay: first) }
            best = max(best, run)
            previous = day
        }
        return (best, earning)
    }

    /// The days focus was worked on, to tell a day off from a missed one. A session ending as a day begins,
    /// or paused through its part of one, worked nothing on it.
    static func focusDays(_ records: [SessionRecord], calendar: Calendar) -> Set<Date> {
        var days = Set<Date>()
        for record in records where record.countsAsFocus && record.workSeconds > 0 {
            var day = calendar.startOfDay(for: record.start)
            guard calendar.startOfDay(for: record.end) > day else { days.insert(day); continue }
            var steps = 0
            while day < record.end, steps < HistoryStats.maximumCalendarDaysPerRecord {
                steps += 1
                if let bounds = SessionRecord.dayBounds(day, calendar: calendar),
                   record.workSeconds(in: (start: bounds.start, end: bounds.end)) > 0 { days.insert(day) }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            }
        }
        return days
    }

    /// Whether `day` is one the person regularly takes off: no focus on it, and
    /// none on the same weekday the week before, by when focus had been
    /// recorded. It reads only what came before the day, so a day off stays one.
    static func isDayOff(_ day: Date, focusDays: Set<Date>, calendar: Calendar) -> Bool {
        let day = calendar.startOfDay(for: day)
        guard let first = focusDays.min(), !focusDays.contains(day),
              let weekBefore = calendar.date(byAdding: .day, value: -7, to: day) else { return false }
        let before = calendar.startOfDay(for: weekBefore)
        return before >= first && !focusDays.contains(before)
    }

    static let goalRunTarget = 5
    static let perfectWeekTarget = 7

    /// A perfect week, and a run award for each goal. A goal that earned its
    /// award keeps it after it is paused or deleted: awards are read from the
    /// recorded days, with each goal's own recorded target. A goal not yet
    /// earned shows its progress only while it is in use. A day with
    /// no record is a gap. In a perfect week a day off is passed over unless a
    /// limit was broken on it, so someone who works chosen weekdays can earn it.
    static func awards(results: [String: [DailyGoalResult]], items: [DailyGoalItem],
                       dailyGoalMet: ((Date) -> Bool)? = nil,
                       isDayOff: (Date) -> Bool = { _ in false },
                       name: (DailyGoalTarget) -> String, calendar: Calendar) -> [Award] {
        let perfectDays = results.compactMap { key, value -> Date? in
            guard isPerfect(value),
                  let day = DailyGoalList.date(forKey: key, calendar: calendar),
                  dailyGoalMet?(day) ?? true else { return nil }
            return day
        }
        let perfectRun = runEvidence(perfectDays, target: perfectWeekTarget, calendar: calendar) { day in
            isDayOff(day) && !(results[DailyGoalList.dayKey(day, calendar: calendar)] ?? []).contains {
                $0.kind == .limit && !$0.met && $0.paused != true && $0.unjudged != true
            }
        }
        let perfect = perfectRun.best
        var awards = [Award(id: "perfect-week", title: "Perfect week",
                            detail: perfect >= perfectWeekTarget ? "\(perfect) perfect days in a row"
                                                                 : "\(perfect) of \(perfectWeekTarget) days",
                            method: "Seven days in a row on which every goal was met or kept, from the days "
                                  + "Daybook has recorded goals for. A weekday you usually take off is passed over.",
                            symbolName: "checkmark.seal", paletteRank: 0, isEarned: perfect >= perfectWeekTarget,
                            progress: Awards.fraction(Double(perfect), Double(perfectWeekTarget)),
                            target: "7 days with every goal met or kept", earning: perfectRun.earning)]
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
            let evidence = goalRunEvidence(id, in: results, calendar: calendar)
            let run = evidence.best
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
                symbolName: isLimit ? "hourglass" : "target", paletteRank: 1, isEarned: earned,
                progress: Awards.fraction(Double(run), Double(goalRunTarget)),
                target: isLimit ? "5 days within this limit" : "5 days at this goal", earning: evidence.earning))
        }
        return awards
    }

    /// The longest run of days a goal was met, in calendar order. A paused day
    /// neither breaks the run nor adds to it; a missed day, or a day with no
    /// record, breaks it.
    static func goalRun(_ id: UUID, in results: [String: [DailyGoalResult]], calendar: Calendar) -> Int {
        goalRunEvidence(id, in: results, calendar: calendar).best
    }

    private static func goalRunEvidence(_ id: UUID, in results: [String: [DailyGoalResult]],
                                        calendar: Calendar) -> (best: Int, earning: AwardEarning?) {
        let days = results.compactMap { key, value -> (Date, DailyGoalResult)? in
            guard let date = DailyGoalList.date(forKey: key, calendar: calendar),
                  let result = value.first(where: { $0.goalID == id }) else { return nil }
            return (date, result)
        }.sorted { $0.0 < $1.0 }
        var best = 0, run = 0
        var previous: Date?
        var first: Date?
        var earning: AwardEarning?
        for (date, result) in days {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               !calendar.isDate(next, inSameDayAs: date) { run = 0 }
            previous = date
            if result.paused == true || result.unjudged == true { continue }
            guard result.met else { run = 0; continue }
            if run == 0 { first = date }
            run += 1
            best = max(best, run)
            if run == goalRunTarget && earning == nil {
                earning = AwardEarning(day: date, firstDay: first, amount: result.counted)
            }
        }
        return (best, earning)
    }
}
