import Foundation

/// A write-ahead journal for narrow corrections. The ordinary session file
/// remains an array, so existing readers and backups remain compatible.
final class DecisionHistory {
    enum Operation: String, Codable {
        case correction, endStretch, discardStretch, automaticSwitch, metadataOnly
        var updatesLiveState: Bool { self != .metadataOnly }
    }
    enum CommitResult {
        case saved, committedAwaitingFinalisation(String), refused(String)
        var didCommit: Bool {
            if case .refused = self { return false }; return true
        }
        var error: String? {
            switch self {
            case .saved: return nil
            case .committedAwaitingFinalisation(let error), .refused(let error): return error
            }
        }
    }
    /// Receipt identity has no authority over the live clock or pause state.
    struct MetadataCheckpoint: Codable {
        let generation: Int
        let awayDecisions: [AwayDecisionReceipt]
        init(_ state: PersistedState) {
            generation = state.correctionGeneration ?? 0
            awayDecisions = state.awayDecisions ?? state.awayDecision.map { [$0] } ?? []
        }
        private init(generation: Int, awayDecisions: [AwayDecisionReceipt]) {
            self.generation = generation
            self.awayDecisions = awayDecisions
        }
        func replacing(_ awayDecisions: [AwayDecisionReceipt]) -> MetadataCheckpoint {
            MetadataCheckpoint(generation: generation, awayDecisions: awayDecisions)
        }
        func applying(to state: PersistedState) -> PersistedState {
            var result = state
            result.correctionGeneration = generation
            let receipts = keepingUnfiled(state.awayDecisions ?? [])
            result.awayDecisions = receipts
            result.awayDecision = receipts.last
            return result
        }
        /// The committed receipts, and after them any unanswered question
        /// `live` holds from since: one whose session's end could not be saved
        /// yet is in no journal, and dropping it would drop the question.
        func keepingUnfiled(_ live: [AwayDecisionReceipt]) -> [AwayDecisionReceipt] {
            let filed = Set(awayDecisions.map(\.id))
            return awayDecisions + live.filter {
                !$0.isResolved && ($0.sequence ?? 0) > generation && !filed.contains($0.id)
            }
        }
    }
    struct Transaction: Codable {
        let id: UUID
        let before: PersistedState
        let after: PersistedState
        let removed: [SessionRecord]
        let added: [SessionRecord]
        let fieldsBefore: [SessionStoreCorrectionState]
        let fieldsAfter: [SessionStoreCorrectionState]
        /// Optional for sidecars written before durable retention was explicit.
        var retiredRecordIDs: Set<UUID>? = nil
        /// Missing means the earlier live-authoritative journal contract.
        var operation: Operation? = nil
        /// What the correction owes beyond the archive; it joins the document's once the records are in.
        var owed: [OwedWork]? = nil
        var updatesLiveState: Bool { operation?.updatesLiveState ?? true }
    }
    struct Document: Codable {
        var version = 1
        var checkpoint: PersistedState?
        var metadataCheckpoint: MetadataCheckpoint?
        var fields: [SessionStoreCorrectionState] = []
        var pending: Transaction?
        /// Work owed by corrections whose records are written, until the store says it is done. Missing in
        /// journals written before it, and ignored by a build that does not know it.
        var owed: [OwedWork]?
        /// Removed sessions whose Undo has run out, until every file that held one is known to be clear of it.
        /// Missing in journals written before it.
        var erasing: Set<UUID>?
    }
    private let url: URL
    private let writeOverride: (() -> String?)?
    private(set) var document = Document()
    private(set) var error: String?
    var metadata: MetadataCheckpoint? {
        document.metadataCheckpoint ?? document.checkpoint.map(MetadataCheckpoint.init)
    }
    /// `error` is left out: it refuses corrections (`reconcile`), but an
    /// ending with nothing to journal goes through the archive. With it in,
    /// a history file this build cannot read refused every Stop, Reset and
    /// long-away end, and every relaunch did the same.
    var requiresTerminalCheckpoint: Bool { metadata != nil || document.pending != nil }

    private struct Stamp: Decodable { let version: Int? }

    init(directory: URL, writeOverride: (() -> String?)? = nil, now: Date = Date()) {
        url = directory.appendingPathComponent("correction-history.json")
        self.writeOverride = writeOverride
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // Read I/O error (not bad JSON): leave the file untouched and read-only.
            self.error = "Correction history couldn't be read. \(error.localizedDescription.endingInFullStop) Its file was kept. Reopen Daybook to try again."
            return
        }
        // A newer build's file is left exactly as it is and nothing of it is
        // used; corrections stay refused until Daybook is updated.
        if let version = (try? JSONDecoder().decode(Stamp.self, from: data))?.version, version != 1 {
            error = "Correction history was written by a newer version of Daybook. Its file was kept. Update Daybook to read it."
            return
        }
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            // Set aside as the other archives do, and start from an empty
            // history. Read-only only when it cannot be moved.
            if UnreadableFile.setAside(url, prefix: "correction-history-corrupt-",
                                       pathExtension: "json", at: now) == nil {
                self.error = "Correction history couldn't be read. \(error.localizedDescription.endingInFullStop) Its file was kept. Reopen Daybook to try again."
            }
        }
    }

    /// No whole-archive snapshot: compare only the exact records this operation
    /// touches. Newer ordinary work is never replaced or removed by recovery.
    func reconcile(archive: SessionArchive) -> String? {
        if let error { return error }
        if archive.isReadOnly {
            return "Session history is read-only right now. No records were changed. Reopen Daybook to try again."
        }
        guard let pending = document.pending else { return nil }
        // Matching decides from which records are present. With records this
        // launch could not read, or an unresolved set-aside copy still beside
        // sessions.json, a transaction that adds nothing would match as
        // committed and one that removes nothing as rolled back, on no
        // evidence either way. It stays pending until the history reads whole.
        if archive.isHistoryIncomplete {
            if archive.hasSetAsideCopies {
                return "Session history has a set-aside recovery copy, so an unfinished correction was kept as it is. "
                    + "Check Recovery in Settings › Privacy & Data before trying again."
            }
            return "Session history couldn't be read in full, so an unfinished correction was kept as it is. "
                + "Reopen Daybook to try again."
        }
        let ids = Set((pending.removed + pending.added).map(\.id))
        let actual = archive.records.filter { ids.contains($0.id) }
        func matches(_ expected: [SessionRecord]) -> Bool {
            actual.count == expected.count && expected.allSatisfy { actual.contains($0) }
        }
        var next = document
        if matches(pending.added) {
            if pending.updatesLiveState { next.checkpoint = pending.after }
            next.metadataCheckpoint = MetadataCheckpoint(pending.after)
            next.fields = pending.fieldsAfter
            next.owed = Self.owing(next.owed, adding: pending.owed)
        } else if matches(pending.removed) {
            if pending.updatesLiveState { next.checkpoint = pending.before }
            next.metadataCheckpoint = MetadataCheckpoint(pending.before)
            next.fields = pending.fieldsBefore
        } else {
            return "A pending correction conflicts with newer changes. No records were replaced. Review the day, then try again."
        }
        next.pending = nil
        return save(next)
    }

    func commit(before: PersistedState, after: PersistedState,
                removing: [SessionRecord] = [], adding: [SessionRecord] = [],
                fields: [SessionStoreCorrectionState]? = nil,
                archive: SessionArchive, allowsEviction: Bool = false,
                operation: Operation = .correction, owing: [OwedWork] = []) -> CommitResult {
        if let failure = reconcile(archive: archive) { return .refused(failure) }
        // Capacity must be checked before journalling. Initial answers may
        // retain ordinary archive retention; historical corrections may not.
        if let failure = archive.validateEdit(removing: removing, adding: adding,
                                               allowsEviction: allowsEviction) { return .refused(failure) }
        let retired = allowsEviction ? archive.capacityRetirements(removing: removing, adding: adding) : []
        let retiredIDs = Set(retired.map(\.id)), removalIDs = Set(removing.map(\.id))
        let scopedRemovals = removing + archive.records.filter { retiredIDs.contains($0.id) && !removalIDs.contains($0.id) }
        let scopedAdditions = adding.filter { !retiredIDs.contains($0.id) }
        let scopedIDs = Set(scopedRemovals.map(\.id))
        let surviving = archive.records.filter { !scopedIDs.contains($0.id) } + scopedAdditions
        let retained = CorrectionRetention.applying(retired, to: after, fields: fields ?? document.fields, surviving: surviving)
        let transaction = Transaction(id: UUID(), before: before, after: retained.state,
            removed: scopedRemovals, added: scopedAdditions, fieldsBefore: document.fields,
            fieldsAfter: retained.fields, retiredRecordIDs: retiredIDs, operation: operation,
            owed: owing.isEmpty ? nil : owing)
        var prepared = document
        prepared.pending = transaction
        if let failure = save(prepared) { return .refused(failure) }
        if let failure = archive.edit(removing: scopedRemovals, adding: scopedAdditions) {
            return .refused(failure)
        }
        var committed = prepared
        if operation.updatesLiveState { committed.checkpoint = transaction.after }
        committed.metadataCheckpoint = MetadataCheckpoint(transaction.after)
        committed.fields = transaction.fieldsAfter
        committed.owed = Self.owing(committed.owed, adding: transaction.owed)
        committed.pending = nil
        if let failure = save(committed) { return .committedAwaitingFinalisation(failure) }
        return .saved
    }

    /// Work still owed by corrections whose records are written, oldest first: the document's, and what a
    /// transaction that is still pending carries when its records are already in. None while the history may be
    /// missing records: owed steps rewrite sidecar entries on the strength of records this launch may not see.
    func owed(in archive: SessionArchive) -> [OwedWork] {
        guard !archive.isHistoryIncomplete else { return [] }
        let finished = pendingAfterIsCommitted(in: archive) ? document.pending?.owed : nil
        return Self.owing(document.owed, adding: finished) ?? []
    }

    /// The summaries owed to `records` and not known to be saved yet (nil: it is to keep none), for reading alone.
    /// A step names its record and carries the whole summary, so unlike `owed(in:)` this answers while the
    /// history may be missing other records.
    func owedSummaries(of records: [UUID], in archive: SessionArchive) -> [UUID: SessionActivityShape?] {
        guard !owedRecordIDs.isDisjoint(with: records) else { return [:] }
        var work = document.owed ?? []
        if let pending = document.pending, let owed = pending.owed,
           pending.added.allSatisfy({ archive.records.contains($0) }) { work += owed }
        var summaries: [UUID: SessionActivityShape?] = [:]
        for step in work.flatMap(\.steps) {
            if case .summary(let record, let shape) = step, records.contains(record) {
                summaries.updateValue(shape, forKey: record)
            }
        }
        return summaries
    }

    /// The sidecar entries that work still owed must not outlive: retention keeps them.
    var owedRecordIDs: Set<UUID> {
        (document.owed ?? []).reduce(into: Set(document.pending?.owed?.flatMap(\.recordIDs) ?? [])) {
            $0.formUnion($1.recordIDs)
        }
    }

    /// Drops work the store has done. Nil when saved, or when none of it was in the document.
    func settle(_ ids: Set<UUID>) -> String? {
        guard let held = document.owed, held.contains(where: { ids.contains($0.id) }) else { return nil }
        var next = document
        let rest = held.filter { !ids.contains($0.id) }
        next.owed = rest.isEmpty ? nil : rest
        return save(next)
    }

    /// Saves receipts that were dated or erased, changing nothing they describe: the generation stays, so the
    /// live session is untouched. Refused while a change is unfinished, whose records decide what is kept.
    /// `erasing` names the sessions whose receipts go with this, in the same write: with the receipt gone,
    /// nothing else would say that another file still holds one.
    func replaceReceipts(fields: [SessionStoreCorrectionState],
                         awayDecisions: [AwayDecisionReceipt]? = nil, erasing: Set<UUID> = []) -> String? {
        if let error { return error }
        guard document.pending == nil else { return "An unfinished change comes first." }
        var next = document
        next.fields = fields
        if !erasing.isEmpty { next.erasing = erasing.union(next.erasing ?? []) }
        if let awayDecisions {
            next.metadataCheckpoint = next.metadataCheckpoint?.replacing(awayDecisions)
            if let checkpoint = next.checkpoint {
                let ids = Set(awayDecisions.map(\.id))
                let held = MetadataCheckpoint(checkpoint).awayDecisions.filter { ids.contains($0.id) }
                next.checkpoint?.awayDecisions = held
                next.checkpoint?.awayDecision = held.last
            }
        }
        return save(next)
    }

    /// Nothing holds the sessions being erased any more.
    func finishErasing() -> String? {
        if let error { return error }
        guard document.erasing != nil else { return nil }
        var next = document
        next.erasing = nil
        return save(next)
    }

    private static func owing(_ held: [OwedWork]?, adding more: [OwedWork]?) -> [OwedWork]? {
        let kept = held ?? []
        let added = (more ?? []).filter { work in !kept.contains { $0.id == work.id } }
        return kept.isEmpty && added.isEmpty ? nil : kept + added
    }

    /// Whether the pending transaction's records are in the archive. Never while the history may be missing
    /// records: an empty `added` would match an archive that simply could not be read.
    func pendingAfterIsCommitted(in archive: SessionArchive) -> Bool {
        guard !archive.isHistoryIncomplete, let pending = document.pending else { return false }
        let ids = Set((pending.removed + pending.added).map(\.id))
        let actual = archive.records.filter { ids.contains($0.id) }
        return actual.count == pending.added.count && pending.added.allSatisfy { actual.contains($0) }
    }

    func committedMetadata(in archive: SessionArchive) -> MetadataCheckpoint? {
        if pendingAfterIsCommitted(in: archive), let pending = document.pending {
            return MetadataCheckpoint(pending.after)
        }
        return metadata
    }

    private func save(_ next: Document) -> String? {
        if let failure = writeOverride?() { return failure }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            document = next
            return nil
        } catch { return "Correction history couldn't be saved. \(error.localizedDescription.endingInFullStop) Check free space and folder access, then try again." }
    }
}
