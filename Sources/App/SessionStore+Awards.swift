import Foundation

/// The Awards read model. It composes facts the app already holds — the day
/// index History builds, the same goal credit Today shows, and the archive's
/// own streak walks — so an award can never claim more than the record proves.
extension SessionStore {

    /// Rebuilt from the History index rather than from a separate walk, so a
    /// day that counts here counts identically in Review and Today. When
    /// Awards is read before History has been opened (or after new evidence
    /// landed while History was closed), derives the up-to-date day rows
    /// without mutating published state during a view pass.
    var awardFacts: AwardFacts {
        let calendar = Calendar.current
        let snapshot = effectiveUsageSnapshot
        let days = currentAwardDays(snapshot: snapshot, calendar: calendar)
        var credit: [Date: TimeInterval] = [:]
        var totalFocused: TimeInterval = 0
        for day in days {
            let key = calendar.startOfDay(for: day.date)
            credit[key] = focusedActiveSeconds(on: key, usageSnapshot: snapshot?.restricted(to: key, calendar: calendar))
            totalFocused += day.focused
        }

        // The longest single stretch on record. A record is one stretch; a
        // session resumed after a break is several, and this award is
        // deliberately about the unbroken one.
        var longest: (seconds: TimeInterval, day: Date)?
        for record in engine.archive.records where record.workSeconds > (longest?.seconds ?? 0) && record.workType.countsAsFocus {
            longest = (record.workSeconds, calendar.startOfDay(for: record.start))
        }

        return AwardFacts(
            goal: engine.store.dailyGoal,
            goalCreditByDay: credit,
            longestStretch: longest,
            activeDays: days.filter { $0.tracked > 0 }.count,
            totalFocused: totalFocused,
            currentStreak: streak,
            bestStreak: streakBest)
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

    var awards: [Award] { Awards.all(from: awardFacts) + goalAwards }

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
