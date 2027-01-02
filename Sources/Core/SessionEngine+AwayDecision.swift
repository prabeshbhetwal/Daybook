import Foundation

extension SessionEngine {
    /// Answers the pending question, optionally naming the break, or saving the
    /// meeting it was beside time left uncounted. The store's
    /// one entry point for decisions; `transition(on: .decision)` remains for
    /// tests and for answers without a name.
    @discardableResult
    func decide(_ decision: UserDecision, label: String? = nil, meeting: AwayMeeting? = nil) -> Bool {
        guard prepareCorrection() else { return false }
        guard case .awaitingUserDecision = state else { return false }
        let previousID = pendingDecisionID
        awayDecisionError = nil
        pendingAwayLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingAwayMeeting = meeting
        transition(on: .decision(decision))
        // An answer to a question held at a second absence past the cap is
        // kept and then ends the session, so idle is a saved answer too.
        // Promoting a queued second absence advances `pendingDecisionID`.
        return awayDecisionError == nil && (!isAwaitingCorrection || pendingDecisionID != previousID)
    }

    func apply(_ decision: UserDecision, promoteQueuedAbsence: Bool = true) {
        guard case .awaitingUserDecision(let away, _) = state else { return }
        guard prepareCorrection() else { return }
        // Answered before any sample saw a second absence pass the cap.
        let heldAt = secondAbsenceOutgrewCap()
        let before = snapshot()
        // Capitalised for the record — the timeline shows it as a title — and
        // consumed here whatever the answer, so it cannot leak into a later one.
        let breakName: String = {
            guard let label = pendingAwayLabel, !label.isEmpty else { return "Break" }
            return label.prefix(1).uppercased() + label.dropFirst()
        }()
        pendingAwayLabel = nil
        let meeting = decision == .continueSession ? pendingAwayMeeting : nil
        pendingAwayMeeting = nil
        // Prepare all durable changes before mutating the live state. Answering
        // is presence; any second absence remains excluded, whichever answer wins.
        let moment = now()
        let openSpan = heldAt == nil ? openNonCountingInterval(until: moment) : nil
        // A break app's pause takes in any absence inside it and is never asked
        // about, as when no question waits.
        let wasInBreakApp = pauseStartDate != nil
        let breakPause = wasInBreakApp ? openSpan : nil
        let openAway = wasInBreakApp ? nil : openSpan
        // One absence in two pieces, which a relaunch behind a lock leaves, is
        // one absence.
        let recordedShadowSpans = AgentLane.merged(shadowAwaySpans + (openAway.map { [$0] } ?? []))
        let shadow = shadowAway + (openAway?.duration ?? 0)
        // Restore restamps the accounting anchor, never the actual absence.
        // Keep both the original range and work already earned before it.
        let returnedAt = awayReturnedAt ?? decisionStartDate
        let awayStarted = returnedAt?.addingTimeInterval(-away)
        let decisionID = pendingDecisionID ?? UUID()
        // Judged before the state changes, because it reads the pending one.
        let keepsThread = returnKeepsThread
        let originalName = sessionName
        let originalWorkType = activeWorkType
        let originalThread = activeThreadID
        let originalStart = sessionStartDate
        // `elapsed` already excludes `shadowAway` and any open pause or absence.
        let availableWork = elapsed
        let beforeSpan = max(0, (awayStarted ?? moment).timeIntervalSince(originalStart))
        let heldDuration = heldAt.map { interval(from: $0) } ?? 0
        let breakPaused = breakPause?.duration ?? 0
        let afterDecisionWork = max(0, (decisionStartDate.map { interval(from: $0) } ?? 0)
            - shadow - heldDuration - breakPaused)
        let beforeReturn = min(availableWork, beforeSpan, max(0, workBeforePendingAway
            ?? max(0, availableWork - afterDecisionWork)))
        let afterReturn = max(0, availableWork - beforeReturn)
        var additions: [SessionRecord] = []
        var answerRecord: SessionRecord?
        if decision != .mergeTime {
            if decision == .tookBreak, let awayStarted,
               away >= store.minimumRecordedSession {
                let record = SessionRecord(id: decisionID, name: breakName, workType: .breakTime,
                    start: awayStarted, end: awayStarted.addingTimeInterval(away),
                    workSeconds: away, threadID: decisionID,
                    breakOrigin: .answered)
                answerRecord = record
                additions.append(record)
            }
            if let awayStarted,
               let record = meeting?.record(id: decisionID, within: DateInterval(start: awayStarted, duration: max(0, away))),
               record.workSeconds >= store.minimumRecordedSession {
                answerRecord = record
                additions.append(record)
            }
            if beforeReturn >= store.minimumRecordedSession {
                additions.append(SessionRecord(id: activeRecordID,
                    name: originalName, workType: originalWorkType,
                    start: originalStart, end: min(max(awayStarted ?? moment, originalStart), moment),
                    workSeconds: beforeReturn, detectedApp: activeDetectedApp,
                    threadID: originalThread, isAuto: activeIsAuto,
                    pausedSpans: trustedPausedSpans(until: awayStarted ?? moment),
                    agentSpans: agentSpansSoFar(until: awayStarted ?? moment))
                    .stamped(activeProvenance))
            }
        }
        if let existing = archive.records.first(where: { $0.id == decisionID }),
           existing != answerRecord {
            awayDecisionError = "An answer is already saved for this stretch. Its record was kept. Reopen the day to see it."
            return
        }
        if decision == .mergeTime, archive.records.contains(where: {
            $0.id == activeRecordID
        }) {
            awayDecisionError = "The preceding stretch is already saved. Finish the original uncounted answer before changing this stretch."
            return
        }
        if let error = validateDecisionEffects(additions) {
            awayDecisionError = error
            return
        }
        awayDecisionError = nil
        if let breakPause {
            totalPausedDuration += breakPause.duration
            addPausedSpan(breakPause.start, breakPause.end)
        }
        let oldPaused = totalPausedDuration
        pauseStartDate = heldAt
        awayInterval = nil
        shadowAway = 0
        shadowAwaySpans = []
        departureApp = nil
        decisionStartDate = nil
        awayReturnedAt = nil
        pendingDecisionID = nil
        workBeforePendingAway = nil

        switch decision {
        case .mergeTime:
            totalPausedDuration -= away   // it was work after all (D12)
            if let awayStarted {
                pausedSpans = AgentLane.subtracting(
                    [DateInterval(start: awayStarted, duration: max(0, away))], from: pausedSpans)
            }
            // "I was working" answered the *first* gap. A second absence the
            // card sat through was never part of the question and stays
            // excluded, with exact spans preserved.
            totalPausedDuration += shadow
            for span in recordedShadowSpans { addPausedSpan(span.start, span.end) }
            state = .running

        case .continueSession, .tookBreak, .resetTimer:
            // The session ended when they walked away. Holding it open across
            // the gap made one record span an afternoon, so its elapsed figure
            // measured the span of the work rather than any stretch worked —
            // which is how the hero timer came to read 5h 57m.
            let thread = activeThreadID
            // Same work, resumed — unless they said it was something else, or
            // came back into a different app than the one they left in, which
            // is new work. `Continue Today` groups by thread, so this is what
            // keeps an afternoon split by lunch reading as one job, and what
            // keeps the old job one click away when the afternoon moved on.
            let continues = decision != .resetTimer && keepsThread
            let postReturnPauses = returnedAt.map { ret in
                pausedSpans.filter { $0.end > ret }
            } ?? []
            // The earlier stretch was already saved, ending at departure and
            // excluding work since return. Only now publish its successor, which
            // keeps how it began exactly when it is the same work.
            beginFreshSession(carryingOn: continues)
            activeThreadID = continues ? thread : UUID()
            if !continues {
                store.sessionName = ""
                activeDetectedApp = recordableApp
            }
            // Answering is not the start of the work — coming back was.
            if let returnedAt { sessionStartDate = returnedAt }
            // Retain work done after the real return, including work observed
            // before a relaunch. Closed-app time and secondary absence stay out,
            // preserving exact spans so midnight splits never prorate.
            totalPausedDuration = max(0, interval(from: sessionStartDate) - afterReturn)
            // The held absence is in the paused total above, so it is here too:
            // without it the two disagreed, every exact pause was dropped, and
            // the work spread evenly over both days.
            let heldSpan = heldAt.flatMap { moment > $0 ? DateInterval(start: $0, end: moment) : nil }
            let clippedSpans = (postReturnPauses + recordedShadowSpans + (heldSpan.map { [$0] } ?? []))
                .compactMap { span -> DateInterval? in
                let low = max(sessionStartDate, span.start)
                let high = min(moment, span.end)
                return high > low ? DateInterval(start: low, end: high) : nil
            }
            pausedSpans = AgentLane.merged(clippedSpans)
        }
        // Whatever the path, the books must balance: a session cannot have
        // been paused for longer than it has existed. Without this, banked
        // absence landing on a young session pinned its clock at zero for
        // as long as the excess lasted.
        totalPausedDuration = max(0, min(totalPausedDuration, interval(from: sessionStartDate)))
        if !PauseAllocation.isTrusted(pausedSpans, start: sessionStartDate, end: moment,
                                      pausedTotal: totalPausedDuration) { pausedSpans = [] }
        if let returnedAt, let awayStarted, returnedAt > awayStarted {
            let uncreditedPause = min(interval(from: originalStart), max(0, oldPaused + shadow))
            lastAwayDecision = AwayDecisionReceipt(id: decisionID,
                range: DateInterval(start: awayStarted, end: returnedAt), name: originalName,
                workType: originalWorkType, threadID: originalThread, sessionStart: originalStart,
                decision: decision, insertedRecord: answerRecord,
                creditedSeconds: decision == .mergeTime ? max(0, uncreditedPause - totalPausedDuration) : 0)
        }
        // Already-saved initial effects are a replay after interrupted legacy
        // persistence; do not insert them a second time.
        let newRecords = additions.filter { wanted in !archive.records.contains { $0.id == wanted.id } }
        linkCreditRecords(additions)
        if !commitCorrection(before: before, adding: newRecords, allowsEviction: true), isAwaitingCorrection {
            scheduleBreakDwellIfNeeded()
            return
        }
        // Held at a second absence past the cap: the answer is kept, then the
        // stretch it continued ends where that absence began — as the restore
        // replay does. A fresh successor banked the absence in its paused
        // total; `endStretch` carries it as the closing pause instead.
        if let heldAt, !isAwaitingCorrection {
            if pauseStartDate == nil {
                totalPausedDuration = max(0, totalPausedDuration - interval(from: heldAt))
                pausedSpans = pausedSpans.compactMap { span -> DateInterval? in
                    let high = min(heldAt, span.end)
                    return high > span.start ? DateInterval(start: span.start, end: high) : nil
                }
            }
            keepQueuedQuestions(recordedShadowSpans, until: heldAt)
            endStretch(leftAt: heldAt)
            // Explicitly choosing "Start Fresh" on a held stretch archives the
            // expired session and starts a clean new session right now.
            if decision == .resetTimer, state == .idle {
                beginFreshSession()
                scheduleBreakDwellIfNeeded()
            }
            return
        }
        // If a significant second absence (>= breakThreshold) occurred while
        // the first card sat unanswered, promote it as the next away question
        // instead of silently swallowing it across multi-hour gaps.
        if promoteQueuedAbsence, !isAwaitingCorrection, state == .running {
            promoteNextShadowAbsence(from: recordedShadowSpans, at: moment)
        }
        // Answering inside a break app does not make the app work: a pause it
        // had already earned goes on, and otherwise it gets its usual dwell.
        if wasInBreakApp, let bundleID = currentAppBundleID, categories.category(for: bundleID) == .breakTime {
            if state == .running {
                enterPause(reason: .distractionApp(bundleID: bundleID))
            } else if isAwaitingCorrection {
                pauseStartDate = now()
            }
        } else {
            scheduleBreakDwellIfNeeded()
        }
    }

    private func promoteNextShadowAbsence(from spans: [DateInterval], at moment: Date) {
        let valid = spans.compactMap { span -> DateInterval? in
            let low = max(sessionStartDate, span.start)
            let high = min(moment, span.end)
            return high > low ? DateInterval(start: low, end: high) : nil
        }.sorted { $0.start < $1.start }
        guard let firstIndex = valid.firstIndex(where: { $0.duration >= breakThreshold }),
              PauseAllocation.isTrusted(pausedSpans, start: sessionStartDate, end: moment,
                                        pausedTotal: totalPausedDuration) else { return }
        let nextSpan = valid[firstIndex]
        let laterSpans = Array(valid[(firstIndex + 1)...])
        if !laterSpans.isEmpty {
            let laterTotal = laterSpans.reduce(0.0) { $0 + $1.duration }
            // Cut out, never matched by their ends: a span joined to its
            // neighbour matched nothing, stayed in both lists, and the finished
            // work before it came out as none.
            pausedSpans = AgentLane.subtracting(laterSpans, from: pausedSpans)
            totalPausedDuration = max(0, totalPausedDuration - laterTotal)
            shadowAway = laterTotal
            shadowAwaySpans = laterSpans
        }
        cancelDwell()
        decisionStartDate = nextSpan.end
        awayReturnedAt = nextSpan.end
        pendingDecisionID = UUID()
        workBeforePendingAway = elapsed(endingAt: nextSpan.start)
        departureApp = recordableApp
        state = .awaitingUserDecision(away: nextSpan.duration, lastApp: currentAppName)
        persist()
    }
}
