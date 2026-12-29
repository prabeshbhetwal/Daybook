import Foundation

/// User-created project. Optional: history works with none.
struct ProjectHistoryProject: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var createdAt: Date
    var archived: Bool

    init(id: UUID = UUID(), name: String, createdAt: Date, archived: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.archived = archived
    }
}

/// A recorded session bound to a project. `recordIDs` is the stable identity
/// across a scoped rename that detaches a stretch onto a new thread.
/// `threadID` is the thread those records last belonged to.
struct ProjectHistoryAssignment: Codable, Equatable, Identifiable {
    var id: UUID { threadID }
    var threadID: UUID
    var projectID: UUID
    var assignedAt: Date
    var recordIDs: [UUID]
}

/// Dated work the person writes against a project. Distinct from recorded
/// sessions: this is what they say they did, not what the clock measured.
struct ProjectHistoryWorkItem: Codable, Equatable, Identifiable {
    let id: UUID
    var projectID: UUID
    var date: Date
    var title: String
    var detail: String

    init(id: UUID = UUID(), projectID: UUID, date: Date, title: String, detail: String = "") {
        self.id = id
        self.projectID = projectID
        self.date = date
        self.title = title
        self.detail = detail
    }
}

struct ProjectHistoryNote: Codable, Equatable, Identifiable {
    let id: UUID
    var projectID: UUID
    var date: Date
    var text: String

    init(id: UUID = UUID(), projectID: UUID, date: Date, text: String) {
        self.id = id
        self.projectID = projectID
        self.date = date
        self.text = text
    }
}

struct ProjectHistoryAccomplishment: Codable, Equatable, Identifiable {
    let id: UUID
    var projectID: UUID
    var date: Date
    var title: String

    init(id: UUID = UUID(), projectID: UUID, date: Date, title: String) {
        self.id = id
        self.projectID = projectID
        self.date = date
        self.title = title
    }
}

/// A user-written accomplishment scoped to a local calendar day.
struct DayReviewAccomplishment: Codable, Equatable, Identifiable {
    let id: UUID
    let day: String
    let title: String
}

/// A name-match offer. Accepting assigns; dismissing hides this pair until
/// Undo. Neither writes session history.
struct ProjectHistorySuggestion: Equatable, Identifiable {
    var id: String { "\(projectID.uuidString)|\(threadID.uuidString)" }
    let projectID: UUID
    let threadID: UUID
    let projectName: String
    let sessionName: String
    let sessionStart: Date
}

/// Offers that file sessions of one name under one project, so a long history
/// is one card rather than a card for every session.
struct ProjectHistorySuggestionGroup: Equatable, Identifiable {
    var id: UUID { projectID }
    let projectID: UUID
    let sessionName: String
    var suggestions: [ProjectHistorySuggestion]

    /// In the order each project's first offer appears.
    static func grouped(_ suggestions: [ProjectHistorySuggestion]) -> [ProjectHistorySuggestionGroup] {
        var groups: [ProjectHistorySuggestionGroup] = []
        for suggestion in suggestions {
            if let index = groups.firstIndex(where: { $0.projectID == suggestion.projectID }) {
                groups[index].suggestions.append(suggestion)
            } else {
                groups.append(ProjectHistorySuggestionGroup(projectID: suggestion.projectID,
                                                            sessionName: suggestion.sessionName,
                                                            suggestions: [suggestion]))
            }
        }
        return groups
    }
}

struct ProjectHistorySuggestionKey: Codable, Equatable, Hashable {
    var projectID: UUID
    var threadID: UUID
}

/// Personal focus, agent time and the shared overlap, never summed into one
/// figure. Same split as `Tokens.laneSplit`.
struct ProjectHistoryTotals: Equatable {
    var personalFocus: TimeInterval
    var agent: TimeInterval
    var shared: TimeInterval
    var sessionCount: Int
    var missingCount: Int
    /// All the time worked, focus or not. A project of meetings has no focus
    /// time and still took hours.
    var worked: TimeInterval = 0

    static let empty = ProjectHistoryTotals(personalFocus: 0, agent: 0, shared: 0,
                                            sessionCount: 0, missingCount: 0)

    var isEmpty: Bool { sessionCount == 0 && missingCount == 0 }
}

/// One recorded session as project history shows it. Identity is `threadID`.
struct ProjectHistorySessionFact: Equatable, Identifiable {
    var id: UUID { threadID }
    let threadID: UUID
    let recordIDs: [UUID]
    let name: String
    let workType: WorkType
    let start: Date
    let end: Date
    let worked: TimeInterval
    let agent: TimeInterval
    let together: TimeInterval
    /// Counting stretches only, each `max(0, worked - agent + shared)`.
    let personalFocus: TimeInterval
    let missing: Bool

    /// Whether the time divides between the person and an agent, or counts for
    /// less than was worked. Otherwise personal focus is the length again.
    var splitsWorkedTime: Bool { agent > 0 || together > 0 || abs(personalFocus - worked) >= 1 }
}

/// The sessions a project can still take: the newest few, and whatever a
/// search finds, so a long history never fills the page.
struct ProjectHistorySessionList {
    static let pageSize = 5
    let shown: [ProjectHistorySessionFact]
    /// How many more match and are not shown.
    let hidden: Int

    /// `facts` are newest first. Every word typed must be in the session's
    /// name or its category, whatever its case or accents.
    init(_ facts: [ProjectHistorySessionFact], matching query: String, limit: Int) {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = words.isEmpty ? facts : facts.filter { fact in
            let text = fact.name + " " + fact.workType.displayName
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        shown = Array(matches.prefix(max(0, limit)))
        hidden = matches.count - shown.count
    }
}

/// Offers accepted or dismissed together, so one Undo takes them all back.
/// `last` repeats the document's `lastUndo`: an earlier version of Daybook
/// reads only that, and takes back the last of them.
struct ProjectHistoryUndoBatch: Codable, Equatable {
    var last: ProjectHistoryUndo
    var earlier: [ProjectHistoryUndo]
}

/// A saved entry being edited. Only the fields the person changed are written,
/// so a save does not put back what else has changed since it was opened.
struct ProjectHistoryEdit: Equatable {
    let id: UUID
    var date: Date
    var title: String
    var detail: String
    private let openedDate: Date
    private let openedTitle: String
    private let openedDetail: String

    init(id: UUID, date: Date, title: String, detail: String = "") {
        self.id = id
        self.date = date
        self.title = title
        self.detail = detail
        openedDate = date
        openedTitle = title
        openedDetail = detail
    }

    var changedDate: Date? { date == openedDate ? nil : date }
    var changedTitle: String? { title == openedTitle ? nil : title }
    var changedDetail: String? { detail == openedDetail ? nil : detail }
    var isChanged: Bool { changedDate != nil || changedTitle != nil || changedDetail != nil }
}

/// Last reversible suggestion (or assignment) so Undo survives a redraw.
/// Previous assignments are stored whole so Undo keeps record IDs and time.
enum ProjectHistoryUndo: Codable, Equatable {
    case acceptedSuggestion(projectID: UUID, threadID: UUID, recordIDs: [UUID], previous: ProjectHistoryAssignment?)
    case dismissedSuggestion(projectID: UUID, threadID: UUID)
    case assigned(threadID: UUID, recordIDs: [UUID], previous: ProjectHistoryAssignment?)
    case unassigned(ProjectHistoryAssignment)
    case deletedWork(ProjectHistoryWorkItem)
    case deletedNote(ProjectHistoryNote)
    case deletedAccomplishment(ProjectHistoryAccomplishment)
    case changedDayAccomplishment(original: DayReviewAccomplishment, replacement: DayReviewAccomplishment?, index: Int)

    var title: String {
        switch self {
        case .acceptedSuggestion, .assigned: return "Undo assignment"
        case .dismissedSuggestion: return "Undo dismissed suggestion"
        case .unassigned: return "Undo unassign"
        case .deletedWork: return "Undo work removal"
        case .deletedNote: return "Undo note removal"
        case .deletedAccomplishment: return "Undo accomplishment removal"
        case .changedDayAccomplishment(_, let replacement, _):
            return replacement == nil ? "Undo accomplishment removal" : "Undo accomplishment edit"
        }
    }

    func references(projectID: UUID) -> Bool {
        switch self {
        case .acceptedSuggestion(let id, _, _, let previous):
            return id == projectID || previous?.projectID == projectID
        case .dismissedSuggestion(let id, _):
            return id == projectID
        case .assigned(_, _, let previous):
            return previous?.projectID == projectID
        case .unassigned(let assignment):
            return assignment.projectID == projectID
        case .deletedWork(let item):
            return item.projectID == projectID
        case .deletedNote(let note):
            return note.projectID == projectID
        case .deletedAccomplishment(let item):
            return item.projectID == projectID
        case .changedDayAccomplishment: return false
        }
    }
}

enum ProjectHistoryLimits {
    static let name = 80
    static let title = 120
    static let body = 4_000
}

enum ProjectHistoryText {
    /// Trimmed text, or nil when empty or longer than `limit`. Never truncates:
    /// a silent cut would drop the person's words.
    static func cleaned(_ raw: String, limit: Int) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit else { return nil }
        return trimmed
    }

    static func folded(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func exceeds(_ raw: String, limit: Int) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).count > limit
    }
}

/// Unsaved sheet drafts, keyed by project so switching projects cannot save
/// one project's words onto another.
struct ProjectHistoryDraft: Equatable {
    var rename = ""
    var workTitle = ""
    var workDetail = ""
    var workDate = Date.distantPast
    var note = ""
    var noteDate = Date.distantPast
    var accomplishment = ""
    var accomplishmentDate = Date.distantPast
    var workEdit: ProjectHistoryEdit?
    var noteEdit: ProjectHistoryEdit?
    var accomplishmentEdit: ProjectHistoryEdit?
}

struct ProjectHistoryDraftBag: Equatable {
    private var drafts: [UUID: ProjectHistoryDraft] = [:]
    private(set) var selectedProjectID: UUID?

    mutating func select(_ id: UUID?, seed: ProjectHistoryDraft) {
        selectedProjectID = id
        guard let id, drafts[id] == nil else { return }
        drafts[id] = seed
    }

    func draft(for id: UUID?) -> ProjectHistoryDraft {
        guard let id else { return ProjectHistoryDraft() }
        return drafts[id] ?? ProjectHistoryDraft()
    }

    mutating func update(_ id: UUID, _ change: (inout ProjectHistoryDraft) -> Void) {
        var draft = drafts[id] ?? ProjectHistoryDraft()
        change(&draft)
        drafts[id] = draft
    }

    mutating func remove(_ id: UUID) {
        drafts[id] = nil
        if selectedProjectID == id { selectedProjectID = nil }
    }
}

/// Pure folds over recorded sessions. Core only; no storage of its own.
enum ProjectHistoryAccounting {
    /// Groups once, then folds each thread. Empty when every stretch of that
    /// thread has been deleted.
    static func grouped(_ records: [SessionRecord]) -> [UUID: [SessionRecord]] {
        var groups: [UUID: [SessionRecord]] = [:]
        for record in records where !record.workType.isBreak {
            groups[record.threadID, default: []].append(record)
        }
        return groups
    }

    /// Nil when two records share an identity. The session archive can load
    /// such a file; project history must not trap or rewrite assignments.
    static func recordsByID(_ records: [SessionRecord]) -> [UUID: SessionRecord]? {
        var map: [UUID: SessionRecord] = [:]
        map.reserveCapacity(records.count)
        for record in records {
            if map[record.id] != nil { return nil }
            map[record.id] = record
        }
        return map
    }

    static func foldedNames(for facts: [ProjectHistorySessionFact]) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for fact in facts { names[fact.threadID] = ProjectHistoryText.folded(fact.name) }
        return names
    }

    static func fact(threadID: UUID, stretches: [SessionRecord]) -> ProjectHistorySessionFact? {
        let ordered = stretches.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }
        guard let first = ordered.first, let last = ordered.last else { return nil }
        var worked: TimeInterval = 0
        var agent: TimeInterval = 0
        var together: TimeInterval = 0
        var personal: TimeInterval = 0
        for record in ordered {
            let recordWorked = max(0, record.workSeconds)
            let recordAgent = record.agentSeconds()
            let recordShared = min(record.agentLane.map { AgentLane.together($0) } ?? 0, recordAgent)
            worked += recordWorked
            agent += recordAgent
            together += recordShared
            if record.countsAsFocus {
                personal += max(0, recordWorked - recordAgent + recordShared)
            }
        }
        return ProjectHistorySessionFact(
            threadID: threadID,
            recordIDs: ordered.map(\.id),
            name: first.workType.sessionTitle(named: last.name),
            workType: last.workType,
            start: first.start,
            end: last.end,
            worked: worked,
            agent: agent,
            together: min(together, agent),
            personalFocus: personal,
            missing: false
        )
    }

    static func fact(threadID: UUID, records: [SessionRecord]) -> ProjectHistorySessionFact? {
        fact(threadID: threadID, stretches: grouped(records)[threadID] ?? [])
    }

    static func missingFact(threadID: UUID, recordIDs: [UUID]) -> ProjectHistorySessionFact {
        ProjectHistorySessionFact(
            threadID: threadID,
            recordIDs: recordIDs,
            name: "Session no longer in history",
            workType: .deepWork,
            start: .distantPast,
            end: .distantPast,
            worked: 0,
            agent: 0,
            together: 0,
            personalFocus: 0,
            missing: true
        )
    }

    static func allFacts(records: [SessionRecord]) -> [ProjectHistorySessionFact] {
        grouped(records).compactMap { threadID, stretches in
            fact(threadID: threadID, stretches: stretches)
        }
        .sorted { $0.end == $1.end ? $0.threadID.uuidString < $1.threadID.uuidString : $0.end > $1.end }
    }

    static func totals(for facts: [ProjectHistorySessionFact]) -> ProjectHistoryTotals {
        var personal: TimeInterval = 0
        var agent: TimeInterval = 0
        var shared: TimeInterval = 0
        var worked: TimeInterval = 0
        var live = 0
        var missing = 0
        for fact in facts {
            if fact.missing {
                missing += 1
                continue
            }
            live += 1
            personal += fact.personalFocus
            agent += fact.agent
            shared += fact.together
            worked += fact.worked
        }
        return ProjectHistoryTotals(personalFocus: personal, agent: agent, shared: shared,
                                    sessionCount: live, missingCount: missing, worked: worked)
    }

    /// Live record IDs this assignment still owns. Continuations join only
    /// when every live stretch of that thread is already owned here.
    static func ownedRecordIDs(for assignment: ProjectHistoryAssignment,
                               recordsByID: [UUID: SessionRecord],
                               grouped: [UUID: [SessionRecord]],
                               claimed: Set<UUID>) -> [UUID] {
        var owned: [UUID] = []
        var threads: Set<UUID> = []
        for id in assignment.recordIDs {
            guard let record = recordsByID[id], !record.workType.isBreak else { continue }
            owned.append(id)
            threads.insert(record.threadID)
        }
        if owned.isEmpty, let stretches = grouped[assignment.threadID] {
            return stretches.map(\.id).filter { !claimed.contains($0) }
        }
        for thread in threads {
            let live = (grouped[thread] ?? []).map(\.id)
            let ownedHere = Set(owned)
            if live.allSatisfy({ ownedHere.contains($0) || !claimed.contains($0) })
                && live.contains(where: { ownedHere.contains($0) }) {
                for id in live where !ownedHere.contains(id) && !claimed.contains(id) {
                    owned.append(id)
                }
            }
        }
        return owned
    }

    static func threads(of recordIDs: [UUID], recordsByID: [UUID: SessionRecord]) -> [UUID] {
        var seen: Set<UUID> = []
        var result: [UUID] = []
        for id in recordIDs {
            guard let record = recordsByID[id], seen.insert(record.threadID).inserted else { continue }
            result.append(record.threadID)
        }
        return result
    }

    /// Facts for the records a project owns, grouped by their current thread.
    static func facts(owning recordIDs: [UUID], records: [SessionRecord]) -> [ProjectHistorySessionFact] {
        let wanted = Set(recordIDs)
        let stretches = records.filter { wanted.contains($0.id) && !$0.workType.isBreak }
        return grouped(stretches).compactMap { threadID, group in
            fact(threadID: threadID, stretches: group)
        }
        .sorted { $0.end == $1.end ? $0.threadID.uuidString < $1.threadID.uuidString : $0.end > $1.end }
    }

    /// Two projects own records that now share a thread.
    static func reuniteConflict(assignments: [ProjectHistoryAssignment],
                                recordsByID: [UUID: SessionRecord]) -> Bool {
        var owner: [UUID: UUID] = [:]
        for assignment in assignments {
            for id in assignment.recordIDs {
                guard let record = recordsByID[id], !record.workType.isBreak else { continue }
                if let existing = owner[record.threadID], existing != assignment.projectID {
                    return true
                }
                owner[record.threadID] = assignment.projectID
            }
        }
        return false
    }

    /// Exact name match after trim and case fold. Conservative on purpose:
    /// a loose contains would offer the wrong project and leak one project's
    /// name onto another's sessions.
    static func suggestions(projects: [ProjectHistoryProject],
                            facts: [ProjectHistorySessionFact],
                            assignedThreads: Set<UUID>,
                            dismissed: Set<ProjectHistorySuggestionKey>,
                            foldedNames: [UUID: String] = [:]) -> [ProjectHistorySuggestion] {
        let open = projects.filter { !$0.archived }
        var result: [ProjectHistorySuggestion] = []
        for project in open {
            let needle = ProjectHistoryText.folded(project.name)
            guard !needle.isEmpty else { continue }
            for fact in facts where !fact.missing && !assignedThreads.contains(fact.threadID) {
                let key = ProjectHistorySuggestionKey(projectID: project.id, threadID: fact.threadID)
                guard !dismissed.contains(key) else { continue }
                let name = foldedNames[fact.threadID] ?? ProjectHistoryText.folded(fact.name)
                guard name == needle else { continue }
                result.append(ProjectHistorySuggestion(
                    projectID: project.id,
                    threadID: fact.threadID,
                    projectName: project.name,
                    sessionName: fact.name,
                    sessionStart: fact.start
                ))
            }
        }
        return result.sorted {
            if $0.sessionStart != $1.sessionStart { return $0.sessionStart > $1.sessionStart }
            return $0.id < $1.id
        }
    }
}
