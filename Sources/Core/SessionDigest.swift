import Foundation

/// One focus session as the day shows it: the records of one thread that ran
/// back to back (only breaks between them), folded into a row with its
/// stretches and spans. Pure value, so the card and the tests share it.
struct DaySession: Identifiable, Equatable {
    let id: UUID
    let threadID: UUID
    let name: String
    let workType: WorkType
    let start: Date
    let end: Date
    let worked: TimeInterval
    let stretches: Int
    /// Each stretch's span, for framing the timeline and for "apps used
    /// inside this session".
    let spans: [DateInterval]
    var recordIDs: [UUID] = []
    let isRunning: Bool
    /// The Agent lane's seconds in `worked` (`AgentLane`). Zero for sessions
    /// from before the lane, which show no split.
    var agent: TimeInterval = 0
    /// The part of `agent` the person also worked, in another app.
    var together: TimeInterval = 0
}

/// A recorded rest between sessions, named when the user named it.
struct RestEntry: Identifiable, Equatable {
    let id: UUID
    let name: String
    let start: Date
    let end: Date
    var length: TimeInterval { end.timeIntervalSince(start) }
}

enum DayEntry: Identifiable, Equatable {
    case session(DaySession)
    case rest(RestEntry)

    var id: UUID {
        switch self {
        case .session(let session): return session.id
        case .rest(let rest): return rest.id
        }
    }

    var start: Date {
        switch self {
        case .session(let session): return session.start
        case .rest(let rest): return rest.start
        }
    }

    var end: Date {
        switch self {
        case .session(let session): return session.end
        case .rest(let rest): return rest.end
        }
    }
}

/// Folds a day's records into the rows the Sessions card shows.
enum SessionDigest {

    /// Trims leading (and optionally trailing) paused spans from a clipped day
    /// window so a stretch that was paused across midnight starts when active
    /// work actually began on that day rather than piling up at 12:00 am with
    /// empty bookends. Leaves spans untouched when no active work remains.
    static func activeBounds(start: Date, end: Date,
                             pausedSpans: [DateInterval]?,
                             trimTrailing: Bool = true) -> (start: Date, end: Date) {
        guard end > start, let pausedSpans, !pausedSpans.isEmpty else { return (start, end) }
        var clipped: [DateInterval] = []
        clipped.reserveCapacity(pausedSpans.count)
        for span in pausedSpans {
            let low = max(span.start, start)
            let high = min(span.end, end)
            if high > low { clipped.append(DateInterval(start: low, end: high)) }
        }
        guard !clipped.isEmpty else { return (start, end) }
        clipped.sort { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        var merged: [DateInterval] = []
        for span in clipped {
            if let last = merged.last, span.start.timeIntervalSince(last.end) <= 1.0 {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
            } else {
                merged.append(span)
            }
        }
        var activeStart = start
        var activeEnd = end
        if let first = merged.first, first.start.timeIntervalSince(activeStart) <= 0.5 {
            activeStart = first.end
        }
        if trimTrailing, let last = merged.last, activeEnd.timeIntervalSince(last.end) <= 0.5 {
            activeEnd = last.start
        }
        return activeEnd > activeStart ? (activeStart, activeEnd) : (start, end)
    }

    /// `records` are the day's (anything overlapping it); `running` is the live
    /// session when the day is today. Sorted by start; a focus record joins the
    /// open session when it shares its thread and nothing but rest came between;
    /// a break record is a rest row and leaves the session open.
    static func entries(records: [SessionRecord],
                        running: RunningThread?,
                        now: Date,
                        day: Date,
                        calendar: Calendar = .current) -> [DayEntry] {
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return [] }
        let day = DateInterval(start: bounds.start, end: bounds.end)
        var items: [(start: Date, end: Date, name: String, type: WorkType, worked: TimeInterval,
                     thread: UUID, id: UUID, running: Bool, agent: TimeInterval, together: TimeInterval)] = records.compactMap { record in
            let clippedStart = max(record.start, bounds.start)
            let clippedEnd = min(record.end, bounds.end)
            guard clippedEnd >= clippedStart else { return nil }
            let worked = record.workSeconds(in: bounds)
            guard clippedEnd > clippedStart || worked > 0 else { return nil }
            let active: (start: Date, end: Date) = worked > 0
                ? activeBounds(start: clippedStart, end: clippedEnd, pausedSpans: record.exactPausedSpans)
                : (start: clippedStart, end: clippedEnd)
            return (active.start, active.end, record.name, record.workType, worked,
                    record.threadID, record.id, false, record.agentSeconds(in: day),
                    record.agentLane.map { AgentLane.together($0, in: day) } ?? 0)
        }
        if let running {
            let clippedStart = max(running.start, bounds.start)
            let clippedEnd = min(now, bounds.end)
            if clippedEnd >= clippedStart {
                let worked = running.workSeconds(in: bounds, now: now)
                let startedToday = running.start >= bounds.start && running.start < bounds.end
                if worked > 0 || startedToday {
                    let active: (start: Date, end: Date) = worked > 0
                        ? activeBounds(start: clippedStart, end: clippedEnd,
                                       pausedSpans: running.pausedSpans, trimTrailing: false)
                        : (start: clippedStart, end: clippedEnd)
                    items.append((active.start, active.end, running.name, running.workType, worked,
                                  running.threadID, running.recordID ?? running.threadID, true,
                                  AgentLane.seconds(running.agentSpans ?? [], in: day),
                                  AgentLane.together(running.agentSpans ?? [], in: day)))
                }
            }
        }
        items.sort { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }

        var entries: [DayEntry] = []
        var open: DaySession?
        func close() {
            if let session = open { entries.append(.session(session)) }
            open = nil
        }
        for item in items {
            let name = item.name.allSatisfy(\.isWhitespace) ? "" : item.name
            if item.type == .breakTime {
                entries.append(.rest(RestEntry(id: item.id,
                                               name: name.isEmpty ? "Break" : name,
                                               start: item.start, end: item.end)))
                continue
            }
            if let current = open, current.threadID == item.thread {
                open = DaySession(id: current.id, threadID: current.threadID,
                                  name: name.isEmpty ? current.name : name,
                                  workType: current.workType,
                                  start: current.start, end: max(current.end, item.end),
                                  worked: current.worked + item.worked,
                                  stretches: current.stretches + 1,
                                  spans: current.spans + [DateInterval(start: item.start, end: max(item.start, item.end))],
                                  recordIDs: current.recordIDs + [item.id],
                                  isRunning: current.isRunning || item.running,
                                  agent: current.agent + item.agent,
                                  together: current.together + item.together)
            } else {
                close()
                open = DaySession(id: item.id, threadID: item.thread,
                                  name: name, workType: item.type,
                                  start: item.start, end: item.end,
                                  worked: item.worked, stretches: 1,
                                  spans: [DateInterval(start: item.start, end: max(item.start, item.end))],
                                  recordIDs: [item.id],
                                  isRunning: item.running, agent: item.agent,
                                  together: item.together)
            }
        }
        close()
        // Rests were appended as met; sessions when closed. Order the lot by start.
        return entries.sorted { $0.start < $1.start }
    }
}
