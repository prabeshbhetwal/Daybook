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

    /// The sessions the words find: those that match them, and when the words
    /// name a project, those assigned to it whatever they are called. Newest first.
    func askMatches(_ words: String, in range: AskRange) -> [AskClip] {
        let interval = askInterval(range)
        let found = askHits(matching: HistoryFilter(query: words), within: interval)
        guard let project = askProject(words) else { return found }
        struct Row: Hashable {
            let thread: UUID
            let day: Date
        }
        let rows = Set(found.map { Row(thread: $0.hit.threadID, day: $0.hit.day) })
        let assigned = askHits(ownedBy: project.recordIDs, within: interval)
            .filter { !rows.contains(Row(thread: $0.hit.threadID, day: $0.hit.day)) }
        return (found + assigned).sorted { ($0.hit.day, $0.hit.start) > ($1.hit.day, $1.hit.start) }
    }
}
