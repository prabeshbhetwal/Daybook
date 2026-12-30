import Foundation

/// What this Mac must remember for personal sync once the sessions themselves are gone: which ones were
/// removed, so the other Mac's copy does not bring them back, and which disagreements were settled, so they
/// are not asked again. Identifiers, dates and one-way fingerprints only, never a name or a note.
final class SharingMemory {
    static let fileName = "sharing-state.json"
    static let setAsidePrefix = "sharing-state-unreadable-"
    /// The newest of each are kept, which bounds the file and what a send carries.
    static let limit = 5_000

    /// Cleanup must survive a newer import replacing the last Undo. Keep no
    /// user text, and never evict unfinished cleanup at the sync history limit.
    struct Cleanup: Codable, Equatable {
        var id: UUID
        var threadID: UUID
        var removedAt: Date
    }

    private struct Document: Codable, Equatable {
        var version = 1
        var removed: [SharingWorkspace.RemovedSession] = []
        var settled: [String] = []
        var cleanup: [Cleanup]?
    }

    private let directory: URL
    private var fileURL: URL { directory.appendingPathComponent(Self.fileName) }
    private var document = Document()
    /// A file from a newer version, or one that could not be read or kept aside, is never written over.
    private(set) var isReadOnly = false

    init(directory: URL) {
        self.directory = directory
        load()
    }

    var removed: [SharingWorkspace.RemovedSession] { document.removed }
    var removedIDs: Set<UUID> { Set(document.removed.map(\.id)) }
    var settled: Set<String> { Set(document.settled) }
    var cleanup: [Cleanup] { document.cleanup ?? [] }

    /// Remembers sessions whose removal can no longer be undone. True once it is on disk, or when nothing
    /// needs it: no sync folder was ever chosen, so no other Mac has a copy to bring back.
    func remember(removals: [SessionStoreCorrectionState], at moment: Date) -> Bool {
        guard syncsWithAnotherMac else { return true }
        return remember(removals.flatMap { removal in
            (removal.removedRecords ?? []).map {
                SharingWorkspace.RemovedSession($0, removedAt: removal.removedAt ?? moment)
            }
        })
    }

    @discardableResult
    func remember(_ sessions: [SharingWorkspace.RemovedSession]) -> Bool {
        change { document in
            let ids = Set(sessions.map(\.id))
            document.removed.removeAll { ids.contains($0.id) }
            document.removed.append(contentsOf: sessions)
        }
    }

    /// One replayable write for every decision made by Apply or Undo. A
    /// refusal leaves the pending import in charge of retrying this change.
    func apply(_ receipt: SharingWorkspace.UndoReceipt, reversing: Bool, cleanup: [Cleanup]) -> Bool {
        guard !isReadOnly else { return false }
        let removed = receipt.removed ?? []
        let returned = Set((reversing ? removed : receipt.added).map(\.id))
        let marks = reversing ? (receipt.priorRemovals ?? []) : removed.map {
            SharingWorkspace.RemovedSession($0, removedAt: receipt.appliedAt)
        }
        let replacing = returned.union(marks.map(\.id))
        let keys = receipt.settledConflicts ?? []
        return change { document in
            document.removed.removeAll { replacing.contains($0.id) }
            document.removed.append(contentsOf: marks)
            if reversing {
                let undone = Set(keys)
                document.settled.removeAll { undone.contains($0) }
            } else {
                var known = Set(document.settled)
                document.settled.append(contentsOf: keys.filter { known.insert($0).inserted })
            }
            let remaining = reversing ? cleanup.filter { !returned.contains($0.id) } : cleanup
            document.cleanup = remaining.isEmpty ? nil : remaining
        }
    }

    func finishCleanup(_ ids: Set<UUID>) -> Bool {
        change { document in
            document.cleanup?.removeAll { ids.contains($0.id) }
            if document.cleanup?.isEmpty == true { document.cleanup = nil }
        }
    }

    @discardableResult
    func settle(_ keys: [String]) -> Bool {
        change { document in
            let known = Set(document.settled)
            document.settled.append(contentsOf: keys.filter { !known.contains($0) })
        }
    }

    private var syncsWithAnotherMac: Bool {
        switch SharingWorkspaceFiles.loadSettings(from: directory) {
        case .missing: return false
        case .loaded(let settings): return settings.personalFolderPath != nil || settings.personalFolderBookmark != nil
        case .failed: return true
        }
    }

    private func change(_ edit: (inout Document) -> Void) -> Bool {
        var candidate = document
        edit(&candidate)
        candidate.removed = Array(candidate.removed.suffix(Self.limit))
        candidate.settled = Array(candidate.settled.suffix(Self.limit))
        guard candidate != document else { return true }
        guard !isReadOnly, write(candidate) else { return false }
        document = candidate
        return true
    }

    private func write(_ candidate: Document) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(candidate).write(to: fileURL, options: .atomic)
            return true
        } catch {
            Diagnostics.log("sync memory not saved: \(error)")
            return false
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let data = try? Data(contentsOf: fileURL), (SavedVersion.read(in: data) ?? 1) == 1 else {
            isReadOnly = true
            Diagnostics.log("sync memory could not be read, or a newer version wrote it; left as it is")
            return
        }
        if let whole = try? JSONDecoder().decode(Document.self, from: data) {
            document = whole
            return
        }
        let cleanup = SalvagedList<Cleanup>("cleanup", in: data).records
        let readable = Document(removed: SalvagedList<SharingWorkspace.RemovedSession>("removed", in: data).records,
                                settled: SalvagedList<String>("settled", in: data).records,
                                cleanup: cleanup.isEmpty ? nil : cleanup)
        document = readable
        let failure = UnreadableFile.recover(fileURL, prefix: Self.setAsidePrefix, at: Date()) {
            write(readable) ? nil : "It could not be saved."
        }
        isReadOnly = failure != nil
    }
}
