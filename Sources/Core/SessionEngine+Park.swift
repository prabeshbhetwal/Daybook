import Foundation

extension SessionEngine {
    /// Whether ending the running session at `endMoment` would meet the
    /// minimum recorded session length. Checked before stopping so parking a
    /// very short session never discards live work.
    func parkStopWouldRecord(endingAt endMoment: Date) -> Bool {
        guard state == .running else { return false }
        let currentNow = now()
        var end = min(max(endMoment, sessionStartDate), currentNow)
        if isHandedOff, let since = handOffSince,
           !FocusConstants.isNever(store.agentUnattendedLimit) {
            end = min(end, since.addingTimeInterval(store.agentUnattendedLimit))
        }
        return elapsed(endingAt: end) >= store.minimumRecordedSession
    }
}
