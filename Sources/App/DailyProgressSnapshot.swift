import Combine
import Foundation

/// Keeps the goal arc, amount and calculation on a single day and evidence read.
/// Session links are only calculated while the person has the calculation open.
@MainActor final class DailyProgressSnapshot: ObservableObject {
    struct Reading {
        let target: TimeInterval
        let detail: GoalReading

        var counted: TimeInterval { detail.totals.personal + detail.totals.additionalAgent }
        var isMet: Bool { target > 0 && counted >= target }

        var share: Double {
            if isMet { return 1 }
            guard target > 0 else { return 0 }
            let wholeMinutes = (DurationText.wholeSeconds(counted) ?? 0) / 60
            return TimeInterval(wholeMinutes * 60) / target
        }
    }

    private struct Key: Equatable {
        let day: Date
        let revision: SessionStore.EvidenceRevision
        let minute: Int
        let live: SessionStore.LiveSessionKey
        let name: String
        let policy: AgentGoalRule
        let zone: TimeZone
        let target: TimeInterval
        let includeSources: Bool
        let currentGoalMinutes: Int?
        let currentGoalMet: Bool?
    }

    private var key: Key?
    private var last: Reading?

    func reading(store: SessionStore, day: Date, target: TimeInterval, includeSources: Bool) -> Reading? {
        let calendar = Calendar.current
        let currentGoal = calendar.isDate(day, inSameDayAs: store.now()) ? store.goal : nil
        let next = Key(day: calendar.startOfDay(for: day), revision: store.evidenceRevision,
                       minute: store.liveMinuteTick, live: store.liveSessionKey,
                       name: store.engine.sessionName, policy: store.engine.store.agentGoalRule,
                       zone: calendar.timeZone, target: target, includeSources: includeSources,
                       currentGoalMinutes: currentGoal.map { (DurationText.wholeSeconds($0.achieved) ?? 0) / 60 },
                       currentGoalMet: currentGoal?.isMet)
        if next != key {
            last = store.goalReading(on: next.day, includeSources: includeSources)
                .map { Reading(target: target, detail: $0) }
            key = next
        }
        return last
    }
}
