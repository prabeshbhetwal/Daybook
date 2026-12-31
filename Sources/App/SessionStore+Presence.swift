import SwiftUI
import AppKit
import Combine

extension SessionStore {
    var hasScheduledTicker: Bool { ticker != nil }

    /// A wake or a lock has passed and no one has shown they are at the Mac
    /// yet. Read-only, for the coordinator: a reminder waits for the person.
    var isAwaitingPresence: Bool { presenceGate.isAwaitingConfirmation }

    /// Apps currently holding a screen-awake watching assertion from the latest
    /// cached powerd sample, without triggering extra polls.
    var currentWatchedApps: Set<String> {
        guard let cache = watchingCache, now().timeIntervalSince(cache.at) < 15 else { return [] }
        return cache.value.watchedApps
    }

    /// True when a connected AI coding tool or explicit agent hook reports
    /// active work on an awake, unlocked screen.
    var isAgentActivelyWorking: Bool {
        guard engine.store.agentQuietPolicy != .ignore,
              !screenLocked, !machineSleeping, readDisplayAwake(), !presenceGate.isAwaitingConfirmation else { return false }
        let moment = now()
        if agentActivity?.hasFreshT3Work(at: moment) == true { return true }
        // A cached working label can survive a disconnected agent.
        return [lastAgentPing, agentActivity?.engine.latestWorkingObservation].contains { ping in
            guard let ping else { return false }
            return (0..<AgentPresence.window).contains(moment.timeIntervalSince(ping))
        }
    }

    /// A session an agent's work can still keep going or bring back.
    var agentKeepsSession: Bool {
        switch engine.state {
        case .running, .paused(reason: .watching), .awaitingUserDecision: return true
        default: return false
        }
    }

    /// Records a system screen lock or sleep, backdating the absence to the
    /// user's last confirmed input when macOS auto-slept or auto-locked after
    /// they had already walked away (and nothing watched was active). Manual
    /// locks (`Cmd+Ctrl+Q`, Apple → Sleep) move input counters and stamp `now()`.
    ///
    /// `lastSeen` is when, for a sleep found only afterwards: the idle timer
    /// has been reset since, so just the counted input says how long before
    /// it they had gone.
    func beginSystemAway(trigger: AwayTrigger, lastSeen: Date? = nil) {
        clockWatch.forget()
        if trigger == .systemSleep {
            machineSleeping = true
            handleAgentActivitySleepWake()
            lastAgentPing = nil
        }
        let moment = lastSeen ?? now()
        if trigger == .screenLock { endBeatRecording(at: moment) }
        let currentInputCount = idle.inputCount()
        let startedAt: Date?
        if engine.isHandedOff {
            startedAt = lastSeen
        } else if let rawStart = presenceGate.quietStartBeforeSystemAway(
            rawIdleSeconds: lastSeen == nil ? idle.idleSeconds() : 0,
            inputCount: currentInputCount,
            at: moment) {
            let rawQuiet = moment.timeIntervalSince(rawStart)
            startedAt = quietSampler.effectiveQuietStart(rawQuiet: rawQuiet, at: moment)
        } else {
            startedAt = lastSeen
        }
        presenceGate.noteSystemAwayBegan(inputCount: currentInputCount, at: moment)
        engine.transition(on: .awayBegan(trigger: trigger, startedAt: startedAt))
        notePomodoroSystemAwayBegan(trigger: trigger, at: startedAt ?? moment)
        if trigger == .systemSleep { updateTicker() }
    }

    /// Wakes are machine events. Keep sampling on the existing ticker, but do
    /// not let the HID reset count as a return.
    func noteMachineWake() {
        clockWatch.forget()
        if !machineSleeping { handleAgentActivitySleepWake() }
        machineSleeping = false
        powerCoverageLapsed = true
        presenceGate.noteMachineWake(inputCount: idle.inputCount())
        deferredAutomationPending = true
        updateTicker()
    }

    /// Display-only wakes reset HID idle just like machine wakes, so presence
    /// and deferred automation still wait for a person — without claiming the
    /// Mac slept (power readings kept running, and live AI agents were not
    /// suspended).
    func noteDisplayWake() {
        clockWatch.forget()
        presenceGate.noteMachineWake(inputCount: idle.inputCount())
        deferredAutomationPending = true
        updateTicker()
    }

    /// Whether `bundleID` names an external user application eligible to be
    /// queued as the pending wake/resume candidate (matching
    /// `AppUsageTracker.prepareToResume` and `noteBeatActivation`, which ignore
    /// Daybook itself and macOS system processes).
    private static func isEligibleResumeCandidate(_ bundleID: String?) -> Bool {
        guard let bundleID, bundleID != FocusConstants.bundleIdentifier else { return false }
        return !AppUsageArchive.systemProcesses.contains(bundleID)
    }

    /// Captures the current frontmost app without delivering an activation. A
    /// later unlock may reveal a newer app than an earlier workspace notice, so
    /// both pending candidates are updated together before confirmation.
    func prepareTrackingResume(bundleID: String?, name: String) {
        withRefreshTransaction {
            tracker?.prepareToResume(bundleID: bundleID, name: name)
            if (presenceGate.isAwaitingConfirmation || screenLocked || !readDisplayAwake()),
               Self.isEligibleResumeCandidate(bundleID) {
                pendingWakeActivation = (bundleID, name)
            }
        }
    }

    /// Arms presence confirmation after cold launch restores an unattended
    /// pause (Step Away or idle pause) so machine-generated app activations
    /// with zero human input cannot bypass the unattended guard.
    ///
    /// - During Step Away (`.paused(.away)`): suspends tracking and keeps
    ///   `pendingWakeActivation` nil so launch-time frontmost state is never
    ///   replayed on minor pointer movement to exit Step Away silently.
    /// - During an idle pause (`.paused(.idle)`): prepares both the tracker and
    ///   `pendingWakeActivation` with `frontmost` so genuine human input in an
    ///   already-frontmost app keeps engine, tracker and beats aligned.
    func prepareRestoredUnattendedPause(frontmost: (bundleID: String?, name: String)? = nil) {
        withRefreshTransaction {
            presenceGate.noteRestoredUnattendedPause(inputCount: idle.inputCount(), at: now())
            if isAway {
                tracker?.suspend()
                pendingWakeActivation = nil
            } else if engine.state == .paused(reason: .idle), let frontmost {
                prepareTrackingResume(bundleID: frontmost.bundleID, name: frontmost.name)
            } else {
                pendingWakeActivation = nil
            }
            updateTicker()
        }
    }

    /// Unlock and explicit returns are direct proof of presence. A waiting app
    /// candidate begins at this instant; an already-active tracker is unchanged.
    @discardableResult
    func confirmPresence(at moment: Date) -> Bool {
        var releasesAutomation = false
        withRefreshTransaction {
            presenceGate.confirm(at: moment)
            // A break or Step Away records nothing, whoever is at the keys.
            if !isOnBreak && !isAway { tracker?.confirmPresence(at: moment) }
            if let pendingWakeActivation {
                engine.transition(on: .appActivated(bundleID: pendingWakeActivation.bundleID,
                                                    name: pendingWakeActivation.name))
                _ = applyLongAwayResult()
                // The engine drops it during a break or neutral Step Away.
                if !isOnBreak && !isAway {
                    // If the waiting activation just ended declared Step Away,
                    // confirm the waiting tracker before switching apps so it
                    // actually starts recording instead of staying queued.
                    tracker?.confirmPresence(at: moment)
                    // A tracker still recording the app from before the pause
                    // moves to the one that came to the front; the same app is
                    // a no-op, as after a wake.
                    tracker?.appActivated(bundleID: pendingWakeActivation.bundleID,
                                          name: pendingWakeActivation.name)
                    noteBeatActivation(bundleID: pendingWakeActivation.bundleID, at: now())
                }
                self.pendingWakeActivation = nil
            }
            if deferredAutomationPending {
                deferredAutomationPending = false
                releasesAutomation = true
            }
            notePomodoroSystemPresenceConfirmed(at: moment)
        }
        if releasesAutomation { onDeferredAutomationReady?() }
        return releasesAutomation
    }

    /// Workspace activation is not proof of presence after wake. The tracker and
    /// coordinator candidates still follow the latest app, while engine state
    /// and automation remain untouched until the gate is confirmed.
    @discardableResult
    func handleApplicationActivation(bundleID: String?, name: String) -> Bool {
        var delivered = false
        withRefreshTransaction {
            // The app being left was in front until now.
            keepHoldForWorkAppInFront()
            // A pause with nobody here ends with a person, and an app coming to
            // the front by itself is not one: it waits, like an activation
            // after a wake, for the first counted input. When the ticker is
            // stopped (e.g. Step Away), consult live idle counters so a stale
            // `latestQuiet == 0` cannot defeat the check.
            let unattended = engine.isPausedWithNobodyHere && (
                presenceGate.isQuietWithoutInput
                || (ticker == nil && presenceGate.isQuietWithoutInput(
                    rawIdleSeconds: idle.idleSeconds(),
                    inputCount: idle.inputCount(),
                    at: now()))
            )
            let screenUnavailable = screenLocked || !readDisplayAwake()
            if presenceGate.isAwaitingConfirmation || screenUnavailable || unattended {
                tracker?.prepareToResume(bundleID: bundleID, name: name)
                if Self.isEligibleResumeCandidate(bundleID) {
                    pendingWakeActivation = (bundleID, name)
                }
                // Only a sample can deliver it, so the ticker runs while it waits,
                // with app-use recording off and in a manual pause too.
                updateTicker()
            } else {
                // Delivered now, so it replaces any that was waiting: the
                // first input must not replay an older app over this one.
                let wasAway = isAway
                let wasPausedByApp = engine.automaticPause != nil
                pendingWakeActivation = nil
                engine.transition(on: .appActivated(bundleID: bundleID, name: name))
                if wasPausedByApp, engine.state == .running { onAnnounce?("Session resumed.") }
                _ = applyLongAwayResult()
                // Deliver to tracker/beats AFTER engine.transition so activating
                // a neutral/break app during Step Away (keeping `isAway == true`)
                // never resumes background recording while Step Away is active.
                if isOnBreak || isAway {
                    tracker?.prepareToResume(bundleID: bundleID, name: name)
                } else {
                    let moment = now()
                    tracker?.appActivated(bundleID: bundleID, name: name)
                    // If a work-app activation just ended Step Away while the
                    // tracker was waiting after an earlier neutral activation,
                    // confirm the updated candidate so recording resumes now.
                    if wasAway { tracker?.confirmPresence(at: moment) }
                    noteBeatActivation(bundleID: bundleID, at: moment)
                }
                delivered = true
            }
        }
        return delivered
    }

    /// How often the open usage stretch is written to disk, bounding what an
    /// unclean exit can lose.
    private static let flushEverySeconds = 60

    /// How often continuous use is re-checked against the break thresholds,
    /// and a break whose end could not be saved is tried again.
    static let breakCheckSeconds = 5

    /// How often heuristic auto-session evaluation runs on the existing 1 Hz
    /// ticker so staying in a single app still satisfies the start dwell.
    static let automationHeartbeatSeconds = 30

    /// Presence is categorical for the engine: once the gate confirms input,
    /// its age must not be reinterpreted as continued quiet. The tracker still
    /// receives the honest `since` date separately.
    func applyPresenceObservation(_ observation: PresenceObservation) -> TimeInterval {
        switch observation {
        case .active(let since):
            confirmPresence(at: since)
            return 0
        case .quiet(let seconds): return seconds
        }
    }

    /// One sample a second: seconds since the last input, told apart into
    /// idle and watched. Quiet in front of a film, a call or a presentation is
    /// presence, and the engine must not read it as an absence. Watching is
    /// read from powerd at most every five seconds and only once a minute of
    /// quiet has built up — nothing depends on it before then.
    private func observeIdle() {
        guard !machineSleeping else { return }
        // Counters first: input landing between the two reads then shows as a
        // low idle time now and a counted input on the next sample, never as
        // counted input beside a stale idle time.
        let inputCount = idle.inputCount()
        let raw = idle.idleSeconds()
        let now = now()
        let displayAwake = readDisplayAwake()
        let observation = presenceGate.observe(rawIdleSeconds: raw,
                                               at: now,
                                               displayAwake: displayAwake,
                                               screenLocked: screenLocked,
                                               inputCount: inputCount)
        let quiet = applyPresenceObservation(observation)
        let screenInUse = displayAwake && !screenLocked && !presenceGate.isAwaitingConfirmation
        let policy = engine.store.agentQuietPolicy
        let canHoldSession = !engine.isHandedOff && screenInUse && policy != .ignore
            && quiet < engine.store.longAwayCap
        // Background agents keep running whenever the Mac is awake, even behind
        // a screen lock or dark display. Keep observing and recording them for
        // Agent Activity, while holding a focus session still requires an
        // awake, unlocked screen.
        let t3Observed = agentActivity?.t3WorkingSince(at: now, observe: true)
        // Legacy notifyutil pings have no separate session tracker: inside an
        // unlocked running session they feed the session's Agent lane; outside
        // one or behind a lock/dark display they go to Agent History.
        let recordOutsidePing = !engine.isHandedOff
            && (engine.state != .running || screenLocked || !displayAwake)
        agentActivity?.noteWorkOutsideSession(ping: lastAgentPing, t3Working: t3Observed != nil,
                                              recording: recordOutsidePing, at: now)
        let t3Since = (canHoldSession && agentKeepsSession) ? t3Observed : nil
        observeStandalonePomodoroIdle(quiet: quiet, now: now)
        let lastInput: Date
        switch observation {
        case .active(let since): lastInput = since
        case .quiet(let seconds): lastInput = now.addingTimeInterval(-seconds)
        }
        let wasHandedOff = engine.isHandedOff
        // Lock-screen typing is not a return. The unattended limit still runs.
        engine.observeHandOff(lastInput: screenLocked ? nil : lastInput)
        if screenLocked, engine.isHandedOff {
            // Declared agent time may continue; nothing is collected while locked.
            noteBeatReading(.quiet, watched: nil)
            return
        }
        if wasHandedOff, engine.state == .paused(reason: .idle) {
            // Drop any stale agent anchor so the idle pause stays paused until
            // real input arrives, and return early so raw pre-hand-off quiet
            // does not immediately trip longAwayCap on the hand-off expiry tick.
            quietSampler.noteInput()
            noteBeatReading(.quiet, watched: nil)
            return
        }
        // Provider lifecycle hooks prove a step at receipt time. A working
        // label can outlive a lost connection, so only T3's fresh runtime
        // observation advances the clock without a new event.
        let explicitPing = [lastAgentPing, agentActivity?.engine.latestWorkingObservation].compactMap { $0 }.max()
        let passiveSignal = [workTraffic.lastBusy, workLoad.lastBusy].compactMap { $0 }.max()
        let lastAgentSignal = [explicitPing, passiveSignal].compactMap { $0 }.max()
        noteAgentSignal(lastAgentSignal, lastInput: now.addingTimeInterval(-quiet))
        sampleWorkTraffic(now: now, quiet: quiet, screenInUse: screenInUse)
        if quiet < 60 {
            // Recent input: nothing to tell apart, and any watching is over.
            noteAgentAlongside(now: now, lastInput: now.addingTimeInterval(-quiet))
            watchingCache = nil
            quietSampler.noteInput()
            tracker?.observeIdle(seconds: quiet)
            engine.transition(on: .idleObserved(seconds: quiet))
            if case .active(let since) = observation {
                // Re-sync attached Pomodoro after `.idleObserved(0)` finishes
                // resolving an open `awayInterval` or `.paused(.idle)` that was
                // still open when `confirmPresence` ran earlier in this tick.
                notePomodoroSystemPresenceConfirmed(at: since)
            }
            noteBeatReading(quiet < 5 ? .input : .quiet, watched: nil)
            return
        }
        noteInsideAgentApp(at: now)
        let holders: WatchDetector.Reading
        if !screenInUse {
            holders = WatchDetector.Reading()
        } else if let cache = watchingCache, now.timeIntervalSince(cache.at) < 5 {
            holders = cache.value
        } else {
            holders = readWatching()
            watchingCache = (now, holders)
        }
        // An agent at work is watched too, but only on a screen someone could
        // be looking at: never locked, asleep, or woken without a person.
        // Passive network/CPU heuristics (`WorkTraffic`) are capped separately
        // at `AgentPresence.passiveCap` (15m) so background IDE/browser work
        // never silently holds a session running for an hour while the person
        // left the Mac; explicit hooks keep the user's configured limit.
        // A live turn is ongoing evidence even when no step emitted a recent
        // ping. It still obeys the user's quiet policy and long-away limit.
        let explicitSeen = t3Since.map { _ in now } ?? (screenInUse
            ? AgentPresence.lastSeen(now: now, quiet: quiet, lastActivity: explicitPing,
                                     policy: policy, cap: engine.store.longAwayCap)
            : nil)
        let configuredUnattended = FocusConstants.isNever(engine.store.agentUnattendedLimit)
            ? AgentPresence.passiveCap
            : min(engine.store.agentUnattendedLimit, AgentPresence.passiveCap)
        let passiveLimit = min(engine.store.longAwayCap, configuredUnattended)
        let passiveSeen = screenInUse
            ? AgentPresence.lastSeen(now: now, quiet: quiet, lastActivity: passiveSignal,
                                     policy: engine.store.agentQuietPolicy, cap: passiveLimit)
            : nil
        let agentSeen: Date?
        let agentIsExplicit: Bool
        if let explicitSeen {
            agentSeen = passiveSeen.map { max(explicitSeen, $0) } ?? explicitSeen
            agentIsExplicit = true
        } else {
            agentSeen = passiveSeen
            agentIsExplicit = false
        }
        let pastCap = quiet >= engine.store.longAwayCap
        let pastPassiveCap = quiet >= passiveLimit
        // Past the cap (or passive-heuristic cap with no explicit hook), nobody
        // was here since the last input: backdate any agent-anchored idle pause.
        if (pastCap && quietSampler.idleAnchoredToAgent)
            || (pastPassiveCap && quietSampler.idleAnchoredToPassiveTraffic) {
            let floor = quietSampler.backdateFloor(lastInput: now.addingTimeInterval(-quiet))
            engine.backdateAgentIdlePause(
                toLastInput: floor,
                convertPassiveWatching: pastPassiveCap && quietSampler.idleAnchoredToPassiveTraffic)
        }
        let reading = quietSampler.read(now: now, quiet: quiet, film: screenInUse && holders.watching,
                                        agentSeen: agentSeen, agentIsExplicit: agentIsExplicit,
                                        idlePaused: engine.state == .paused(reason: .idle),
                                        pastCap: pastCap, pastPassiveCap: pastPassiveCap,
                                        cap: engine.store.longAwayCap, passiveLimit: passiveLimit)
        tracker?.observeIdle(seconds: reading.trackerSeconds)
        engine.transition(on: reading.event)
        if case .watchingObserved(_, true) = reading.event, let agentSeen {
            noteAgentAtWork(signal: agentSeen, lastInput: now.addingTimeInterval(-quiet),
                            liveSince: t3Since, app: t3Since == nil ? nil : AgentPresence.t3CodeBundleID,
                            exact: agentIsExplicit)
        }
        if case .watchingObserved(_, let byAgent) = reading.event {
            noteBeatReading(byAgent ? .agent : .watched, watched: holders.watchedApps)
        } else {
            noteBeatReading(.quiet, watched: holders.watchedApps)
        }
    }

    /// One network reading every `WorkTraffic.interval` of quiet, so a coding
    /// or AI app at work is known by the time quiet would pause anything.
    /// Only where an agent can still change something — a running session, a
    /// watched pause, the away question — and on a screen in use: an idle
    /// pause or a locked night would otherwise read every 20 seconds for hours,
    /// for nothing. Typing stops the readings; the next quiet starts afresh.
    private func sampleWorkTraffic(now: Date, quiet: TimeInterval, screenInUse: Bool) {
        #if MAS_BUILD
        return
        #else
        switch engine.state {
        case .running, .paused(reason: .watching), .awaitingUserDecision: break
        default: return
        }
        guard quiet >= WorkTraffic.interval, quiet < engine.store.longAwayCap, screenInUse, !trafficReadPending,
              engine.store.noticesAppsAtWork, engine.store.agentQuietPolicy != .ignore,
              lastTrafficRead.map({ now.timeIntervalSince($0) >= WorkTraffic.interval }) ?? true
        else { return }
        trafficReadPending = true
        lastTrafficRead = now
        readWorkTraffic { [weak self] reading in
            guard let self else { return }
            self.trafficReadPending = false
            guard let reading else { return }
            let used = self.appsUsedInSession(), watched = self.readWatching().watchedApps
            let overrides = self.engine.store.purposeOverrides
            let own = Bundle.main.bundleIdentifier
            let tracksT3 = self.agentActivity?.isAdapterEnabled(AgentAdapterRegistry.t3CodeID) == true
            func counting(sending: Bool) -> (Int32) -> String? {
                { pid in
                    guard let app = reading.apps[pid], !tracksT3 || app != AgentPresence.t3CodeBundleID else {
                        return nil
                    }
                    return WorkTraffic.counts(app, used: used, watched: watched, own: own,
                                              sending: sending, overrides: overrides) ? app : nil
                }
            }
            let at = self.now()
            if let sent = reading.sent { self.workTraffic.observe(totals: sent, app: counting(sending: true), at: at) }
            self.workLoad.observe(totals: reading.cpu, app: counting(sending: false), at: at)
        }
        #endif
    }

    /// The apps worked in since the running session began.
    private func appsUsedInSession() -> Set<String> {
        let start = engine.sessionStartDate, today = now()
        var usage = effectiveUsageSnapshot?.sessions(touching: today) ?? []
        if !Calendar.current.isDate(start, inSameDayAs: today) {
            usage += effectiveUsageSnapshot?.sessions(touching: start) ?? []
        }
        return WorkTraffic.appsUsed(usage, since: start, frontmost: engine.currentAppBundleID)
    }

    /// The app's one repeating timer: it observes presence, drives engine
    /// transitions, persists checkpoints, updates live figures and evaluates
    /// breaks. It is operational state machinery, not a cosmetic title timer.
    func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.runTick() }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// One second of the ticker's work. The timer calls it; a check calls it
    /// with its clock moved on, so what runs here is what runs in the app.
    func runTick() {
        tick += 1
        checkClocks()
        tickAgentActivity()
        if screenLocked, idle.idleSeconds() < 5 { onInputWhileLocked?() }
        observeIdle()
        recordBeatTick(at: now())
        // A break under way is timed, ended and announced from here, after the
        // idle reading above has told the presence gate what it needs to know.
        tickBreak()
        tickPomodoro()
        // Nothing else writes the open stretch to disk on a schedule, so a
        // crash, a Force Quit or a `kill` took everything since the last app
        // switch with it — `applicationWillTerminate` does not run for any
        // of those. Bounded to a minute now, instead of unbounded.
        if tick % SessionStore.flushEverySeconds == 0 {
            if tracker?.openSeconds(
                exceeds: TimeInterval(SessionStore.flushEverySeconds)) == true {
                tracker?.flush()
            }
            // The engine's snapshot has the same problem: `savedAt` is the
            // last app switch, and a relaunch reads everything since it as
            // an absence. A heartbeat bounds that to a minute too.
            if engine.state != .idle { engine.persist() }
            heartbeatPomodoro()
            writeActivitySnapshots()
        }
        // Breaks are timed from continuous use, which nothing else observes
        // on a schedule: staying inside one app posts no notification, so a
        // check driven only by refreshes never fired for exactly the person
        // this feature exists for. Every few seconds is enough for a
        // countdown shown in minutes, and keeps the archive walk off 1 Hz.
        if tick % SessionStore.breakCheckSeconds == 0 { refreshBreak() }
        if tick % SessionStore.automationHeartbeatSeconds == 0 {
            keepHoldForWorkAppInFront()
            if engine.store.usesFocusDetector,
               tracker?.currentBundleID != nil || engine.automaticPause != nil {
                onAutomationHeartbeat?()
            } else {
                onRewardHeartbeat?()
            }
        }
        updateTimeDrivenFigures()
    }

    func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Finds what no notice told of since the last tick. A changed clock moves
    /// what is running along with it, so nothing is gained or lost; a sleep is
    /// the absence its notice would have begun, from the last tick before it.
    private func checkClocks() {
        guard let readClocks, let jump = clockWatch.read(readClocks()) else { return }
        withRefreshTransaction {
            if jump.moved != 0 {
                agentActivity?.resetT3Presence()
                let last = jump.lastSeen.addingTimeInterval(-jump.moved)
                let began = engine.state == .idle ? last : engine.sessionStartDate
                engine.clockMoved(by: jump.moved)
                presenceGate.clockMoved(by: jump.moved)
                quietSampler.clockMoved(by: jump.moved)
                pomodoroEngine.clockMoved(by: jump.moved)
                tracker?.clockMoved(after: last)
                usage?.clockMoved(by: jump.moved, during: began < last ? DateInterval(start: began, end: last) : nil)
                watchingCache = nil
                lastTrafficRead = nil
                calendarAccess?.invalidateAndRefreshIfEnabled()
            }
            if jump.slept {
                beginSystemAway(trigger: .systemSleep, lastSeen: jump.lastSeen)
                tracker?.suspend(at: jump.lastSeen)
                noteMachineWake()
                calendarAccess?.invalidateAndRefreshIfEnabled()
                if let front = frontmostApplication() {
                    prepareTrackingResume(bundleID: front.bundleID, name: front.name)
                }
            }
        }
    }
}
