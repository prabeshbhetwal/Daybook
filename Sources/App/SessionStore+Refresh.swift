import SwiftUI
import AppKit
import Combine

extension SessionStore {
    struct LiveFrame: Equatable {
        let day: Date
        let minute: Date?
        let archiveRevision: Int
        let usageID: ObjectIdentifier?
        let usageRevision: Int
        let overlayRevision: Int
        let overlays: [AppUsageSession]
        let state: SessionState
        let threadID: UUID?
        let workType: WorkType
        let worked: TimeInterval
        let spanStart: Date?
        let spanEnd: Date?
        let goal: TimeInterval
    }

    private func liveFrame(at moment: Date) -> LiveFrame {
        let calendar = Calendar.current
        let span = engine.runningSpan
        return LiveFrame(day: calendar.startOfDay(for: moment),
                         minute: calendar.dateInterval(of: .minute, for: moment)?.start,
                         archiveRevision: engine.archive.revision,
                         usageID: usage.map { ObjectIdentifier($0) },
                         usageRevision: usage?.revision ?? -1,
                         overlayRevision: tracker?.overlayRevision ?? -1,
                         overlays: tracker?.usageOverlaySessions() ?? [],
                         state: engine.state,
                         threadID: engine.state == .idle ? nil : engine.activeThreadID,
                         workType: engine.activeWorkType,
                         worked: engine.state == .idle ? 0 : engine.elapsed,
                         spanStart: span?.start, spanEnd: span?.end,
                         goal: engine.store.dailyGoal)
    }

    // MARK: - Derived state

    func apply(_ state: SessionState) {
        // A refused automatic Stop republishes the same pause so its error
        // is visible. Retrying from that publication would loop immediately.
        let refusedEnd = state == self.state && engine.automaticPause != nil && engine.awayDecisionError != nil
        self.state = state
        _ = applyLongAwayResult()
        canUndoCorrection = lastCorrection != nil || engine.canUndoAwayDecision
        if case .awaitingUserDecision(let away, _) = state {
            pendingAwayRange = engine.pendingAwayRange
            pendingAway = away
        } else {
            pendingAwayRange = nil
            pendingAway = nil
        }
        syncPomodoroWithSessionState()
        refresh()
        if !refusedEnd { onAutomationStateChanged?() }
    }

    /// Turns the main run loop until every main-queue hop queued so far has
    /// run and this mirror shows the engine's state. The engine reaches the
    /// mirror on such a hop, so code that drives the engine directly waits
    /// here before reading the store. A fixed wait lost that race whenever
    /// the hop landed later than the wait. Call it on the main thread,
    /// outside a main-queue block.
    @discardableResult
    func catchUpWithEngine(timeout: TimeInterval = 10) -> Bool {
        let landed = RunLoopFlag()
        DispatchQueue.main.async { landed.isSet = true }
        return InstalledAppCatalog.turnRunLoop(until: { landed.isSet && state == engine.state },
                                               timeout: timeout)
    }

    /// True whenever something on screen is still moving.
    ///
    /// Not `state.isRunning`: an unanswered away question froze the clock, the
    /// totals and the background flush until the card was dismissed, so the app
    /// looked stopped while the user was plainly working. And not sessions
    /// alone either — "at the Mac" climbs whether or not anyone pressed Start,
    /// so an open stretch is reason enough to keep counting. Both go quiet on
    /// lock and sleep, which is when `suspend()` closes the stretch.
    private var ticks: Bool {
        if tracker?.isObserving == true { return true }
        // A silent tool can leave work or an approval open even when the
        // person has no focus session and app recording is off.
        if hasAgentActivitySurfaceContent { return true }
        // T3 Code polling and open outside-session runs keep observing while
        // the Mac is awake, including behind a screen lock or dark display.
        if hasBackgroundAgentTickerNeed { return true }
        // A break counts down, and ends, on this ticker, with a session
        // paused beneath it or none at all.
        if isOnBreak { return true }
        // A Pomodoro timer counts down on this ticker even when standalone.
        if activePomodoro != nil { return true }
        // A restored automatic pause needs a heartbeat to expire or retry
        // even when there is no open app visit yet.
        if engine.automaticPause != nil && engine.store.usesFocusDetector { return true }
        // An idle or watching pause ends by itself, on input or at the
        // long-away cap, and only the ticker's samples can see either. With
        // app-use recording off nothing else keeps it running, and such a
        // pause never resumed for input in the app already in front.
        if engine.state == .paused(reason: .idle) || engine.state == .paused(reason: .watching) { return true }
        // The return from an absence that ended its session is the first input,
        // which only a sample sees.
        if engine.awaitsReturn { return true }
        // An app waiting for a person is delivered only by a sample.
        if pendingWakeActivation != nil { return true }
        // A configured finish line with focus today still needs a heartbeat so
        // crossing it while idle delivers the calm moment even with recording off.
        if awaitsFinishLineMoment { return true }
        // A nearby meeting keeps Focus counting down and clearing on time even
        // when app recording is off, only while the calendar option is on.
        if needsBeforeMeetingTicker { return true }
        return engine.state != .idle && !engine.state.isPaused
    }

    func updateTicker() {
        if schedulesTicker && ticks { return startTicker() }
        stopTicker()
        // Ticks that begin again later must not take the time between for a sleep. One that is still ticking,
        // by hand in a check, goes on watching the clock.
        if !ticks { clockWatch.forget() }
        // The tick that would have ended recording is not coming (the setting went off, the session
        // stopped with nothing else to watch), so it ends here, and the next start names the app in
        // front again. A store whose ticks a check drives by hand ends it on its next tick.
        if schedulesTicker { endBeatRecording(at: now()) }
    }

    /// Recomputes everything the surfaces display. One pass over each archive.
    func refresh() {
        // A break may have ended anywhere in the engine since the last pass;
        // credit it before the figures below are worked out.
        settleEndedBreak()
        syncBreakRemaining()
        withRefreshTransaction {
            // Fold the in-flight stretch in first, or the frontmost app always looks
            // idle in its own menu.
            tracker?.flush()
            // After the ended break and the in-flight stretch are credited: a closed
            // day is written once and never recomputed.
            recordGoalResultsIfNewDay()
            // First, so every figure below is computed under the current settings.
            applyPreferences()
            let moment = now()
            refreshTypical(at: moment)
            refreshThread()
            refreshContinuations()
            refreshLiveFigures(at: moment)
            reconcilePowerBoundaries()
            // After the readings queued before it, and before retention drops what it still needs.
            settleOwedWork()
            eraseRemovalsPastUndo()
            refreshSessionMetadataRetention()

            // A recent name that is only a category's name repeats the
            // category picker beside the field, so it is not offered.
            let categoryNames = Set(WorkType.allCases.map { SavedActivities.key($0.displayName) })
            quickStarts = ActivityChoices.merging(engine.store.recentActivities,
                engine.archive.quickStarts(limit: ActivityChoices.limit))
                .filter { !categoryNames.contains(SavedActivities.key($0.name)) }
            savedActivities = engine.store.savedActivities
            // A running session shows its own category; while idle, the one the
            // user picked for the next session stays picked.
            if engine.state != .idle { workType = engine.activeWorkType }
            // A rename in the session's card claims it; the Name row it left
            // open has nothing left to ask, and must not hold an update.
            if isNamingAutomaticSession && !isAutoSession { isNamingAutomaticSession = false }
            closeEmptyParkFieldIfSessionStarted()
            automaticActivityRecord = engine.activeAutomaticAction.map {
                AutomaticActivityRecord(action: $0, resultingRecordID: engine.activeRecordID)
            }
            isTrackingEnabled = tracker?.isEnabled ?? false
            dashboardArchiveRefreshPending = true
            if reviewVisible {
                reviewLiveTailRefreshPending = false
                refreshReview()
            } else { reviewRefreshPending = true }
            if insightsVisible { refreshVisibleInsights() } else { insightsRefreshPending = true }
            refreshBeforeMeeting(at: moment)
            refreshBreak()
            updateTicker()
            // The launch sweep first, so a record at the edge of the 90 days is written before its beats go.
            writeActivitySnapshotsAfterStop()
            followAppleIntelligenceSwitch()
            pruneBeatsOncePerDay(at: moment)
        }
    }

    /// Every figure that moves second by second, in one place.
    ///
    /// These used to be split: the ticker advanced `elapsed` while `goal`,
    /// `streak` and `longestToday` were only rebuilt on a state change. With the
    /// popover open — exactly when someone is comparing them — the goal bar sat
    /// frozen at whatever it read when the panel opened while the timer directly
    /// beneath it counted on, so the two disagreed by however long you looked.
    private func refreshLiveFigures(at moment: Date? = nil) {
        let moment = moment ?? now()
        // Subscribers can synchronously correct evidence during publication.
        // Cache the frame we read, not a newer revision raised by an observer.
        let consumedFrame = liveFrame(at: moment)
        let usageSnapshot = effectiveUsageSnapshot
        // `engine.state`, not the published mirror: `state` is updated on an
        // async hop, and several callers refresh synchronously right after
        // mutating the engine, when the mirror still says `.idle`.
        let inFlight = engine.elapsedToday()
        // Each write is guarded: a `@Published` assignment notifies every
        // observer even when the value is equal, and this runs every second.
        // Gated on state like `threadElapsed`: `engine.elapsed` keeps counting
        // from the last start after a stop, and publishing that every second
        // woke every observer of the store for nothing while no session ran.
        let stretchToday = SessionRecord.dayBounds(moment, calendar: Calendar.current).map {
            engine.elapsedInStretch(in: (start: $0.start, end: $0.end))
        } ?? 0
        publish(\.elapsed, engine.state == .idle ? 0 : engine.elapsed)
        publish(\.stretchToday, engine.state == .idle ? 0 : stretchToday)
        let lane = engine.runningAgentSpans
        let agentElapsed = lane.map { AgentLane.seconds($0) } ?? 0
        publish(\.agentElapsed, agentElapsed)
        publish(\.agentTogether, lane.map { AgentLane.together($0) } ?? 0)
        let showsAgentLane = lane != nil
            && (agentElapsed > 0 || engine.store.agentQuietPolicy.keepsSessionRunning || engine.isHandedOff)
        if clock.showsAgentLane != showsAgentLane { clock.showsAgentLane = showsAgentLane }
        let isT3Working = agentKeepsSession && !screenLocked && readDisplayAwake()
            && !presenceGate.isAwaitingConfirmation && agentActivity?.hasFreshT3Work(at: moment) == true
        if clock.isT3Working != isT3Working { clock.isT3Working = isT3Working }
        publish(\.isHandedOff, engine.isHandedOff)
        publish(\.offersHandOff, engine.store.offersHandOff)
        publish(\.isPastFinishLine, isAfterFinishLine(at: moment))
        publish(\.canFinishEarlyToday, FinishLine.canFinishEarly(
            finishMinute: engine.store.finishLineMinute,
            at: moment,
            calendar: periodCalendar,
            finishedEarlyDay: engine.store.finishLineEarlyDay))
        publish(\.threadElapsed, engine.state == .idle ? 0 : threadBaseSeconds + stretchToday)
        publish(\.todayTotal, engine.todayTotal)
        publish(\.sessionsToday, engine.sessionsToday)
        publish(\.streak, engine.currentStreak(includingToday: inFlight))
        publish(\.streakBest, engine.bestStreak(includingToday: inFlight))
        publish(\.goal, GoalProgress(goal: engine.store.dailyGoal,
                            achieved: DailyGoal(archive: engine.archive,
                                                goal: engine.store.dailyGoal,
                                                // Only today's records: the goal
                                                // clips to today, and history is uncapped.
                                                usage: usageSnapshot?.sessions(touching: moment) ?? [],
                                                usageAccurateFrom: usageSnapshot?.accurateFrom,
                                                running: engine.runningSpan,
                                                runningWork: inFlight,
                                                runningPaused: engine.runningPausedSpans,
                                                runningAgent: engine.runningAgentSpans,
                                                agent: engine.store.agentGoalRule,
                                                now: { moment },
                                                windowDays: engine.store.paceWindowDays)
                                .achievedToday(),
                            typical: cachedTypical))
        syncPomodoroClock(at: moment)
        lastLiveFrame = consumedFrame
    }

    /// The runtime copies of preferences, so a change in Settings — which ends
    /// in `refresh()` — applies at once instead of at the next launch.
    private func applyPreferences() {
        engine.archive.streakMinimum = engine.store.streakMinimum
        engine.archive.quickStartWindowDays = engine.store.suggestionWindowDays
        publish(\.menuBarShowsTime, engine.store.menuBarShowsTime)
        publish(\.menuBarShowsBreakCountdown, engine.store.menuBarShowsBreakCountdown)
        applyPomodoroPreferences()
        // Only while idle: during a session the picker shows that session's
        // category, and a new default waits until the session ends.
        let defaultWorkType = engine.store.defaultWorkType
        if engine.state == .idle, defaultWorkType != appliedDefaultWorkType {
            appliedDefaultWorkType = defaultWorkType
            workType = defaultWorkType
        }
        // A category retired while the picker held it is offered nowhere new.
        if engine.state == .idle, !WorkType.startable.contains(workType) { workType = defaultWorkType }
    }

    private func publish<Value: Equatable>(_ property: ReferenceWritableKeyPath<SessionStore, Value>,
                                           _ value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    private func refreshTypical(at moment: Date) {
        let usageSnapshot = effectiveUsageSnapshot
        cachedTypical = DailyGoal(archive: engine.archive,
                                  goal: engine.store.dailyGoal,
                                  usage: usageSnapshot?.sessions ?? [],
                                  usageAccurateFrom: usageSnapshot?.accurateFrom,
                                  running: engine.runningSpan,
                                  agent: engine.store.agentGoalRule,
                                  now: { moment },
                                  windowDays: engine.store.paceWindowDays).typical()
        cachedTypicalMinute = Calendar.current.dateInterval(of: .minute,
                                                            for: moment)?.start
    }

    /// The time-driven part of the one existing ticker. Historical pace is
    /// recalculated once on each local minute boundary; the inexpensive live
    /// figures continue to move every second.
    func updateTimeDrivenFigures() {
        // Goals change only on an edit (which refreshes) or at midnight: once a minute is enough.
        // One reading of the clock, so the gate and the minute cache never disagree.
        let moment = now()
        let newMinute = Calendar.current.dateInterval(of: .minute, for: moment)?.start != cachedTypicalMinute
        defer { if newMinute { recordGoalResultsIfNewDay() } }
        withRefreshTransaction {
            let frame = liveFrame(at: moment)
            let minute = Calendar.current.dateInterval(of: .minute, for: moment)?.start
            let minuteChanged = minute != cachedTypicalMinute
            let beforeMeetingBoundary = beforeMeetingCrossedBoundary(at: moment)
            guard frame != lastLiveFrame || minuteChanged || beforeMeetingBoundary else { return }
            if frame.day != lastLiveFrame?.day { refreshThread() }
            if minuteChanged { refreshTypical(at: moment) }
            refreshLiveFigures(at: moment)
            let revision = evidenceRevision
            if dashboardEvidenceRevision != revision { dashboardArchiveRefreshPending = true }
            // App use alone is patched into the days it touched; anything
            // else is a full rebuild. Read before the tracker's own refresh,
            // so this decides which one a checkpoint gets.
            if reviewEvidenceRevision?.sameArchive(as: revision) != true {
                reviewRefreshPending = true
            } else if reviewEvidenceRevision?.withoutBeats != revision.withoutBeats {
                reviewLiveTailRefreshPending = true
            }
            // Open tails genuinely advance each second; an idle archive does
            // not. Keep live data current without republishing large unchanged
            // Dashboard/History read models at rest.
            let hasLiveAgentTail = hasAgentActivitySurfaceContent
                || agentActivity?.hasOpenOutsideAgentWork == true
            let hasLiveTail = engine.state != .idle || tracker?.currentBundleID != nil || hasLiveAgentTail
            if hasLiveTail && dashboardVisible { dashboardLiveTailRefreshPending = true }
            // History prints whole minutes over a long record, so its open day
            // moves with the minute, not the second.
            if hasLiveTail && reviewVisible && minuteChanged {
                reviewLiveTailRefreshPending = true
            }
            if minuteChanged && hasLiveTail { liveMinuteTick &+= 1 }
            if minuteChanged || beforeMeetingBoundary {
                refreshBeforeMeeting(at: moment)
                updateTicker()
            }
            if minuteChanged {
                if dashboardVisible || !parkedWork.isEmpty { clock.storyMinute = minute }
                // Pace and the comparable previous period advance even while idle.
                if insightsVisible {
                    refreshVisibleInsights()
                } else if hasLiveTail {
                    insightsRefreshPending = true
                }
            }
        }
    }
}
