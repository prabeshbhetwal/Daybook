import Foundation

/// A project as Ask reads it: its name and the stretches assigned to it.
struct AskProject {
    let name: String
    let recordIDs: Set<UUID>
}

/// Projects in Ask. The sessions of a project are the ones its history sheet
/// lists, decided by the same ownership rules; reading them writes nothing.
extension SessionStore {
    /// The project the words name, as "website" or "the Website project", or nil.
    /// Projects that share a name are read as one.
    func askProject(_ words: String) -> AskProject? {
        let archive = projectHistoryArchive
        guard !archive.projects.isEmpty else { return nil }
        let wanted = Self.askProjectNames(words)
        let named = archive.projects.filter { project in
            let name = SearchWords.words(in: project.name).joined(separator: " ")
            return !name.isEmpty && wanted.contains(name)
        }
        guard let first = named.first else { return nil }
        let records = engine.archive.records
        let ids = Set(named.map(\.id))
        let recordsByID = ProjectHistoryAccounting.recordsByID(records) ?? [:]
        let grouped = ProjectHistoryAccounting.grouped(records)
        var claimed = Set(archive.document.assignments.flatMap(\.recordIDs))
        var owned = Set<UUID>()
        for assignment in archive.document.assignments {
            let stretches = ProjectHistoryAccounting.ownedRecordIDs(
                for: assignment, recordsByID: recordsByID, grouped: grouped, claimed: claimed)
            claimed.formUnion(stretches)
            if ids.contains(assignment.projectID) { owned.formUnion(stretches) }
        }
        return AskProject(name: first.name, recordIDs: owned)
    }

    /// The words as they are, and without a "the" or "project" around the name.
    private static func askProjectNames(_ words: String) -> Set<String> {
        var name = SearchWords.words(in: words)
        var names: Set<String> = [name.joined(separator: " ")]
        if name.count > 1, name.first == "the" { name.removeFirst() }
        if name.count > 1, name.last == "project" {
            name.removeLast()
        } else if name.count > 1, name.first == "project" {
            name.removeFirst()
        }
        names.insert(name.joined(separator: " "))
        return names
    }

    /// The sessions the words find: those assigned to the project they name,
    /// as its totals count them, or else those that match them. Newest first.
    func askMatches(_ words: String, in range: AskRange) -> [AskClip] {
        let interval = askInterval(range)
        return askProject(words).map { askHits(ownedBy: $0.recordIDs, within: interval) }
            ?? askHits(matching: HistoryFilter(query: words), within: interval)
    }

    /// Whether the session running now carries on one assigned to the project.
    func askRunningIsIn(_ project: AskProject) -> Bool {
        engine.archive.records.contains { $0.threadID == engine.activeThreadID && project.recordIDs.contains($0.id) }
    }
}
