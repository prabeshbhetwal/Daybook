import Foundation

/// What the automatic mode wants to do about the current session, decided
/// from a stream of `FocusScore`s. Never acted on directly — the caller owns
/// the real `SessionEngine` transition and can always refuse.
enum AutoDecision: Equatable {
    case none
    case start(workType: WorkType, name: String, backdatedTo: Date, because: String)
    /// `from`: when a work app was last in front. What came after it is not
    /// this session's work, however long the score took to say so.
    case pause(from: Date, because: String)
    /// `from`: when work began again, before it had gone on long enough to say so.
    case resume(from: Date)
    case end(at: Date, because: String)
}

/// Turns a stream of `FocusScore`s into start/pause/resume/end decisions.
///
/// `evaluate` fires at event boundaries — app switches, lock, unlock, wake —
/// never on a fixed tick, so nothing here may assume a regular interval
/// between calls or read the clock itself; every timestamp comes from
/// `moment`. This is deliberately the only file that decides when automatic
/// mode acts, so the flapping problem (macOS Focus turning on, then off
/// again seconds later) has exactly one place to be solved: asymmetric
/// thresholds plus minimum dwell times, both encoded in `FocusConstants`.
struct AutoSessionDetector {

    var autoSessionPauseLimit: TimeInterval
    /// Sustained qualification time required before starting an automatic
    /// session. Backdated to when the run began once reached.
    var startDwell = FocusConstants.autoStartDwell
    /// Set per evaluation from `PurposeLearner`, so the app can be slower to
    /// start for an app whose sessions the user keeps rejecting. Defaults to the
    /// shared constant until enough answers exist to move it.
    var startThreshold = FocusConstants.autoStartThreshold

    /// When the current qualifying run toward auto-start began. Any
    /// evaluation below `autoStartThreshold` clears this — the run must be
    /// unbroken, not merely frequent.
    private var qualifyingRunStart: Date?
    private var unassignedSegment: UUID?

    /// The real moment the session we auto-started actually began, i.e. when
    /// `.start` was returned — not the backdated time credited in the
    /// decision. `autoMinRunDwell` is measured from here: a session backdated
    /// five minutes into the past must still survive its first three minutes
    /// of *real* time before it can be paused, or the backdating would let a
    /// single bad evaluation undo a session that only just appeared.
    private var autoStartedAt: Date?

    /// Whether the session we auto-started is currently in our own pause,
    /// as opposed to genuinely ended.
    private var isPaused = false

    /// When the current pause was made: the pause limit counts from here.
    private var pauseStartedAt: Date?

    /// Where that pause was dated from. `.end` reports this moment, not
    /// `now`, so neither the minutes that led to the pause nor the idle tail
    /// inside the break allowance are counted as work.
    private var workStoppedAt: Date?

    /// The last moment an agent's turn kept the session running: that work
    /// counts, so a pause never reaches back before it.
    private var agentWorkedAt: Date?

    init(autoSessionPauseLimit: TimeInterval) {
        self.autoSessionPauseLimit = autoSessionPauseLimit
    }

    mutating func cancelQualification() {
        qualifyingRunStart = nil
        unassignedSegment = nil
    }

    /// Once observation stops, a later pause need not be the one we made.
    /// Forget its timer as well as any unfinished dwell.
    mutating func suspend() {
        cancelQualification()
        clearRunningState()
    }

    mutating func reset() { suspend() }

    mutating func evaluate(score: FocusScore, at moment: Date,
                           sessionRunning: Bool,
                           sessionWasAutoStarted: Bool,
                           enginePaused: Bool,
                           holdQualifyingRun: Bool = false,
                           agentKeepsRunning: Bool = false) -> AutoDecision {
        guard sessionRunning else {
            // Nothing open right now, so any pause/end bookkeeping left over
            // from a prior auto session is stale — the engine already
            // considers that session over.
            clearRunningState()
            return evaluateForStart(score: score, at: moment, workBegan: score.signals.workBegan,
                                    holdQualifyingRun: holdQualifyingRun)
        }

        // Rule 1: the app may guess about its own guesses, never about a
        // deliberate act. A hand-started session is never paused or ended.
        guard sessionWasAutoStarted else {
            // Clearing the qualifying run matters as much as the rest: a run
            // that began before the user pressed Start would otherwise survive
            // the whole manual session and fire the instant it ends, backdated
            // across work already archived.
            qualifyingRunStart = nil
            clearRunningState()
            return .none
        }

        // The engine can leave a pause by routes this type never sees — a work
        // app activated, an override applied, the Resume button. Believing a
        // pause the engine has already left would end the session at a moment
        // work was still being done.
        if isPaused && !enginePaused {
            isPaused = false
            pauseStartedAt = nil
            workStoppedAt = nil
            // Opening a work app is how most pauses end, with the time away
            // still filling the window. The stretch gets its minimum again,
            // or it would be paused in the second it went on.
            autoStartedAt = moment
        }

        // Never override, re-pause, resume, or time out a pause this detector
        // did not create (manual Pause, Step Away, Watching, Distraction, Idle).
        if enginePaused && !isPaused {
            return .none
        }

        // A session is in progress, so the start-dwell tracker has nothing
        // to do until this one ends.
        qualifyingRunStart = nil

        guard let startedAt = autoStartedAt else {
            // We believe this session is ours but never recorded when it
            // began — state was likely reset mid-session. Anchor here so the
            // minimum-dwell rule still has something to measure from, without
            // emitting a decision this call.
            autoStartedAt = moment
            return .none
        }

        if isPaused {
            return evaluateWhilePaused(score: score, at: moment)
        }
        // A confirmed working turn can outlast the keyboard input window.
        // Do not turn that silence into a manual pause, which stops observation.
        if agentKeepsRunning {
            agentWorkedAt = moment
            return .none
        }
        return evaluateWhileRunning(score: score, at: moment, startedAt: startedAt)
    }

    /// When rules own automation, only a continuous visit to a focused,
    /// unassigned app can qualify. Never inherit time from the previous app,
    /// an idle gap, a disabled rule, or the general 15-minute score.
    mutating func evaluateUnassigned(_ input: ActivityRuleInput, visit: AppUsageSession?,
                                     scorer: FocusScorer, activity: InputActivity,
                                     learner: PurposeLearner, holdQualifyingRun: Bool = false) -> AutoDecision {
        clearRunningState()
        guard input.automationEnabled, input.trackingEnabled, input.presence == .present,
              input.ownership == .none, !input.pendingManualState, input.foregroundIsActive,
              !input.controlsAreForeground, let visit, visit.bundleID == input.foregroundBundleID,
              let id = ActivityRule.normalisedBundleID(visit.bundleID),
              id != ActivityRule.normalisedBundleID(FocusConstants.bundleIdentifier),
              !input.rules.contains(where: { $0.bundleIDs.contains(id) }),
              let coverage = input.recordingCoverage, coverage.end >= input.timestamp,
              visit.start < input.timestamp, visit.end >= input.timestamp.addingTimeInterval(-1),
              activity != .absent else {
            cancelQualification()
            return .none
        }
        if unassignedSegment != visit.id || (qualifyingRunStart.map { $0 < coverage.start } ?? false) {
            qualifyingRunStart = nil
            unassignedSegment = visit.id
        }
        let score = scorer.score(segments: [visit], activity: activity,
                                 window: (visit.start, input.timestamp))
        guard score.signals.dominantPurpose.isFocused else {
            cancelQualification()
            return .none
        }
        startThreshold = learner.startThreshold(for: visit.bundleID)
        return evaluateForStart(score: score, at: input.timestamp, holdQualifyingRun: holdQualifyingRun)
    }

    // MARK: - Not running: watching for a start

    /// `workBegan`: when the work being scored began, where that is known. The
    /// wait and the credit count from there, not from the first reading that
    /// happened to pass.
    private mutating func evaluateForStart(score: FocusScore, at moment: Date, workBegan: Date? = nil,
                                           holdQualifyingRun: Bool = false) -> AutoDecision {
        guard score.value >= startThreshold else {
            if !holdQualifyingRun { qualifyingRunStart = nil }
            return .none
        }

        let runStart = workBegan ?? qualifyingRunStart ?? moment
        qualifyingRunStart = runStart
        // On a short trip to another app: the start waits for the work.
        if workBegan != nil, let left = score.signals.lastWorkEnd,
           moment.timeIntervalSince(left) > FocusConstants.awayDebounce { return .none }

        guard moment.timeIntervalSince(runStart) >= startDwell else {
            return .none
        }

        // The dwell qualified. Credit the session from when the run actually
        // began, not from now — the wait is banked, not thrown away.
        qualifyingRunStart = nil
        autoStartedAt = moment
        return .start(workType: Self.workType(for: score.signals.dominantPurpose),
                      name: Self.sessionName(forApp: score.signals.dominantApp,
                                             purpose: score.signals.dominantPurpose),
                      backdatedTo: runStart, because: score.explanation)
    }

    // MARK: - Running: watching for a pause

    private mutating func evaluateWhileRunning(score: FocusScore, at moment: Date,
                                               startedAt: Date) -> AutoDecision {
        // Time in another app is not this session's work, however much work
        // the window still holds: judged by the score alone, eight minutes of
        // mail between twenty of coding counted every time.
        if let since = tripUnderWay(score: score, at: moment) {
            return pause(from: since, at: moment, because: score.explanation)
        }
        // Rule 4: one trip to Slack must not undo a session that only just
        // started.
        guard moment.timeIntervalSince(startedAt) >= FocusConstants.autoMinRunDwell else {
            return .none
        }
        guard score.value <= FocusConstants.autoStopThreshold else {
            // Includes the whole hysteresis band between the two thresholds —
            // drifting through it must never read as a stop.
            return .none
        }
        // Back at work after a while in something else, which still fills
        // most of the window: the work in front decides, not that.
        if score.signals.workBegan != nil, score.signals.activity != .absent { return .none }
        let stopped = min(moment, max(score.signals.lastWorkEnd ?? moment, agentWorkedAt ?? .distantPast))
        return pause(from: stopped, at: moment, because: score.explanation)
    }

    /// When the trip to another app now under way began, once it has gone on
    /// for longer than a short one. Changes nothing, so a session about to be
    /// saved asks the same question between two evaluations.
    func tripUnderWay(score: FocusScore, at moment: Date) -> Date? {
        guard !isPaused, let startedAt = autoStartedAt, let left = score.signals.leftWorkAt else { return nil }
        let since = max(left, startedAt, agentWorkedAt ?? .distantPast)
        return moment.timeIntervalSince(since) > FocusConstants.autoWorkInterruption ? since : nil
    }

    private mutating func pause(from stopped: Date, at moment: Date, because: String) -> AutoDecision {
        isPaused = true
        pauseStartedAt = moment
        workStoppedAt = stopped
        return .pause(from: stopped, because: because)
    }

    // MARK: - Paused: watching for a resume or a timeout into end

    private mutating func evaluateWhilePaused(score: FocusScore, at moment: Date) -> AutoDecision {
        // A glance is not a return: work has to hold for a moment first.
        let settled = score.signals.workBegan.map {
            moment.timeIntervalSince($0) >= FocusConstants.autoWorkInterruption
        } ?? true
        if score.value >= startThreshold, settled {
            isPaused = false
            pauseStartedAt = nil
            workStoppedAt = nil
            // Its time away from work is measured afresh.
            autoStartedAt = moment
            return .resume(from: score.signals.workBegan ?? moment)
        }

        guard let pausedAt = pauseStartedAt else {
            pauseStartedAt = moment
            return .none
        }

        guard moment.timeIntervalSince(pausedAt) > autoSessionPauseLimit else {
            return .none
        }

        let endedAt = workStoppedAt ?? pausedAt
        clearRunningState()
        return .end(at: endedAt, because: score.explanation)
    }

    private mutating func clearRunningState() {
        isPaused = false
        pauseStartedAt = nil
        workStoppedAt = nil
        agentWorkedAt = nil
        autoStartedAt = nil
    }

    /// What an automatic session is called, from what the user is doing. In a
    /// browser or an AI client the tool says nothing, so the act does:
    /// "Browsing". Elsewhere the purpose names it; a purpose with nothing to
    /// say leaves the name empty and the UI shows its usual placeholder.
    static func sessionName(forApp bundleID: String?, purpose: AppPurpose) -> String {
        if PurposeMap.isAmbiguous(bundleID) { return "Browsing" }
        switch purpose {
        case .coding: return "Coding"
        case .writingAI: return "Writing & AI"
        case .design: return "Design"
        case .research: return "Reading"
        case .communication: return "Catching up"
        case .media, .utility: return ""
        default: return purpose.isFocused ? purpose.displayName : ""
        }
    }

    /// Maps the dominant observed purpose to a startable category. When the
    /// person has a matching category in their catalogue (for example a custom
    /// "Coding" focus category), automatic sessions start there directly instead
    /// of always collapsing into Deep work. Focused work without a narrower
    /// category starts as Deep work; unfocused work starts as Unsorted unless a
    /// matching non-focus category exists, so unfocused apps never fill focus.
    static func workType(for purpose: AppPurpose) -> WorkType {
        if purpose.isFocused {
            return purpose.matchingWorkType(in: WorkType.goalable) ?? .deepWork
        }
        return purpose.matchingWorkType(in: WorkType.startable.filter { !$0.countsAsFocus }) ?? .unsorted
    }
}
