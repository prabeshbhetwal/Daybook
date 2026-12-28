import CryptoKit
import Foundation

/// What personal sync carries beside the sessions, and how a long history is cut into files. The first file is
/// a whole version 1 file under the name every version has used: Daybook 1.17 and earlier read the newest
/// sessions in it and pass over the keys added since. The others have names those versions pass over.
extension SharingWorkspace {
    /// A session taken out of one Mac's history. The fingerprint says which version was taken out, so a copy
    /// that was edited since is never treated as the removed one.
    struct RemovedSession: Codable, Equatable {
        var id: UUID
        var fingerprint: String
        var removedAt: Date

        init(id: UUID, fingerprint: String, removedAt: Date) {
            self.id = id
            self.fingerprint = fingerprint
            self.removedAt = removedAt
        }

        init(_ record: SessionRecord, removedAt: Date) {
            self.init(id: record.id, fingerprint: SharingWorkspace.fingerprint(SharingWorkspace.portable(record)),
                      removedAt: removedAt)
        }
    }

    /// What a session's category is on the Mac that sent it, so another Mac does not have to guess.
    struct PersonalCategory: Codable, Equatable {
        var id: String
        var name: String
        var symbolName: String
        var hue: String
        var countsTowardFocus: Bool
        var countsWhileWatching: Bool
        var remindsBreaks: Bool
        var isRetired: Bool
        /// Earlier settings of `countsTowardFocus`, oldest first, so a day counts the same on both Macs.
        var focusRuleChanges: [FocusRuleChange]? = nil

        init(_ definition: WorkTypeDefinition) {
            id = definition.id
            name = definition.name
            symbolName = definition.symbolName
            hue = definition.hue.rawValue
            countsTowardFocus = definition.countsTowardFocus
            countsWhileWatching = definition.countsWhileWatching
            remindsBreaks = definition.remindsBreaks
            isRetired = definition.isRetired
            focusRuleChanges = PersonalCategory.rules(definition.focusRuleChanges, now: definition.countsTowardFocus)
        }

        /// The changes that make a difference, oldest first and to the second; nil when there are none.
        private static func rules(_ changes: [FocusRuleChange]?, now countsNow: Bool) -> [FocusRuleChange]? {
            var counts = countsNow
            var kept: [FocusRuleChange] = []
            for change in (changes ?? []).sorted(by: { $0.from > $1.from }) where change.countedBefore != counts {
                let from = Date(timeIntervalSince1970: change.from.timeIntervalSince1970.rounded())
                kept.append(FocusRuleChange(from: from, countedBefore: change.countedBefore))
                counts = change.countedBefore
            }
            return kept.isEmpty ? nil : Array(kept.reversed())
        }

        /// Whether every day counts, or does not, as it does under `definition`.
        func countsLike(_ definition: WorkTypeDefinition) -> Bool {
            countsTowardFocus == definition.countsTowardFocus
                && PersonalCategory.rules(focusRuleChanges, now: countsTowardFocus)
                    == PersonalCategory.rules(definition.focusRuleChanges, now: definition.countsTowardFocus)
        }

        /// `definition` with this category's focus rule, for earlier days too, and everything else its own.
        func givingFocusRule(to definition: WorkTypeDefinition) -> WorkTypeDefinition {
            var next = definition
            next.countsTowardFocus = countsTowardFocus
            next.focusRuleChanges = PersonalCategory.rules(focusRuleChanges, now: countsTowardFocus)
            return next
        }

        /// The category as this Mac keeps it: under the same identifier, with a name none of `existing` has.
        func definition(among existing: [WorkTypeDefinition]) -> WorkTypeDefinition {
            let limit = WorkTypeDefinition.nameLimit
            let wanted = String(WorkTypeDefinition.normalisedName(name).prefix(limit))
            var free = wanted
            var number = 2
            while !isRetired, number < 100,
                  WorkTypeDefinition.nameProblem(free, for: id, among: existing) != nil {
                free = "\(wanted.prefix(limit - 3)) \(number)"
                number += 1
            }
            let symbols = Set(WorkTypeSymbols.groups.flatMap(\.symbols))
            return givingFocusRule(to: WorkTypeDefinition(
                id: id, name: free, symbolName: symbols.contains(symbolName) ? symbolName : WorkTypeSymbols.fallback,
                hue: WorkTypeHue(rawValue: hue) ?? .blue, countsWhileWatching: countsWhileWatching, isRetired: isRetired,
                remindsBreaks: remindsBreaks, countsTowardFocus: countsTowardFocus))
        }
    }

    /// Whether a category counts toward focus now, and the changes that decide for earlier days.
    struct FocusRule: Equatable {
        var counts: Bool
        var changes: [FocusRuleChange]?

        init(_ definition: WorkTypeDefinition) {
            let category = PersonalCategory(definition)
            counts = category.countsTowardFocus
            changes = category.focusRuleChanges
        }
    }

    /// A category both Macs have and count toward focus differently. This Mac's rule stays unless it is accepted.
    struct FocusRuleOffer: Equatable, Identifiable {
        var category: PersonalCategory
        /// What this Mac calls it, and the whole rule it has here, which the person compared the other one with.
        var name: String
        var here: FocusRule
        var isAccepted = false
        var id: String { category.id }
    }

    // MARK: - Categories

    private static var categoriesOfThisVersion: Set<String> {
        Set(WorkTypeCatalog.builtInDefinitions.map(\.id) + [WorkType.unsorted.rawValue])
    }

    /// The categories these sessions carry, but for the two that are the same everywhere. The built-in ones go
    /// too: what they are called stays with each Mac, and whether they count toward focus is compared.
    static func categories(usedBy sessions: [PersonalSession]) -> [PersonalCategory] {
        let used = Set(sessions.map(\.workType)).subtracting([WorkType.breakTime.rawValue, WorkType.unsorted.rawValue])
        return WorkTypeCatalog.shared.allDefinitions.filter { used.contains($0.id) }
            .prefix(maxCategories).map(PersonalCategory.init)
    }

    /// The categories in `payloads` that `sessions` use and this Mac does not know.
    static func unknownCategories(in payloads: [PersonalPayload], usedBy sessions: Set<String>) -> [PersonalCategory] {
        var seen = Set(WorkTypeCatalog.shared.allDefinitions.map(\.id)).union(categoriesOfThisVersion)
        return payloads.sorted { $0.exportedAt > $1.exportedAt }.flatMap { $0.categories ?? [] }.filter { category in
            sessions.contains(category.id) && !category.id.isEmpty && category.id.count <= maxNameLength
                && category.name.utf8.count <= maxNameBytes
                && !WorkTypeDefinition.normalisedName(category.name).isEmpty
                && !WorkTypeCatalog.shared.definition(for: WorkType(rawValue: category.id)).isUnkeptAILabel
                && seen.insert(category.id).inserted
        }
    }

    /// The categories in `payloads` this Mac has too and counts by another rule, as the latest send has them.
    static func focusRuleOffers(in payloads: [PersonalPayload]) -> [FocusRuleOffer] {
        let known = Dictionary(WorkTypeCatalog.shared.allDefinitions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return payloads.sorted { $0.exportedAt > $1.exportedAt }.flatMap { $0.categories ?? [] }
            .compactMap { category -> FocusRuleOffer? in
                guard seen.insert(category.id).inserted, let here = known[category.id],
                      !here.isHidden, !here.workType.isBreak, !category.countsLike(here) else { return nil }
                return FocusRuleOffer(category: category, name: here.name, here: FocusRule(here))
            }
    }

    // MARK: - Fingerprints

    /// Two versions of a session give the same fingerprint when `samePortable` holds for them. Times are
    /// taken to a tenth of a second, past what a trip through JSON can move.
    static func fingerprint(_ session: PersonalSession) -> String {
        func tenths(_ value: Double) -> String { String(format: "%.0f", (value * 10).rounded()) }
        var parts = [session.id.uuidString, session.name, session.workType,
                     tenths(session.start.timeIntervalSince1970), tenths(session.end.timeIntervalSince1970),
                     tenths(session.workSeconds), session.threadID.uuidString, session.isAuto ? "auto" : "own",
                     session.plannedLength.map(tenths) ?? "-", session.breakOrigin ?? "-"]
        if let pauses = session.pausedSpans {
            parts += pauses.map { tenths($0.start.timeIntervalSince1970) + "+" + tenths($0.duration) }
            parts.append("pauses")
        }
        return digest(parts).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Names one disagreement: the same session, in these two versions. Changing either asks again.
    static func disagreement(_ local: PersonalSession, _ incoming: PersonalSession) -> String {
        digest([fingerprint(local), fingerprint(incoming)]).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The identifier the folder's version takes when both are kept: the same every time, so keeping both
    /// twice, or on two Macs, still makes one copy.
    static func copyIdentifier(of id: UUID, in session: PersonalSession) -> UUID {
        var bytes = Array(digest(["copy", id.uuidString, fingerprint(session)]).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80   // version 8: made from a hash
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Each part is preceded by its length, so no two lists of parts read alike.
    private static func digest(_ parts: [String]) -> SHA256Digest {
        SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8))
    }

    // MARK: - Files of one history

    /// The files `payload` is written as: one when it fits, as every version has written it, and otherwise
    /// as many as it takes, each small enough for every version to open. The first holds everything that is
    /// not a session or its note.
    ///
    /// The others are named for this send alone, so writing them touches nothing of the send before.
    static func files(for payload: PersonalPayload) throws -> [(name: String, data: Data)] {
        let encoder = encoder()
        if payload.sessions.count <= maxSessions, payload.notes.count <= maxNotes {
            let whole = try encoder.encode(payload)
            if whole.count <= maxFileBytes {
                return [(personalFileName(writerID: payload.writerID), whole)]
            }
        }
        let send = String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(16))
        var head = payload
        head.sessions = []
        head.notes = []
        head.send = send
        head.part = maxFilesInFolder
        head.parts = maxFilesInFolder
        let notes = Dictionary(payload.notes.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        var groups: [(sessions: [PersonalSession], notes: [PersonalNote])] = [([], [])]
        var size = try encoder.encode(head).count
        // Newest first, so a version that reads only the first file has the days people look at.
        for session in payload.sessions.sorted(by: { $0.start > $1.start }) {
            let note = notes[session.id]
            var cost = try encoder.encode(session).count + 1
            if let note { cost += try encoder.encode(note).count + 1 }
            if size + cost > maxFileBytes || groups[groups.count - 1].sessions.count >= maxSessions,
               !groups[groups.count - 1].sessions.isEmpty {
                groups.append(([], []))
                size = 1_000
            }
            size += cost
            groups[groups.count - 1].sessions.append(session)
            if let note { groups[groups.count - 1].notes.append(note) }
        }
        guard groups.count <= maxFilesInFolder else { throw tooMuchToRead(hasNotes: !payload.notes.isEmpty) }
        return try groups.enumerated().map { index, group in
            var part = PersonalPayload(format: payload.format, version: payload.version, writerID: payload.writerID,
                                       exportedAt: payload.exportedAt, sessions: group.sessions, notes: group.notes)
            part.part = index + 1
            part.parts = groups.count
            part.send = send
            part.machine = payload.machine
            if index == 0 {
                part.categories = payload.categories
                part.removed = payload.removed
            }
            if let problem = validatePersonal(part) { throw SharingWorkspaceError.invalid(problem) }
            let data = try encoder.encode(part)
            guard data.count <= maxFileBytes else { throw SharingWorkspaceError.tooLarge }
            let name = index == 0 ? personalFileName(writerID: payload.writerID)
                : partPrefix(writerID: payload.writerID, send: send) + "\(index + 1)" + fileSuffix
            return (name, data)
        }
    }

    static func tooMuchToRead(hasNotes: Bool) -> SharingWorkspaceError {
        .invalid("This history is larger than another Mac can read (\(maxAggregateReadBytes / 1_000_000) MB). Nothing was sent, and the last send is still there."
                 + (hasNotes ? " Try again without notes." : ""))
    }

    static let stillArriving = "Another Mac’s history is still arriving in this folder, so some of its sessions aren’t listed yet. Look for updates again later."

    /// One send per Mac out of the files found: the one its first file names. Without that file nothing of it
    /// counts, since the send may still fail. While any of its files is missing, the notice says more is coming.
    static func resolvingParts(_ files: [(file: String, payload: PersonalPayload)])
        -> (files: [(file: String, payload: PersonalPayload)], notices: [String]) {
        var used = Set<Int>()
        var isArriving = false
        for (_, indices) in Dictionary(grouping: files.indices, by: { files[$0].payload.writerID }) {
            let firsts = indices.filter { (files[$0].payload.part ?? 1) == 1 }
            guard let lead = firsts.max(by: { files[$0].payload.exportedAt < files[$1].payload.exportedAt }) else {
                isArriving = true
                continue
            }
            let head = files[lead].payload
            let current = indices.filter {
                files[$0].payload.exportedAt == head.exportedAt && files[$0].payload.send == head.send
            }
            let count = head.parts ?? 1
            let found = Set(current.map { files[$0].payload.part ?? 1 })
            if !(1...maxFilesInFolder).contains(count) || !found.isSuperset(of: 1...count) { isArriving = true }
            used.formUnion(current)
        }
        return (files.indices.filter(used.contains).map { files[$0] }, isArriving ? [stillArriving] : [])
    }

    /// What the names of `writerID`'s files after the first start with. Not `personal-`: Daybook 1.17 and
    /// earlier read every file named so, and would take one of their own Mac's for another's.
    static func partPrefix(writerID: UUID, send: String? = nil) -> String {
        extraFilePrefix + writerID.uuidString.lowercased() + "-" + (send.map { $0 + "-" } ?? "")
    }

    /// Whether a file name is one of `writerID`'s.
    static func isPersonalFile(_ name: String, of writerID: UUID) -> Bool {
        name == personalFileName(writerID: writerID) || name.hasPrefix(partPrefix(writerID: writerID))
    }
}
