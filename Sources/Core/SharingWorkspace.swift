import Foundation

/// Opt-in personal sync and team summaries. Transport is a folder the person
/// chooses; Daybook never talks to a server and never syncs on its own.
enum SharingWorkspace {
    static let personalFormat = "daybook-personal-sync"
    static let teamFormat = "daybook-team-share"
    static let formatVersion = 1
    static let personalFolderName = "Daybook Personal Sync"
    static let teamFolderName = "Daybook Team"
    static let sidecarFileName = "sharing-workspace.json"
    static let undoFileName = "sharing-undo.json"
    static let pendingFileName = "sharing-pending.json"
    static let personalFilePrefix = "personal-"
    /// The second file of a long history and those after it (`partPrefix(writerID:send:)`).
    static let extraFilePrefix = "history-"
    static let teamFilePrefix = "share-"
    static let fileSuffix = ".json"

    /// The most one file may be, which every version so far opens. A longer history takes several
    /// (`files(for:)`).
    static let maxFileBytes = 2_000_000
    static let maxSettingsBytes = 256_000
    static let maxUndoBytes = 256_000_000
    static let maxAggregateReadBytes = 128_000_000
    static let maxSessions = 20_000
    static let maxNotes = 20_000
    /// The most sessions one Mac sends, over all its files.
    static let maxSessionsInAll = 200_000
    static let maxCategories = 500
    /// Changes to one category's focus rule: at most one a day, over many years.
    static let maxFocusRuleChanges = 10_000
    static let maxTeamDays = 800
    static let maxFilesInFolder = 400
    static let maxNameLength = 200
    static let maxNoteLength = 8_000
    /// One character can be any number of bytes, so what is sent is bounded in those too.
    static let maxNameBytes = 8_000
    static let maxNoteBytes = 64_000
    static let maxDisplayNameLength = 80
    static let maxPausedSpans = 500
    static let maxCategoryRows = 40

    static let revocationLimits =
        "Withdrawing removes the summary files this Mac wrote in the shared folder. "
        + "Anyone who already copied or opened those files may still have them. "
        + "macOS and the folder’s owner control who can open the folder."

    // MARK: - Portable personal data

    struct PersonalSession: Codable, Equatable {
        var id: UUID
        var name: String
        var workType: String
        var start: Date
        var end: Date
        var workSeconds: Double
        var threadID: UUID
        var isAuto: Bool
        var pausedSpans: [Span]?
        var plannedLength: Double?
        var breakOrigin: String?
        /// When the person last changed it on the Mac that sent it, where that is still known.
        var editedAt: Date? = nil
    }

    struct Span: Codable, Equatable {
        var start: Date
        var duration: Double
    }

    struct PersonalNote: Codable, Equatable {
        var recordID: UUID
        var text: String
    }

    struct PersonalPayload: Codable, Equatable {
        var format: String
        var version: Int
        var writerID: UUID
        var exportedAt: Date
        var sessions: [PersonalSession]
        var notes: [PersonalNote]
        /// Where this file stands when a history takes several. Nil when it is all in one.
        var part: Int? = nil
        var parts: Int? = nil
        /// Which send this file belongs to when it takes several, as in the names of the others.
        var send: String? = nil
        /// A one-way tag of the Mac that wrote it, so two that started from one copied folder are told apart.
        var machine: String? = nil
        var categories: [PersonalCategory]? = nil
        var removed: [RemovedSession]? = nil
    }

    struct PersonalExportPreview: Equatable {
        var destinationPath: String
        var destinationIdentity: String
        var includeNotes: Bool
        var payload: PersonalPayload
        var sessionLines: [String]
        var noteCount: Int
        var excluded: [String]
        var warnings: [String]
        /// What is excluded is named in the preview and stays on this Mac; the rest can go. With every session
        /// removed there is still that to tell the other Macs, and the last send to replace.
        var canSend: Bool { warnings.isEmpty && !(payload.sessions.isEmpty && (payload.removed ?? []).isEmpty) }
    }

    // MARK: - Team summaries

    struct TeamCategoryTotal: Codable, Equatable {
        var name: String
        var seconds: Double
    }

    struct TeamDaySummary: Codable, Equatable {
        var day: String
        var focusedSeconds: Double
        var restSeconds: Double
        var otherSeconds: Double
        var sessionCount: Int
        var categories: [TeamCategoryTotal]
    }

    struct TeamPayload: Codable, Equatable {
        var format: String
        var version: Int
        var displayName: String
        var exportedAt: Date
        var includeCategories: Bool
        var days: [TeamDaySummary]
    }

    struct TeamSharePreview: Equatable {
        var destinationPath: String
        var destinationIdentity: String
        var displayName: String
        var includeCategories: Bool
        var payload: TeamPayload
    }

    // MARK: - Local settings (never written into a shared folder)

    struct UndoNote: Codable, Equatable {
        var recordID: UUID
        var previous: String?
        var applied: String?
    }

    struct UndoReceipt: Codable, Equatable {
        var appliedAt: Date
        var added: [SessionRecord]
        var replaced: [SessionRecord]
        var incomingReplacements: [SessionRecord]
        var notes: [UndoNote]
        var notesBefore: [UUID: String]
        /// Sessions taken out because another Mac had removed them.
        var removed: [SessionRecord]? = nil
        /// Only decisions this import changed. Older receipts still decode.
        var settledConflicts: [String]? = nil
        var priorRemovals: [RemovedSession]? = nil
    }

    struct Settings: Codable, Equatable {
        var personalWriterID: UUID
        var teamShareKey: UUID
        var teamDisplayName: String
        var personalFolderBookmark: Data?
        var teamFolderBookmark: Data?
        var personalFolderPath: String?
        var teamFolderPath: String?
        var hasPublishedTeamShare: Bool? = nil
        /// Which Mac `personalWriterID` belongs to. A Mac set up from this one starts with a copy of these
        /// settings, and takes an identity of its own.
        var machine: String? = nil

        /// Whether anything changed.
        mutating func belongToThisMac() -> Bool {
            guard let here = MachineIdentity.fingerprint(for: "daybook-sync"), machine != here else { return false }
            if machine != nil { personalWriterID = UUID() }
            machine = here
            return true
        }

        static func fresh() -> Settings {
            Settings(personalWriterID: UUID(),
                     teamShareKey: UUID(),
                     teamDisplayName: "",
                     personalFolderBookmark: nil,
                     teamFolderBookmark: nil,
                     personalFolderPath: nil,
                     teamFolderPath: nil,
                     machine: MachineIdentity.fingerprint(for: "daybook-sync"))
        }
    }

    enum SettingsLoad: Equatable {
        case missing
        case loaded(Settings)
        case failed(String)
    }

    struct PendingImport: Codable, Equatable {
        var removing: [SessionRecord]
        var adding: [SessionRecord]
        var notes: [PersonalNote]
        var notesBefore: [UUID: String]
        var undo: UndoReceipt
        var archiveApplied: Bool
        var notesApplied: Bool
        var isUndo: Bool? = nil
    }

    // MARK: - Import preview

    enum ImportKind: String, Equatable {
        case add
        case duplicate
        case addNote
        case conflict
        case overlap
        case incomingDisagreement
        case rejected
        /// Here, unchanged, and removed on another Mac. Offered, never ticked.
        case removeLocal
    }

    enum ConflictChoice: String, Equatable, Hashable, CaseIterable {
        case keepLocal
        case takeIncoming
        case keepBoth
        case skip
    }

    struct ImportItem: Equatable, Identifiable {
        var sessionID: UUID
        var kind: ImportKind
        var incoming: PersonalSession?
        var alternates: [PersonalSession]
        var local: PersonalSession?
        var reason: String
        var choice: ConflictChoice
        /// What the person wrote on this Mac that a removal would take with the session: "its note".
        var alsoRemoves: String? = nil
        var id: String { "\(kind.rawValue)|\(sessionID.uuidString)|\(reason)" }
    }

    struct BoundNote: Equatable {
        var sourceRecordID: UUID
        var text: String
        var sourceFile: String
    }

    struct ImportPreview: Equatable {
        var sourceFiles: [String]
        var items: [ImportItem]
        var notes: [BoundNote]
        var rejectedNotes: [String]
        var problems: [String]
        var includeNotes: Bool
        var archiveRevision: Int
        var metadataRevision: Int
        var localRecords: [SessionRecord]
        var localNotes: [UUID: String]
        /// Categories the sessions carry that this Mac does not have yet.
        var newCategories: [PersonalCategory] = []
        /// Categories this Mac has too, counted toward focus by another rule on the other one.
        var focusRules: [FocusRuleOffer] = []
        /// What could not be read, or has not arrived. The rest can still be imported.
        var notices: [String] = []

        /// A category's name, whether this Mac has it already or gets it with this import.
        func categoryName(_ stored: String) -> String {
            newCategories.first { $0.id == stored }?.name ?? SharingWorkspace.categoryName(stored)
        }

        /// Whether confirming would settle a disagreement by keeping this Mac's version of it.
        var settlesConflict: Bool {
            problems.isEmpty && items.contains { $0.kind == .conflict && $0.choice == .keepLocal }
        }

        var canApply: Bool {
            guard problems.isEmpty else { return false }
            let sessionChange = items.contains { item in
                switch item.kind {
                case .add, .addNote, .removeLocal: return item.choice != .skip
                case .incomingDisagreement: return false
                case .conflict:
                    return item.choice == .takeIncoming || item.choice == .keepBoth
                case .overlap: return item.choice == .keepBoth
                case .duplicate, .rejected: return false
                }
            }
            return sessionChange || !newCategories.isEmpty || focusRules.contains(where: \.isAccepted)
                || (includeNotes && !selectedNotes().isEmpty)
        }

        func selectedNotes() -> [PersonalNote] {
            guard includeNotes else { return [] }
            var remapped: [UUID: UUID] = [:]
            for item in items {
                guard let incoming = item.incoming else { continue }
                switch item.kind {
                case .add where item.choice != .skip, .addNote where item.choice != .skip:
                    remapped[incoming.id] = incoming.id
                case .conflict where item.choice == .takeIncoming:
                    remapped[incoming.id] = incoming.id
                case .overlap where item.choice == .keepBoth,
                     .conflict where item.choice == .keepBoth:
                    remapped[incoming.id] = incoming.id
                default:
                    break
                }
            }
            return notes.compactMap { note in
                guard remapped[note.sourceRecordID] != nil else { return nil }
                return PersonalNote(recordID: note.sourceRecordID, text: note.text)
            }
        }
    }

    struct ApplyPlan: Equatable {
        var adding: [SessionRecord]
        /// Replaced sessions as they were, and those another Mac removed.
        var removing: [SessionRecord]
        var replacements: [SessionRecord]
        var notes: [PersonalNote]
        var notesBefore: [UUID: String]
        var undo: UndoReceipt
        var idRemap: [UUID: UUID]
    }

    /// Incoming portable fields on top of the local record, so app attribution
    /// and other local-only evidence are not wiped by a folder copy.
    static func mergedReplacement(local: SessionRecord, incoming: PersonalSession) -> SessionRecord? {
        guard var record = record(from: incoming) else { return nil }
        record.detectedApp = local.detectedApp
        record.agentSpans = local.agentSpans
        record.origin = local.origin
        record.originRuleID = local.originRuleID
        record.originRuleName = local.originRuleName
        record.categorySource = local.categorySource
        record.nameByApp = local.nameByApp
        return record
    }

    // MARK: - JSON

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.timeIntervalSince1970)
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(Double.self)
            guard value.isFinite, (-62_135_596_800...253_402_300_799).contains(value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date is outside the supported calendar")
            }
            return Date(timeIntervalSince1970: value)
        }
        return decoder
    }

    // MARK: - Build payloads

    static func portable(_ record: SessionRecord) -> PersonalSession {
        PersonalSession(
            id: record.id,
            name: record.name,
            workType: record.workType.rawValue,
            start: record.start,
            end: record.end,
            workSeconds: record.workSeconds,
            threadID: record.threadID,
            isAuto: record.isAuto,
            pausedSpans: record.pausedSpans?.map { Span(start: $0.start, duration: $0.duration) },
            plannedLength: record.plannedLength,
            breakOrigin: record.breakOrigin?.rawValue
        )
    }

    static func record(from session: PersonalSession) -> SessionRecord? {
        guard isValid(session) == nil else { return nil }
        let spans = session.pausedSpans?.compactMap { span -> DateInterval? in
            guard span.duration.isFinite, span.duration >= 0 else { return nil }
            return DateInterval(start: span.start, duration: span.duration)
        }
        return SessionRecord(
            id: session.id,
            name: session.name,
            workType: WorkType(rawValue: session.workType),
            start: session.start,
            end: session.end,
            workSeconds: session.workSeconds,
            detectedApp: nil,
            threadID: session.threadID,
            isAuto: session.isAuto,
            pausedSpans: spans,
            agentSpans: nil,
            breakOrigin: session.breakOrigin.flatMap(BreakOrigin.init(rawValue:)),
            plannedLength: session.plannedLength
        )
    }

    static func personalExportPreview(records: [SessionRecord],
                                      notes: [UUID: String],
                                      writerID: UUID,
                                      exportedAt: Date,
                                      includeNotes: Bool,
                                      destinationPath: String,
                                      destinationIdentity: String,
                                      edits: [UUID: Date] = [:],
                                      removed: [RemovedSession] = [],
                                      machine: String? = nil) -> PersonalExportPreview {
        var excluded: [String] = []
        var warnings: [String] = []
        var sessions: [PersonalSession] = []
        for record in records where record.end >= record.start {
            if record.name.count > maxNameLength || record.name.utf8.count > maxNameBytes {
                excluded.append("“\(clipped(record.name, 40))…” has a name longer than \(maxNameLength) characters, so it stays on this Mac. Shorten the name to send it.")
                continue
            }
            if let spans = record.pausedSpans, spans.count > maxPausedSpans {
                excluded.append("“\(record.name)” has too many pauses to send, so it stays on this Mac.")
                continue
            }
            var portable = portable(record)
            portable.editedAt = edits[record.id]
            if let problem = isValid(portable) {
                excluded.append("“\(record.name)” stays on this Mac. \(problem)")
                continue
            }
            sessions.append(portable)
        }
        if sessions.count > maxSessionsInAll {
            warnings.append("This Mac has \(sessions.count) completed sessions, more than the \(maxSessionsInAll) personal sync can send. Nothing was left out or sent.")
        }
        var exportedNotes: [PersonalNote] = []
        if includeNotes {
            for session in sessions {
                guard let text = notes[session.id] else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if trimmed.count > maxNoteLength || trimmed.utf8.count > maxNoteBytes {
                    excluded.append("The note on “\(session.name)” is longer than \(maxNoteLength) characters, so the session is sent without it. Shorten the note to send it too.")
                    continue
                }
                exportedNotes.append(PersonalNote(recordID: session.id, text: trimmed))
            }
            exportedNotes.sort { $0.recordID.uuidString < $1.recordID.uuidString }
        }
        var payload = PersonalPayload(format: personalFormat,
                                      version: formatVersion,
                                      writerID: writerID,
                                      exportedAt: exportedAt,
                                      sessions: sessions,
                                      notes: includeNotes ? exportedNotes : [])
        let categories = categories(usedBy: sessions)
        if !categories.isEmpty { payload.categories = categories }
        let present = Set(records.map(\.id))
        let gone = removed.filter { !present.contains($0.id) }
            .sorted { ($0.removedAt, $0.id.uuidString) < ($1.removedAt, $1.id.uuidString) }.suffix(SharingMemory.limit)
        if !gone.isEmpty { payload.removed = Array(gone) }
        payload.machine = machine
        let lines = sessions.map { session in
            "\(session.name) · \(categoryName(session.workType))"
        }
        return PersonalExportPreview(destinationPath: destinationPath,
                                     destinationIdentity: destinationIdentity,
                                     includeNotes: includeNotes,
                                     payload: payload,
                                     sessionLines: lines,
                                     noteCount: payload.notes.count,
                                     excluded: excluded,
                                     warnings: warnings)
    }

    /// A category's name as people read it. The file carries the stored
    /// value, which for a category someone made is a string of digits.
    static func categoryName(_ stored: String) -> String { WorkType(rawValue: stored).displayName }

    static func teamPayload(records: [SessionRecord],
                            displayName: String,
                            calendar: Calendar,
                            exportedAt: Date,
                            includeCategories: Bool) -> TeamPayload {
        struct DayBucket {
            var focused = 0.0
            var rest = 0.0
            var other = 0.0
            var threads = Set<UUID>()
            var categories: [String: Double] = [:]
        }
        var days: [String: DayBucket] = [:]
        for record in records where record.end >= record.start && record.workSeconds.isFinite && record.workSeconds > 0 {
            var cursor = calendar.startOfDay(for: record.start)
            let last = calendar.startOfDay(for: record.end.addingTimeInterval(-0.001))
            var hops = 0
            while cursor <= last && hops < 400 {
                hops += 1
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                let worked = record.workSeconds(in: (start: cursor, end: next))
                if worked > 0 {
                    let key = dayKey(cursor, calendar: calendar)
                    var day = days[key] ?? DayBucket()
                    if record.workType.isBreak {
                        day.rest += worked
                    } else if record.countsAsFocus {
                        day.focused += worked
                        day.threads.insert(record.threadID)
                    } else {
                        day.other += worked
                    }
                    if includeCategories {
                        let label = record.workType.displayName
                        day.categories[label, default: 0] += worked
                    }
                    days[key] = day
                }
                cursor = next
            }
        }
        let ordered = days.keys.sorted().suffix(maxTeamDays).map { key -> TeamDaySummary in
            let day = days[key] ?? DayBucket()
            let categories = includeCategories
                ? day.categories.keys.sorted().prefix(maxCategoryRows).map {
                    TeamCategoryTotal(name: $0, seconds: day.categories[$0] ?? 0)
                }
                : []
            return TeamDaySummary(day: key,
                                  focusedSeconds: day.focused,
                                  restSeconds: day.rest,
                                  otherSeconds: day.other,
                                  sessionCount: day.threads.count,
                                  categories: Array(categories))
        }
        return TeamPayload(format: teamFormat,
                           version: formatVersion,
                           displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                           exportedAt: exportedAt,
                           includeCategories: includeCategories,
                           days: Array(ordered))
    }

    static func teamPayloadContainsPrivateFields(_ payload: TeamPayload) -> Bool {
        guard let data = try? encoder().encode(payload),
              let object = try? JSONSerialization.jsonObject(with: data) else { return true }
        return containsBannedTeamKey(object)
    }

    private static let bannedTeamKeys: Set<String> = [
        "id", "note", "notes", "detectedapp", "detectedApp", "threadid", "threadID",
        "recordid", "recordID", "bundle", "bundleid", "bundleID", "appusage",
        "appUsage", "sessions", "writerid", "writerID", "usagesession", "usageSession"
    ]

    private static func containsBannedTeamKey(_ object: Any) -> Bool {
        if let dictionary = object as? [String: Any] {
            for (key, value) in dictionary {
                if bannedTeamKeys.contains(key) || bannedTeamKeys.contains(key.lowercased()) {
                    return true
                }
                if containsBannedTeamKey(value) { return true }
            }
            return false
        }
        if let array = object as? [Any] {
            return array.contains { containsBannedTeamKey($0) }
        }
        return false
    }

    // MARK: - Validation

    static func isValid(_ session: PersonalSession) -> String? {
        if session.name.count > maxNameLength { return "A session name is too long." }
        if session.workType.isEmpty || session.workType.count > maxNameLength { return "A session category is missing or too long." }
        if !session.start.timeIntervalSince1970.isFinite || !session.end.timeIntervalSince1970.isFinite {
            return "A session has an unreadable time."
        }
        if session.end < session.start { return "A session ends before it starts." }
        if !session.workSeconds.isFinite || session.workSeconds < 0 { return "A session has an unreadable duration." }
        let span = session.end.timeIntervalSince(session.start)
        if span > 366 * 86_400 { return "A session spans more than a year." }
        if session.workSeconds > span + 1 { return "A session’s worked time is longer than its span." }
        if let spans = session.pausedSpans {
            if spans.count > maxPausedSpans { return "A session has too many pauses." }
            for span in spans {
                if !span.start.timeIntervalSince1970.isFinite || !span.duration.isFinite || span.duration < 0
                    || span.start < session.start || span.start.addingTimeInterval(span.duration) > session.end.addingTimeInterval(0.001) {
                    return "A session has an unreadable pause."
                }
            }
        }
        if let planned = session.plannedLength, !planned.isFinite || planned < 0 || planned > 366 * 86_400 {
            return "A session has an unreadable planned length."
        }
        return nil
    }

    static func validatePersonal(_ payload: PersonalPayload) -> String? {
        guard payload.format == personalFormat else { return "This file is not a Daybook personal sync file." }
        guard payload.version == formatVersion else { return "This personal sync file was written by a newer Daybook." }
        if payload.sessions.count > maxSessions { return "This personal sync file has too many sessions." }
        if payload.notes.count > maxNotes { return "This personal sync file has too many notes." }
        let parts = payload.parts ?? 1
        guard (1...maxFilesInFolder).contains(parts), (1...parts).contains(payload.part ?? 1) else {
            return "This personal sync file is not a readable part of a history."
        }
        if (payload.removed?.count ?? 0) > SharingMemory.limit || (payload.categories?.count ?? 0) > maxCategories
            || (payload.categories ?? []).contains(where: { ($0.focusRuleChanges?.count ?? 0) > maxFocusRuleChanges }) {
            return "This personal sync file has too many entries."
        }
        var seen = Set<UUID>()
        for session in payload.sessions {
            if let problem = isValid(session) { return problem }
            if !seen.insert(session.id).inserted { return "This personal sync file repeats a session." }
        }
        var noteIDs = Set<UUID>()
        let sessionIDs = Set(payload.sessions.map(\.id))
        for note in payload.notes {
            if note.text.count > maxNoteLength { return "A note is too long." }
            if !sessionIDs.contains(note.recordID) { return "A note does not belong to a session in this file." }
            if !noteIDs.insert(note.recordID).inserted { return "This personal sync file repeats a note." }
        }
        return nil
    }

    static func validateTeam(_ payload: TeamPayload) -> String? {
        guard payload.format == teamFormat else { return "This file is not a Daybook team summary." }
        guard payload.version == formatVersion else { return "This team summary was written by a newer Daybook." }
        let name = payload.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > maxDisplayNameLength { return "A team summary has no usable display name." }
        if payload.days.count > maxTeamDays { return "This team summary has too many days." }
        if !payload.includeCategories && payload.days.contains(where: { !$0.categories.isEmpty }) {
            return "This team summary includes category names that were not approved."
        }
        var days = Set<String>()
        for day in payload.days {
            guard days.insert(day.day).inserted, Set(day.categories.map(\.name)).count == day.categories.count else {
                return "A team summary repeats a day or category."
            }
            if day.day.count != 10 { return "A team summary has an unreadable day." }
            if !day.focusedSeconds.isFinite || day.focusedSeconds < 0 || day.focusedSeconds > 1_000_000_000 { return "A team summary has an unreadable focus total." }
            if !day.restSeconds.isFinite || day.restSeconds < 0 || day.restSeconds > 1_000_000_000 { return "A team summary has an unreadable rest total." }
            if !day.otherSeconds.isFinite || day.otherSeconds < 0 || day.otherSeconds > 1_000_000_000 { return "A team summary has an unreadable work total." }
            if day.sessionCount < 0 || day.sessionCount > maxSessions { return "A team summary has an unreadable session count." }
            if day.categories.count > maxCategoryRows { return "A team summary has too many categories." }
            for category in day.categories {
                if category.name.isEmpty || category.name.count > maxNameLength {
                    return "A team summary has an unreadable category."
                }
                if !category.seconds.isFinite || category.seconds < 0 || category.seconds > 1_000_000_000 {
                    return "A team summary has an unreadable category total."
                }
            }
        }
        return nil
    }

    static func decodePersonal(_ data: Data) -> Result<PersonalPayload, SharingWorkspaceError> {
        if data.count > maxFileBytes { return .failure(.tooLarge) }
        do {
            let payload = try decoder().decode(PersonalPayload.self, from: data)
            if let problem = validatePersonal(payload) { return .failure(.invalid(problem)) }
            return .success(payload)
        } catch {
            return .failure(.invalid("This personal sync file could not be read."))
        }
    }

    static func decodeTeam(_ data: Data) -> Result<TeamPayload, SharingWorkspaceError> {
        if data.count > maxFileBytes { return .failure(.tooLarge) }
        do {
            let raw = try JSONSerialization.jsonObject(with: data)
            guard !containsBannedTeamKey(raw) else {
                return .failure(.invalid("This team summary contains personal fields Daybook will not open."))
            }
            let payload = try decoder().decode(TeamPayload.self, from: data)
            if let problem = validateTeam(payload) { return .failure(.invalid(problem)) }
            if teamPayloadContainsPrivateFields(payload) {
                return .failure(.invalid("This team summary contains personal fields Daybook will not open."))
            }
            return .success(payload)
        } catch {
            return .failure(.invalid("This team summary could not be read."))
        }
    }

    // MARK: - Preview and apply plan

    static func previewPersonalImport(localRecords: [SessionRecord],
                                      localNotes: [UUID: String],
                                      payloads: [(file: String, payload: PersonalPayload)],
                                      archiveRevision: Int,
                                      metadataRevision: Int,
                                      includeNotes: Bool,
                                      edits: [UUID: Date] = [:],
                                      removedHere: [UUID: RemovedSession] = [:],
                                      settled: Set<String> = [],
                                      runningThread: UUID? = nil,
                                      nextSteps: Set<UUID> = [],
                                      skippedFiles: [String] = []) -> ImportPreview {
        let resolved = resolvingParts(payloads)
        let payloads = resolved.files
        var items: [ImportItem] = []
        var notes: [BoundNote] = []
        var rejectedNotes: [String] = []
        var problems: [String] = []
        var incomingByID: [UUID: (file: String, session: PersonalSession)] = [:]
        var disagreements: [UUID: [PersonalSession]] = [:]
        /// Sessions another Mac says it removed, by the version it took out.
        var removedElsewhere: [UUID: Set<String>] = [:]
        let localByID = Dictionary(localRecords.map { record -> (UUID, PersonalSession) in
            var session = portable(record)
            session.editedAt = edits[record.id]
            return (record.id, session)
        }, uniquingKeysWith: { first, _ in first })
        if localByID.count != localRecords.count { problems.append("Local session identifiers are ambiguous.") }

        for entry in payloads {
            if let problem = validatePersonal(entry.payload) {
                problems.append("\(entry.file): \(problem)")
                continue
            }
            for gone in entry.payload.removed ?? [] { removedElsewhere[gone.id, default: []].insert(gone.fingerprint) }
            for session in entry.payload.sessions {
                if let existing = incomingByID[session.id] {
                    if samePortable(existing.session, session) {
                        continue
                    }
                    disagreements[session.id, default: [existing.session]].append(session)
                    continue
                }
                incomingByID[session.id] = (entry.file, session)
            }
            if includeNotes {
                var seenNotes = Set<UUID>()
                let sessionIDs = Set(entry.payload.sessions.map(\.id))
                for note in entry.payload.notes {
                    let trimmed = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { continue }
                    if !sessionIDs.contains(note.recordID) {
                        rejectedNotes.append("A note in \(entry.file) does not belong to a session in that file.")
                        continue
                    }
                    if !seenNotes.insert(note.recordID).inserted {
                        rejectedNotes.append("A note in \(entry.file) is repeated.")
                        continue
                    }
                    notes.append(BoundNote(sourceRecordID: note.recordID, text: trimmed, sourceFile: entry.file))
                }
            }
        }

        var incomingSessions: [PersonalSession] = []
        for (id, entry) in incomingByID where disagreements[id] == nil {
            incomingSessions.append(entry.session)
        }
        incomingSessions.sort { left, right in
            if left.start == right.start { return left.id.uuidString < right.id.uuidString }
            return left.start < right.start
        }
        // Each note must agree across all copies of that same portable session.
        let grouped = Dictionary(grouping: notes, by: \.sourceRecordID)
        notes = grouped.compactMap { id, copies in
            guard disagreements[id] == nil else { return nil }
            guard Set(copies.map(\.text)).count == 1 else {
                rejectedNotes.append("Different notes for the same session were skipped (\(id.uuidString.prefix(8))).")
                return nil
            }
            return copies.first
        }.sorted { $0.sourceRecordID.uuidString < $1.sourceRecordID.uuidString }
        let availableNotes = Set(notes.map(\.sourceRecordID))
        for (id, versions) in disagreements.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let unique = versions.reduce(into: [PersonalSession]()) { list, session in
                if !list.contains(where: { samePortable($0, session) }) { list.append(session) }
            }
            items.append(ImportItem(sessionID: id, kind: .incomingDisagreement,
                                    incoming: unique.first, alternates: unique,
                                    local: localByID[id],
                                    reason: "These files disagree. This session and its notes are skipped until you keep a single version in the folder.",
                                    choice: .skip))
        }

        // Sorted starts let us check both sets without scanning every local
        // and incoming interval once per row. Keep the longest preceding end.
        let orderedLocal = localRecords.sorted { $0.start < $1.start }
        var localIndex = 0
        var previous: PersonalSession?
        for (index, session) in incomingSessions.enumerated() {
            while localIndex < orderedLocal.count && orderedLocal[localIndex].end <= session.start {
                localIndex += 1
            }
            let firstLocal = localIndex < orderedLocal.count ? orderedLocal[localIndex] : nil
            let next = index + 1 < incomingSessions.count ? incomingSessions[index + 1] : nil
            let neighbour = previous.flatMap { incomingOverlap($0, session) ? $0 : nil } ?? next
            if session.end > (previous?.end ?? .distantPast) { previous = session }
            if let problem = isValid(session) {
                items.append(ImportItem(sessionID: session.id, kind: .rejected, incoming: session, alternates: [],
                                        local: nil, reason: problem, choice: .skip))
                continue
            }
            if let local = localByID[session.id] {
                if samePortable(local, session) {
                    let canAddNote = availableNotes.contains(session.id) && localNotes[session.id] == nil
                    items.append(ImportItem(sessionID: session.id, kind: canAddNote ? .addNote : .duplicate,
                                            incoming: session, alternates: [], local: local,
                                            reason: canAddNote ? "The session is already here and has no local note."
                                                : "Already on this Mac. Existing notes are kept.",
                                            choice: canAddNote ? .takeIncoming : .skip))
                } else if localByID[copyIdentifier(of: session.id, in: session)] != nil {
                    items.append(ImportItem(sessionID: session.id, kind: .duplicate, incoming: session, alternates: [],
                                            local: local, reason: "Both versions are already on this Mac.",
                                            choice: .skip))
                } else if settled.contains(disagreement(local, session)) {
                    items.append(ImportItem(sessionID: session.id, kind: .duplicate, incoming: session, alternates: [],
                                            local: local,
                                            reason: "You kept this Mac’s version. You are asked again if either one changes.",
                                            choice: .skip))
                } else {
                    items.append(ImportItem(sessionID: session.id, kind: .conflict, incoming: session, alternates: [],
                                            local: local,
                                            reason: "This Mac and the folder disagree about the same session."
                                                + newer(local: local, incoming: session),
                                            choice: .keepLocal))
                }
                continue
            }
            let print = fingerprint(session)
            var removal: String?
            if let gone = removedHere[session.id] {
                removal = gone.fingerprint == print ? "You removed this session on this Mac."
                    : "You removed an earlier version of this session on this Mac, and it was changed on the other one."
            } else if removedElsewhere[session.id]?.contains(print) == true {
                removal = "You removed this session on another Mac."
            }
            func listed(_ kind: ImportKind, over other: PersonalSession?, _ reason: String, _ choice: ConflictChoice) {
                items.append(ImportItem(sessionID: session.id, kind: kind, incoming: session, alternates: [], local: other,
                                        reason: [removal, removal == nil || kind == .overlap ? reason : nil]
                                            .compactMap { $0 }.joined(separator: " "),
                                        choice: removal == nil ? choice : .skip))
            }
            if let overlap = firstLocal, overlaps(overlap, session) {
                listed(.overlap, over: portable(overlap),
                       "This session overlaps “\(overlap.name)” already on this Mac.", .skip)
                continue
            }
            if let other = neighbour, incomingOverlap(other, session) {
                listed(.overlap, over: other, "This session overlaps “\(other.name)” from the folder.", .skip)
                continue
            }
            listed(.add, over: nil, "New completed session.", .keepBoth)
        }
        // Only the version that was removed: one edited here since is newer than the removal, and stays.
        for (id, versions) in removedElsewhere.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let local = localByID[id], local.threadID != runningThread,
                  versions.contains(fingerprint(local)) else { continue }
            let known = items.firstIndex { $0.sessionID == id }
            if let known {
                guard items[known].kind == .duplicate || items[known].kind == .addNote else { continue }
                items.remove(at: known)
            }
            // The other Mac may never have had these, so taking them along is asked for by name.
            let written = [localNotes[id]?.isEmpty == false ? "note" : nil, nextSteps.contains(id) ? "next step" : nil]
                .compactMap { $0 }.joined(separator: " and ")
            items.append(ImportItem(sessionID: id, kind: .removeLocal, incoming: nil, alternates: [], local: local,
                                    reason: "You removed this session on another Mac."
                                        + (written.isEmpty ? "" : " Removing it here also removes the \(written) it has on this Mac."),
                                    choice: .skip, alsoRemoves: written.isEmpty ? nil : "its \(written)"))
        }
        let used = Set(incomingByID.values.map(\.session.workType)).union(localRecords.map(\.workType.rawValue))

        return ImportPreview(sourceFiles: payloads.map(\.file),
                             items: items,
                             notes: notes,
                             rejectedNotes: rejectedNotes,
                             problems: problems,
                             includeNotes: includeNotes,
                             archiveRevision: archiveRevision,
                             metadataRevision: metadataRevision,
                             localRecords: localRecords,
                             localNotes: localNotes,
                             newCategories: unknownCategories(in: payloads.map(\.payload), usedBy: used),
                             focusRules: focusRuleOffers(in: payloads.map(\.payload)),
                             notices: skippedFiles + resolved.notices.filter { !skippedFiles.contains($0) })
    }

    private static func newer(local: PersonalSession, incoming: PersonalSession) -> String {
        guard let here = local.editedAt, let there = incoming.editedAt, here != there else { return "" }
        return here > there ? " This Mac’s version was changed later." : " The folder’s version was changed later."
    }

    /// The same preview over history as it is now, with every choice kept that is still about the same two
    /// versions. The rest go back to what is safe.
    static func carryingChoices(from old: ImportPreview, to fresh: ImportPreview) -> ImportPreview {
        let earlier = Dictionary(old.items.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        var result = fresh
        for index in result.items.indices {
            let item = result.items[index]
            guard let before = earlier[item.sessionID], before.kind == item.kind,
                  before.incoming == item.incoming, before.local == item.local,
                  // A removal was agreed to with the note as it was then.
                  item.kind != .removeLocal || (before.alsoRemoves == item.alsoRemoves
                      && old.localNotes[item.sessionID] == fresh.localNotes[item.sessionID]) else { continue }
            result.items[index].choice = before.choice
        }
        for index in result.focusRules.indices {
            let offer = result.focusRules[index]
            result.focusRules[index].isAccepted = old.focusRules.contains {
                $0.isAccepted && $0.category == offer.category && $0.here == offer.here
            }
        }
        return result
    }

    static func previewStillCurrent(_ preview: ImportPreview,
                                    records: [SessionRecord],
                                    notes: [UUID: String],
                                    archiveRevision: Int,
                                    metadataRevision: Int) -> String? {
        if preview.archiveRevision != archiveRevision || preview.metadataRevision != metadataRevision {
            return "History or notes changed after this preview. Look for updates again."
        }
        if preview.localRecords != records || preview.localNotes != notes {
            return "History or notes changed after this preview. Look for updates again."
        }
        return nil
    }

    static func applyPlan(preview: ImportPreview, localRecords: [SessionRecord],
                          localNotes: [UUID: String], now: Date) -> Result<ApplyPlan, SharingWorkspaceError> {
        if !preview.problems.isEmpty { return .failure(.invalid(preview.problems.joined(separator: " "))) }
        let localByID = Dictionary(localRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard localByID.count == localRecords.count else {
            return .failure(.invalid("Local session identifiers are ambiguous."))
        }
        var adding: [SessionRecord] = []
        var removing: [SessionRecord] = []
        var replacements: [SessionRecord] = []
        var addedRecords: [SessionRecord] = []
        var replacedRecords: [SessionRecord] = []
        var incomingReplacements: [SessionRecord] = []
        var removedRecords: [SessionRecord] = []
        var idRemap: [UUID: UUID] = [:]
        var notes: [PersonalNote] = []
        var undoNotes: [UndoNote] = []
        var notesBefore: [UUID: String] = [:]

        for item in preview.items {
            if item.kind == .removeLocal {
                guard item.choice != .skip, let local = localByID[item.sessionID] else { continue }
                removing.append(local)
                removedRecords.append(local)
                continue
            }
            guard let incoming = item.incoming else { continue }
            switch item.kind {
            case .add:
                guard item.choice != .skip, let record = record(from: incoming) else { continue }
                adding.append(record)
                addedRecords.append(record)
                idRemap[incoming.id] = record.id
            case .overlap:
                guard item.choice == .keepBoth, let copy = record(from: incoming) else { continue }
                adding.append(copy)
                addedRecords.append(copy)
                idRemap[incoming.id] = copy.id
            case .incomingDisagreement:
                continue
            case .addNote:
                guard preview.includeNotes, item.choice != .skip,
                      localNotes[incoming.id] == nil, let local = localByID[incoming.id],
                      samePortable(portable(local), incoming) else { continue }
                idRemap[incoming.id] = incoming.id
            case .conflict:
                if item.choice == .takeIncoming {
                    // A note on this Mac stays with the session, whichever version of it is kept.
                    if let local = localByID[incoming.id] {
                        guard let record = mergedReplacement(local: local, incoming: incoming) else { continue }
                        removing.append(local)
                        replacements.append(record)
                        replacedRecords.append(local)
                        incomingReplacements.append(record)
                        idRemap[incoming.id] = record.id
                    }
                } else if item.choice == .keepBoth, let copy = copiedRecord(from: incoming), localByID[copy.id] == nil {
                    adding.append(copy)
                    addedRecords.append(copy)
                    idRemap[incoming.id] = copy.id
                }
            case .duplicate, .rejected, .removeLocal:
                continue
            }
        }

        if preview.includeNotes {
            var used = Set<UUID>()
            for note in preview.notes {
                guard let destination = idRemap[note.sourceRecordID] else { continue }
                if !used.insert(destination).inserted {
                    return .failure(.invalid("Two notes would land on the same session."))
                }
                let previous = localNotes[destination]
                if destination == note.sourceRecordID, let previous, !previous.isEmpty, previous != note.text {
                    continue
                }
                notes.append(PersonalNote(recordID: destination, text: note.text))
                undoNotes.append(UndoNote(recordID: destination, previous: previous, applied: note.text))
                if let previous { notesBefore[destination] = previous }
            }
        }

        if adding.isEmpty && removing.isEmpty && notes.isEmpty && preview.newCategories.isEmpty
            && !preview.focusRules.contains(where: \.isAccepted) {
            return .failure(.invalid("Nothing in this preview is selected to import."))
        }

        var undo = UndoReceipt(appliedAt: now, added: addedRecords, replaced: replacedRecords,
                               incomingReplacements: incomingReplacements, notes: undoNotes,
                               notesBefore: notesBefore)
        if !removedRecords.isEmpty { undo.removed = removedRecords }
        return .success(ApplyPlan(adding: adding, removing: removing, replacements: replacements,
                                  notes: notes, notesBefore: notesBefore, undo: undo, idRemap: idRemap))
    }

    static func copiedRecord(from incoming: PersonalSession) -> SessionRecord? {
        guard let copy = record(from: incoming) else { return nil }
        return SessionRecord(id: copyIdentifier(of: incoming.id, in: incoming), name: copy.name, workType: copy.workType, start: copy.start,
                             end: copy.end, workSeconds: copy.workSeconds, detectedApp: nil,
                             threadID: copyIdentifier(of: incoming.threadID, in: incoming), isAuto: copy.isAuto, pausedSpans: copy.pausedSpans,
                             breakOrigin: copy.breakOrigin, plannedLength: copy.plannedLength)
    }

    static func samePortable(_ left: PersonalSession, _ right: PersonalSession) -> Bool {
        left.id == right.id
            && left.name == right.name
            && left.workType == right.workType
            && abs(left.start.timeIntervalSince(right.start)) < 0.001
            && abs(left.end.timeIntervalSince(right.end)) < 0.001
            && abs(left.workSeconds - right.workSeconds) < 0.001
            && left.threadID == right.threadID
            && left.isAuto == right.isAuto
            && matchingPauses(left.pausedSpans, right.pausedSpans)
            && matchingDurations(left.plannedLength, right.plannedLength)
            && left.breakOrigin == right.breakOrigin
    }

    private static func matchingDurations(_ lhs: Double?, _ rhs: Double?) -> Bool {
        guard let left = lhs, let right = rhs else { return lhs == rhs }
        return abs(left - right) < 0.001
    }

    private static func matchingPauses(_ lhs: [Span]?, _ rhs: [Span]?) -> Bool {
        guard let left = lhs, let right = rhs else { return lhs == rhs }
        return left.count == right.count && zip(left, right).allSatisfy { a, b in
            abs(a.start.timeIntervalSince(b.start)) < 0.001 && abs(a.duration - b.duration) < 0.001
        }
    }

    static func overlaps(_ local: SessionRecord, _ incoming: PersonalSession) -> Bool {
        local.id != incoming.id && local.start < incoming.end && incoming.start < local.end
    }

    static func incomingOverlap(_ left: PersonalSession, _ right: PersonalSession) -> Bool {
        left.start < right.end && right.start < left.end
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The start of the day a team file calls `key`.
    static func day(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func clipped(_ text: String, _ limit: Int) -> String {
        if text.count <= limit { return text }
        return String(text.prefix(limit))
    }

    static func personalFileName(writerID: UUID) -> String {
        personalFilePrefix + writerID.uuidString.lowercased() + fileSuffix
    }

    static func teamFileName(shareKey: UUID) -> String {
        teamFilePrefix + shareKey.uuidString.lowercased() + fileSuffix
    }

    static func isPersonalFileName(_ name: String) -> Bool {
        (name.hasPrefix(personalFilePrefix) || name.hasPrefix(extraFilePrefix)) && name.hasSuffix(fileSuffix)
            && isSafeFileName(name)
    }

    static func isTeamFileName(_ name: String) -> Bool {
        name.hasPrefix(teamFilePrefix) && name.hasSuffix(fileSuffix) && isSafeFileName(name)
    }

    static func isSafeFileName(_ name: String) -> Bool {
        if name.isEmpty || name.count > 80 { return false }
        if name.contains("/") || name.contains("\\") || name.contains(":") || name.contains("\0") { return false }
        if name == "." || name == ".." || name.contains("..") { return false }
        return name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._")).contains($0) }
    }
}

enum SharingWorkspaceError: Error, Equatable, LocalizedError {
    case tooLarge
    case importTooLarge
    case invalid(String)
    case unsafePath(String)
    case folderMissing
    case sameFolder
    case overlappingFolders
    case insideDataFolder
    case symlink
    case settingsUnreadable(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "That file is too large for Daybook to open."
        case .importTooLarge: return "That is too much to import at once and still be able to undo. Choose fewer sessions."
        case .invalid(let text), .unsafePath(let text), .io(let text), .settingsUnreadable(let text): return text
        case .folderMissing: return "That folder is not available. If it is on another disk, connect it."
        case .sameFolder: return "Personal sync and team sharing need different folders."
        case .overlappingFolders: return "Personal sync and team sharing cannot use overlapping folders."
        case .insideDataFolder: return "Choose a folder outside Daybook’s own data folder."
        case .symlink: return "Daybook will not follow a shortcut or write through one."
        }
    }
}
