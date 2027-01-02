import SwiftUI

// The store's timeline and per-app history: hover and selection on the day
// band, per-app sessions and buckets, threads and continuing them. Split from
// `SessionStore+Dashboard.swift` for size only — same object, same rules.
extension SessionStore {

    // MARK: - Offers

    /// Whether any session has been finished and recorded here.
    var hasRecordedASession: Bool { !engine.archive.records.isEmpty }

    // MARK: - Timeline inspection

    /// `fraction` is the pointer's position across the band, 0...1. Nil clears.
    func hoverTimeline(at fraction: Double?) {
        guard let fraction, let layout = timelineLayout, let usage,
              // Over an elided separator there is nothing to name.
              let date = layout.date(at: min(max(fraction, 0), 1)) else {
            if hoveredSegment != nil { hoveredSegment = nil }
            return
        }
        let found = DashboardStats(sessions: engine.archive, usage: usage,
                                   usageSnapshot: effectiveUsageSnapshot)
            .segment(at: date, on: selectedDay)
        // Only publish on a real change, or every mouse move redraws the band.
        if found?.id != hoveredSegment?.id { hoveredSegment = found }
    }

    // MARK: - Sessions of the day

    func clearSession() {
        selectedSession = nil
    }

    /// Apps used inside the spans on their own day, including a day in History. The story opens
    /// entries independently, so it cannot use the single-selection cache.
    func appRanks(within spans: [DateInterval]) -> [AppRank] {
        guard let usage, let day = spans.first?.start else { return [] }
        return DashboardStats(sessions: engine.archive, usage: usage,
                              usageSnapshot: effectiveUsageSnapshot)
            .rankedApps(for: day, within: spans)
    }

    func clearTimelineSelection() {
        selectedSegment = nil
    }

    /// Grouped sittings for one app on the selected day.
    func sessions(for bundleID: String) -> [AppSession] {
        guard let usage else { return [] }
        let grouped = DashboardStats(sessions: engine.archive, usage: usage,
                                     usageSnapshot: effectiveUsageSnapshot)
            .sessions(for: selectedDay, bundleID: bundleID)
            .sorted { $0.start > $1.start }
        return Array(grouped.prefix(engine.store.menuSessionCount))
    }

    /// Minutes per hour for one app, for the drill-down strip.
    func hourlyBuckets(for bundleID: String) -> [HourBucket] {
        guard let usage else { return [] }
        return DashboardStats(sessions: engine.archive, usage: usage,
                              usageSnapshot: effectiveUsageSnapshot)
            .hourlyBuckets(for: selectedDay, bundleID: bundleID)
    }

    /// `9:02 am – 4:41 pm` for one app on the selected day.
    func span(for bundleID: String) -> (start: Date, end: Date)? {
        guard let usage else { return nil }
        return DashboardStats(sessions: engine.archive, usage: usage,
                              usageSnapshot: effectiveUsageSnapshot)
            .span(for: selectedDay, bundleID: bundleID)
    }

    // MARK: - Surface refresh transactions

    /// Archive callbacks are synchronous. Nest them inside the caller's refresh
    /// and publish each surface at most once when the outer transaction ends.
    func withRefreshTransaction(_ body: () -> Void) {
        refreshTransactionDepth += 1
        body()
        refreshTransactionDepth -= 1
        if refreshTransactionDepth == 0 { consumePendingSurfaceRefreshes() }
    }

    func archiveUsageDidChange() {
        withRefreshTransaction {
            dashboardArchiveRefreshPending = true
            insightsRefreshPending = true
            reviewLiveTailRefreshPending = true
        }
    }

    /// Requests a selected-day/period rebuild. When the window is hidden the
    /// request remains pending until appearance; callers never bypass the gate.
    func refreshDashboard() {
        withRefreshTransaction { dashboardArchiveRefreshPending = true }
    }

    private func consumePendingSurfaceRefreshes() {
        guard refreshTransactionDepth == 0 else { return }
        refreshTransactionDepth = 1
        if dashboardVisible, dashboardArchiveRefreshPending || dashboardLiveTailRefreshPending {
            let liveOnly = !dashboardArchiveRefreshPending
            dashboardArchiveRefreshPending = false
            dashboardLiveTailRefreshPending = false
            rebuildDashboard(liveOnly: liveOnly)
        }
        if reviewVisible, reviewRefreshPending || reviewLiveTailRefreshPending {
            let liveTailOnly = !reviewRefreshPending
            reviewRefreshPending = false
            reviewLiveTailRefreshPending = false
            refreshReview(rebuildingHistory: !liveTailOnly)
        }
        if insightsVisible, insightsRefreshPending {
            insightsRefreshPending = false
            refreshVisibleInsights()
        }
        refreshTransactionDepth = 0
        // A synchronous observer may have requested another pass while values
        // were publishing. Coalesce that work into the next single pass.
        if (dashboardVisible && (dashboardArchiveRefreshPending || dashboardLiveTailRefreshPending))
            || (reviewVisible && (reviewRefreshPending || reviewLiveTailRefreshPending))
            || (insightsVisible && insightsRefreshPending) {
            consumePendingSurfaceRefreshes()
        }
    }

    /// Rebuilds every full dashboard figure from the two archives in one pass.
    /// Called only by the visibility gate above.
    private func rebuildDashboard(liveOnly: Bool = false) {
        guard let usage else { return }
        let day = Calendar.current.startOfDay(for: selectedDay)
        let live = liveOnly && period == .day && dashboardReadModelDay == day
            && dashboardEvidenceRevision == evidenceRevision
        if live, let bounds = SessionRecord.dayBounds(day, calendar: .current) {
            let changingFocus = engine.runningSpan.map { $0.start < bounds.end && $0.end > bounds.start } ?? false
            let changingUsage = (tracker?.usageOverlaySessions() ?? []).contains {
                $0.start < bounds.end && $0.end > bounds.start
            }
            guard changingFocus || changingUsage else { return }
        }
        dashboardEvidenceRevision = evidenceRevision
        dashboardReadModelDay = day
        // A live refresh is the Day view each second, and reads only that day:
        // its records, not the whole uncapped history. A full rebuild also
        // reads other days (sparklines, yesterday, the first recorded day).
        let usageSnapshot = live
            ? effectiveUsageSnapshot?.restricted(to: day)
            : effectiveUsageSnapshot
        let stats = DashboardStats(sessions: engine.archive, usage: usage,
                                   usageSnapshot: usageSnapshot, now: now)
        let periods = PeriodStats(sessions: engine.archive, usage: usage,
                                  usageSnapshot: usageSnapshot, calendar: periodCalendar, now: now)
        // Each selected day gets its own share of an overnight stretch.
        // A session just started today counts even before its first second.
        let runningSeconds = storyRunningFocusSeconds(on: day)
        let countsRunning = runningSeconds > 0 || (engine.state != .idle && isToday && engine.sessionStartDate >= day)

        rankedApps = stats.rankedApps(for: day)
        let hasApps = !rankedApps.isEmpty
        if hasRecordedAppsForSelectedDay != hasApps { hasRecordedAppsForSelectedDay = hasApps }
        timelineSegments = stats.timeline(for: day)
        cachedWindow = stats.timelineWindow(for: day)
        timelineLayout = TimelineLayout(segments: timelineSegments)
        var qualityStats = stats
        qualityStats.activeWorkType = engine.activeWorkType
        qualityStats.activeCountsAsFocus = engine.activeCountsAsFocus
        focusQuality = qualityStats.focusQuality(
            for: day,
            runningSeconds: countsRunning ? runningSeconds : nil,
            runningThreadID: countsRunning ? engine.activeThreadID : nil)
        trackedForSelectedDay = stats.trackedTotal(for: day)
        focusedActiveForSelectedDay = live && isToday ? goal.achieved
            : focusedActiveSeconds(on: day, usageSnapshot: usageSnapshot)
        if !live {
            insights = stats.insights(for: day)
            trackedYesterday = Calendar.current.date(byAdding: .day, value: -1, to: day)
                .map { stats.trackedTotal(for: $0) } ?? 0
            focusedForSelectedDay = engine.archive.workSeconds(on: day)
            earliestDay = stats.earliestRecordedDay()
            let selectedBounds = periods.bounds(for: period, containing: day)
            let accuracyEpoch = usageSnapshot?.accurateFrom ?? usage.metadata.accurateFrom
            if usage.containsUsage(in: DateInterval(start: selectedBounds.start,
                                                    end: selectedBounds.end),
                                                    before: accuracyEpoch) {
                selectedDayIntegrityNote = Self.olderAppUseNote(before: accuracyEpoch, onSameDay: false)
            } else {
                selectedDayIntegrityNote = nil
            }
        }

        // A month is 31 day-slices, each one pass over the usage array. One
        // rollup call walks them once; asking for the pieces separately walked
        // them three times and cost 16 MB of churn.
        daySessions = SessionDigest.entries(records: engine.archive.records(on: day),
                                            running: runningThread(),
                                            now: now(), day: day)
        // A selection that no longer matches the day's rows is stale.
        if let selected = selectedSession,
           !daySessions.contains(where: { $0.id == selected.id }) {
            clearSession()
        }

        let rollup = periods.rollup(for: period, containing: day)
        periodAppGroups = PeriodStats.appGroups(from: rollup.log)
        periodSummary = rollup.summary
        if !live {
            previousPeriodTracked = periods.previousPeriodTracked(for: period, containing: day)
        }

        // Charts. The rhythm is the day's segments re-cut by the hour; the
        // donut is the work-type split of whatever is selected. Both from the
        // same passes the figures above already made.
        rhythm = cachedWindow.map { Rhythm.hours(segments: timelineSegments, window: $0) } ?? []
        rhythmPeak = Rhythm.peakLabel(rhythm) { DateFormats.hourLabel($0) }
        if live {
            workTypeShares = focusQuality.byWorkType
            noteDashboardReadModelRebuild(full: false)
            return
        }
        if period == .day {
            workTypeShares = focusQuality.byWorkType
        } else {
            workTypeShares = Self.reviewWorkTypes(from: rollup.days)
        }
        noteDashboardReadModelRebuild()
    }

    /// Window lifecycle gate for archive-driven refreshes. A hidden dashboard
    /// retains its last rendered state until it appears, then consumes at most
    /// one pending refresh however many checkpoints changed underneath it.
    func setDashboardVisible(_ visible: Bool) {
        withRefreshTransaction {
            dashboardVisible = visible
            if visible { dashboardArchiveRefreshPending = true }
        }
    }

    /// The first day with anything recorded — the calendar cannot reach behind
    /// it, because there is nothing there to show.
    var earliestSelectableDay: Date? { earliestDay }

    // MARK: - Per-app history

    /// Whether an app is running right now, so its session can be continued.
    func isRunning(bundleID: String) -> Bool {
        applicationIsRunning(bundleID)
    }

    /// The live session expressed as a thread, or nil when idle. Kept in step
    /// with `sessionsToday`: a running session counts everywhere or nowhere.
    func runningThread() -> RunningThread? {
        guard engine.state != .idle else { return nil }
        return RunningThread(recordID: engine.activeRecordID, threadID: engine.activeThreadID,
                             name: engine.sessionName,
                             workType: engine.activeWorkType,
                             start: engine.sessionStartDate,
                             worked: engine.elapsed,
                             pausedSpans: engine.runningPausedSpans,
                             agentSpans: engine.runningAgentSpans)
    }

    /// The live thread's literal overlap with a selected day. A session begun
    /// before midnight must not render its earlier hours in today's card.
    func runningThread(on day: Date,
                       now: Date = Date(),
                       calendar: Calendar = .current) -> RunningThread? {
        guard let running = runningThread(),
              let bounds = SessionRecord.dayBounds(day, calendar: calendar) else { return nil }
        let end = min(now, bounds.end)
        let start = max(running.start, bounds.start)
        guard end >= start else { return nil }
        let worked = running.workSeconds(in: bounds, now: now)
        let clippedPauses = running.pausedSpans?.compactMap { pause -> DateInterval? in
            let low = max(pause.start, start), high = min(pause.end, end)
            return high > low ? DateInterval(start: low, end: high) : nil
        }
        return RunningThread(recordID: running.recordID, threadID: running.threadID, name: running.name,
                             workType: running.workType, start: start, worked: worked,
                             pausedSpans: clippedPauses,
                             agentSpans: running.agentSpans)
    }

    /// The primary and side apps a thread was worked in.
    func threadApps(_ thread: ThreadSummary) -> ThreadApps {
        guard let usage else { return .none }
        return ThreadStats(sessions: engine.archive, usage: usage,
                           usageSnapshot: effectiveUsageSnapshot,
                           purposeOverrides: engine.store.purposeOverrides,
                           now: now)
            .apps(for: thread, on: now())
    }

    /// Reading the archive revision here also protects delayed menu callbacks
    /// when a correction or removal landed before the next UI refresh.
    var currentContinuationIndex: ContinuationPolicy.Index {
        if let continuationIndex, continuationRevision == engine.archive.revision {
            return continuationIndex
        }
        let index = ContinuationPolicy.Index(records: engine.archive.records)
        continuationIndex = index
        continuationRevision = engine.archive.revision
        return index
    }

    func refreshContinuations() {
        let active = runningThread()
        continuationCandidates = ThreadStats(sessions: engine.archive, usage: usage,
                                             usageSnapshot: effectiveUsageSnapshot,
                                             purposeOverrides: engine.store.purposeOverrides,
                                             now: now)
            .continuationThreads(running: active)
        refreshNextSteps()
        scheduleContinuationExpiry()
    }

    /// The ordinary ticker sleeps while idle and recording is off. Wake just
    /// after each inclusive deadline so an open card changes its action too.
    private func scheduleContinuationExpiry() {
        guard schedulesTicker else { return }
        continuationExpiry?.invalidate()
        let moment = now()
        guard let last = continuableThreads.last else { return }
        let delay = last.lastEnd.addingTimeInterval(ContinuationPolicy.maximumAge)
            .timeIntervalSince(moment)
        let timer = Timer(timeInterval: max(0, delay) + 0.01, repeats: false) { [weak self] _ in
            self?.objectWillChange.send()
            self?.scheduleContinuationExpiry()
        }
        continuationExpiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Focus reads grouped summaries, not archive records. Current time and
    /// active ownership are still evaluated here before anything is displayed.
    var continuableThreads: [ThreadSummary] {
        guard !hasUnresolvedAwayDecision else { return [] }
        let index = currentContinuationIndex
        let active = runningThread()
        let moment = now()
        // Sorted newest first. No older thread can be eligible past this
        // point, so an idle timer never normalises the whole archive.
        return continuationCandidates.prefix {
            !ContinuationPolicy.hasExpired(end: $0.lastEnd, now: moment)
        }.filter { thread in
            guard let canonical = canonicalRecord(for: thread, index: index) else { return false }
            return index.isEligible(canonical, active: active, now: moment)
        }
    }

    /// Resumes earlier work as a new segment of the same thread, and restores
    /// the context it was done in: if the thread's primary app is still
    /// running, it comes forward. If it was quit during the break, nothing is
    /// launched — reopening an app the user deliberately closed would be worse
    /// than doing nothing.
    func continueThread(_ thread: ThreadSummary) {
        let index = currentContinuationIndex
        guard !hasUnresolvedAwayDecision, !thread.isRunning,
              let canonical = canonicalRecord(for: thread, index: index),
              index.isEligible(canonical, active: runningThread(), now: now()),
              endBreakIfNeeded() else { return }
        let primary = threadApps(thread).primary?.bundleID
        guard replaceSession(workType: canonical.workType, intent: canonical.name,
                             threadID: canonical.threadID) else { return }
        if let primary, isRunning(bundleID: primary) {
            activateApplication(primary, true)
        }
        refresh()
    }

    /// Continues work on an app: brings it forward and starts a focus session
    /// labelled with it. Refuses when the app is not running — there is nothing
    /// to continue.
    func continueApp(_ summary: AppUsageSummary) {
        guard !hasUnresolvedAwayDecision,
              isRunning(bundleID: summary.bundleID),
              endBreakIfNeeded() else { return }
        guard replaceSession(workType: engine.categories.suggestedWorkType(for: summary.bundleID),
                             intent: summary.appName) else { return }
        activateApplication(summary.bundleID, false)
        refresh()
    }

    func setTrackingEnabled(_ enabled: Bool) {
        engine.store.isUsageTrackingEnabled = enabled
        tracker?.setEnabled(enabled)
        isTrackingEnabled = enabled
        if !enabled {
            engine.forgetApps()
            endBeatRecording(at: now())
        }
        refresh()
        onAutomationStateChanged?()
    }

    var menuSessionCount: Int { engine.store.menuSessionCount }

    /// What this session's recording shows, as prose composed only from the
    /// segments that actually intersect it. Nil when nothing was recorded
    /// inside the session, which the surface says in its own words.
    func sessionShape(_ session: DaySession) -> String? {
        storySessionDetail(session, on: selectedDay, withPhases: false).text
    }

    // MARK: - Correcting a recorded session

    /// The focus sessions a recorded break can be counted into: those on the
    /// break's own day, nearest to it first, one per session. The whole
    /// archive made a menu of hundreds of look-alike rows.
    func legacyFocusTargets(for rest: RestEntry, calendar: Calendar = .current) -> [SessionRecord] {
        func distance(_ record: SessionRecord) -> TimeInterval {
            record.end <= rest.start ? rest.start.timeIntervalSince(record.end)
                : max(0, record.start.timeIntervalSince(rest.end))
        }
        var threads = Set<UUID>()
        return engine.archive.records
            .filter { !$0.workType.isBreak && $0.end > $0.start
                && calendar.isDate($0.start, inSameDayAs: rest.start) }
            .sorted { distance($0) == distance($1) ? $0.start < $1.start : distance($0) < distance($1) }
            .filter { threads.insert($0.threadID).inserted }
    }

    /// `Browsing · Deep work · 2:24 pm – 3:11 pm`: the time tells apart
    /// sessions that share a name.
    static func legacyFocusTargetLabel(_ record: SessionRecord) -> String {
        "\(record.name.allSatisfy(\.isWhitespace) ? "Unnamed session" : record.name) · \(record.workType.displayName) · "
            + DateFormats.clockRange(record.start, record.end)
    }

    func legacyBreakRecord(id: UUID) -> SessionRecord? {
        engine.archive.records.first { $0.id == id && $0.workType == .breakTime }
    }

    /// Names a break that no away answer recorded. The name is a correction
    /// to its record, so the story offers Undo for it like any rename.
    @discardableResult
    func renameBreak(recordID: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let record = legacyBreakRecord(id: recordID) else { return false }
        let titled = trimmed.prefix(1).uppercased() + trimmed.dropFirst()
        return applyCorrection(threadID: record.threadID, correction: .rename(titled))
    }

    /// Re-answers a break the away question recorded: the answer is undone
    /// and the new one saved over the same interval, counted into the session
    /// the absence interrupted or left uncounted. Undo on the new answer
    /// reopens the question, where "Call it a break" restores the break.
    @discardableResult
    func changeBreak(_ receipt: AwayDecisionReceipt, to decision: UserDecision) -> Bool {
        guard receipt.decision == .tookBreak, decision == .mergeTime || decision == .continueSession,
              undoAwayDecision(expectedID: receipt.id),
              let reopened = engine.lastAwayDecision, !reopened.isResolved,
              reopened.range == receipt.range else { return false }
        return applyAwayDecision(decision, reviewing: true, expectedID: reopened.id)
    }

    @discardableResult
    func reclassifyLegacyBreak(recordID: UUID, decision: UserDecision, focusTargetID: UUID? = nil,
                              expectedRecord: SessionRecord? = nil, expectedTarget: SessionRecord? = nil) -> Bool {
        guard let original = legacyBreakRecord(id: recordID),
              expectedRecord == nil || expectedRecord == original,
              expectedTarget == nil || engine.archive.records.contains(expectedTarget!) else {
            publishCorrectionError("The confirmed record or focus target changed. Review it before trying again.")
            return false
        }
        let target = focusTargetID.flatMap { id in engine.archive.records.first { $0.id == id } }
        let range = DateInterval(start: original.start, end: max(original.start, original.end))
        let saved = keepingClosedGoals(over: range) {
            engine.reclassifyLegacyBreak(recordID: recordID, decision: decision, focusTargetID: focusTargetID)
        }
        publishCorrectionError(saved ? nil : engine.awayDecisionError ?? "This break changed. Its newer changes were kept. Review the day, then try again.")
        if saved { correctionRetry = nil }
        else { correctionRetry = .legacy(record: original, decision: decision, target: target) }
        refresh()
        return saved
    }

    /// The exact stretch record IDs a card represents. Every real Story card,
    /// History row, and report populates `recordIDs`; only synthetic thread-only
    /// rows without `recordIDs` fall back to `nil` (whole-thread scope).
    func targetRecordIDs(for session: DaySession) -> Set<UUID>? {
        session.recordIDs.isEmpty ? nil : Set(session.recordIDs)
    }

    /// Renames the stretch (or merged row) the user edited. If other stretches
    /// share the same thread, this stretch detaches onto its own thread so
    /// unrelated stretches and other days stay untouched.
    @discardableResult
    func renameSession(_ session: DaySession, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            publishCorrectionError("Enter a session name before saving the correction.")
            return false
        }
        return applyCorrection(threadID: session.threadID,
                               targetRecordIDs: targetRecordIDs(for: session),
                               correction: .rename(trimmed), claims: true)
    }

    /// The name a recorded break carries now, or nil while it is still the
    /// unnamed default. Read from the archive, so a later rename shows.
    func breakName(for receipt: AwayDecisionReceipt) -> String? {
        guard receipt.decision == .tookBreak, let id = receipt.insertedRecord?.id,
              let record = engine.archive.records.first(where: { $0.id == id }) else { return nil }
        let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "Break" ? nil : name
    }

    /// Whether the break behind this receipt is a record that can take a name.
    func canNameBreak(for receipt: AwayDecisionReceipt) -> Bool {
        guard receipt.decision == .tookBreak, let id = receipt.insertedRecord?.id else { return false }
        return engine.archive.records.contains { $0.id == id }
    }

    /// Names a break after the fact: what the away prompt's field does, for a
    /// break that was answered with the button or from the story.
    @discardableResult
    func nameBreak(for receipt: AwayDecisionReceipt, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let titled = trimmed.prefix(1).uppercased() + trimmed.dropFirst()
        return nameBreak(decisionID: receipt.id, titled: titled)
    }

    /// Reclassifies the work a session belongs to. Correcting a session to a
    /// break removes it from focus, which is the point: the record should say
    /// what happened.
    @discardableResult
    func setWorkType(_ workType: WorkType, for session: DaySession) -> Bool {
        fileSession(session, as: workType)
    }

    /// The same, by thread, for corrections made outside a session's card:
    /// the goal tile's tidy-up of names spelled like a category.
    @discardableResult
    func setWorkType(_ workType: WorkType, threadID: UUID) -> Bool {
        applyCorrection(threadID: threadID, correction: .workType(workType))
    }

    /// Whether this session can be taken out of the record right now: nothing
    /// running on its thread, and no away question pending.
    func canRemoveSession(_ session: DaySession) -> Bool {
        removalBlockReason(for: session) == nil
            && engine.archive.records.contains { $0.threadID == session.threadID }
    }

    /// Why Remove is offered but not yet possible, in the user's terms. Nil
    /// when nothing stands in the way. A stretch of the thread that is
    /// running now is the usual reason: the live stretch is not in the
    /// archive yet, so removing the rest would leave a session in two minds.
    func removalBlockReason(for session: DaySession) -> String? {
        if hasUnresolvedAwayDecision {
            return "Answer the away question first."
        }
        if session.isRunning || (engine.state != .idle && engine.activeThreadID == session.threadID) {
            return "This session is running now. End it, then remove it."
        }
        return nil
    }

    /// What Remove would take, counted from every stretch in the archive, on
    /// whichever day it ran.
    func removalScope(for session: DaySession, calendar: Calendar = .current) -> SessionRemovalScope {
        let records = engine.archive.records.filter { $0.threadID == session.threadID }
        var days = Set<Date>()
        for record in records {
            var day = calendar.startOfDay(for: record.start)
            repeat {
                days.insert(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            } while day < record.end && days.count < 400
        }
        return SessionRemovalScope(stretches: records.count,
                                   seconds: records.reduce(0) { $0 + $1.workSeconds },
                                   days: days.sorted(),
                                   shownDay: calendar.startOfDay(for: session.start),
                                   calendar: calendar)
    }

    /// Takes every stretch of the session out of the archive. The span then
    /// reads as time outside sessions — the app use stays, the claim that it
    /// was focus goes — and the story offers Undo, which restores the very
    /// same records.
    @discardableResult
    func removeSession(_ session: DaySession) -> Bool {
        guard canRemoveSession(session) else {
            publishCorrectionError("This session is running or waiting on an answer, so it cannot be removed yet. Stop it or answer first.")
            return false
        }
        guard engine.prepareCorrection() else {
            publishCorrectionError(engine.awayDecisionError); return false
        }
        let before = engine.snapshot()
        let removed = engine.archive.records.filter { $0.threadID == session.threadID }
        guard let first = removed.first else { publishCorrectionError(nil); return false }
        var receipt = SessionStoreCorrectionState(
            sequence: (before.correctionGeneration ?? 0) + 1,
            threadID: session.threadID, correction: .removed, archiveSnapshot: nil,
            originalFields: .init(name: first.name, workType: first.workType),
            archiveRecordIDs: Set(removed.map(\.id)))
        receipt.removedRecords = removed
        receipt.removedAt = now()
        guard engine.commitCorrection(before: before, removing: removed, adding: [],
                                      fields: corrections + [receipt]) else {
            publishCorrectionError(engine.awayDecisionError)
            correctionRetry = .correction(threadID: session.threadID, correction: .removed)
            return false
        }
        publishCanUndoCorrection(true)
        publishCorrectionError(nil)
        correctionRetry = nil
        refresh()
        return true
    }

    /// Retries a previously refused Remove Session for `threadID`.
    @discardableResult
    func retryRemoveThread(_ threadID: UUID) -> Bool {
        if engine.state != .idle && engine.activeThreadID == threadID {
            publishCorrectionError("This session is running or waiting on an answer, so it cannot be removed yet. Stop it or answer first.")
            return false
        }
        guard engine.prepareCorrection() else {
            publishCorrectionError(engine.awayDecisionError); return false
        }
        let before = engine.snapshot()
        let removed = engine.archive.records.filter { $0.threadID == threadID }
        guard let first = removed.first else {
            publishCorrectionError(nil)
            correctionRetry = nil
            return false
        }
        var receipt = SessionStoreCorrectionState(
            sequence: (before.correctionGeneration ?? 0) + 1,
            threadID: threadID, correction: .removed, archiveSnapshot: nil,
            originalFields: .init(name: first.name, workType: first.workType),
            archiveRecordIDs: Set(removed.map(\.id)))
        receipt.removedRecords = removed
        receipt.removedAt = now()
        guard engine.commitCorrection(before: before, removing: removed, adding: [],
                                      fields: corrections + [receipt]) else {
            publishCorrectionError(engine.awayDecisionError)
            correctionRetry = .correction(threadID: threadID, correction: .removed)
            return false
        }
        publishCanUndoCorrection(true)
        publishCorrectionError(nil)
        correctionRetry = nil
        refresh()
        return true
    }

    /// Retries either the failed save or a failed undo against the same narrow
    /// record IDs. No caller needs to reconstruct potentially stale evidence.
    @discardableResult
    func retryLastCorrection() -> Bool {
        guard let retry = correctionRetry else { return false }
        if let pending = engine.decisionHistory.document.pending {
            guard retry.matches(pending) else {
                // A current End/discard can be waiting behind an older action
                // whose archive effects are already committed. Retry that
                // exact current intent; its normal write boundary finalises
                // the older journal before attempting its own terminal write.
                if engine.decisionHistory.pendingAfterIsCommitted(in: engine.archive),
                   (pending.after.correctionGeneration ?? 0) <= engine.decisionHistoryRevision,
                   let completed = retryCurrentTerminalIntent(retry) { return completed }
                publishCorrectionError("That retry belongs to a different action. The pending correction was kept. Use the retry shown now.")
                return false
            }
            // Finishing an away answer that was cut short can be what adds its focus.
            let awayRange: DateInterval?
            switch retry {
            case .awayDecision(_, _, _, let id, _), .awayUndo(let id): awayRange = engine.awayDecision(id: id)?.range
            default: awayRange = nil
            }
            let isReady = keepingClosedGoals(over: awayRange) { engine.prepareCorrection() }
            guard isReady else {
                publishCorrectionError(engine.awayDecisionError); return false
            }
            if engine.decisionHistoryRevision == pending.after.correctionGeneration {
                correctionRetry = nil; publishCorrectionError(nil); refresh()
                // An Undo of a rewrite may still owe the label file (`labelsOwedAfterUndo`).
                if case .undo(let state) = retry, let finished = labelsOwedAfterUndo(state) { return finished }
                return true
            }
        }
        switch retry {
        case .correction(let threadID, let targetRecordIDs, let correction, let claims, let filing):
            return retryCorrection(threadID: threadID, targetRecordIDs: targetRecordIDs,
                                   correction: correction, claims: claims, filing: filing)
        case .tidy(let threadID, let target):
            return applyCorrection(threadID: threadID, correction: .workType(target), clearingCategoryName: true)
        case .undo(let state):
            return undo(state)
        case .awayUndo(let id):
            return undoAwayDecision(expectedID: id)
        case .awayDecision(let decision, let label, let reviewing, let id, let meeting):
            return applyAwayDecision(decision, label: label, meeting: meeting, reviewing: reviewing, expectedID: id)
        case .legacy(let record, let decision, let target):
            return reclassifyLegacyBreak(recordID: record.id, decision: decision, focusTargetID: target?.id,
                                        expectedRecord: record, expectedTarget: target)
        case .split, .merge: return retryRestructure(retry)
        case .ending, .parking, .discarding, .longAway:
            return retryCurrentTerminalIntent(retry) ?? false
        }
    }

    private func retryCurrentTerminalIntent(_ retry: SessionCorrectionRetry) -> Bool? {
        switch retry {
        case .ending(let thread, let start):
            guard engine.state != .idle, engine.activeThreadID == thread, engine.sessionStartDate == start else {
                publishCorrectionError("That retry belongs to an earlier session. Current work was kept. Use the retry shown now.")
                return false
            }
            stop()
            return engine.state == .idle && engine.awayDecisionError == nil
        case .parking(let thread, let start, let surface):
            guard engine.state != .idle, engine.activeThreadID == thread, engine.sessionStartDate == start else {
                publishCorrectionError("That retry belongs to an earlier session. Current work was kept. Use the retry shown now.")
                return false
            }
            // Retry is pressed inside Daybook, where the shortcut's floating
            // panel is not on screen, so the note field opens in Focus instead.
            guard case .parked = parkRunningWork(on: surface == .panel ? .focus : surface) else { return false }
            return engine.awayDecisionError == nil
        case .discarding(let thread, let start, let resumeTracking):
            guard engine.state != .idle, engine.activeThreadID == thread, engine.sessionStartDate == start else {
                publishCorrectionError("That retry belongs to an earlier automatic session. Current work was kept. Use the retry shown now.")
                return false
            }
            return undoAutoSession(resumeTracking: resumeTracking)
        case .longAway(let request, let resumeTracking):
            _ = engine.retryLongAwayTransition(request)
            let applied = applyLongAwayResult(resumeTracking: resumeTracking) ?? false
            if applied && resumeTracking { onAwayEnded?() }
            refresh()
            return applied && engine.awayDecisionError == nil
        default: return nil
        }
    }

    @discardableResult
    func undoLastCorrection() -> Bool {
        switch lastUndo {
        case .awayAnswer?: return undoAwayDecision()
        case .field(let state)?: return undo(state)
        case nil: return false
        }
    }

    @discardableResult
    func undoCorrection(expectedID: UUID) -> Bool {
        guard let correction = corrections.first(where: { $0.id == expectedID }) else {
            publishCorrectionError("That correction is no longer available. Later work was kept. Reopen the day to see what is there now.")
            return false
        }
        return undo(correction)
    }

    func correctionScopeNote(expectedID: UUID) -> String? {
        guard let correction = corrections.first(where: { $0.id == expectedID }) else { return nil }
        if correction.restructure == .addition {
            return "Undo removes this logged session and restores the outside-session app use."
        }
        let isRestructure = correction.removedRecords != nil || correction.addedRecords != nil
        if isRestructure {
            return "Undo restores the session exactly as it was before this change."
        }
        if case .removed = correction.correction {
            return nil
        }
        let records = engine.archive.records.filter { $0.threadID == correction.threadID }
        let count = records.count + (engine.state != .idle && engine.activeThreadID == correction.threadID ? 1 : 0)
        guard count > 1 else { return nil }
        if correction.clearedCategoryName == true {
            return "Undo restores the name and category in all \(count) stretches of the session, including any on other days."
        }
        return "Undo affects this field in all \(count) stretches of the session, including any on other days. Timing and other fields are unchanged."
    }

    /// `claims`: made in the session's own card, so a running automatic
    /// session becomes the person's (see `stageActiveCorrection`).
    /// `targetRecordIDs`: when non-nil, only those stretch records (and the live
    /// stretch if its `activeRecordID` is included) are edited; if other
    /// stretches remain on `threadID`, the edited stretch(es) detach onto a new
    /// thread so other stretches and other days are never silently rewritten.
    func applyCorrection(threadID: UUID, targetRecordIDs: Set<UUID>? = nil,
                         correction: SessionCorrection, claims: Bool = false,
                         clearingCategoryName: Bool = false,
                         remembering filings: [RememberedFiling] = []) -> Bool {
        guard engine.prepareCorrection() else {
            publishCorrectionError(engine.awayDecisionError); return false
        }
        let before = engine.snapshot()
        let allThreadRecords = engine.archive.records.filter { $0.threadID == threadID }
        let liveMatchesThread = engine.state != .idle && engine.activeThreadID == threadID
        let scopedRecords: [SessionRecord]
        let targetsLive: Bool
        let detaches: Bool
        if let targetRecordIDs {
            scopedRecords = allThreadRecords.filter { targetRecordIDs.contains($0.id) }
            targetsLive = liveMatchesThread && targetRecordIDs.contains(engine.activeRecordID)
            detaches = (allThreadRecords.count > scopedRecords.count) || (liveMatchesThread && !targetsLive)
        } else {
            scopedRecords = allThreadRecords
            targetsLive = liveMatchesThread
            detaches = false
        }
        let archiveRecordIDs = Set(scopedRecords.map(\.id))
        let activeBefore: SessionStoreCorrectionState.ActiveFields? = targetsLive
            ? .init(name: engine.sessionName, workType: engine.activeWorkType, provenance: engine.activeProvenance.undoable)
            : nil

        // A tidy-up (including Retry) must never clear a newer, unrelated name.
        if clearingCategoryName {
            guard case .workType(let type) = correction, targetsLive || !scopedRecords.isEmpty,
                  scopedRecords.allSatisfy({ SessionNaming.contradicts(name: $0.name, workType: $0.workType) == type }),
                  activeBefore.map({ SessionNaming.contradicts(name: $0.name, workType: $0.workType) == type }) ?? true else {
                correctionRetry = nil
                publishCorrectionError("The session changed. Review its name and category before moving it.")
                return false
            }
        }

        let activeChanged: Bool = activeBefore.map { value in
            switch correction {
            case .rename(let name): return value.name != name
            case .workType(let type): return value.workType != type
            case .removed: return false
            }
        } ?? false
        var mutated: [(original: SessionRecord, updated: SessionRecord)] = []
        var archiveFieldChanged = false
        for record in scopedRecords {
            var changed = record
            switch correction {
            case .rename(let name): changed.rename(to: name)
            case .workType(let type): changed.recategorise(to: type, confirming: claims)
            case .removed: continue   // each has its own path
            }
            if clearingCategoryName { changed.rename(to: "") }
            if changed != record { archiveFieldChanged = true }
            mutated.append((record, changed))
        }
        guard archiveFieldChanged || activeChanged else {
            publishCorrectionError(nil)
            correctionRetry = nil
            // Saving the name or category it already has still claims it.
            guard claims, activeBefore != nil, engine.activeIsAuto else { return false }
            engine.claim()
            refresh()
            return true
        }

        let effectiveThreadID = detaches ? UUID() : threadID
        let previousThreadID: UUID? = detaches ? threadID : nil

        var removed: [SessionRecord] = [], added: [SessionRecord] = []
        for (original, var changed) in mutated {
            if detaches { changed.threadID = effectiveThreadID }
            if changed != original { removed.append(original); added.append(changed) }
        }
        let archiveSnapshot: SessionArchiveCorrectionSnapshot? = removed.isEmpty ? nil : .init(
            threadID: effectiveThreadID, correction: correction, fields: removed.map { .init(record: $0) })

        guard let originalFields = activeBefore ?? archiveSnapshot?.fields.first.map({
            SessionStoreCorrectionState.ActiveFields(name: $0.name, workType: $0.workType, provenance: $0.provenance)
        }) else {
            // The success branches above necessarily carry a prior field value;
            // keep this fail-closed guard rather than inventing one for Undo.
            publishCorrectionError("Could not keep the original value for Undo. Nothing was changed. Try again.")
            return false
        }

        let receipt = SessionStoreCorrectionState(sequence: (before.correctionGeneration ?? 0) + 1,
                               threadID: effectiveThreadID, correction: correction,
                               archiveSnapshot: archiveSnapshot, originalFields: originalFields,
                               archiveRecordIDs: archiveRecordIDs,
                               madeAt: now(), remembered: filings.isEmpty ? nil : filings,
                               previousThreadID: previousThreadID,
                               targetRecordIDs: targetRecordIDs,
                               clearedCategoryName: clearingCategoryName ? true : nil)
        // Staged inside the change, so a closed day is measured with the live session as it was.
        let done = rejudgingClosedGoals(of: correction.isCategoryChange ? removed : []) { () -> Bool in
            if targetsLive {
                engine.stageActiveCorrection(correction, threadID: threadID,
                                             newThreadID: detaches ? effectiveThreadID : nil,
                                             claims: claims)
                if clearingCategoryName {
                    engine.stageActiveCorrection(.rename(""), threadID: effectiveThreadID)
                }
            }
            if detaches {
                engine.stageAwayDecisionThreadMove(for: added, from: threadID, to: effectiveThreadID)
            }
            return engine.commitCorrection(before: before, removing: removed, adding: added, fields: corrections + [receipt])
        }
        tallyChoices(of: correction, added)
        guard done else {
            publishCorrectionError(engine.awayDecisionError)
            if clearingCategoryName, case .workType(let type) = correction {
                correctionRetry = .tidy(threadID: threadID, target: type)
            } else {
                correctionRetry = .correction(threadID: threadID, targetRecordIDs: targetRecordIDs,
                                              correction: correction, claims: claims)
            }
            return false
        }
        publishCanUndoCorrection(true)
        publishCorrectionError(nil); correctionRetry = nil
        refresh()
        return true
    }

    private func undo(_ state: SessionStoreCorrectionState) -> Bool {
        // Retry of an Undo whose records came back without the label file: only the label file is left.
        if let finished = labelsOwedAfterUndo(state) { return finished }
        guard engine.prepareCorrection(), corrections.contains(where: { $0.id == state.id }) else {
            publishCorrectionError(engine.awayDecisionError ?? "That correction was already undone.")
            return false
        }
        let before = engine.snapshot()
        if state.correction == .removed { return undoRestoringRecords(state, before: before) }
        let originals = Dictionary(uniqueKeysWithValues: (state.archiveSnapshot?.fields ?? []).map { ($0.recordID, $0) })
        let existingIDs = Set(engine.archive.records.map(\.id))
        guard Set(originals.keys).isSubset(of: existingIDs) else {
            publishCorrectionError("The original record is not available. Restore its category first, then undo this change.")
            correctionRetry = .undo(state)
            return false
        }
        let restoreThreadID = state.previousThreadID
        var removed: [SessionRecord] = [], added: [SessionRecord] = []
        for record in engine.archive.records
        where record.threadID == state.threadID
            || originals[record.id] != nil
            || state.targetRecordIDs?.contains(record.id) == true {
            let matchesTarget = !state.archiveRecordIDs.contains(record.id)
                && (record.threadID == state.threadID || state.targetRecordIDs?.contains(record.id) == true)
            guard let original = originals[record.id] ?? (matchesTarget
                ? .init(recordID: record.id, name: state.originalFields.name, workType: state.originalFields.workType, provenance: state.originalFields.provenance) : nil)
            else { continue }
            var changed = record
            switch state.correction {
            case .rename(let expected):
                guard record.name == expected || record.name == original.name else { return correctionConflict(state) }
                changed.name = original.name
                if let kept = original.provenance { changed.nameByApp = kept.nameByApp }
            case .workType(let expected):
                guard record.workType == expected || record.workType == original.workType else { return correctionConflict(state) }
                if state.clearedCategoryName == true {
                    guard record.name.isEmpty || record.name == original.name else { return correctionConflict(state) }
                    changed.name = original.name
                    if let kept = original.provenance { changed.nameByApp = kept.nameByApp }
                }
                changed.workType = original.workType
                if let kept = original.provenance { changed.categorySource = kept.categorySource }
            case .removed: continue
            }
            if let restoreThreadID, record.threadID == state.threadID { changed.threadID = restoreThreadID }
            if changed != record { removed.append(record); added.append(changed) }
        }
        let liveMatchesUndo = engine.state != .idle && (
            engine.activeThreadID == state.threadID
            || (state.targetRecordIDs?.contains(engine.activeRecordID) == true && restoreThreadID == nil)
        )
        var liveUndo: SessionCorrection?
        if liveMatchesUndo {
            switch state.correction {
            case .rename(let expected):
                guard engine.sessionName == expected || engine.sessionName == state.originalFields.name else {
                    return correctionConflict(state)
                }
                liveUndo = .rename(state.originalFields.name)
            case .workType(let expected):
                guard engine.activeWorkType == expected || engine.activeWorkType == state.originalFields.workType else {
                    return correctionConflict(state)
                }
                if state.clearedCategoryName == true, !engine.sessionName.isEmpty, engine.sessionName != state.originalFields.name {
                    return correctionConflict(state)
                }
                liveUndo = .workType(state.originalFields.workType)
            case .removed: break
            }
        }
        let undone = rejudgingClosedGoals(of: state.correction.isCategoryChange ? removed : []) { () -> Bool in
            if let liveUndo {
                engine.stageActiveCorrection(liveUndo, threadID: engine.activeThreadID,
                                             newThreadID: restoreThreadID, fromUndo: true,
                                             restoring: state.originalFields.provenance)
                if state.clearedCategoryName == true {
                    engine.stageActiveCorrection(.rename(state.originalFields.name), threadID: engine.activeThreadID,
                                                 fromUndo: true, restoring: state.originalFields.provenance)
                }
            }
            if let restoreThreadID {
                engine.stageAwayDecisionThreadMove(for: added, from: state.threadID, to: restoreThreadID)
            }
            return engine.commitCorrection(before: before, removing: removed, adding: added,
                                           fields: corrections.filter { $0.id != state.id },
                                           owing: owedForgetting(state))
        }
        guard undone else {
            return undoRefused(state)
        }
        publishCanUndoCorrection(!corrections.isEmpty || engine.canUndoAwayDecision)
        publishCorrectionError(nil); correctionRetry = nil; settleOwedWork()
        refresh()
        return true
    }

    private func correctionConflict(_ state: SessionStoreCorrectionState) -> Bool {
        publishCorrectionError("This field changed after the correction. Its newer value was kept. Review it, then try again.")
        correctionRetry = .undo(state)
        return false
    }

    /// Whether an outside-session app-use stretch of `seconds` can be logged as
    /// a session right now (writeable archive, no pending away decision, and at
    /// least the minimum length).
    func canLogLooseAppUse(seconds: TimeInterval) -> Bool {
        !hasUnresolvedAwayDecision && !engine.archive.isReadOnly
            && seconds >= engine.store.minimumRecordedSession
    }

    /// Suggested session category and title for retroactively logging a loose
    /// outside-session app stretch, derived from its dominant observed app.
    func suggestedLogTarget(for span: DateInterval) -> (workType: WorkType, name: String) {
        let dominantBundleID = dominantObservedBundleID(within: span) ?? appRanks(within: [span]).first?.bundleID
        guard let topBundleID = dominantBundleID else {
            return (engine.store.defaultWorkType, "")
        }
        let purpose = appPurpose(topBundleID)
        let suggestedType: WorkType
        if purpose != .utility {
            suggestedType = AutoSessionDetector.workType(for: purpose)
        } else {
            suggestedType = engine.categories.suggestedWorkType(for: topBundleID)
        }
        let type = (!suggestedType.isBreak && WorkType.startable.contains(suggestedType))
            ? suggestedType : engine.store.defaultWorkType
        let suggestedName = AutoSessionDetector.sessionName(forApp: topBundleID, purpose: purpose)
        let name = SessionNaming.resolve(name: suggestedName, workType: type).name
        return (type, name)
    }

    private func dominantObservedBundleID(within span: DateInterval) -> String? {
        let rawSessions = effectiveUsageSnapshot?.restricted(to: span).sessions
            ?? usage?.sessions.filter { $0.end > span.start && $0.start < span.end } ?? []
        var totals: [String: TimeInterval] = [:]
        for seg in rawSessions {
            let s = max(seg.start, span.start)
            let e = min(seg.end, span.end)
            if e > s { totals[seg.bundleID, default: 0] += e.timeIntervalSince(s) }
        }
        return totals.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.key
    }

    /// Retroactively logs a past outside-session app-use stretch as a real
    /// session, preserving exact observed hands-on time (any internal idle
    /// pauses become explicit `pausedSpans`) with full atomic Undo.
    @discardableResult
    func logLooseAppUse(span: DateInterval, workType: WorkType, name: String? = nil) -> Bool {
        guard !hasUnresolvedAwayDecision,
              span.end > span.start,
              !workType.isBreak,
              WorkType.startable.contains(workType),
              !engine.archive.isReadOnly,
              engine.prepareCorrection() else {
            if let error = engine.awayDecisionError { publishCorrectionError(error) }
            return false
        }
        let overlapsArchived = engine.archive.records.contains { $0.end > span.start && $0.start < span.end }
        let overlapsRunning = engine.runningSpan.map { $0.end > span.start && $0.start < span.end } ?? false
        guard !overlapsArchived && !overlapsRunning else {
            publishCorrectionError("That time already overlaps an existing session. Nothing was changed.")
            return false
        }
        let rawSessions = effectiveUsageSnapshot?.restricted(to: span).sessions
            ?? usage?.sessions.filter { $0.end > span.start && $0.start < span.end } ?? []
        let clipped = rawSessions.compactMap { seg -> DateInterval? in
            let s = max(seg.start, span.start)
            let e = min(seg.end, span.end)
            return e > s ? DateInterval(start: s, end: e) : nil
        }.sorted { $0.start < $1.start }

        var merged: [DateInterval] = []
        for interval in clipped {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        guard let first = merged.first, let last = merged.last else {
            publishCorrectionError("No recorded app use was found in that interval.")
            return false
        }
        let observedSeconds = merged.reduce(0.0) { $0 + $1.duration }
        guard observedSeconds >= engine.store.minimumRecordedSession else {
            publishCorrectionError("Only stretches of at least \(DurationText.precise(engine.store.minimumRecordedSession)) can be logged as a session.")
            return false
        }
        var internalPauses: [DateInterval] = []
        for pair in zip(merged, merged.dropFirst()) where pair.1.start > pair.0.end {
            internalPauses.append(DateInterval(start: pair.0.end, end: pair.1.start))
        }
        let dominantApp = dominantObservedBundleID(within: span) ?? appRanks(within: [span]).first?.bundleID
        let rawName = name ?? suggestedLogTarget(for: span).name
        let resolved = SessionNaming.resolve(name: rawName, workType: workType)
        let threadID = UUID()
        let record = SessionRecord(
            name: resolved.name,
            workType: resolved.workType,
            start: first.start,
            end: last.end,
            workSeconds: observedSeconds,
            detectedApp: engine.store.isUsageTrackingEnabled ? dominantApp : nil,
            threadID: threadID,
            isAuto: false,
            pausedSpans: internalPauses.isEmpty ? nil : internalPauses,
            origin: .manual,
            categorySource: .user,
            nameByApp: false)

        let before = engine.snapshot()
        let receipt = SessionStoreCorrectionState(
            sequence: (before.correctionGeneration ?? 0) + 1,
            threadID: threadID,
            correction: .removed,
            archiveSnapshot: nil,
            originalFields: .init(name: record.name, workType: record.workType, provenance: nil),
            archiveRecordIDs: [],
            removedRecords: [],
            addedRecords: [record],
            madeAt: now(),
            targetRecordIDs: [record.id])
        // Keep the original idle readings for Undo. The timeline identifies a
        // reading by its UUID, so it appears once while the session owns it.
        let samples = ambientPower.observations(in: DateInterval(start: record.start, end: record.end))
        let steps: [OwedStep] = samples.isEmpty ? [] : [.recordPower(record: record.id, samples: samples)]
        let done = engine.commitCorrection(before: before, removing: [], adding: [record],
                                           fields: corrections + [receipt], owing: owedWork(steps))
        guard done else {
            publishCorrectionError(engine.awayDecisionError)
            return false
        }
        publishCanUndoCorrection(true)
        publishCorrectionError(nil)
        correctionRetry = nil
        refresh()
        return true
    }

    /// Starts a new stretch of the same work. Continuing never reopens a closed
    /// record — it starts a new one on the same thread, so a long gap is never
    /// rendered as worked time.
    func continueSession(_ session: DaySession) {
        guard !hasUnresolvedAwayDecision, !session.isRunning,
              let canonical = canonicalRecord(for: session),
              currentContinuationIndex.isEligible(canonical, active: runningThread(), now: now()),
              endBreakIfNeeded() else { return }
        guard replaceSession(workType: canonical.workType, intent: canonical.name,
                             threadID: canonical.threadID) else { return }
        refresh()
    }

    /// Whether this session can be continued right now.
    func canContinue(_ session: DaySession) -> Bool {
        guard !hasUnresolvedAwayDecision, !session.isRunning,
              let canonical = canonicalRecord(for: session) else { return false }
        return currentContinuationIndex.isEligible(canonical, active: runningThread(), now: now())
    }

    /// An expired row may still seed an intentionally new session, but it must
    /// never bypass the continuation guard by silently retaining its thread.
    func canStartNewSession(_ session: DaySession) -> Bool {
        guard !hasUnresolvedAwayDecision, !session.isRunning,
              let source = canonicalRecord(for: session) else { return false }
        return !ContinuationPolicy.isActive(source, active: runningThread())
    }

    func startNewSession(from session: DaySession) {
        guard canStartNewSession(session),
              let source = canonicalRecord(for: session) else { return }
        guard replaceSession(workType: source.workType, intent: source.name) else { return }
        refresh()
    }

    /// Resolves a displayed Story row to its last actual stretch. A stale row
    /// carries that stretch's archive ID even when chronology clips it at
    /// midnight. A legacy grouped row without that ID is accepted only if its
    /// displayed end/name/type still describe the latest stretch.
    private func canonicalRecord(for session: DaySession) -> SessionRecord? {
        let index = currentContinuationIndex
        let moment = now()
        // A grouped row keeps the first ID for view identity, but its last
        // recorded stretch owns the action. Never fall back from a deleted ID.
        if let id = session.recordIDs.last {
            guard let source = index.completedWork(id, now: moment),
                  source.threadID == session.threadID else { return nil }
            return source
        }
        if let source = index.completedWork(session.id, now: moment) {
            return source.threadID == session.threadID ? source : nil
        }
        guard let canonical = index.latestByThread[session.threadID],
              index.completedWork(canonical.id, now: moment) == canonical,
              session.end == canonical.end, session.workType == canonical.workType,
              ContinuationPolicy.activityKey(name: session.name, workType: session.workType)
                == ContinuationPolicy.activityKey(name: canonical.name, workType: canonical.workType)
        else { return nil }
        return canonical
    }

    /// A Focus row is a snapshot. Its summary must still describe the archive's
    /// latest record for that thread before it may be used as an action.
    private func canonicalRecord(for thread: ThreadSummary,
                                 index: ContinuationPolicy.Index) -> SessionRecord? {
        guard let canonical = index.latestByThread[thread.threadID], canonical.end == thread.lastEnd,
           canonical.workType == thread.workType,
           ContinuationPolicy.activityKey(name: canonical.name, workType: canonical.workType)
               == ContinuationPolicy.activityKey(name: thread.name, workType: thread.workType)
        else { return nil }
        return canonical
    }
}
