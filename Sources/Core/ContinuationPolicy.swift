import Foundation

/// The one eligibility rule for resuming recorded work. A continuation begins
/// a new stretch; it never fills the gap since the recorded stretch ended.
enum ContinuationPolicy {
    static let maximumAge: TimeInterval = 3_600
    static let windowLabel = "\(Int(maximumAge / 60)) minutes"
    static let explanation = "Continue keeps the same session for up to \(windowLabel) after you stop. "
        + "Then Start Again begins a new session. Neither counts the gap."

    static func hasExpired(end: Date, now: Date) -> Bool {
        now.timeIntervalSince(end) > maximumAge
    }

    /// A pause still owns its thread and activity, even when an older stretch
    /// with the same normalised name was recorded on a different thread.
    static func isActive(_ record: SessionRecord, active: RunningThread?) -> Bool {
        guard let active else { return false }
        return active.threadID == record.threadID
            || activityKey(name: active.name, workType: active.workType)
                == activityKey(name: record.name, workType: record.workType)
    }

    /// Archive facts which are stable until the next archive revision. Building
    /// this once lets a continuation list inspect each candidate without
    /// repeatedly scanning the entire history. Actions check the revision
    /// and the current clock again at their own boundary.
    struct Index {
        private let recordsByID: [UUID: SessionRecord]
        private let duplicateIDs: Set<UUID>
        let latestByThread: [UUID: SessionRecord]
        let latestByActivity: [String: SessionRecord]

        init(records: [SessionRecord]) {
            var byID: [UUID: SessionRecord] = [:]
            var duplicates = Set<UUID>()
            var threads: [UUID: SessionRecord] = [:]
            var activities: [String: SessionRecord] = [:]
            for record in records {
                if byID[record.id] != nil { duplicates.insert(record.id) }
                byID[record.id] = record
                guard !record.workType.isBreak else { continue }
                if let previous = threads[record.threadID] {
                    if isLater(record, than: previous) { threads[record.threadID] = record }
                } else {
                    threads[record.threadID] = record
                }
                let key = activityKey(name: record.name, workType: record.workType)
                if let previous = activities[key] {
                    if isLater(record, than: previous) { activities[key] = record }
                } else {
                    activities[key] = record
                }
            }
            recordsByID = byID
            duplicateIDs = duplicates
            latestByThread = threads
            latestByActivity = activities
        }

        /// A deleted, ambiguous, future or malformed record cannot seed
        /// either action, even if its old card is still on screen.
        func completedWork(_ id: UUID, now: Date) -> SessionRecord? {
            guard !duplicateIDs.contains(id), let record = recordsByID[id],
                  !record.workType.isBreak, record.start <= record.end,
                  record.end <= now else { return nil }
            return record
        }

        /// Expiry changes an action. Supersession removes the action entirely,
        /// while leaving any reminder attached to its original stretch.
        func latestWork(_ id: UUID, now: Date) -> SessionRecord? {
            guard let record = completedWork(id, now: now),
                  latestByThread[record.threadID]?.id == id else { return nil }
            let key = activityKey(name: record.name, workType: record.workType)
            return latestByActivity[key]?.id == id ? record : nil
        }

        func isEligible(_ canonical: SessionRecord, active: RunningThread?, now: Date) -> Bool {
            latestWork(canonical.id, now: now) == canonical
                && !isActive(canonical, active: active)
                && !hasExpired(end: canonical.end, now: now)
        }
    }

    /// Names are user text, so casing, surrounding space and repeated internal
    /// whitespace must not manufacture separate activities. Work type remains
    /// part of the identity: "Planning" as Admin is not the same activity as a
    /// later deliberately reclassified "Planning" as Learning.
    static func activityKey(name: String, workType: WorkType) -> String {
        let words = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive],
                     locale: Locale(identifier: "en_AU"))
        return "\(workType.rawValue)|\(words)"
    }

    /// Eligibility is deliberately archive-wide, rather than day-scoped. A
    /// midnight boundary must not resurrect an earlier stretch, and an older
    /// row can never become current merely because the view is browsing it.
    static func isEligible(_ canonical: SessionRecord, records: [SessionRecord],
                           active: RunningThread?, now: Date) -> Bool {
        Index(records: records).isEligible(canonical, active: active, now: now)
    }

    private static func isLater(_ candidate: SessionRecord, than current: SessionRecord) -> Bool {
        if candidate.end != current.end { return candidate.end > current.end }
        if candidate.start != current.start { return candidate.start > current.start }
        return candidate.id.uuidString > current.id.uuidString
    }
}
