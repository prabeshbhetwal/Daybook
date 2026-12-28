import SwiftUI
import AppKit
import Combine

extension SessionStore {
    var timelineWindow: (start: Date, end: Date)? { cachedWindow }
    var corrections: [SessionStoreCorrectionState] { engine.fieldCorrections }
    var lastCorrection: SessionStoreCorrectionState? { corrections.last }

    func publishCorrectionError(_ error: String?) { correctionError = error }

    /// True when the shown correction error has a Retry that can still land.
    /// A refusal of a stale answer keeps no retry, and history kept read-only
    /// refuses every write, so neither offers one.
    var canRetryCorrection: Bool { correctionRetry != nil && !engine.archive.isReadOnly }

    /// Clears an error that has nothing left to retry. Without this a refusal
    /// stayed on every surface until some unrelated correction succeeded.
    func dismissCorrectionError() {
        // A pending away answer keeps its error for the prompt's own Retry.
        guard correctionError != nil, !canRetryCorrection, pendingAwaySaveError == nil else { return }
        correctionRetry = nil
        publishCorrectionError(nil)
    }
    func publishCanUndoCorrection(_ available: Bool) { canUndoCorrection = available }

    var logGrouping: LogGrouping {
        get { engine.store.logGrouping }
        set {
            engine.store.logGrouping = newValue
            objectWillChange.send()
        }
    }
    /// The first day with anything recorded, kept per evidence revision. It
    /// bounds day stepping, the date picker and History's journal, which can all
    /// be reached while the dashboard is hidden and not rebuilding, so it is
    /// derived on demand rather than left to that rebuild.
    var earliestDay: Date? {
        get {
            let revision = evidenceRevision
            if let cached = earliestDayCache, cached.revision == revision { return cached.day }
            guard let usage else { return earliestDayCache?.day }
            let day = DashboardStats(sessions: engine.archive, usage: usage,
                                     usageSnapshot: effectiveUsageSnapshot, now: now)
                .earliestRecordedDay()
            earliestDayCache = (revision, day)
            return day
        }
        set { earliestDayCache = (evidenceRevision, newValue) }
    }
    struct EvidenceRevision: Hashable {
        let day: Date
        let sessions: Int
        let usageID: ObjectIdentifier?
        var usage: Int
        var overlay: Int
        let metadata: Int
        var beats: Int
        /// The category catalogue, whose edit in Settings changes what counts toward focus with no record written.
        let catalogue: UInt64

        /// For what no beat can change: History's figures, a search and the
        /// awards. Beats arrive several times a minute while a session runs.
        var withoutBeats: EvidenceRevision {
            var revision = self
            revision.beats = 0
            return revision
        }

        /// For what can say by itself which days new app use reached.
        var withoutAppUse: EvidenceRevision {
            var revision = withoutBeats
            revision.usage = 0
            revision.overlay = 0
            return revision
        }

        /// True when only app use or beat evidence moved: the live overlay,
        /// beats, or a checkpoint the usage archive can name the days of.
        /// Sessions, corrections, categories and midnight change any day, so
        /// those still rebuild.
        func sameArchive(as other: EvidenceRevision) -> Bool {
            day == other.day && sessions == other.sessions && usageID == other.usageID
                && metadata == other.metadata && catalogue == other.catalogue
        }
    }
    var evidenceRevision: EvidenceRevision {
        EvidenceRevision(day: Calendar.current.startOfDay(for: now()),
                         sessions: engine.archive.revision,
                         usageID: usage.map { ObjectIdentifier($0) },
                         usage: usage?.revision ?? -1, overlay: tracker?.overlayRevision ?? -1,
                         metadata: metadataArchive.revision,
                         beats: activityEvidence.archive.revision,
                         catalogue: WorkTypeCatalog.shared.generation)
    }
    func noteDashboardReadModelRebuild(full: Bool = true) {
        dashboardReadModelGeneration &+= 1
        if full { dashboardArchiveReadModelGeneration &+= 1 }
    }
    func noteReviewReadModelRebuild() { reviewReadModelGeneration &+= 1 }
    func noteHistoryIndexRebuild() { historyIndexGeneration &+= 1 }
}
