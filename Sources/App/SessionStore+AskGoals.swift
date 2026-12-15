import Foundation

/// Ask's account of the daily goal, the streak and the awards. Each figure is
/// read from the place its screen reads it: the goal setting; a day's goal
/// credit from the Story's day projection (focus during recorded app use, the
/// goal tile's figure) and the days met counted as the notes count them; the
/// streak on the store's clock; the awards the Awards sheet shows. `AskFacts` only words them.
extension SessionStore {
    func askGoals(_ range: AskRange?) -> AskLookupResult {
        let calendar = periodCalendar
        let goal = engine.store.dailyGoal
        let today = storyDayProjection(on: calendar.startOfDay(for: now()), calendar: calendar).goalCredit
        let awards = self.awards
        // One reading of the running session's seconds for the streak and the
        // best, so the streak cannot pass the best between two reads.
        let inFlight = engine.elapsedToday()
        let streak = askStreak(includingToday: inFlight)
        let goals = AskGoals(
            goal: goal, today: today,
            todayPercent: DurationText.percent(GoalProgress(goal: goal, achieved: today, typical: nil).share),
            period: range.map { askGoalPeriod($0, goal: goal) },
            streakDays: streak?.days ?? 0, streakSince: streak.map { askDay($0.since) },
            streakMinimum: engine.store.streakMinimum, bestStreak: engine.bestStreak(includingToday: inFlight),
            earned: awards.filter(\.isEarned).map { AskAwardLine(title: $0.title, detail: $0.detail) },
            toEarn: awards.filter { !$0.isEarned }.map { AskAwardLine(title: $0.title, detail: $0.detail) })
        // An award is named by the words that name Awards, and by its title.
        let names = ["streak", "streaks", "award", "awards"] + awards.map(\.title)
        return AskLookupResult(
            text: AskFacts.goals(goals),
            links: [askPeriodLink(range ?? .today, role: .dailyGoal),
                    AskLink(target: .awards, label: "Awards", role: .streakAndAwards, names: names)])
    }

    /// The days of the range, from the first day on record to today, whose
    /// goal credit reached today's goal: pre-buckets focus records and usage
    /// in one linear pass so multi-year ranges stay fast without thrashing
    /// `AppUsageSnapshot`'s 8-day cache or `StoryDayProjection`'s 96-day cache.
    private func askGoalPeriod(_ range: AskRange, goal: TimeInterval) -> AskGoalPeriod {
        let calendar = periodCalendar
        let dayCalendar = Calendar.current
        let interval = askInterval(range)
        let today = calendar.startOfDay(for: now())
        var cursor = calendar.startOfDay(for: max(interval.start, historyTop().firstDay))

        struct DaySlot {
            let day: Date
            let start: Date
            let end: Date
        }
        var slots: [DaySlot] = []
        while cursor < interval.end, cursor <= today {
            if let bounds = SessionRecord.dayBounds(cursor, calendar: dayCalendar) {
                slots.append(DaySlot(day: cursor, start: bounds.start, end: bounds.end))
            }
            cursor = HistoryTreeBuilder.dayAfter(cursor, calendar: calendar)
        }
        guard !slots.isEmpty else { return AskGoalPeriod(label: askTitled(range), met: 0, days: 0) }
        guard let snapshot = effectiveUsageSnapshot else {
            return AskGoalPeriod(label: askTitled(range), met: 0 >= goal ? slots.count : 0, days: slots.count)
        }

        let spanStart = slots[0].start
        let spanEnd = slots[slots.count - 1].end

        func firstSlot(endingAfter date: Date) -> Int {
            var low = 0
            var high = slots.count
            while low < high {
                let mid = (low + high) / 2
                if slots[mid].end <= date { low = mid + 1 } else { high = mid }
            }
            return low
        }

        var recordsByDay: [[SessionRecord]] = Array(repeating: [], count: slots.count)
        var hasFocus = Array(repeating: false, count: slots.count)
        for record in engine.archive.records where record.workType.countsAsFocus
            && record.end >= spanStart && record.start < spanEnd {
            var i = firstSlot(endingAfter: record.start)
            while i < slots.count && slots[i].start <= record.end {
                recordsByDay[i].append(record)
                hasFocus[i] = true
                i += 1
            }
        }

        let liveRunning: (start: Date, end: Date)? = engine.activeWorkType.countsAsFocus ? engine.runningSpan : nil
        if let run = liveRunning, run.end > spanStart, run.start < spanEnd {
            var i = firstSlot(endingAfter: run.start)
            while i < slots.count && slots[i].start < run.end {
                hasFocus[i] = true
                i += 1
            }
        }

        var usageByDay: [[AppUsageSession]] = Array(repeating: [], count: slots.count)
        for session in snapshot.sessions where session.end > spanStart && session.start < spanEnd {
            var i = firstSlot(endingAfter: session.start)
            while i < slots.count && slots[i].start < session.end {
                if hasFocus[i] { usageByDay[i].append(session) }
                i += 1
            }
        }

        let runningPaused = liveRunning == nil ? nil : engine.runningPausedSpans
        let runningAgent = liveRunning == nil ? nil : engine.runningAgentSpans
        let agentRule = engine.store.agentGoalRule
        let currentNow = now()
        var met = 0
        for i in slots.indices {
            if !hasFocus[i] {
                if 0 >= goal { met += 1 }
                continue
            }
            let slot = slots[i]
            let touchesRunning = liveRunning.map { $0.end > slot.start && $0.start < slot.end } ?? false
            let running = touchesRunning ? liveRunning : nil
            let runningWork: TimeInterval?
            if touchesRunning {
                runningWork = dayCalendar.isDate(slot.day, inSameDayAs: currentNow)
                    ? engine.elapsedToday()
                    : engine.elapsed(in: (start: slot.start, end: slot.end))
            } else {
                runningWork = nil
            }
            let credit = FocusedActiveTime.seconds(
                in: DateInterval(start: slot.start, end: slot.end),
                records: recordsByDay[i],
                usage: usageByDay[i],
                running: running,
                runningWork: runningWork,
                runningPaused: touchesRunning ? runningPaused : nil,
                runningAgent: touchesRunning ? runningAgent : nil,
                agent: agentRule)
            if credit >= goal { met += 1 }
        }
        return AskGoalPeriod(label: askTitled(range), met: met, days: slots.count)
    }
}
