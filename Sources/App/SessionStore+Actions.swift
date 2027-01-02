import SwiftUI
import AppKit
import Combine

extension SessionStore {
    // MARK: - Actions

    /// The sole start/stop route for the global shortcut. An unresolved Away
    /// question is evidence awaiting classification, not a running state the
    /// shortcut may stop. The coordinator uses the returned route to re-present
    /// the existing answer surface; no second decision UI is introduced.
    @discardableResult
    func performSessionHotKeyAction() -> SessionHotKeyActionResult {
        guard !hasUnresolvedAwayDecision else { return .showAwayDecision }
        guard endBreakIfNeeded() else { return .saveFailed }
        if engine.state == .idle {
            // The category the picker shows, as the Start button would use.
            guard replaceSession(workType: workType, intent: "") else { return .saveFailed }
            refresh()
            return .started
        }
        let wasAway = isAway
        let origin = (engine.activeThreadID, engine.sessionStartDate)
        let endingID = engine.state == .idle ? nil : engine.activeRecordID
        let stopped = engine.stop()
        if stopped {
            nextStepPromptID = endingID
            if endingID != nil { holdAutomaticStarts() }
        }
        let finalisationPending = stopped && engine.awayDecisionError != nil
        if !stopped || finalisationPending { retainEndingRetry(origin: origin) }
        if stopped && wasAway && !isAway { onAwayEnded?() }
        refresh()
        return stopped ? (finalisationPending ? .stoppedPendingFinalisation : .stopped) : .saveFailed
    }

    /// Pressing Start continues a session already running on the same kind of
    /// work — including one the app started by itself — and only begins a new
    /// one when the work type differs. Background recording is unaffected
    /// either way: app usage is captured all day regardless of sessions.
    func start() {
        _ = startSessionFromDraft()
    }

    @discardableResult
    private func startSessionFromDraft() -> Bool {
        guard !hasUnresolvedAwayDecision, endBreakIfNeeded() else { return false }
        // A name spelled like a category is that category (see SessionNaming).
        (intent, workType) = SessionNaming.resolve(name: intent, workType: workType)
        let wasAway = isAway
        if engine.wouldAdopt(workType: workType, intent: intent) {
            engine.adopt(intent: intent)
            if applyLongAwayResult(resumeTracking: wasAway) != false, wasAway && !isAway {
                onAwayEnded?()
            }
        } else {
            guard replaceSession(workType: workType, intent: intent) else { return false }
        }
        engine.store.rememberActivity(name: intent, workType: workType)
        // Remember the pairing of the app in front and the category chosen,
        // so starting from that app next time suggests this category.
        engine.store.rememberCategoryChoice(workType, for: tracker?.currentBundleID)
        intent = ""
        refresh()
        return true
    }

    /// Starts a session using explicit draft values without mutating the live
    /// store fields beforehand (e.g. from New session popovers while running).
    /// Returns `true` when the session started or adopted, `false` if blocked.
    @discardableResult
    func start(intent draftIntent: String, workType draftWorkType: WorkType) -> Bool {
        guard !hasUnresolvedAwayDecision else { return false }
        let previousIntent = intent
        let previousWorkType = workType
        intent = draftIntent
        workType = draftWorkType
        if !startSessionFromDraft() {
            intent = previousIntent
            workType = previousWorkType
            return false
        }
        return true
    }

    /// The running or paused session's actual work category, independent of any
    /// unsaved draft choice in the New session popover or automatic naming form.
    var activeWorkType: WorkType { engine.activeWorkType }

    func startQuick(_ quick: QuickStart) {
        guard !hasUnresolvedAwayDecision, endBreakIfNeeded() else { return }
        let (name, type) = SessionNaming.resolve(name: quick.name, workType: quick.workType)
        workType = type
        let wasAway = isAway
        if engine.wouldAdopt(workType: type, intent: name) {
            engine.adopt(intent: name)
            if applyLongAwayResult(resumeTracking: wasAway) != false, wasAway && !isAway {
                onAwayEnded?()
            }
        } else {
            guard replaceSession(workType: type, intent: name) else { return }
        }
        engine.store.rememberActivity(name: name, workType: type)
        intent = ""
        refresh()
    }

    /// The meeting under way, unless it is the session already running.
    var startableMeeting: UpcomingMeeting? {
        // The engine, not the published mirror, which lands a moment after a start.
        let idle = engine.state == .idle
        guard let meeting = calendarGlance?.underWay, !hasUnresolvedAwayDecision, !automationWaits || !idle else { return nil }
        guard !idle else { return meeting }
        let resolved = SessionNaming.resolve(name: meeting.title, workType: meetingWorkType)
        // A title that only names a category says no more than the session already does.
        if resolved.name.isEmpty, resolved.workType == activeWorkType { return nil }
        let key = ContinuationPolicy.activityKey(name: resolved.name, workType: resolved.workType)
        return key == ContinuationPolicy.activityKey(name: activeIntent, workType: activeWorkType) ? nil : meeting
    }

    /// Starts a session for the meeting under way, from now, under its name:
    /// the name is kept from here on, as a typed one is.
    func startMeeting(_ meeting: UpcomingMeeting) {
        guard startableMeeting == meeting else { return }
        startQuick(QuickStart(id: "meeting", name: meeting.title, workType: meetingWorkType))
    }

    // MARK: - Saved activities

    /// Recent names not already pinned, for the menu's second group.
    var recentActivities: [QuickStart] {
        SavedActivities.recents(quickStarts, excluding: savedActivities)
    }

    /// Whether one more can be pinned.
    var canPinActivity: Bool { savedActivities.count < SavedActivities.limit }

    /// Adds or updates a pinned activity. A matching id replaces in place; a
    /// new one goes at the end. False when the list is full or the name is
    /// blank or already pinned under another id.
    @discardableResult
    func saveActivity(_ activity: SavedActivity) -> Bool {
        var items = engine.store.savedActivities
        let name = SavedActivities.normalisedName(activity.name)
        guard !name.isEmpty, !activity.workType.isBreak else { return false }
        let taken = items.contains { $0.id != activity.id && SavedActivities.key($0.name) == SavedActivities.key(name) }
        guard !taken else { return false }
        if let index = items.firstIndex(where: { $0.id == activity.id }) {
            items[index] = SavedActivity(id: activity.id, name: name, workType: activity.workType)
        } else {
            guard items.count < SavedActivities.limit else { return false }
            items.append(SavedActivity(id: activity.id, name: name, workType: activity.workType))
        }
        engine.store.savedActivities = items
        savedActivities = engine.store.savedActivities
        return true
    }

    /// Pins a recent name as it was last used.
    @discardableResult
    func pinActivity(_ quick: QuickStart) -> Bool {
        saveActivity(SavedActivity(name: quick.name, workType: quick.workType))
    }

    func removeSavedActivity(id: UUID) {
        engine.store.savedActivities = engine.store.savedActivities.filter { $0.id != id }
        savedActivities = engine.store.savedActivities
    }

    /// Moves one row up or down by one place.
    func moveSavedActivity(id: UUID, up: Bool) {
        var items = engine.store.savedActivities
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let target = up ? index - 1 : index + 1
        guard items.indices.contains(target) else { return }
        items.swapAt(index, target)
        engine.store.savedActivities = items
        savedActivities = engine.store.savedActivities
    }

    /// Fills the field from a pinned activity. Never starts anything.
    func chooseActivity(_ activity: SavedActivity) {
        intent = activity.name
        workType = activity.startableWorkType
    }

    func stop() {
        guard !hasUnresolvedAwayDecision else { return }
        // The break is recorded and the stretch it paused closed before the
        // session is: stopping beside a live break left it running, alone.
        // If that cannot be saved the break and its error stay as they are.
        guard endBreakIfNeeded() else { return }
        isNamingAutomaticSession = false
        let wasAway = isAway
        let thread = engine.activeThreadID, start = engine.sessionStartDate
        let endingID = engine.state == .idle ? nil : engine.activeRecordID
        let stopped = engine.stop()
        if stopped { nextStepPromptID = endingID }
        if stopped, endingID != nil { holdAutomaticStarts() }
        if let error = engine.awayDecisionError {
            publishCorrectionError(error)
            correctionRetry = .ending(threadID: thread, sessionStart: start)
        } else {
            publishCorrectionError(nil)
            correctionRetry = nil
        }
        if stopped && wasAway && !isAway { onAwayEnded?() }
        refresh()
    }

    private func retainEndingRetry(origin: (threadID: UUID, sessionStart: Date)) {
        publishCorrectionError(engine.awayDecisionError)
        correctionRetry = .ending(threadID: origin.threadID, sessionStart: origin.sessionStart)
    }

    /// Every app-level replacement retains the originating save action before
    /// changing live identity. Callers perform their existing eligibility gate
    /// first, and only activate apps/clear drafts/backdate after true success.
    @discardableResult
    func replaceSession(workType: WorkType, intent: String, threadID: UUID = UUID(), isAuto: Bool = false,
                        nameByApp: Bool = false) -> Bool {
        // Whichever way a session starts, a break under way is over first.
        guard endBreakIfNeeded() else { return false }
        isReplacingSessionForPomodoro = true
        defer { isReplacingSessionForPomodoro = false }
        let wasAway = isAway
        let origin = (engine.activeThreadID, engine.sessionStartDate)
        let started = engine.start(workType: workType, intent: intent, threadID: threadID, isAuto: isAuto,
                                   nameByApp: nameByApp)
        let retry = SessionCorrectionRetry.ending(threadID: origin.0, sessionStart: origin.1)
        let unfinishedEnding = engine.awayDecisionError != nil
            && engine.decisionHistory.document.pending.map { retry.matches($0) } == true
        if !started || unfinishedEnding { retainEndingRetry(origin: origin) }
        if started {
            rebindPomodoroToActiveSession()
            if wasAway && !isAway { onAwayEnded?() }
        }
        if !started { refresh() }
        return started
    }

    func togglePause() {
        guard !hasUnresolvedAwayDecision else { return }
        // Resume on a break is End break; pressing it must not also pause.
        guard !isOnBreak else { return endBreak() }
        let wasAway = isAway
        let resumable = !engine.state.isRunning && engine.state != .idle
        engine.transition(on: resumable ? .manualResume : .manualPause)
        if applyLongAwayResult(resumeTracking: wasAway) != false, wasAway && !isAway {
            onAwayEnded?()
        }
        syncPomodoroWithSessionState()
    }

    // MARK: - Presentation helpers

    /// The running session's title: its name, or its category while it has
    /// none, as its card on the timeline reads.
    var activeIntent: String { activeWorkType.sessionTitle(named: engine.sessionName) }

    var isIdle: Bool { state == .idle }
    var isPaused: Bool { state.isPaused }
}
