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

/// Pure rules for parked work: selection and ordering.
/// Storage reuses `SessionMetadata.nextStep` so there is never a second store
/// of reminders.
enum ParkedWork {
    static func normalizedText(_ draft: String) -> String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ordered newest-first parked candidates from one archive/metadata
    /// snapshot, excluding dismissed, completed and superseded stretches.
    /// Current-time and active-session eligibility are filtered cheaply on read.
    static func candidates(records: [SessionRecord],
                           index: ContinuationPolicy.Index,
                           metadata: (UUID) -> SessionMetadata?) -> [ParkedWorkItem] {
        var found: [ParkedWorkItem] = []
        for record in records {
            guard !record.workType.isBreak, record.start <= record.end,
                  let step = metadata(record.id)?.nextStep,
                  let parkedAt = step.parkedAt,
                  !step.dismissed,
                  step.completedAt == nil,
                  index.latestByThread[record.threadID]?.id == record.id else {
                continue
            }
            let key = ContinuationPolicy.activityKey(name: record.name, workType: record.workType)
            guard index.latestByActivity[key]?.id == record.id else { continue }
            let text = normalizedText(step.text)
            found.append(ParkedWorkItem(
                recordID: record.id,
                title: record.workType.sessionTitle(named: record.name),
                stepText: text.isEmpty ? nil : text,
                parkedAt: parkedAt,
                workType: record.workType,
                threadID: record.threadID,
                end: record.end,
                activityKey: key
            ))
        }
        return found.sorted { lhs, rhs in
            if lhs.parkedAt != rhs.parkedAt { return lhs.parkedAt > rhs.parkedAt }
            if lhs.end != rhs.end { return lhs.end > rhs.end }
            return lhs.recordID.uuidString > rhs.recordID.uuidString
        }
    }
}
