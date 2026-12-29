import Foundation

/// One piece of parked work that can still be resumed. Read-only value shared
/// by Focus, the menu-bar popover, and downstream suggestions.
struct ParkedWorkItem: Equatable, Identifiable {
    let recordID: UUID
    let title: String
    let stepText: String?
    let parkedAt: Date
    let workType: WorkType
    let threadID: UUID
    let end: Date
    let activityKey: String

    var id: UUID { recordID }
}

/// Pure rules for parked work: selection, ordering and boundary clamping.
/// Storage reuses `SessionMetadata.nextStep` so there is never a second store
/// of reminders.
enum ParkedWork {
    static func normalizedText(_ draft: String) -> String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Clamps the captured park instant within `[sessionStart, now]` so a
    /// backwards clock move between pressing Park and confirming cannot place
    /// the session's end in the future or before its own start.
    static func clampedParkTime(_ pressedAt: Date, sessionStart: Date, now: Date) -> Date {
        let lower = min(sessionStart, now)
        return min(max(pressedAt, lower), now)
    }

    /// Active parked work, newest parked time first. Excludes dismissed,
    /// completed, superseded and currently running work.
    static func items(records: [SessionRecord],
                      index: ContinuationPolicy.Index,
                      active: RunningThread?,
                      now: Date,
                      metadata: (UUID) -> SessionMetadata?) -> [ParkedWorkItem] {
        var found: [ParkedWorkItem] = []
        for record in records {
            guard let step = metadata(record.id)?.nextStep,
                  let parkedAt = step.parkedAt,
                  !step.dismissed,
                  step.completedAt == nil,
                  index.latestWork(record.id, now: now) == record,
                  !ContinuationPolicy.isActive(record, active: active) else {
                continue
            }
            let text = normalizedText(step.text)
            found.append(ParkedWorkItem(
                recordID: record.id,
                title: record.workType.sessionTitle(named: record.name),
                stepText: text.isEmpty ? nil : text,
                parkedAt: parkedAt,
                workType: record.workType,
                threadID: record.threadID,
                end: record.end,
                activityKey: ContinuationPolicy.activityKey(name: record.name, workType: record.workType)
            ))
        }
        return found.sorted { lhs, rhs in
            if lhs.parkedAt != rhs.parkedAt { return lhs.parkedAt > rhs.parkedAt }
            if lhs.end != rhs.end { return lhs.end > rhs.end }
            return lhs.recordID.uuidString > rhs.recordID.uuidString
        }
    }
}
