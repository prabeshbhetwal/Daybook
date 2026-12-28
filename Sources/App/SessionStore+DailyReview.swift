import Foundation

/// The optional end-of-day review's read model. It gathers unanswered
/// activity, corrections, notes, the day's figures and the next actions
/// Focus already offers. It writes nothing: Finish, Continue and every
/// answer stay on the paths those surfaces already own.
extension SessionStore {
    /// Offered when today can be wrapped up, or when something is still
    /// waiting for an answer. A running session does not hide an away
    /// question; it does keep Wrap up from being the reason.
    var dailyReviewOffered: Bool {
        wrapUpOffered || hasUnresolvedAwayDecision || dailyReviewHasUnanswered()
    }

    /// The review for `date`, or for today when `date` is nil. Days are
    /// `periodCalendar`'s, so a check can hand in its own calendar.
    func dailyReviewSnapshot(on date: Date? = nil) -> DailyReviewSnapshot {
        let calendar = periodCalendar
        let day = calendar.startOfDay(for: date ?? now())
        let projection = storyDayProjection(on: day, calendar: calendar)
        let sessions = projection.sessions.compactMap { entry -> DaySession? in
            if case .session(let session) = entry { return session }
            return nil
        }
        let hasFocus = sessions.contains(where: { $0.countsAsFocus && $0.worked > 0 })
        let current = calendar.isDate(day, inSameDayAs: now())
        let pending = current && hasUnresolvedAwayDecision
        let rhythm = dayReviewRhythm(on: day)
        let writing = dayReviewWriting(on: day)
        let steps = dayReviewSteps(on: day, sessions: sessions)
        return DailyReviewSnapshot(
            day: day,
            figuresLine: hasFocus ? dailyReviewFiguresLine(projection) : "",
            sessionRunning: current && !pending && (sessions.contains(where: \.isRunning) || engine.state != .idle),
            pendingAway: pending,
            dayIsCurrent: current,
            unanswered: dailyReviewUnanswered(on: day, sessions: sessions, naming: reviewNamingTargets(projection),
                                              calendar: calendar),
            corrections: dailyReviewCorrections(on: day, sessions: sessions, calendar: calendar),
            recovery: dailyReviewRecovery(),
            notes: dailyReviewNotes(sessions: sessions),
            sessions: sessions,
            nextActions: dailyReviewNextActions(dayIsCurrent: current),
            canFinish: true,
            ribbon: dayRibbon(for: projection, includesPace: false),
            rhythm: rhythm,
            headline: dayReviewHeadline(rhythm, on: day),
            accomplishments: writing.day,
            projectAccomplishments: writing.project,
            openSteps: steps.open,
            completedSteps: steps.completed,
            agents: DailyReviewAgents(
                yours: sessions.reduce(0) { $0 + max(0, $1.worked - $1.agent + $1.together) },
                agents: sessions.reduce(0) { $0 + $1.agent },
                together: sessions.reduce(0) { $0 + $1.together }))
    }

    func dayReviewWriting(on day: Date) -> (day: [DayReviewAccomplishment], project: [ProjectHistoryAccomplishment]) {
        let key = DailyGoalList.dayKey(day, calendar: periodCalendar)
        let document = projectHistoryArchive.document
        return ((document.dayAccomplishments ?? []).filter { $0.day == key },
                document.accomplishments.filter { periodCalendar.isDate($0.date, inSameDayAs: day) })
    }

    func saveDayReviewAccomplishment(_ title: String, on day: Date, id: UUID) -> SessionMetadataWriteResult {
        let key = DailyGoalList.dayKey(day, calendar: periodCalendar)
        guard projectHistoryArchive.saveDayAccomplishment(id: id, day: key, title: title) else {
            return .failed(projectHistoryArchive.lastWriteError ?? "Could not save the accomplishment.")
        }
        objectWillChange.send()
        return .saved
    }

    func changeDayReviewAccomplishment(_ original: DayReviewAccomplishment,
                                       title: String?) -> SessionMetadataWriteResult {
        guard projectHistoryArchive.changeDayAccomplishment(original, title: title) else {
            return .failed(projectHistoryArchive.lastWriteError ?? "Could not save the accomplishment.")
        }
        objectWillChange.send()
        return .saved
    }

    func dayReviewAccomplishmentUndo(on day: Date) -> ProjectHistoryUndo? {
        guard let undo = projectHistoryArchive.document.lastUndo,
              case .changedDayAccomplishment(let item, _, _) = undo,
              item.day == DailyGoalList.dayKey(day, calendar: periodCalendar) else { return nil }
        return undo
    }

    func undoDayReviewAccomplishment(_ undo: ProjectHistoryUndo) -> SessionMetadataWriteResult {
        guard projectHistoryArchive.document.lastUndo == undo, undoProjectHistory() else {
            return .failed(projectHistoryArchive.lastWriteError ?? "That accomplishment changed before Undo.")
        }
        return .saved
    }

    func dayReviewHeadline(_ rhythm: DayReviewRhythm, on day: Date) -> String {
        let current = periodCalendar.isDate(day, inSameDayAs: now())
        let met = pastGoals(on: day)?.results.contains { $0.kind == .target && $0.met && $0.paused != true } ?? false
        let currentMet = current && unifiedGoalRows(on: day).contains { $0.isTarget && $0.achieved >= $0.goal }
        var first = met || currentMet
        if first, let start = periodCalendar.dateInterval(of: .weekOfYear, for: day)?.start {
            var cursor = start
            while cursor < periodCalendar.startOfDay(for: day) {
                guard let saved = pastGoals(on: cursor), !saved.results.isEmpty,
                      !saved.results.contains(where: { $0.kind == .target && ($0.met || $0.unjudged == true) }),
                      let next = periodCalendar.date(byAdding: .day, value: 1, to: cursor) else {
                    first = false
                    break
                }
                cursor = next
            }
        }
        return rhythm.headline(firstGoalThisWeek: first, isCurrent: current)
    }

    private func dayReviewSteps(on day: Date, sessions: [DaySession])
        -> (open: [DailyReviewStep], completed: [DailyReviewStep]) {
        let ids = Set(sessions.flatMap(\.recordIDs))
        var open: [DailyReviewStep] = []
        var completed: [DailyReviewStep] = []
        for record in engine.archive.records.reversed() {
            guard let step = sessionMetadata(for: record.id)?.nextStep else { continue }
            let row = DailyReviewStep(id: record.id,
                                      sessionTitle: record.workType.sessionTitle(named: record.name), value: step)
            if let completion = step.completedAt, periodCalendar.isDate(completion, inSameDayAs: day) {
                completed.append(row)
            } else if ids.contains(record.id), !step.dismissed, step.completedAt == nil {
                open.append(row)
            }
        }
        return (open, completed.sorted { ($0.value.completedAt ?? .distantPast) > ($1.value.completedAt ?? .distantPast) })
    }

    func dailyReviewPendingID() -> UUID? { engine.pendingDecisionID }

    /// Next actions already on Focus, capped the same way. A live session
    /// or a waiting away question leaves the list empty. An undone
    /// historical away answer does not.
    func dailyReviewNextActions(dayIsCurrent: Bool = true) -> [DailyReviewNextAction] {
        guard dayIsCurrent, !hasUnresolvedAwayDecision, engine.state == .idle else { return [] }
        let threads = continuableThreads
        if !threads.isEmpty {
            return threads.prefix(3).map(DailyReviewNextAction.continueThread)
        }
        let starts = quickStarts.prefix(3).map(DailyReviewNextAction.quickStart)
        return starts.isEmpty ? [.startSession] : Array(starts)
    }

    /// Re-reads idle state, a waiting away question and the action's own
    /// eligibility immediately before dispatch. A session started after the
    /// review drew must not be replaced by a stale Continue or Start.
    @discardableResult
    func takeDailyReviewNextAction(_ action: DailyReviewNextAction) -> Bool {
        guard engine.state == .idle, !hasUnresolvedAwayDecision else { return false }
        guard dailyReviewNextActions().contains(action) else { return false }
        switch action {
        case .continueThread(let thread):
            guard continuableThreads.contains(where: { $0.threadID == thread.threadID }) else { return false }
            continueThread(thread)
            return engine.state != .idle
        case .quickStart(let quick):
            startQuick(quick)
            return engine.state != .idle
        case .startSession:
            return true
        }
    }

    /// Whether `action` is still the one Focus would offer right now.
    func dailyReviewAllows(_ action: DailyReviewNextAction) -> Bool {
        engine.state == .idle && !hasUnresolvedAwayDecision && dailyReviewNextActions().contains(action)
    }

    // MARK: - Figures from one projection

    private func dailyReviewFiguresLine(_ projection: StoryDayProjection) -> String {
        NoteFacts.figuresLine(focused: projection.focused, sessions: projection.focusSessionCount,
                              goal: engine.store.dailyGoal, goalCredit: projection.goalCredit)
    }

    /// A digest row can join short stretches or mix named and unnamed
    /// records. Offer only the exact stretch the editor will change.
    private func reviewNamingTargets(_ projection: StoryDayProjection) -> [DaySession] {
        projection.chronology.compactMap { item in
            guard case .moment(.entry(.session(let stretch))) = item,
                  !stretch.isRunning, stretch.countsAsFocus,
                  stretch.worked >= Self.nameSuggestionMinimumWorked,
                  stretch.name.allSatisfy(\.isWhitespace) else { return nil }
            return stretch
        }
    }

    /// Unanswered items without building the full snapshot, for the offer.
    private func dailyReviewHasUnanswered() -> Bool {
        if hasUnresolvedAwayDecision { return true }
        let calendar = periodCalendar
        let day = calendar.startOfDay(for: now())
        if engine.awayDecisions.contains(where: { !$0.isResolved && dailyReviewDayOverlaps($0.range, day: day, calendar: calendar) }) {
            return true
        }
        let projection = storyDayProjection(on: day, calendar: calendar)
        if !reviewNamingTargets(projection).isEmpty { return true }
        let sessions = projection.sessions.compactMap { entry -> DaySession? in
            if case .session(let session) = entry { return session }
            return nil
        }
        return sessions.contains { correctionSuggestion(for: $0) != nil }
    }

    // MARK: - Unanswered

    private func dailyReviewUnanswered(on day: Date, sessions: [DaySession],
                                       naming: [DaySession], calendar: Calendar) -> [DailyReviewUnanswered] {
        var items: [DailyReviewUnanswered] = []
        let pendingRange = (engine.pendingAwayRange ?? pendingAwayRange).map {
            DateInterval(start: $0.start, end: max($0.start, $0.end))
        }
        let localPendingRange = pendingRange.flatMap { range in
            calendar.dateInterval(of: .day, for: day)?.intersection(with: range)
        }
        if hasUnresolvedAwayDecision,
           calendar.isDate(day, inSameDayAs: now()) || (localPendingRange?.duration ?? 0) > 0 {
            let detail: String
            if let range = localPendingRange ?? pendingRange {
                detail = "\(Tokens.timeRange(range.start, range.end)) is waiting for an answer."
            } else if let away = pendingAway {
                detail = "\(DurationText.compact(away)) away is waiting for an answer."
            } else {
                detail = "An away stretch is waiting for an answer."
            }
            items.append(DailyReviewUnanswered(
                id: "pending-away",
                kind: .pendingAway,
                title: "Answer what happened while you were away",
                detail: detail,
                link: .story,
                visibleRange: localPendingRange))
        }
        for receipt in engine.awayDecisions where !receipt.isResolved {
            guard dailyReviewDayOverlaps(receipt.range, day: day, calendar: calendar) else { continue }
            if items.contains(where: { $0.kind == .pendingAway }) { continue }
            items.append(DailyReviewUnanswered(
                id: "away-\(receipt.id.uuidString)",
                kind: .unansweredAway,
                title: receipt.title,
                detail: "\(Tokens.timeRange(receipt.range.start, receipt.range.end)) · \(DurationText.compact(receipt.range.duration))",
                link: .story,
                receipt: receipt,
                visibleRange: calendar.dateInterval(of: .day, for: day)?.intersection(with: receipt.range)))
        }
        for session in naming {
            items.append(DailyReviewUnanswered(
                id: "unnamed-\(session.id.uuidString)",
                kind: .unnamedSession,
                title: "Name this session",
                detail: "\(session.workType.displayName) · \(DurationText.compact(session.worked))",
                link: .rename(session)))
        }
        for session in sessions {
            guard let offer = correctionSuggestion(for: session) else { continue }
            items.append(DailyReviewUnanswered(
                id: "offer-\(session.id.uuidString)",
                kind: .correctionOffer,
                title: "You usually file this as \(offer.displayName)",
                detail: session.workType.sessionTitle(named: session.name),
                link: .session(session)))
        }
        return items
    }

    // MARK: - Corrections and notes

    private func dailyReviewCorrections(on day: Date, sessions: [DaySession],
                                        calendar: Calendar) -> [DailyReviewCorrection] {
        let undoID: UUID?
        if case .field(let state) = lastUndo, editUndoKind != nil {
            undoID = state.id
        } else {
            undoID = nil
        }
        return corrections.compactMap { correction -> DailyReviewCorrection? in
            let onDay: Bool
            if let made = correction.madeAt {
                onDay = calendar.isDate(made, inSameDayAs: day)
            } else if correction.restructure == .removal, let range = correction.removedRange {
                onDay = dailyReviewDayOverlaps(range, day: day, calendar: calendar)
            } else {
                onDay = dailyReviewSession(for: correction, in: sessions) != nil
            }
            guard onDay else { return nil }
            let session = dailyReviewSession(for: correction, in: sessions)
            return DailyReviewCorrection(
                id: correction.id,
                title: dailyReviewCorrectionTitle(correction),
                detail: session.map { $0.workType.sessionTitle(named: $0.name) }
                    ?? correction.originalFields.workType.sessionTitle(named: correction.originalFields.name),
                session: session,
                canUndo: correction.id == undoID,
                scopeNote: correctionScopeNote(expectedID: correction.id))
        }
    }

    /// The day's row whose record IDs the correction actually touched. A
    /// continued thread's other stretch is not a match, and a missing record
    /// leaves the row without a link.
    private func dailyReviewSession(for correction: SessionStoreCorrectionState,
                                    in sessions: [DaySession]) -> DaySession? {
        let ids = dailyReviewCorrectionRecordIDs(correction)
        guard !ids.isEmpty else { return nil }
        return sessions.first { session in
            !Set(session.recordIDs).isDisjoint(with: ids) || ids.contains(session.id)
        }
    }

    private func dailyReviewCorrectionRecordIDs(_ correction: SessionStoreCorrectionState) -> Set<UUID> {
        if let targets = correction.targetRecordIDs, !targets.isEmpty { return targets }
        if !correction.archiveRecordIDs.isEmpty { return correction.archiveRecordIDs }
        let restored = (correction.removedRecords ?? []) + (correction.addedRecords ?? [])
        return Set(restored.map(\.id))
    }

    private func dailyReviewDayOverlaps(_ range: DateInterval, day: Date, calendar: Calendar) -> Bool {
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        return range.start < dayEnd && range.end > day
    }

    private func dailyReviewRecovery() -> DailyReviewRecovery? {
        guard let message = correctionError else { return nil }
        return DailyReviewRecovery(
            revision: correctionRetryRevision,
            message: message,
            retryLabel: dailyReviewRetryLabel(),
            canRetry: canRetryCorrection,
            canDismiss: !canRetryCorrection && pendingAwaySaveError == nil)
    }

    private func dailyReviewRetryLabel() -> String {
        switch correctionRetry {
        case .undo(let state)?:
            return "Retry undoing \(dailyReviewCorrectionTitle(state))"
        case .correction(_, _, let correction, _, _)?:
            switch correction {
            case .rename: return "Retry renaming the session"
            case .workType: return "Retry changing the category"
            case .removed: return "Retry removing the session"
            }
        case .split?: return "Retry splitting the session"
        case .merge?: return "Retry joining the session"
        case .awayUndo?: return "Retry undoing the away answer"
        case .awayDecision?: return "Retry saving the away answer"
        case .legacy?: return "Retry the away answer"
        case .ending?: return "Retry ending the session"
        case .discarding?: return "Retry discarding the session"
        case .longAway?: return "Retry saving the long absence"
        case nil: return "Retry"
        }
    }

    private func dailyReviewCorrectionTitle(_ correction: SessionStoreCorrectionState) -> String {
        switch correction.correction {
        case .rename(let name):
            return name.allSatisfy(\.isWhitespace) ? "Session renamed" : "Renamed to \(name)"
        case .workType(let type):
            return "Changed to \(type.displayName)"
        case .removed:
            switch correction.restructure {
            case .split: return "Session split"
            case .merge: return "Sessions joined"
            case .rewrite: return "Session rewritten"
            case .addition: return "Session added"
            case .removal, nil: return "Session removed"
            }
        }
    }

    private func dailyReviewNotes(sessions: [DaySession]) -> [DailyReviewNote] {
        sessions.flatMap { session in
            session.recordIDs.compactMap { id -> DailyReviewNote? in
                let note = sessionMetadata(for: id)?.note?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let note, !note.isEmpty else { return nil }
                return DailyReviewNote(id: id, sessionTitle: session.workType.sessionTitle(named: session.name),
                                       text: note, session: session)
            }
        }
    }
}
