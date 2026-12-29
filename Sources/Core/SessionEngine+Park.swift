import Foundation

extension SessionEngine {
    /// One shared calculation for the exact record `archiveCurrentSession` /
    /// `stop()` will write, including any app trip that would be banked first.
    /// Mutates nothing until the caller commits to stopping.
    struct ArchiveCandidate {
        let tripSpan: DateInterval?
        let end: Date
        let record: SessionRecord?
    }

    enum ParkStopResult {
        case recorded(SessionRecord)
        case tooShort
        case failed
    }

    func tripUnderWaySpan(until moment: Date? = nil) -> DateInterval? {
        guard state == .running, activeIsAuto, !isHandedOff, awayInterval == nil,
              let tripUnderWay else { return nil }
        let end = min(moment ?? now(), now())
        guard let left = tripUnderWay(end) else { return nil }
        let start = max(left, pauseFloor)
        return end > start ? DateInterval(start: start, end: end) : nil
    }

    func archiveCandidate(endingAt endMoment: Date? = nil) -> ArchiveCandidate {
        let trip = tripUnderWaySpan(until: endMoment)
        let savedPausedDuration = totalPausedDuration
        let savedPausedSpans = pausedSpans
        if let trip {
            totalPausedDuration += trip.duration
            addPausedSpan(trip.start, trip.end)
        }
        defer {
            totalPausedDuration = savedPausedDuration
            pausedSpans = savedPausedSpans
        }
        // A second absence past the cap behind a waiting question — or an
        // unattended pause / open absence already past `longAwayCap` — already
        // stopped the stretch where the user left; Stop, Start, or Reset must
        // not stretch it to now. Likewise, a declared hand-off past its
        // unattended limit stops at the limit so overflow is never credited to
        // the "You" lane.
        let held: Date? = {
            if isAwaitingCorrection { return secondAbsenceOutgrewCap() }
            if absenceOutgrewCap(), let began = pauseStartDate {
                return awayInterval.map { min(began, max(pauseFloor, $0.start)) } ?? began
            }
            if let away = awayInterval, interval(from: away.start) >= store.longAwayCap {
                let awayStart = max(pauseFloor, away.start)
                return pauseStartDate.map { min($0, awayStart) } ?? awayStart
            }
            return nil
        }()
        let handOffLimitEnd: Date? = {
            guard isHandedOff, let since = handOffSince,
                  !FocusConstants.isNever(store.agentUnattendedLimit) else { return nil }
            return since.addingTimeInterval(store.agentUnattendedLimit)
        }()
        let defaultEnd = handOffLimitEnd.map { min($0, now()) } ?? now()
        let end = min(max(endMoment ?? held ?? defaultEnd, sessionStartDate), now())
        // `elapsed(endingAt:)` and `trustedPausedSpans(until:)` already account
        // for `shadowAway` / `shadowAwaySpans` and any open `awayInterval`.
        let worked = elapsed(endingAt: end)
        let record: SessionRecord? = worked < store.minimumRecordedSession ? nil : SessionRecord(
            id: activeRecordID,
            name: sessionName,
            workType: activeWorkType,
            start: sessionStartDate,
            // Clamped both ways. `endingAt` comes from the detector, which can
            // be told a moment that predates this session entirely; an
            // unclamped value writes end < start and lands on the wrong day.
            end: end,
            workSeconds: worked,
            detectedApp: activeDetectedApp,
            threadID: activeThreadID,
            isAuto: activeIsAuto,
            pausedSpans: trustedPausedSpans(until: end),
            agentSpans: agentSpansSoFar(until: end)
        ).stamped(activeProvenance)
        return ArchiveCandidate(tripSpan: trip, end: end, record: record)
    }

    /// Ends the running session through the ordinary `stop()` path only if the
    /// actual archive candidate meets `minimumRecordedSession`. When under the
    /// minimum, mutates nothing so the session carries on untouched.
    func stopForPark() -> ParkStopResult {
        guard state == .running else { return .failed }
        let candidate = archiveCandidate(endingAt: nil)
        guard let record = candidate.record else { return .tooShort }
        return stop(precomputedCandidate: candidate) ? .recorded(record) : .failed
    }
}
