import Foundation

extension SessionStore {
    /// Only a genuinely near-simultaneous transition may be labelled as an
    /// observed start/end. Stored timestamps always remain the sampling clock.
    private static let powerBoundaryTolerance: TimeInterval = 2

    /// Readings kept while the sidecar refuses writes; past this the oldest
    /// go. A read-only sidecar grew the queue, and the preference rewritten
    /// whole on each reading, without bound.
    private static let pendingPowerObservationLimit = 200

    private func refreshPowerMetadataError() {
        let next = pendingPowerObservations.lazy.compactMap(\.lastError).first
            ?? pendingPowerTransferError
        if powerMetadataError != next { powerMetadataError = next }
    }

    private func persistPowerObservationRecovery() {
        engine.store.pendingPowerObservations = pendingPowerObservations
        refreshPowerMetadataError()
    }

    private func persistPowerTransferRecovery() {
        engine.store.pendingPowerTransfers = pendingPowerTransfers
        engine.store.pendingPowerMetadataError = pendingPowerTransferError
        refreshPowerMetadataError()
    }

    /// Durably queues before touching the sidecar. A callback arriving behind a
    /// failed front is retained but cannot trigger a retry or overtake it; the
    /// next refresh (including cold launch) owns replay.
    func enqueuePowerObservation(_ observation: PowerObservation, for recordID: UUID) {
        let mayAttemptImmediately = pendingPowerObservations.isEmpty
        pendingPowerObservations.append(PendingPowerObservation(
            recordID: recordID, observation: observation, lastError: nil))
        let excess = pendingPowerObservations.count - Self.pendingPowerObservationLimit
        if excess > 0 {
            // The front holds the refusal the queue waits on; the new front
            // takes it over, so the error stays shown.
            let error = pendingPowerObservations[0].lastError
            pendingPowerObservations.removeFirst(excess)
            let front = pendingPowerObservations[0]
            pendingPowerObservations[0] = PendingPowerObservation(
                recordID: front.recordID, observation: front.observation, lastError: front.lastError ?? error)
        }
        persistPowerObservationRecovery()
        if mayAttemptImmediately { _ = replayPendingPowerObservations() }
    }

    @discardableResult
    private func replayPendingPowerObservations() -> Bool {
        while let pending = pendingPowerObservations.first {
            switch metadataArchive.appendPower(pending.observation, for: pending.recordID) {
            case .failed(let error):
                pendingPowerObservations[0] = PendingPowerObservation(
                    recordID: pending.recordID, observation: pending.observation,
                    lastError: error)
                persistPowerObservationRecovery()
                return false
            case .saved:
                pendingPowerObservations.removeFirst()
                persistPowerObservationRecovery()
            }
        }
        return true
    }

    private func capturePowerObservation(for recordID: UUID,
                                         boundary: PowerCoverageBoundary?) {
        guard let powerMonitor else { return }
        let timestamp = now()
        let observation = powerMonitor.observation(at: timestamp, boundary: boundary)
        enqueuePowerObservation(observation, for: recordID)
    }

    /// One reading into the day's log at a session boundary, so the quiet
    /// block on the idle side of it has a sample at its edge even on mains,
    /// where the level does not tick.
    private func seedAmbientPower(at time: Date, closing: Bool = false) {
        guard let powerMonitor else { return }
        let boundary: PowerCoverageBoundary? = closing ? .stretchEnded : nil
        ambientPower.append(powerMonitor.observation(at: time, boundary: boundary), now: time)
    }

    struct StoryPowerKey: Equatable {
        let day: DateInterval
        let sessions: Int
        let metadata: Int
        let ambient: Int
        let machineLog: ObjectIdentifier?
        let machineEvents: Int
        let activeID: UUID?
    }

    /// A delayed stop or Away answer can leave samples beyond the record's
    /// final end, even on the following day. Read them by observation time
    /// without moving or copying evidence that Undo may need again.
    func storyPower(on date: Date) -> StoryPowerTrace {
        let day = Calendar.current.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 0)
        let key = StoryPowerKey(day: day, sessions: engine.archive.revision, metadata: metadataArchive.revision,
                                ambient: ambientPower.revision, machineLog: machineEventLog.map(ObjectIdentifier.init),
                                machineEvents: machineEventLog?.events.count ?? 0,
                                activeID: engine.state == .idle ? nil : engine.activeRecordID)
        if let cached = storyPowerCache, cached.key == key { return cached.trace }
        let trace = powerTrace(in: day)
        storyPowerCache = (key, trace)
        return trace
    }

    func ambientPowerSummary(within span: DateInterval, trace: StoryPowerTrace? = nil) -> PowerContextSummary? {
        if let trace, trace.interval.holds(span.start), trace.interval.holds(span.end) {
            return trace.summary(within: span)
        }
        let calendar = Calendar.current
        if calendar.isDate(span.start, inSameDayAs: span.end) {
            return storyPower(on: span.start).summary(within: span)
        }
        // Sample endpoints are inclusive. Include the day of the last reading,
        // even at midnight, without evicting the current day's cached trace.
        let end = calendar.dateInterval(of: .day, for: span.end)?.end ?? span.end
        let range = DateInterval(start: calendar.startOfDay(for: span.start), end: end)
        return powerTrace(in: range).summary(within: span)
    }

    private func powerTrace(in interval: DateInterval) -> StoryPowerTrace {
        var observations: [PowerObservation] = []
        var prior: PowerObservation?
        func include(_ samples: [PowerObservation]) {
            guard let first = samples.first, first.timestamp < interval.end else { return }
            if first.timestamp < interval.start,
               let last = samples.last(where: { $0.timestamp < interval.start }),
               last.timestamp > (prior?.timestamp ?? .distantPast) { prior = last }
            if let last = samples.last, last.timestamp >= interval.start {
                observations.append(contentsOf: samples.filter { interval.holds($0.timestamp) })
            }
        }
        include(ambientPower.observations)
        for record in engine.archive.records where record.start < interval.end {
            if let power = metadataArchive.metadata(for: record.id)?.power { include(power) }
        }
        if engine.state != .idle, let power = metadataArchive.metadata(for: engine.activeRecordID)?.power {
            include(power)
        }
        var start = interval.start
        if let prior, interval.start.timeIntervalSince(prior.timestamp) <= 24 * 3_600 {
            // StoryPowerTrace sorts all sources together, including this baseline.
            observations.append(prior)
            start = prior.timestamp
        }
        let reach = DateInterval(start: start, end: interval.end)
        return StoryPowerTrace(interval: interval, observations: observations, events: machineEventLog?.events(in: reach) ?? [])
    }

    /// Queue a previous active stretch provisionally, including one restored
    /// from a snapshot. Only retention can authorize a transfer, after it has
    /// validated both live history and every set-aside copy.
    private func canQueueAmbientPowerRecovery(for recordID: UUID) -> Bool {
        guard !engine.archive.records.contains(where: { $0.id == recordID }) else { return false }
        if engine.archive.hasSetAsideCopies, case .ids(let setAsideIDs) = engine.archive.setAsideRecordIDs {
            return !setAsideIDs.contains(recordID)
        }
        return true
    }

    func reconcilePowerBoundaries() {
        // Recovery must precede ownership transfers and retention. Otherwise a
        // queued predecessor sample could be appended after its transfer ran.
        let currentID = engine.state == .idle ? nil : engine.activeRecordID
        // A blocked queue can outlive the process, but lastPowerRecordID
        // cannot. Remember a dropped owner before replay can return early.
        if !pendingPowerObservations.isEmpty, let previous = lastPowerRecordID, previous != currentID,
           canQueueAmbientPowerRecovery(for: previous) {
            engine.store.pendingAmbientPowerOwners.insert(previous)
        }
        guard replayPendingPowerObservations() else { return }
        let sampleTime = now()
        // Whether the monitor was sampling right up to this call. It was if
        // this process tracked a stretch before now and the machine has not
        // slept since. `lastPowerRecordID` is in-memory on purpose: after a
        // relaunch it is nil however many transfers are queued on disk.
        let wasSampling = lastPowerRecordID != nil && !powerCoverageLapsed
        let firstSource = pendingPowerTransfers.first?.sourceID ?? lastPowerRecordID

        // A later engine transition cannot replace an earlier failed transfer.
        // Extend the chain from its exact tail and then commit it front-to-back.
        if let currentID,
           let tail = pendingPowerTransfers.last?.destinationID ?? lastPowerRecordID,
           tail != currentID {
            pendingPowerTransfers.append(PendingPowerTransfer(
                sourceID: tail, destinationID: currentID,
                factualBoundary: engine.sessionStartDate))
            persistPowerTransferRecovery()
        }
        while let transfer = pendingPowerTransfers.first {
            switch metadataArchive.reassignPower(from: transfer.sourceID,
                to: transfer.destinationID, atOrAfter: transfer.factualBoundary) {
            case .failed(let error):
                pendingPowerTransferError = error
                persistPowerTransferRecovery()
                return
            case .saved:
                lastPowerRecordID = transfer.destinationID
                pendingPowerTransfers.removeFirst()
                pendingPowerTransferError = nil
                persistPowerTransferRecovery()
            }
        }
        if pendingPowerTransferError != nil
            || !engine.store.pendingPowerTransfers.isEmpty
            || engine.store.pendingPowerMetadataError != nil {
            pendingPowerTransferError = nil
            persistPowerTransferRecovery()
        } else {
            refreshPowerMetadataError()
        }

        let previousID = currentID == nil ? lastPowerRecordID : firstSource
        if let previousID, previousID != currentID {
            if let record = engine.archive.records.first(where: { $0.id == previousID }) {
                if abs(sampleTime.timeIntervalSince(record.end)) <= Self.powerBoundaryTolerance {
                    capturePowerObservation(for: previousID, boundary: .stretchEnded)
                }
            } else if canQueueAmbientPowerRecovery(for: previousID),
                      let power = metadataArchive.metadata(for: previousID)?.power,
                      power.contains(where: { $0.boundary != .stretchStarted }) {
                // The minimum-duration rule may discard a short predecessor
                // after a long absence. Retention is about to drop its sidecar.
                engine.store.pendingAmbientPowerOwners.insert(previousID)
            }
            // Idle now: the quiet block that begins here gets its first reading.
            if currentID == nil { seedAmbientPower(at: sampleTime) }
        }
        if let currentID, currentID != firstSource {
            // First sample for this stretch. At its start it marks the start.
            // Later than that it is a resume only if sampling had stopped —
            // a relaunch, a wake, an automatic start backdated across idle
            // time. A stretch that an Away answer split off a tracked
            // predecessor was sampled straight through the split, and its
            // first own sample is just a sample: "coverage resumed" here was
            // written at 0m of every such stretch.
            let boundary: PowerCoverageBoundary?
            if abs(sampleTime.timeIntervalSince(engine.sessionStartDate)) <= Self.powerBoundaryTolerance {
                boundary = .stretchStarted
            } else if wasSampling {
                boundary = nil
            } else {
                boundary = .coverageResumed
            }
            capturePowerObservation(for: currentID, boundary: boundary)
            // A stretch beginning now ends a quiet block; give it a last reading.
            if boundary == .stretchStarted, previousID == nil { seedAmbientPower(at: sampleTime, closing: true) }
        } else if powerCoverageLapsed {
            // Mains power may not produce another notification for hours after a wake.
            if let currentID {
                capturePowerObservation(for: currentID, boundary: .coverageResumed)
            } else if previousID == nil {
                seedAmbientPower(at: sampleTime)
            }
        } else if let currentID, case .running = engine.state, lastPowerState.isPaused {
            capturePowerObservation(for: currentID, boundary: nil)
        }
        powerCoverageLapsed = false
        lastPowerRecordID = currentID
        lastPowerState = engine.state
    }
    func beginNoteEditing(for recordID: UUID) {
        if sessionNoteDrafts[recordID] == nil {
            sessionNoteDrafts[recordID] = metadataArchive.metadata(for: recordID)?.note ?? ""
        }
        sessionNoteErrors.removeValue(forKey: recordID)
        expandedNoteEditorIDs.insert(recordID)
    }

    func setNoteDraft(_ text: String, for recordID: UUID) {
        sessionNoteDrafts[recordID] = text
    }

    func noteDraft(for recordID: UUID) -> String { sessionNoteDrafts[recordID] ?? "" }
    func noteError(for recordID: UUID) -> String? { sessionNoteErrors[recordID] }

    @discardableResult func saveNote(for recordID: UUID) -> Bool {
        let draft = sessionNoteDrafts[recordID] ?? ""
        switch metadataArchive.saveNote(draft, for: recordID) {
        case .saved:
            sessionNoteErrors.removeValue(forKey: recordID)
            expandedNoteEditorIDs.remove(recordID)
            sessionNoteDrafts.removeValue(forKey: recordID)
            if focusedNoteEditorID == recordID { focusedNoteEditorID = nil }
            storyProjectionCache.removeAll(keepingCapacity: true)
            storyProjectionCacheOrder.removeAll(keepingCapacity: true)
            insightReadingCache.removeAll(keepingCapacity: true)
            insightReadingCacheOrder.removeAll(keepingCapacity: true)
            insightFactsCache.removeAll(keepingCapacity: true)
            insightFactsCacheOrder.removeAll(keepingCapacity: true)
            awardsCache = nil
            objectWillChange.send()
            return true
        case .failed(let error):
            sessionNoteErrors[recordID] = error
            return false
        }
    }

    /// Saves every open note that says something new, for a quit. A blank
    /// draft is left alone: emptying a note takes Save, so a quit never
    /// erases one or writes an empty one. False when any write failed; that
    /// draft keeps its text and error, but nothing outlives the quit to show
    /// them.
    @discardableResult func saveNoteDraftsBeforeQuit() -> Bool {
        var allSaved = true
        for (recordID, draft) in sessionNoteDrafts {
            let saved = metadataArchive.metadata(for: recordID)?.note ?? ""
            guard draft != saved, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if !saveNote(for: recordID) { allSaved = false }
        }
        for (_, draft) in inlineDrafts.tomorrowIntentions.sorted(by: { $0.key < $1.key }) {
            guard let typed = draft.unsavedText else { continue }
            guard let target = FinishLine.nextDay(after: draft.reviewedDay, calendar: periodCalendar) else { continue }
            if let existing = engine.store.firstThingTomorrow, existing.forDay > target { continue }
            if saveTomorrowIntention(typed, from: draft.reviewedDay) != .saved { allSaved = false }
        }
        return allSaved
    }

    @discardableResult func saveFocusedNote() -> Bool {
        guard let focusedNoteEditorID else { return false }
        return saveNote(for: focusedNoteEditorID)
    }

    @discardableResult func cancelNoteEditing(for recordID: UUID,
                                              discardingChanges: Bool = false) -> Bool {
        let saved = metadataArchive.metadata(for: recordID)?.note ?? ""
        let draft = sessionNoteDrafts[recordID] ?? saved
        guard discardingChanges || draft == saved else { return false }
        expandedNoteEditorIDs.remove(recordID)
        if focusedNoteEditorID == recordID { focusedNoteEditorID = nil }
        sessionNoteDrafts.removeValue(forKey: recordID)
        sessionNoteErrors.removeValue(forKey: recordID)
        return true
    }

    func refreshSessionMetadataRetention() {
        // Never prune sidecar metadata or drop ambient-power owners when
        // history or the correction journal could not be read — a transient
        // I/O error leaves `archive.records` empty and pruning would
        // permanently delete notes/power/splits. The same holds for a launch
        // that read only part of the history, or a later launch whose
        // set-aside copy could not be safely validated (`.holdAll`): those
        // records' notes, next steps, split links, summaries and readings wait
        // until history is whole.
        guard !engine.archive.isDegraded, !metadataArchive.isReadOnly, engine.decisionHistory.error == nil else { return }
        guard case .ids(let setAsideIDs) = engine.archive.setAsideRecordIDs else { return }
        var retained = Set(engine.archive.records.map(\.id))
        // On later launches too, while intact set-aside copies are still there.
        retained.formUnion(setAsideIDs)
        retained.formUnion(engine.retainedCorrectionRecordIDs)
        retained.formUnion(engine.decisionHistory.owedRecordIDs)
        retained.formUnion(sharingRemovals?.ids ?? [])
        retained.formUnion(sessionNoteDrafts.keys)
        retained.formUnion(expandedNoteEditorIDs)
        for transfer in pendingPowerTransfers {
            retained.insert(transfer.sourceID)
            retained.insert(transfer.destinationID)
        }
        retained.formUnion(pendingPowerObservations.map(\.recordID))
        if engine.state != .idle { retained.insert(engine.activeRecordID) }

        engine.archive.checkMissingHistory(using: metadataArchive, retaining: retained)
        guard !engine.archive.isDegraded else { return }

        // Retry after relaunch too. Keep the original sidecars until the idle
        // log has actually committed, including when the file is read-only.
        let pending = engine.store.pendingAmbientPowerOwners
        let discarded = pending.subtracting(retained)
        if !discarded.isEmpty {
            let samples = discarded.flatMap { metadataArchive.metadata(for: $0)?.power ?? [] }
            switch ambientPower.recover(samples, now: now()) {
            case .saved:
                engine.store.pendingAmbientPowerOwners = pending.intersection(retained)
            case .failed:
                retained.formUnion(pending)
            }
        }
        _ = metadataArchive.retain(recordIDs: retained)
        metadataArchive.eraseRemovedEntries()
    }

    func sessionMetadata(for recordID: UUID) -> SessionMetadata? {
        metadataArchive.metadata(for: recordID)
    }

    func powerMetadataError(for recordID: UUID) -> String? {
        if let error = pendingPowerObservations.lazy.compactMap({ pending in
            pending.recordID == recordID ? pending.lastError : nil
        }).first {
            return error
        }
        guard let transfer = pendingPowerTransfers.first,
              transfer.sourceID == recordID || transfer.destinationID == recordID
        else { return nil }
        return pendingPowerTransferError
    }

    func powerMetadataError(for recordIDs: [UUID]) -> String? {
        recordIDs.lazy.compactMap { self.powerMetadataError(for: $0) }.first
    }

    /// SessionDigest pairs each record with its own span. A late stop can
    /// leave readings in the gap before the next stretch of the same thread.
    func powerGroups(for recordIDs: [UUID], interval: DateInterval, spans: [DateInterval] = []) -> [[PowerObservation]] {
        var seen = Set<UUID>()
        return recordIDs.enumerated().compactMap { index, id in
            guard seen.insert(id).inserted else { return nil }
            let own = spans.count == recordIDs.count ? spans[index] : interval
            guard let span = interval.intersection(with: own) else { return [] }
            return metadataArchive.metadata(for: id)?.power.filter { $0.falls(in: span) } ?? []
        }
    }

    func powerSummary(for recordIDs: [UUID], interval: DateInterval, spans: [DateInterval] = []) -> PowerContextSummary? {
        powerSummary(groups: powerGroups(for: recordIDs, interval: interval, spans: spans), interval: interval)
    }

    func powerSummary(groups: [[PowerObservation]], interval: DateInterval) -> PowerContextSummary? {
        let observations = groups.flatMap { $0 }
        guard let summary = PowerContextSummary.make(observations: observations,
                                                     interval: interval) else { return nil }
        guard groups.count > 1 else { return summary }
        let covered = groups.filter { !$0.isEmpty }.count
        let qualification = covered == groups.count
            ? "Recorded across \(groups.count) stretches; gaps between stretches are not power coverage."
            : "Recorded for \(covered) of \(groups.count) stretches; coverage is partial."
        return PowerContextSummary(headline: summary.headline,
            detail: [qualification, summary.detail].compactMap { $0 }.joined(separator: " "),
            symbolName: summary.symbolName, lastReading: summary.lastReading)
    }
}
