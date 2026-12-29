import Foundation

/// Local project history in `project-history.json` beside the session archive.
/// Nothing here is transmitted. A read I/O error leaves the file untouched and
/// the archive read-only; a newer version stays read-only without being moved;
/// corrupt JSON is set aside the way the other archives do, and stays
/// read-only only when that move fails.
final class ProjectHistoryArchive {
    static let fileName = "project-history.json"
    private static let projectOnlyVersion = 1
    static let version = 2
    static let supportedVersions = projectOnlyVersion...version

    struct Document: Codable, Equatable {
        var version: Int
        var projects: [ProjectHistoryProject]
        var assignments: [ProjectHistoryAssignment]
        var work: [ProjectHistoryWorkItem]
        var notes: [ProjectHistoryNote]
        var accomplishments: [ProjectHistoryAccomplishment]
        var dismissedSuggestions: [ProjectHistorySuggestionKey]
        var lastUndo: ProjectHistoryUndo?
        /// Absent in files from before offers could be taken together.
        var undoBatch: ProjectHistoryUndoBatch?
        var dayAccomplishments: [DayReviewAccomplishment]?
        var addedSuggestedProject: UUID?
    }

    private struct VersionStamp: Codable {
        let version: Int
    }

    private let directory: URL
    private let fileURL: URL
    private let now: () -> Date
    private let writeOverride: ((Data) -> String?)?
    private(set) var document: Document
    private(set) var loadFailure: String?
    private(set) var lastWriteError: String?
    private(set) var integrityFailure: String?
    private(set) var revision = 0
    private var factCache: (sessions: Int, catalogue: UInt64, facts: [ProjectHistorySessionFact], folded: [UUID: String])?

    var isReadOnly: Bool { loadFailure != nil }

    init(directory: URL,
         now: @escaping () -> Date = Date.init,
         writeOverride: ((Data) -> String?)? = nil) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(Self.fileName)
        self.now = now
        self.writeOverride = writeOverride
        self.document = Self.emptyDocument
        load()
    }

    static var emptyDocument: Document {
        Document(version: projectOnlyVersion, projects: [], assignments: [], work: [], notes: [],
                 accomplishments: [], dismissedSuggestions: [], lastUndo: nil)
    }

    var projects: [ProjectHistoryProject] {
        document.projects.sorted {
            if $0.archived != $1.archived { return !$0.archived && $1.archived }
            return $0.createdAt == $1.createdAt
                ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                : $0.createdAt > $1.createdAt
        }
    }

    func project(id: UUID) -> ProjectHistoryProject? {
        document.projects.first { $0.id == id }
    }

    func assignment(threadID: UUID) -> ProjectHistoryAssignment? {
        document.assignments.first { $0.threadID == threadID }
    }

    func assignment(containing recordIDs: [UUID]) -> ProjectHistoryAssignment? {
        let wanted = Set(recordIDs)
        return document.assignments.first { !wanted.isDisjoint(with: $0.recordIDs) }
    }

    func assignments(for projectID: UUID) -> [ProjectHistoryAssignment] {
        document.assignments.filter { $0.projectID == projectID }
    }

    func work(for projectID: UUID) -> [ProjectHistoryWorkItem] {
        document.work.filter { $0.projectID == projectID }
            .sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }

    func notes(for projectID: UUID) -> [ProjectHistoryNote] {
        document.notes.filter { $0.projectID == projectID }
            .sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }

    func accomplishments(for projectID: UUID) -> [ProjectHistoryAccomplishment] {
        document.accomplishments.filter { $0.projectID == projectID }
            .sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }

    /// What Undo would take back, oldest first.
    var undoSteps: [ProjectHistoryUndo] {
        guard let last = document.lastUndo else { return [] }
        if let batch = document.undoBatch, batch.last == last { return batch.earlier + [last] }
        return [last]
    }

    var undoTitle: String? {
        if document.addedSuggestedProject != nil { return "Undo project addition" }
        let steps = undoSteps
        guard let last = steps.last else { return nil }
        guard steps.count > 1 else { return last.title }
        if case .dismissedSuggestion = last { return "Undo \(steps.count) dismissals" }
        return "Undo \(steps.count) assignments"
    }

    var dismissed: Set<ProjectHistorySuggestionKey> {
        Set(document.dismissedSuggestions)
    }

    @discardableResult
    func createProject(name: String) -> ProjectHistoryProject? {
        guard let cleaned = ProjectHistoryText.cleaned(name, limit: ProjectHistoryLimits.name) else {
            lastWriteError = ProjectHistoryText.exceeds(name, limit: ProjectHistoryLimits.name)
                ? "A project name can be at most \(ProjectHistoryLimits.name) characters."
                : "Enter a project name."
            return nil
        }
        let project = ProjectHistoryProject(name: cleaned, createdAt: now())
        var next = document
        next.projects.append(project)
        return commit(next) ? project : nil
    }

    /// Creates the project and files its matching sessions in one write.
    func addSuggestedProject(name: String, sessions: [ProjectHistorySessionFact]) -> Bool {
        guard let name = ProjectHistoryText.cleaned(name, limit: ProjectHistoryLimits.name),
              !projects.contains(where: { ProjectHistoryText.folded($0.name) == ProjectHistoryText.folded(name) }),
              sessions.allSatisfy({ assignment(threadID: $0.threadID) == nil
                  && assignment(containing: $0.recordIDs) == nil }) else {
            lastWriteError = "This suggestion changed. Choose it again to use the latest sessions."
            return false
        }
        let project = ProjectHistoryProject(name: name, createdAt: now())
        var next = document
        next.projects.append(project)
        next.assignments.append(contentsOf: sessions.map {
            ProjectHistoryAssignment(threadID: $0.threadID, projectID: project.id,
                                     assignedAt: project.createdAt, recordIDs: $0.recordIDs)
        })
        next.lastUndo = nil
        next.undoBatch = nil
        next.addedSuggestedProject = project.id
        return commit(next, keepingSuggestedProjectUndo: true)
    }

    func undoSuggestedProject() -> Bool? {
        guard let id = document.addedSuggestedProject else { return nil }
        var next = document
        next.projects.removeAll { $0.id == id }
        next.assignments.removeAll { $0.projectID == id }
        return commit(next)
    }

    @discardableResult
    func renameProject(id: UUID, name: String) -> Bool {
        guard let cleaned = ProjectHistoryText.cleaned(name, limit: ProjectHistoryLimits.name),
              let index = document.projects.firstIndex(where: { $0.id == id }) else {
            lastWriteError = ProjectHistoryText.exceeds(name, limit: ProjectHistoryLimits.name)
                ? "A project name can be at most \(ProjectHistoryLimits.name) characters."
                : "Enter a project name."
            return false
        }
        var next = document
        next.projects[index].name = cleaned
        return commit(next)
    }

    @discardableResult
    func setProjectArchived(id: UUID, archived: Bool) -> Bool {
        guard let index = document.projects.firstIndex(where: { $0.id == id }) else { return false }
        var next = document
        next.projects[index].archived = archived
        return commit(next)
    }

    /// Removes the project and every assignment, work item, note and
    /// accomplishment that belonged only to it. Session records stay.
    /// Undo that named this project is cleared so it cannot fail forever.
    @discardableResult
    func deleteProject(id: UUID) -> Bool {
        guard document.projects.contains(where: { $0.id == id }) else { return false }
        var next = document
        next.projects.removeAll { $0.id == id }
        next.assignments.removeAll { $0.projectID == id }
        next.work.removeAll { $0.projectID == id }
        next.notes.removeAll { $0.projectID == id }
        next.accomplishments.removeAll { $0.projectID == id }
        next.dismissedSuggestions.removeAll { $0.projectID == id }
        if next.lastUndo?.references(projectID: id) == true {
            next.lastUndo = nil
        }
        if case .assigned(let threadID, _, _)? = next.lastUndo,
           !next.assignments.contains(where: { $0.threadID == threadID }) {
            next.lastUndo = nil
        }
        return commit(next)
    }

    @discardableResult
    func assign(threadID: UUID, to projectID: UUID, recordIDs: [UUID], undo: ProjectHistoryUndo?) -> Bool {
        guard document.projects.contains(where: { $0.id == projectID && !$0.archived }) else {
            lastWriteError = document.projects.contains(where: { $0.id == projectID && $0.archived })
                ? "Unarchive this project before assigning sessions."
                : "That project is no longer available."
            return false
        }
        var next = document
        let previous = next.assignments.first { $0.threadID == threadID }
            ?? next.assignments.first { !Set($0.recordIDs).isDisjoint(with: recordIDs) }
        next.assignments.removeAll {
            $0.threadID == threadID || !Set($0.recordIDs).isDisjoint(with: recordIDs)
        }
        next.assignments.append(ProjectHistoryAssignment(
            threadID: threadID, projectID: projectID, assignedAt: now(), recordIDs: recordIDs))
        next.lastUndo = undo ?? .assigned(threadID: threadID, recordIDs: recordIDs, previous: previous)
        return commit(next)
    }

    /// Files several sessions under a project in one write, undone together.
    @discardableResult
    func assignAll(_ sessions: [(threadID: UUID, recordIDs: [UUID])], to projectID: UUID) -> Bool {
        guard document.projects.contains(where: { $0.id == projectID && !$0.archived }) else {
            lastWriteError = "That project is no longer available."
            return false
        }
        var next = document
        var steps: [ProjectHistoryUndo] = []
        for session in sessions {
            let ids = Set(session.recordIDs)
            let previous = next.assignments.first { $0.threadID == session.threadID }
                ?? next.assignments.first { !ids.isDisjoint(with: $0.recordIDs) }
            next.assignments.removeAll {
                $0.threadID == session.threadID || !ids.isDisjoint(with: $0.recordIDs)
            }
            next.assignments.append(ProjectHistoryAssignment(
                threadID: session.threadID, projectID: projectID, assignedAt: now(),
                recordIDs: session.recordIDs))
            steps.append(.acceptedSuggestion(projectID: projectID, threadID: session.threadID,
                                             recordIDs: session.recordIDs, previous: previous))
        }
        return commit(next, undoing: steps)
    }

    @discardableResult
    func dismissAll(projectID: UUID, threadIDs: [UUID]) -> Bool {
        var next = document
        var steps: [ProjectHistoryUndo] = []
        for threadID in threadIDs {
            let key = ProjectHistorySuggestionKey(projectID: projectID, threadID: threadID)
            if !next.dismissedSuggestions.contains(key) {
                next.dismissedSuggestions.append(key)
            }
            steps.append(.dismissedSuggestion(projectID: projectID, threadID: threadID))
        }
        return commit(next, undoing: steps)
    }

    private func commit(_ candidate: Document, undoing steps: [ProjectHistoryUndo]) -> Bool {
        guard let last = steps.last else { return false }
        var next = candidate
        next.lastUndo = last
        next.undoBatch = steps.count > 1
            ? ProjectHistoryUndoBatch(last: last, earlier: Array(steps.dropLast())) : nil
        return commit(next)
    }

    /// Changes only the fields given.
    @discardableResult
    func updateWork(id: UUID, date: Date?, title: String?, detail: String?) -> Bool {
        guard let index = document.work.firstIndex(where: { $0.id == id }) else {
            lastWriteError = Self.entryGone
            return false
        }
        var next = document
        if let date { next.work[index].date = date }
        if let title {
            guard let cleaned = ProjectHistoryText.cleaned(title, limit: ProjectHistoryLimits.title) else {
                lastWriteError = ProjectHistoryText.exceeds(title, limit: ProjectHistoryLimits.title)
                    ? "A work title can be at most \(ProjectHistoryLimits.title) characters."
                    : "Enter what was done."
                return false
            }
            next.work[index].title = cleaned
        }
        if let detail {
            if ProjectHistoryText.exceeds(detail, limit: ProjectHistoryLimits.body) {
                lastWriteError = "Work detail can be at most \(ProjectHistoryLimits.body) characters."
                return false
            }
            next.work[index].detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return commit(next)
    }

    @discardableResult
    func updateNote(id: UUID, date: Date?, text: String?) -> Bool {
        guard let index = document.notes.firstIndex(where: { $0.id == id }) else {
            lastWriteError = Self.entryGone
            return false
        }
        var next = document
        if let date { next.notes[index].date = date }
        if let text {
            guard let cleaned = ProjectHistoryText.cleaned(text, limit: ProjectHistoryLimits.body) else {
                lastWriteError = ProjectHistoryText.exceeds(text, limit: ProjectHistoryLimits.body)
                    ? "A note can be at most \(ProjectHistoryLimits.body) characters."
                    : "Enter a note."
                return false
            }
            next.notes[index].text = cleaned
        }
        return commit(next)
    }

    @discardableResult
    func updateAccomplishment(id: UUID, date: Date?, title: String?) -> Bool {
        guard let index = document.accomplishments.firstIndex(where: { $0.id == id }) else {
            lastWriteError = Self.entryGone
            return false
        }
        var next = document
        if let date { next.accomplishments[index].date = date }
        if let title {
            guard let cleaned = ProjectHistoryText.cleaned(title, limit: ProjectHistoryLimits.title) else {
                lastWriteError = ProjectHistoryText.exceeds(title, limit: ProjectHistoryLimits.title)
                    ? "An accomplishment can be at most \(ProjectHistoryLimits.title) characters."
                    : "Enter what was finished."
                return false
            }
            next.accomplishments[index].title = cleaned
        }
        return commit(next)
    }

    private static let entryGone = "That entry has been removed, so the change was not saved."

    @discardableResult
    func unassign(threadID: UUID, recordIDs: [UUID] = [], recordUndo: Bool = true) -> Bool {
        let current = document.assignments.first { $0.threadID == threadID }
            ?? document.assignments.first { !Set($0.recordIDs).isDisjoint(with: recordIDs) }
        guard let current else { return false }
        var next = document
        next.assignments.removeAll { $0.threadID == current.threadID && $0.projectID == current.projectID }
        if recordUndo {
            next.lastUndo = .unassigned(current)
        }
        return commit(next)
    }

    func cachedFacts(records: [SessionRecord], sessionRevision: Int, catalogue: UInt64) -> (facts: [ProjectHistorySessionFact], folded: [UUID: String]) {
        if let cached = factCache, cached.sessions == sessionRevision, cached.catalogue == catalogue {
            return (cached.facts, cached.folded)
        }
        let facts = ProjectHistoryAccounting.allFacts(records: records)
        let folded = ProjectHistoryAccounting.foldedNames(for: facts)
        factCache = (sessionRevision, catalogue, facts, folded)
        return (facts, folded)
    }

    /// After a scoped rename or Undo, keep record-level ownership. Ambiguous
    /// reunions and duplicate record IDs are left unchanged and reported.
    @discardableResult
    func reconcile(records: [SessionRecord]) -> Bool {
        integrityFailure = nil
        guard let recordsByID = ProjectHistoryAccounting.recordsByID(records) else {
            integrityFailure = "Session history has duplicate record identities. Project assignments were left unchanged."
            return false
        }
        if ProjectHistoryAccounting.reuniteConflict(assignments: document.assignments, recordsByID: recordsByID) {
            integrityFailure = "Two projects own stretches that now share a session. Assignments were left unchanged."
            return false
        }
        let grouped = ProjectHistoryAccounting.grouped(records)
        // Reserve every explicit owner before inferring continuations.
        var claimed = Set(document.assignments.flatMap(\.recordIDs))
        var next: [ProjectHistoryAssignment] = []
        for assignment in document.assignments {
            let owned = ProjectHistoryAccounting.ownedRecordIDs(
                for: assignment, recordsByID: recordsByID, grouped: grouped, claimed: claimed)
            claimed.formUnion(owned)
            if owned.isEmpty {
                next.append(assignment)
                continue
            }
            let threads = ProjectHistoryAccounting.threads(of: owned, recordsByID: recordsByID)
            let missing = assignment.recordIDs.filter { recordsByID[$0] == nil }
            for (index, thread) in threads.enumerated() {
                var ids = owned.filter { recordsByID[$0]?.threadID == thread }
                if index == 0 { ids.append(contentsOf: missing) }
                next.append(ProjectHistoryAssignment(
                    threadID: thread, projectID: assignment.projectID,
                    assignedAt: assignment.assignedAt, recordIDs: ids))
            }
        }
        guard next != document.assignments else { return true }
        var document = self.document
        document.assignments = next
        return commit(document)
    }

    @discardableResult
    func dismissSuggestion(projectID: UUID, threadID: UUID) -> Bool {
        let key = ProjectHistorySuggestionKey(projectID: projectID, threadID: threadID)
        var next = document
        if !next.dismissedSuggestions.contains(key) {
            next.dismissedSuggestions.append(key)
        }
        next.lastUndo = .dismissedSuggestion(projectID: projectID, threadID: threadID)
        return commit(next)
    }

    @discardableResult
    func addWork(projectID: UUID, date: Date, title: String, detail: String) -> ProjectHistoryWorkItem? {
        guard document.projects.contains(where: { $0.id == projectID }) else { return nil }
        guard let cleaned = ProjectHistoryText.cleaned(title, limit: ProjectHistoryLimits.title) else {
            lastWriteError = ProjectHistoryText.exceeds(title, limit: ProjectHistoryLimits.title)
                ? "A work title can be at most \(ProjectHistoryLimits.title) characters."
                : "Enter what was done."
            return nil
        }
        if ProjectHistoryText.exceeds(detail, limit: ProjectHistoryLimits.body) {
            lastWriteError = "Work detail can be at most \(ProjectHistoryLimits.body) characters."
            return nil
        }
        let detailText = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = ProjectHistoryWorkItem(projectID: projectID, date: date, title: cleaned, detail: detailText)
        var next = document
        next.work.append(item)
        return commit(next) ? item : nil
    }

    @discardableResult
    func deleteWork(id: UUID) -> Bool {
        guard let item = document.work.first(where: { $0.id == id }) else { return false }
        var next = document
        next.work.removeAll { $0.id == id }
        next.lastUndo = .deletedWork(item)
        return commit(next)
    }

    @discardableResult
    func addNote(projectID: UUID, date: Date, text: String) -> ProjectHistoryNote? {
        guard document.projects.contains(where: { $0.id == projectID }) else { return nil }
        guard let cleaned = ProjectHistoryText.cleaned(text, limit: ProjectHistoryLimits.body) else {
            lastWriteError = ProjectHistoryText.exceeds(text, limit: ProjectHistoryLimits.body)
                ? "A note can be at most \(ProjectHistoryLimits.body) characters."
                : "Enter a note."
            return nil
        }
        let note = ProjectHistoryNote(projectID: projectID, date: date, text: cleaned)
        var next = document
        next.notes.append(note)
        return commit(next) ? note : nil
    }

    @discardableResult
    func deleteNote(id: UUID) -> Bool {
        guard let note = document.notes.first(where: { $0.id == id }) else { return false }
        var next = document
        next.notes.removeAll { $0.id == id }
        next.lastUndo = .deletedNote(note)
        return commit(next)
    }

    @discardableResult
    func addAccomplishment(projectID: UUID, date: Date, title: String) -> ProjectHistoryAccomplishment? {
        guard document.projects.contains(where: { $0.id == projectID }) else { return nil }
        guard let cleaned = ProjectHistoryText.cleaned(title, limit: ProjectHistoryLimits.title) else {
            lastWriteError = ProjectHistoryText.exceeds(title, limit: ProjectHistoryLimits.title)
                ? "An accomplishment can be at most \(ProjectHistoryLimits.title) characters."
                : "Enter what was finished."
            return nil
        }
        let item = ProjectHistoryAccomplishment(projectID: projectID, date: date, title: cleaned)
        var next = document
        next.accomplishments.append(item)
        return commit(next) ? item : nil
    }

    func saveDayAccomplishment(id: UUID, day: String, title: String) -> Bool {
        guard let cleaned = cleanedDayTitle(title) else { return false }
        let item = DayReviewAccomplishment(id: id, day: day, title: cleaned)
        var next = document
        var items = next.dayAccomplishments ?? []
        if let index = items.firstIndex(where: { $0.id == id }) {
            if items[index] == item { return true }
            lastWriteError = "That accomplishment has changed."
            return false
        }
        items.append(item)
        next.dayAccomplishments = items
        return commit(next)
    }

    func changeDayAccomplishment(_ original: DayReviewAccomplishment, title: String?) -> Bool {
        var items = document.dayAccomplishments ?? []
        guard let index = items.firstIndex(where: { $0.id == original.id }), items[index] == original else {
            lastWriteError = "That accomplishment changed. Reopen it before editing."
            return false
        }
        let replacement: DayReviewAccomplishment?
        if let title {
            guard let cleaned = cleanedDayTitle(title) else { return false }
            guard cleaned != original.title else { return true }
            let edited = DayReviewAccomplishment(id: original.id, day: original.day, title: cleaned)
            items[index] = edited
            replacement = edited
        } else {
            items.remove(at: index)
            replacement = nil
        }
        var next = document
        next.dayAccomplishments = items
        next.lastUndo = .changedDayAccomplishment(original: original, replacement: replacement, index: index)
        return commit(next)
    }

    private func cleanedDayTitle(_ title: String) -> String? {
        if let cleaned = ProjectHistoryText.cleaned(title, limit: ProjectHistoryLimits.title) { return cleaned }
        lastWriteError = ProjectHistoryText.exceeds(title, limit: ProjectHistoryLimits.title)
            ? "An accomplishment can be at most \(ProjectHistoryLimits.title) characters."
            : "Enter what was finished."
        return nil
    }

    @discardableResult
    func deleteAccomplishment(id: UUID) -> Bool {
        guard let item = document.accomplishments.first(where: { $0.id == id }) else { return false }
        var next = document
        next.accomplishments.removeAll { $0.id == id }
        next.lastUndo = .deletedAccomplishment(item)
        return commit(next)
    }

    @discardableResult
    func applyUndo(_ undo: ProjectHistoryUndo) -> Bool {
        var next = document
        let together = next.undoBatch.flatMap { $0.last == undo ? $0.earlier : nil } ?? []
        for step in ([undo] + together.reversed()) {
        switch step {
        case .acceptedSuggestion(_, let threadID, let recordIDs, let previous):
            restore(previous, replacingThread: threadID, recordIDs: recordIDs, into: &next)
        case .assigned(let threadID, let recordIDs, let previous):
            restore(previous, replacingThread: threadID, recordIDs: recordIDs, into: &next)
        case .dismissedSuggestion(let projectID, let threadID):
            next.dismissedSuggestions.removeAll { $0.projectID == projectID && $0.threadID == threadID }
        case .unassigned(let assignment):
            guard next.projects.contains(where: { $0.id == assignment.projectID }) else {
                lastWriteError = "That project is no longer available, so Undo cannot restore the assignment."
                next.lastUndo = nil
                _ = commit(next)
                return false
            }
            next.assignments.removeAll { $0.threadID == assignment.threadID }
            next.assignments.append(assignment)
        case .deletedWork(let item):
            if !next.work.contains(where: { $0.id == item.id }) { next.work.append(item) }
        case .deletedNote(let note):
            if !next.notes.contains(where: { $0.id == note.id }) { next.notes.append(note) }
        case .deletedAccomplishment(let item):
            if !next.accomplishments.contains(where: { $0.id == item.id }) { next.accomplishments.append(item) }
        case .changedDayAccomplishment(let original, let replacement, let index):
            var items = next.dayAccomplishments ?? []
            guard items.first(where: { $0.id == original.id }) == replacement else {
                lastWriteError = "That accomplishment changed. Undo kept its newer value."
                return false
            }
            items.removeAll { $0.id == original.id }
            items.insert(original, at: min(max(0, index), items.count))
            next.dayAccomplishments = items
        }
        }
        next.lastUndo = nil
        next.undoBatch = nil
        return commit(next)
    }

    private func restore(_ previous: ProjectHistoryAssignment?, replacingThread threadID: UUID,
                         recordIDs: [UUID], into next: inout Document) {
        let ids = Set(recordIDs)
        next.assignments.removeAll { $0.threadID == threadID || !Set($0.recordIDs).isDisjoint(with: ids) }
        if let previous, next.projects.contains(where: { $0.id == previous.projectID }) {
            next.assignments.removeAll {
                $0.threadID == previous.threadID || !Set($0.recordIDs).isDisjoint(with: previous.recordIDs)
            }
            next.assignments.append(previous)
        }
    }

    // MARK: - Disk

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            loadFailure = "Project history couldn't be read. Its file was kept."
            Diagnostics.log(loadFailure!)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let stamp = try? decoder.decode(VersionStamp.self, from: data), !Self.supportedVersions.contains(stamp.version) {
            loadFailure = "Project history was written by a newer version of Daybook. Its file was kept."
            Diagnostics.log(loadFailure!)
            return
        }
        do {
            let decoded = try decoder.decode(Document.self, from: data)
            guard Self.supportedVersions.contains(decoded.version) else {
                loadFailure = "Project history was written by a newer version of Daybook. Its file was kept."
                Diagnostics.log(loadFailure!)
                return
            }
            document = sanitise(decoded)
        } catch {
            if UnreadableFile.setAside(fileURL, prefix: "project-history-corrupt-",
                                       pathExtension: "json", at: now()) == nil {
                loadFailure = "Project history couldn't be read. Its file was kept."
                Diagnostics.log(loadFailure!)
            }
        }
    }

    private func sanitise(_ decoded: Document) -> Document {
        var next = decoded
        next.projects = decoded.projects.compactMap { project in
            guard let name = ProjectHistoryText.cleaned(project.name, limit: ProjectHistoryLimits.name) else { return nil }
            var copy = project
            copy.name = name
            return copy
        }
        let ids = Set(next.projects.map(\.id))
        if let added = next.addedSuggestedProject, !ids.contains(added) { next.addedSuggestedProject = nil }
        next.assignments = decoded.assignments.filter { ids.contains($0.projectID) }
        next.work = decoded.work.filter { ids.contains($0.projectID) }
        next.notes = decoded.notes.filter { ids.contains($0.projectID) }
        next.accomplishments = decoded.accomplishments.filter { ids.contains($0.projectID) }
        next.dismissedSuggestions = decoded.dismissedSuggestions.filter { ids.contains($0.projectID) }
        if let undo = next.lastUndo, next.projects.allSatisfy({ !undo.references(projectID: $0.id) })
            && undoProjectGone(undo, ids: ids) {
            next.lastUndo = nil
        }
        return next
    }

    private func undoProjectGone(_ undo: ProjectHistoryUndo, ids: Set<UUID>) -> Bool {
        switch undo {
        case .acceptedSuggestion(let projectID, _, _, let previous):
            return !ids.contains(projectID) || (previous.map { !ids.contains($0.projectID) } ?? false)
        case .dismissedSuggestion(let projectID, _):
            return !ids.contains(projectID)
        case .assigned(_, _, let previous):
            return previous.map { !ids.contains($0.projectID) } ?? false
        case .unassigned(let assignment):
            return !ids.contains(assignment.projectID)
        case .deletedWork(let item):
            return !ids.contains(item.projectID)
        case .deletedNote(let note):
            return !ids.contains(note.projectID)
        case .deletedAccomplishment(let item):
            return !ids.contains(item.projectID)
        case .changedDayAccomplishment: return false
        }
    }

    @discardableResult
    private func commit(_ candidate: Document, keepingSuggestedProjectUndo: Bool = false) -> Bool {
        guard loadFailure == nil else {
            lastWriteError = loadFailure
            return false
        }
        var sanitised = sanitise(candidate)
        // Version 1 apps discard unknown fields on rewrite. Stamp the added
        // day data as version 2, which makes those apps keep the file intact.
        if sanitised.dayAccomplishments != nil { sanitised.version = Self.version }
        if !keepingSuggestedProjectUndo { sanitised.addedSuggestedProject = nil }

        // A newer action replaces what Undo takes back, the batch with it.
        if sanitised.lastUndo != document.lastUndo, sanitised.undoBatch == document.undoBatch {
            sanitised.undoBatch = nil
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(sanitised)
        } catch {
            lastWriteError = "Project history couldn't be saved."
            Diagnostics.log("failed to encode \(Self.fileName)")
            return false
        }
        if let writeOverride {
            if let error = writeOverride(data) {
                lastWriteError = error
                return false
            }
            document = sanitised
            lastWriteError = nil
            factCache = nil
            revision &+= 1
            return true
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            document = sanitised
            lastWriteError = nil
            factCache = nil
            revision &+= 1
            return true
        } catch {
            lastWriteError = "Project history couldn't be saved. \(error.localizedDescription)"
            Diagnostics.log("failed to write \(Self.fileName)")
            return false
        }
    }
}
