import Foundation

/// Sessions and rules whose name spells one category while they are filed
/// under another, gathered by the category the name spells.
struct NameCategoryTidy: Equatable {
    /// The category the name spells.
    let target: WorkType
    /// The sessions' threads, the running one included.
    let threads: [UUID]
    /// Where those sessions are filed now, for the sentence.
    let filedUnder: [WorkType]
    let rules: [ActivityRule]
    /// Whether the sessions are one day's, which the sentence then says.
    var isOneDay = false

    /// Changes when a session or rule joins, so a kept tidy-up comes back.
    var signature: String {
        (threads.map(\.uuidString) + rules.map(\.id.uuidString)).sorted().joined(separator: ",")
    }

    /// Describe filing only. Matching apps and rules can already give a
    /// session credit towards a goal in another category.
    var sentence: String {
        let name = "“\(target.displayName)”"
        let places = filedUnder.map(\.displayName).joined(separator: " and ")
        var parts: [String] = []
        if !threads.isEmpty {
            let noun = threads.count == 1 ? "1 session named \(name) is" : "\(threads.count) sessions named \(name) are"
            parts.append((isOneDay ? "today, " : "") + "\(noun) filed under \(places)")
        }
        if !rules.isEmpty {
            let ruleNoun = rules.count == 1 ? "the rule \(name) files" : "\(rules.count) rules named \(name) file"
            let destination = Set(rules.map(\.workType)) == Set(filedUnder) && !threads.isEmpty
                ? "there" : "under " + rules.map(\.workType.displayName).uniqued().joined(separator: " and ")
            parts.append("\(ruleNoun) new \(threads.isEmpty ? "sessions" : "ones") \(destination)")
        }
        let opening = parts.joined(separator: ", and ")
        return opening.prefix(1).uppercased() + opening.dropFirst() + "."
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// What one Move did, so Undo can put it back exactly.
struct NameCategoryTidyUndo {
    let target: WorkType
    var corrections: [UUID] = []
    var rules: [ActivityRule] = []

    var isEmpty: Bool { corrections.isEmpty && rules.isEmpty }

    var sentence: String {
        guard !isEmpty else { return "Nothing moved." }
        var things: [String] = []
        if !corrections.isEmpty { things.append(corrections.count == 1 ? "1 session" : "\(corrections.count) sessions") }
        if !rules.isEmpty { things.append(rules.count == 1 ? "the rule" : "\(rules.count) rules") }
        return "Moved \(things.joined(separator: " and ")) to \(target.displayName)."
    }

    func movedRule(_ original: ActivityRule) -> ActivityRule {
        var rule = original
        rule.workType = target
        return rule
    }

    /// The same session can also be restored from its own Undo or Retry.
    func standing(in receipts: [SessionStoreCorrectionState]) -> NameCategoryTidyUndo? {
        var remaining = self
        let available = Set(receipts.map(\.id))
        remaining.corrections.removeAll { !available.contains($0) }
        return remaining.isEmpty ? nil : remaining
    }
}

extension SessionStore {
    /// With a day, only sessions with a stretch on that day, and the running
    /// one: the goal tile is a day's, and offering every past session from it
    /// read as sixteen of today's when two were.
    func nameCategoryTidies(rules: [ActivityRule], on day: Date? = nil) -> [NameCategoryTidy] {
        let calendar = Calendar.current
        var threads: [UUID: (name: String, type: WorkType)] = [:]
        for record in engine.archive.records where !record.workType.isBreak {
            if let day, !calendar.isDate(record.start, inSameDayAs: day),
               !calendar.isDate(record.end, inSameDayAs: day) { continue }
            threads[record.threadID] = (record.name, record.workType)
        }
        if engine.state != .idle {
            let includeRunning: Bool
            if let day, let bounds = calendar.dateInterval(of: .day, for: day) {
                includeRunning = engine.runningSpan.map { $0.end > bounds.start && $0.start < bounds.end } ?? false
            } else {
                includeRunning = true
            }
            if includeRunning {
                threads[engine.activeThreadID] = (engine.sessionName, engine.activeWorkType)
            }
        }
        var byTarget: [WorkType: (threads: [UUID], filed: [WorkType], rules: [ActivityRule])] = [:]
        for (thread, value) in threads.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let target = SessionNaming.contradicts(name: value.name, workType: value.type) else { continue }
            byTarget[target, default: ([], [], [])].threads.append(thread)
            if byTarget[target]?.filed.contains(value.type) == false { byTarget[target]?.filed.append(value.type) }
        }
        for rule in rules {
            guard let target = SessionNaming.contradicts(name: rule.name, workType: rule.workType) else { continue }
            byTarget[target, default: ([], [], [])].rules.append(rule)
        }
        return WorkType.startable.compactMap { target in
            byTarget[target].map { NameCategoryTidy(target: target, threads: $0.threads,
                                                    filedUnder: $0.filed, rules: $0.rules,
                                                    isOneDay: day != nil) }
        }
    }

    /// One receipt per session. A refused journal finalisation can leave the
    /// edit in place, so use its actual receipt and stop on either failure.
    func fileSessionsUnderTheirNamedCategory(_ tidy: NameCategoryTidy, settings: SettingsModel) -> NameCategoryTidyUndo {
        var made = NameCategoryTidyUndo(target: tidy.target)
        for thread in tidy.threads {
            let previous = lastCorrection?.id
            let saved = applyCorrection(threadID: thread, correction: .workType(tidy.target), clearingCategoryName: true)
            if let receipt = lastCorrection, receipt.id != previous, receipt.threadID == thread,
               receipt.clearedCategoryName == true, receipt.correction == .workType(tidy.target) {
                made.corrections.append(receipt.id)
            }
            if !saved { return made }
        }
        for rule in tidy.rules {
            guard settings.activityRules.contains(rule) else {
                publishCorrectionError("A rule changed. Review it before moving it.")
                break
            }
            let moved = made.movedRule(rule)
            settings.saveActivityRule(moved)
            guard settings.activityRules.contains(moved) else {
                publishCorrectionError("Couldn’t save the category for the rule.")
                break
            }
            made.rules.append(rule)
        }
        return made
    }

    /// Keep exactly what is still outstanding. Never replace an edited rule
    /// or re-create one the person has deleted since the move.
    func undoNameCategoryTidy(_ changes: inout NameCategoryTidyUndo, settings: SettingsModel) -> Bool {
        while let id = changes.corrections.last {
            let saved = undoCorrection(expectedID: id)
            if saved || !corrections.contains(where: { $0.id == id }) { changes.corrections.removeLast() }
            if !saved { return false }
        }
        while let rule = changes.rules.last {
            guard settings.activityRules.contains(changes.movedRule(rule)) else {
                changes.rules.removeLast()
                publishCorrectionError("The rule changed after the move. Its newer settings were kept.")
                return false
            }
            settings.saveActivityRule(rule)
            guard settings.activityRules.contains(rule) else {
                publishCorrectionError("Couldn’t put the rule back. Try Undo again.")
                return false
            }
            changes.rules.removeLast()
        }
        return true
    }
}
