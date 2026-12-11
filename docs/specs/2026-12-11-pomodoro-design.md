# Daybook Pomodoro Timer — Design Specification

Date: 2026-12-11
Status: Ready for approval (builder-checked)
Owner: Daybook

---

## 1. Intent & Why

People using Daybook already rely on honest, open-ended focus sessions (started manually, by automatic/AI sessions, or by Activity Rules) that count up in the menu bar and account cleanly across pauses, absences, and breaks.

Sometimes, though, you want a structured **Pomodoro countdown** running on top of your work — seeing time count *backwards* in the menu bar to pace a focused sprint and step into a break — without giving up Daybook's existing sessions, automatic tracking, or honest history.

This feature layers a full, seamless Pomodoro timer directly on top of Daybook's existing sessions. Everything Daybook does today continues working unchanged; Pomodoro is an optional pacing layer you can turn on over any running session (or start from idle), with complete control over how it appears in the menu bar, how it couples to sessions and breaks, and factual recording in Story and History.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Zero disruption to existing sessions:** Normal user-started, AI/auto-started, and Activity-Rule-started sessions continue working identically when Pomodoro is not active, and keep recording honest work underneath when Pomodoro *is* active.
- **Flexible menu bar presentation:** Support all four menu bar display layouts while Pomodoro is running:
  1. **Pomodoro only** (replaces the count-up session timer in the menu bar — *default*)
  2. **Pomodoro left · Session right**
  3. **Session left · Pomodoro right**
  4. **Session only** (Pomodoro runs quietly without showing in the menu bar)
  Plus configurable countdown precision (`24:35` live vs `25m → 45s` calm minutes), icon style (daily-goal ring + timer mark vs depleting Pomodoro progress ring), and overtime display (`Over` / `+1m` vs hold at `00:00` / `Done`).
- **Configurable lifecycle & transitions:** Give users clear Settings controls for idle-start behaviour, session-stop coupling, pause-with-session vs independent wall clock, away-return handling, Agent Hand-Off handling, auto-start breaks, auto-start next round, overtime display, sound alerts, and interaction with Daybook's existing Break Reminders.
- **Presets & cycle modes:** Built-in presets (`Classic 25/5 · 15m after 4`, `Extended 50/10 · 20m after 4`, `Short sprint 15/3 · 10m after 4`) + `Custom`, and both **repeating cycles** and **one-off single blocks**, accessible in Settings and via a quick dropdown on the Start Pomodoro control.
- **Clear, unmistakable controls:** Dedicated Pomodoro controls in the menu bar popover, main window chrome, Session menu/keyboard shortcut, Settings → Pomodoro (under Focus), and Ask Daybook — visually distinct from session Pause/Stop so you never stop the wrong timer.
- **Honest accounting & factual history:** Pomodoro breaks run through Daybook's real `ActiveBreak` system and record at their actual length with factual labels (`Pomodoro break` / `Long Pomodoro break`). Completed and early-stopped Pomodoro rounds persist indefinitely in `pomodoro-log.json` and surface cleanly in Today's Story rail (only on days with Pomodoro activity), session details, and History.

### Non-Goals
- Replacing or removing Daybook's passive usage-based Break Rhythms (`Settings → Breaks`, including its passive `Pomodoro · 25/5` reminder preset).
- Ambient soundscapes, ticking audio, or third-party integrations (Spotify, Focus Filters, external calendars).
- Cloud sync outside Daybook's existing local folder & iCloud `DataBackup`.
- Modifying how `SessionEngine` measures focus time, pauses, away decisions, hand-off, or splits.

### Anti-Goals (A Failure Even If It Works)
- **No guilt, blame, or gamification:** Never show failure scores, red/green compliance grades, streaks of "unbroken Pomodoros", or blaming copy ("you quit 3 rounds early"). Report factual counts calmly in Australian English.
- **No accidental session loss:** Stopping or ending Pomodoro must *never* stop or discard the underlying focus session.
- **No faked durations:** Recorded focus sessions, recorded breaks, and `PomodoroLog` work times always reflect real active elapsed time, never planned lengths or unattended closed-app/away time.
- **No 1 Hz SwiftUI invalidation regressions:** High-frequency ticking stays inside `SessionClockModel` and `MenuBarLabelModel`, never triggering 1 Hz redraws on History, Awards, Settings, or ended Story cards.
- **No zero-state clutter:** On days or periods with no Pomodoro activity, the Pomodoro Story tile and History Pomodoro summary stay hidden.
- **No surprise double-nudges:** By default, active Pomodoro silences the passive main break rhythm so two competing break prompts never collide.

---

## 3. Architectural Constraints

- **Platform & build:** Swift 5 (`-swift-version 5`), macOS 14.0+, AppKit + SwiftUI, compiled as one module via `build.sh` with `-warnings-as-errors`.
- **Layering:** Strict one-way dependency `Core → App → Design/Surfaces`. `build.sh` typechecks `Sources/Core` standalone; Core files must stay UI-free and inject their clock (`now: () -> Date`) and calendar.
- **Encapsulation:** `build.sh` enforces `keep_internals` on `Sources/Core/SessionEngine*` and `Sources/App/SessionStore*`. Any read-only accessor needed from `SessionEngine` (such as `currentPauseStart` / `currentAwayStart`) must be added as a clean method/property on `SessionEngine`, and any new internal member on `SessionStore` must follow `keep_internals`.
- **Single ticker:** The one 1 Hz timer lives in `SessionStore`; views add no timers of their own.
- **Zoom & layout:** Every length in `App`, `Design`, and `Surfaces` must use a design token or `N.zoomed`, except deliberately fixed lengths (menu bar items, hairlines) marked `// zoom: fixed`.
- **Accessibility & localisation:** VoiceOver, Full Keyboard Access, Light/Dark appearance, Reduce Motion, `rendersStill` snapshot safety, and Australian English copy (`PRODUCT.md`).
- **Testing & live-data safety:** All self-checks use `TestClock`, `SelfTest.scratchDirectory()`, and `MemoryDefaults.suite(named:)` (never `UserDefaults(suiteName:)`). New suites append to the end of `registeredTests` in `Sources/Verification/SelfTest/SelfTest+Registry.swift`. Live user data under `~/Library/Application Support/Daybook/` (including the new `pomodoro-log.json`) is guarded by `.claude/hooks/guard-live-data.py`.

---

## 4. Approaches Considered & Chosen

### Approach A — Dedicated Core `PomodoroEngine` + `PomodoroLog` coordinated by `SessionStore` *(Chosen)*
Build a pure, headless Core state machine (`PomodoroEngine`, `ActivePomodoro`, `PomodoroPreferences`, `PomodoroLog`) alongside `SessionEngine`. `SessionEngine` stays focused on honest session/pause/away/break accounting (adding only tiny read-only accessors where needed). `SessionStore+Pomodoro.swift` coordinates the two engines on the existing 1 Hz ticker, publishes 1 Hz countdown figures through `SessionClockModel`, and routes Pomodoro breaks through Daybook's real `startBreak(length:label:)`.

- **Why chosen:** Zero regression risk to `SessionEngine`'s 2,000+ self-checks; naturally supports standalone mode and independent wall-clock mode without fighting a session-stretch state machine; compiles and tests headlessly in Core; clean separation of persistence (`pomodoro-log.json`).
- **Trade-off managed by design:** Coordination across crash/relaunch, system away, away decisions, session switches, and break-end handoffs lives explicitly in `SessionStore+Pomodoro.swift` and is covered by dedicated headless self-checks.

### Approach B — Embed `ActivePomodoro` inside `SessionEngine` and `EngineSnapshot`
Store and mutate Pomodoro directly inside `SessionEngine` alongside `ActiveBreak`.

- **Why rejected:** While it offers a single atomic snapshot write, it couples standalone and wall-clock Pomodoro timers into a 14-file state machine built around session stretches, away decisions, hand-offs, and strict `keep_internals` guards — significantly raising complexity and regression risk.

### Approach C — Extend `BreakReminder` / `BreakClock` into an explicit countdown timer
Adapt the existing usage-based break reminder evaluator to power Pomodoro.

- **Why rejected:** `BreakReminder` evaluates foreground app usage every 5 seconds with 3-minute idle resets and is intentionally decoupled from sessions. Stretching it into an explicit 1 Hz start/pause/standalone/overtime/cycle timer conflicts with its architecture and risks breaking passive break reminders.

---

## 5. Core Domain Model & State Machine (`Sources/Core/`)

### 5.1 Configuration & Presets

```swift
enum PomodoroPreset: String, Codable, CaseIterable {
    case classic   // 25 min work, 5 min short break, 15 min long break every 4 rounds
    case extended  // 50 min work, 10 min short break, 20 min long break every 4 rounds
    case sprint    // 15 min work, 3 min short break, 10 min long break every 4 rounds
    case custom
}

struct PomodoroCustomConfig: Codable, Equatable {
    var workMinutes: Int = 25          // clamped 5...180 (stepper 5...120 step 5)
    var shortBreakMinutes: Int = 5     // clamped 1...30 (step 1)
    var longBreakEvery: Int? = 4       // nil (Off) or clamped 2...8
    var longBreakMinutes: Int = 15     // clamped max(shortBreakMinutes, 5)...60 (step 5)
    func clamped() -> PomodoroCustomConfig
}

enum PomodoroCycleMode: String, Codable, CaseIterable {
    case repeating    // cycles work -> short/long break -> next round
    case singleBlock  // one timed work block; finishes after work block (or its optional break) without starting Round 2
}

struct PomodoroConfig: Codable, Equatable {
    let preset: PomodoroPreset
    let workLength: TimeInterval
    let shortBreakLength: TimeInterval
    let longBreakEvery: Int?
    let longBreakLength: TimeInterval?
    let cycleMode: PomodoroCycleMode
}
```

### 5.2 Active Pomodoro State

```swift
enum PomodoroPhase: Codable, Equatable {
    case working               // counting down targetDuration
    case workOvertime          // targetDuration reached, waiting for break/skip/end (when autoStartBreak == false)
    case onBreak(isLong: Bool) // break running via SessionEngine's ActiveBreak
    case awaitingNextRound     // break finished in repeating mode with autoStartNextRound == false
}

enum PomodoroPauseReason: String, Codable, Equatable {
    case manual          // user explicitly clicked Pause on Pomodoro (or upgraded by requireManualResume)
    case sessionPaused   // auto-paused due to session manual pause, Step Away, idle, distractionApp, watching, away question, or Agent Hand-Off
    case systemAbsent    // paused due to screen lock, display/machine sleep, closed-app gap, or standalone HID idle
}

/// A recorded paused interval during the current work round (including overtime).
/// Keeping exact spans allows `.mergeTime` ("I was working") to retroactively credit
/// an away interval cleanly without corrupting earlier pauses.
struct PomodoroPauseSpan: Codable, Equatable {
    let start: Date
    let end: Date
    let reason: PomodoroPauseReason
    /// Matches an away interval when triggered by lock/sleep/idle absence so
    /// `.mergeTime` can un-pause only the credited absence span.
    var awayRange: DateInterval?
}

struct ActivePomodoro: Codable, Equatable {
    let id: UUID
    let config: PomodoroConfig
    /// 1-based round within the current long-break cycle (1...longBreakEvery, wraps to 1 after a long break).
    var round: Int
    /// Total work rounds completed in this Pomodoro run.
    var completedRounds: Int
    var phase: PomodoroPhase
    var phaseStartedAt: Date
    /// Current work block target length (may increase via "+5 min").
    var targetDuration: TimeInterval
    /// Closed paused spans during the current round (covers `.working` and `.workOvertime`).
    var pausedSpans: [PomodoroPauseSpan]
    /// Non-nil while the current work/overtime clock is frozen.
    var pauseStart: Date?
    var pauseReason: PomodoroPauseReason?
    /// When the current work block first reached 0:00 (set on transition to `.workOvertime`).
    var workReachedZeroAt: Date?
    /// True once the work-complete HUD/sound has fired for this block; reset to false on "+5 min".
    var workDoneNoticed: Bool
    /// Session thread currently attached when layered on a session; nil when standalone.
    var attachedThreadID: UUID?
    /// ID of the `ActiveBreak` currently serving `.onBreak`.
    var linkedBreakID: UUID?
    /// True when started standalone or detached after the underlying session stopped.
    var isStandalone: Bool
    /// ID of the `PomodoroRoundEntry` already written for the current round (when `.completed`),
    /// updated in place on `+5 min` or exit from `.workOvertime` so a round is never double-logged.
    var currentRoundEntryID: UUID?
    /// Last heartbeat / persist timestamp, used on relaunch to bank closed-app gaps under `pauseWithSession`.
    var savedAt: Date
}
```

**Credibility check (`isCredible`):** Mirrors `ActiveBreak.isCredible` — rejects non-finite dates, `targetDuration <= 0` or `> 86_400`, `round < 1`, or malformed `pausedSpans` (`end < start`). A damaged snapshot is discarded cleanly at launch so it can never trap the menu bar.

**Time arithmetic (pure functions on `ActivePomodoro`, with overlapping pause spans merged before summing):**
- `pausedSeconds(in interval: DateInterval, openNow now: Date) -> TimeInterval`: merges closed `pausedSpans` plus any open `[pauseStart, now]` and sums their intersection with `interval`.
- `elapsedWork(at now: Date) -> TimeInterval`: `max(0, now.timeIntervalSince(phaseStartedAt) - pausedSeconds(in: DateInterval(start: phaseStartedAt, end: max(phaseStartedAt, now)), openNow: now))`
- `remaining(at now: Date) -> TimeInterval`:
  - `.working`: `max(0, targetDuration - elapsedWork(at: now))`
  - `.workOvertime`, `.onBreak`, `.awaitingNextRound`: `0`
- `overtime(at now: Date) -> TimeInterval`:
  - `.workOvertime`: `max(0, elapsedWork(at: now) - targetDuration)` (respects pauses during overtime so walking away in overtime never inflates overtime or logged work!).
  - otherwise: `0`
- `remainingShare(at now: Date) -> Double`: `targetDuration > 0 ? min(1, max(0, remaining(at: now) / targetDuration)) : 0` (drives the depleting Pomodoro ring).
- `isNextBreakLong: Bool`: `config.longBreakEvery.map { round >= $0 } ?? false`
- `nextBreakLength: TimeInterval`: `isNextBreakLong ? (config.longBreakLength ?? config.shortBreakLength) : config.shortBreakLength`

### 5.3 State Machine Rules (`PomodoroEngine`)

`PomodoroEngine` is a pure Core class with injected `now: () -> Date` and persistence callbacks (reads/writes `ActivePomodoro?` via `PersistenceStore` key `fc.activePomodoro`).

| Event | Behaviour |
|---|---|
| `start(config, attachedThreadID, isStandalone)` | Replaces any `.awaitingNextRound` cleanly; starts Round 1 in `.working` with `savedAt = now()`, persists snapshot. |
| `tick()` | In `.working`, if `pauseStart == nil` and `remaining(at: now) <= 0`: transitions to `.workOvertime`, sets `workReachedZeroAt = now()`, increments `completedRounds` (if `currentRoundEntryID == nil`), creates/updates the `.completed` `PomodoroRoundEntry` in `PomodoroLog`, and signals `onWorkBlockReachedZero`. |
| `pause(reason:, at:)` | Applies in both `.working` and `.workOvertime` (so walking away in overtime freezes overtime accounting too). Precedence: `.manual` upgrades `.sessionPaused`/`.systemAbsent` (so resuming the session never overrides an explicit manual Pomodoro pause); `.sessionPaused` and `.systemAbsent` never overwrite `.manual`. Supports backdated `at: Date` (clamped `>= phaseStartedAt`), so idle/away pauses freeze Pomodoro at the exact moment absence began. |
| `resume(for reason:, at:, awayRange:)` | Only resumes when `pauseReason == reason` (or `.manual` resumes any pause). Closes `[pauseStart, moment]` into `pausedSpans` (recording optional `awayRange`) and clears `pauseStart` / `pauseReason`. |
| `creditAwayRange(_ range: DateInterval)` | Used only when `awayBehavior == .followSessionHonestly` and the user answers **"I was working"** (`.mergeTime`): removes/trims `pausedSpans` intersecting `range` (and clears an open matching away pause if still open). Immediately re-evaluates `tick()` so if crediting pushes `elapsedWork >= targetDuration`, the round completes cleanly into `.workOvertime`. |
| `resetCurrentRoundAfterAwayBreak()` | Used when `awayBehavior == .followSessionHonestly` and the user answers **"It was a break"** (`.tookBreak`) with duration `>= config.shortBreakLength`: resets the current `.working` round cleanly to full `targetDuration` (discarding the interrupted partial round if `< 60s`, or logging `.stoppedEarly` if `>= 60s`), advancing or resetting the cycle appropriately if the away break was `>= longBreakLength`. |
| `upgradePauseToManual()` | Used when `awayBehavior == .requireManualResume`: converts an active `.sessionPaused`/`.systemAbsent` pause into `.manual` so when the session resumes `.running` after an away answer, Pomodoro waits for an explicit Resume click. |
| `extendWork(by: 300)` | Valid in `.working` and `.workOvertime`. Adds 300 s (clamped to `BreakLength.maximum`). If in `.workOvertime`, sets `targetDuration = elapsedWork(at: now) + 300` (giving 5 full minutes from now, matching `extendBreak`), returns to `.working`, clears `workReachedZeroAt`, and resets `workDoneNoticed = false`. Preserves `currentRoundEntryID` so when the extended block finishes it updates the existing `PomodoroLog` entry rather than double-counting. |
| `enterBreak(breakID:, isLong:)` | Transitions `.working` (early break) or `.workOvertime` into `.onBreak(isLong:)`, storing `linkedBreakID` and clearing any open pause. If leaving `.workOvertime`, updates the logged entry's `end` & `actualWorkSeconds` to final active work. If triggered early from `.working` with `elapsedWork >= 60s` and `currentRoundEntryID == nil`, logs `.stoppedEarly`. |
| `handleBreakEnded(breakID:, byPerson:, autoStartNext:)` | Only reacts when in `.onBreak` and `linkedBreakID == breakID`. If `!byPerson` (break expired at `longAwayCap`), ends Pomodoro cleanly (`activePomodoro = nil`). If `config.cycleMode == .singleBlock`: ends Pomodoro cleanly. If `.repeating`: advances round (`round = isLong ? 1 : round + 1`). If `autoStartNext` is true, starts the next `.working` round immediately; otherwise transitions to `.awaitingNextRound`. |
| `skipBreakAndStartNextRound()` | Valid from `.workOvertime` or `.onBreak` (after ending the break). Finalises any `.workOvertime` log entry. If `.singleBlock`, ends Pomodoro. If `.repeating`, advances round (`isNextBreakLong ? 1 : round + 1`) and immediately starts `.working`. |
| `startNextRound()` | Valid from `.awaitingNextRound`. Starts the next `.working` round immediately. |
| `rebindAttachedSession(threadID:)` | Updates `attachedThreadID` without interrupting or resetting the running countdown. |
| `detachFromSession()` | Sets `isStandalone = true`, `attachedThreadID = nil`, and clears any `.sessionPaused` pause so Pomodoro continues independently. |
| `stop()` | Ends Pomodoro (`activePomodoro = nil`). If in `.workOvertime`, finalises the logged `.completed` entry's `end` & `actualWorkSeconds`. If in `.working` with `elapsedWork >= 60s` and `currentRoundEntryID == nil`, logs `.stoppedEarly`. Never touches `SessionEngine` directly. |
| `heartbeat()` | Updates `savedAt = now()` and persists snapshot (called on `SessionStore`'s existing 60 s heartbeat and on app terminate / power-off). |
| `expireIfStale(cap:)` | Clears Pomodoro quietly if stuck in `.awaitingNextRound`, `.systemAbsent` pause, or paused `.workOvertime` for longer than `cap` (`longAwayCap`, default 4h). |

**Mid-Pomodoro settings changes:** Changing duration presets or custom lengths while a Pomodoro is running updates `PersistenceStore` immediately and takes effect on the **next** Pomodoro run (never distorting the currently ticking block). Menu bar layout/format/icon, overtime display, pause/away/hand-off coupling, break-reminder policy, sound, and auto-start toggles take effect **immediately**.

---

## 6. Preferences & Defaults

All preferences persist in `PersistenceStore` (included in `exportPreferences`, cleared by `eraseAllData`, and restored by `SettingsModel+RestoreDefaults`).

| Preference Key | Type / Options | Default |
|---|---|---|
| `fc.pomodoroPreset` | `classic` (25/5 · 15m/4), `extended` (50/10 · 20m/4), `sprint` (15/3 · 10m/4), `custom` | `.classic` |
| `fc.pomodoroCustom` | `PomodoroCustomConfig` (work, shortBreak, longEvery, longBreak) | `25 / 5 / every 4 / 15` |
| `fc.pomodoroCycleMode` | `repeating`, `singleBlock` | `.repeating` |
| `fc.pomodoroMenuBarMode` | `pomodoroOnly`, `pomodoroLeftSessionRight`, `sessionLeftPomodoroRight`, `sessionOnly` | `.pomodoroOnly` |
| `fc.pomodoroMenuBarFormat` | `minutesAndSeconds` (`24:35`), `calmMinutes` (`25m` → `45s`) | `.minutesAndSeconds` |
| `fc.pomodoroMenuBarIcon` | `goalRingAndTimerMark`, `depletingPomodoroRing` | `.goalRingAndTimerMark` |
| `fc.pomodoroOvertimeDisplay` | `countUp` (`Over`, `+1m`), `holdAtZero` (`00:00` / `Done`) | `.countUp` |
| `fc.pomodoroIdleStartBehavior` | `startFocusSession`, `standalone`, `requireRunningSession` | `.startFocusSession` |
| `fc.pomodoroOnSessionStop` | `endPomodoro`, `continueStandalone` | `.endPomodoro` |
| `fc.pomodoroPauseBehavior` | `pauseWithSession`, `independentWallClock` | `.pauseWithSession` |
| `fc.pomodoroAwayBehavior` | `followSessionHonestly`, `excludeAwayAutoResume`, `requireManualResume` | `.followSessionHonestly` |
| `fc.pomodoroHandOffBehavior` | `pauseWhileHandedOff`, `keepTicking` | `.pauseWhileHandedOff` |
| `fc.pomodoroAutoStartBreak` | `Bool` | `false` |
| `fc.pomodoroAutoStartNextRound` | `Bool` | `false` |
| `fc.pomodoroWorkEndSound` | `Bool` | `true` |
| `fc.pomodoroBreakReminderPolicy` | `muteMainRhythm`, `muteAll`, `keepRunning` | `.muteMainRhythm` |

---

## 7. Coordination Layer (`Sources/App/`)

### 7.1 `SessionClockModel` (1 Hz Isolation)
Add three `@Published` properties to `SessionClockModel`:
- `pomodoroRemaining: TimeInterval = 0`
- `pomodoroOvertime: TimeInterval = 0`
- `pomodoroProgress: Double = 0` (remaining fraction `0…1`)

Non-ticking Pomodoro state (`activePomodoro`, round label, pause status, preferences, cached day/range summaries) publishes on `SessionStore` only on state transitions — preserving zero 1 Hz redraws for History, Awards, Settings, and ended Story cards.

### 7.2 `SessionStore+Pomodoro.swift` Coordination Contracts

1. **Starting Pomodoro (`startPomodoro(configOverride:, modeOverride:, standaloneOverride:)`):**
   - `canStartPomodoro` is `false` while `isOnBreak` or `hasUnresolvedAwayDecision`, or when `state == .idle && idleStartBehavior == .requireRunningSession && standaloneOverride != true`.
   - If `engine.state == .running`: attaches `attachedThreadID = engine.activeThreadID`, `isStandalone = false`, and begins counting immediately (respecting `handOffBehavior` if `engine.isHandedOff`).
   - If `engine.state` is `.paused` (not `.onBreak`): attaches to `activeThreadID`; if `pauseBehavior == .pauseWithSession`, starts paused with `.sessionPaused` (`"Paused with session"`) so it never contradicts a paused session; if `independentWallClock`, counts immediately.
   - If `engine.state == .idle`:
     - `standaloneOverride == true` or `idleStartBehavior == .standalone` → starts standalone (`attachedThreadID = nil`, `isStandalone = true`).
     - `idleStartBehavior == .startFocusSession` → calls `start()` to begin a normal focus session, then attaches Pomodoro to `engine.activeThreadID`.

2. **Seamless Layering Across Session Switches & Auto/Activity-Rule Sessions:**
   - Pomodoro works identically whether the running session started manually, via `AutoSessionDetector`, or via `ActivityAutomation` (Activity Rules).
   - **Follows session switches seamlessly:** Whenever an attached Pomodoro is running and the underlying session switches to another activity without an explicit user Stop — including manual activity switch (`replaceSession` / Continue Today, suppressing `onSessionStop` across `replaceSession`'s transient `.idle`), Activity Rule auto-switch (`switchAutomatically`), away decision `"Start Fresh"` (`.resetTimer`) / different-app return, or live stretch rename/recategorise (`stageActiveCorrection`) — `SessionStore+Pomodoro` calls `pomodoroEngine.rebindAttachedSession(threadID: engine.activeThreadID)` and keeps the countdown running uninterrupted.
   - A Pomodoro explicitly started standalone (`isStandalone == true`) stays standalone even if an automatic or Activity-Rule session later starts in the background.

3. **Reacting to Pauses, Lock/Sleep, Away Decisions, Distraction Apps & Agent Hand-Off:**
   Because Daybook handles screen lock, display sleep, and machine sleep via `SessionEngine.awayInterval` while `engine.state` stays `.running` (and `pauseStartDate` is `nil` during `.awaitingUserDecision`), `SessionStore+Pomodoro` wires directly into all lifecycle boundaries rather than observing `apply(engine.state)` alone (using small read-only accessors on `SessionEngine` such as `currentPauseStart` and `currentAwayStart`, keeping `build.sh`'s `keep_internals` clean):
   - **Under `pauseBehavior == .pauseWithSession` (attached session):**
     - `engine.state` enters `.paused(.manual)`, `.paused(.away)`, `.paused(.idle)`, `.paused(.distractionApp)`, `.paused(.watching)`, or `.awaitingUserDecision` → `pomodoroEngine.pause(reason: .sessionPaused, at: engine.currentPauseStart ?? engine.currentAwayStart ?? now())`.
     - `beginSystemAway` (screen lock / display sleep / machine sleep) → `pomodoroEngine.pause(reason: .systemAbsent, at: awayStart)` immediately.
     - `endSystemAway` (short absence that resolves directly back to `.running` without an away question) → `pomodoroEngine.resume(for: .systemAbsent)`.
     - `applyAwayDecision(action, awayRange)` (resolving *"What happened while you were away?"*):
       - `.followSessionHonestly` *(default)*:
         - `.mergeTime` ("I was working") → `pomodoroEngine.creditAwayRange(awayRange)` (and resume remaining countdown if still `.working`).
         - `.continueSession` ("I was away") / `.resetTimer` ("Start Fresh") → keep away span excluded, `pomodoroEngine.resume(for: .sessionPaused)` (and rebind `attachedThreadID` if `.resetTimer`).
         - `.tookBreak` ("It was a break") → if `awayRange.duration >= config.shortBreakLength`, call `pomodoroEngine.resetCurrentRoundAfterAwayBreak()` (starting a fresh round with the resumed session); otherwise resume remaining countdown.
       - `.excludeAwayAutoResume`: for all three answers (`.mergeTime`, `.continueSession`, `.tookBreak`, `.resetTimer`), keep the away span excluded and resume the remaining Pomodoro countdown with the session.
       - `.requireManualResume`: keep the away span excluded and call `pomodoroEngine.upgradePauseToManual()` so Pomodoro stays visibly paused until the user explicitly clicks Resume on Pomodoro.
     - **Agent Hand-Off (`handOff` / `endHandOff`):**
       - When `pomodoroHandOffBehavior == .pauseWhileHandedOff` *(default)*: entering hand-off pauses Pomodoro with `.sessionPaused`; ending hand-off resumes it.
       - When `pomodoroHandOffBehavior == .keepTicking`: Pomodoro continues counting down while handed off.
     - Resuming from `.paused(.manual / .away / .idle / .distractionApp / .watching)` back to `.running` → `pomodoroEngine.resume(for: .sessionPaused)`.
   - **Under `pauseBehavior == .pauseWithSession` (standalone Pomodoro):**
     - `beginSystemAway` (lock/sleep) and `observeIdle()` (`idleSeconds >= idlePauseThreshold`, backdated to last input) pause Pomodoro with `.systemAbsent`; return of presence/input resumes `.systemAbsent`.
   - **Under `pauseBehavior == .independentWallClock`:**
     - Session pauses, lock/sleep, away prompts, distraction apps, and Agent Hand-Off never pause Pomodoro; only explicit user `pausePomodoro()` / `resumePomodoro()` pauses it.

4. **Reacting to Session Stop (`onSessionStop`):**
   - Only explicit `SessionStore.stop()`, `discard`, or long-away session termination (`.idle` outside a `replaceSession` switch) triggers `pomodoroOnSessionStop`:
     - `.endPomodoro` *(default)* → calls `stopPomodoro()`.
     - `.continueStandalone` → calls `pomodoroEngine.detachFromSession()` so Pomodoro continues running standalone.
   - Calling `stopPomodoro()` **never** stops or modifies the underlying focus session. If Pomodoro is currently in `.onBreak` when the user clicks `End Pomodoro`, `stopPomodoro()` ends the Pomodoro cycle while letting the active `ActiveBreak` continue cleanly until the user clicks `End Break` (so no break is abruptly cut short).

5. **Unified Break Integration (`Take a Break`, `⌥⌘B`, Long-Stretch Guard & Pomodoro Break):**
   - While Pomodoro is active in `.working` or `.workOvertime`, there are never two competing break mechanisms:
     - `SessionStore.suggestedBreakLength` returns `recordableBreakLength(activePomodoro.nextBreakLength)` so clicking `Take a Break`, pressing `⌥⌘B`, or clicking Pomodoro's `Break Now` / `Start Break` all default to the exact Pomodoro short or long break length.
     - `SessionStore.startBreak(length:label:from:)` checks if Pomodoro is active in `.working` or `.workOvertime`: if so, supplies the default factual label (`isLong ? "Long Pomodoro break" : "Pomodoro break"`) whenever `label == nil`, starts Daybook's real `ActiveBreak`, and immediately calls `pomodoroEngine.enterBreak(breakID: activeBreak.id, isLong: isLong)`.
     - Choosing a custom length from `Take a Break`'s chevron menu (e.g., 10 minutes) still links cleanly into the active Pomodoro break at the chosen length.
     - Result: `Take a Break`, `⌥⌘B`, Long-stretch guard `Start Break`, Pomodoro `Break Now`, and Pomodoro HUD `Start Break` all converge onto one clean `ActiveBreak` linked to the Pomodoro cycle.

6. **Work Block Completion → Break Handoff:**
   - On 1 Hz `tickPomodoro()`:
     - When `PomodoroEngine` transitions `.working → .workOvertime`:
       - Writes `.completed` `PomodoroRoundEntry` to `PomodoroLog`.
       - If `pomodoroAutoStartBreak == true` and `canTakeBreak`:
         - Play optional work-end sound & haptic cue (`if pomodoroWorkEndSound`, respecting `breakReminderReachesScreen`).
         - Immediately call `startPomodoroBreak()` (which uses `startBreak` and links `activeBreak.id`).
       - Else (prompt mode, or `canTakeBreak` is temporarily false e.g. away question waiting):
         - When `!workDoneNoticed` and `AppCoordinator.breakReminderReachesScreen(...)` is true:
           - Show calm completion HUD via `BreakHUD` (`title`: `"Pomodoro complete — take 5 minutes"` or `"4 rounds done — take 15 minutes"`, `detail`: factual round + elapsed summary, buttons: `Start Break` [primary, if `canTakeBreak`], `+5 min`, `Skip Break` [if repeating], `End Pomodoro`), play optional sound + haptics, and mark `workDoneNoticed = true`.
           - If the HUD times out without a click, Pomodoro remains in `.workOvertime` (respecting `pomodoroOvertimeDisplay`) so the user can act from the popover or toolbar whenever ready.

7. **Break Completion → Next Round:**
   - In `SessionStore.afterBreakEnded(_ ended: EndedBreak)`:
     - Notify `pomodoroEngine.handleBreakEnded(breakID: ended.id, byPerson: ended.byPerson, autoStartNext: pomodoroAutoStartNextRound)`.
     - If `!ended.byPerson` (break expired at `longAwayCap`): Pomodoro ends cleanly rather than starting an unattended round.
     - If `cycleMode == .repeating` and `pomodoroAutoStartNextRound == true`: the next `.working` round begins immediately alongside the resumed session.
     - If `cycleMode == .repeating` and `pomodoroAutoStartNextRound == false`: Pomodoro enters `.awaitingNextRound`, offering `Start Round N` and `End Pomodoro` in the popover, chrome pill, and break-over HUD.

8. **Interaction with Existing Break Reminders (`refreshBreak()`):**
   - Checked whenever `activePomodoro != nil` and `phase != .awaitingNextRound`:
     - `.muteMainRhythm` *(default)*: evaluate `BreakReminder` with `plan.rhythm = nil` (Eyes every 20m and Long-stretch guard keep following their own switches; passive main rhythm stays quiet).
     - `.muteAll`: call `silenceBreakReminders()` so no passive break prompts fire during Pomodoro.
     - `.keepRunning`: evaluate `BreakPlan` completely unchanged.
   - `breakLog.noteRhythm(...)` continues logging the day's configured rhythm untouched.

9. **Relaunch Restoration & Closed-App Time:**
   - During `SessionStore.init`, restore `SessionEngine` first, then `PomodoroEngine.restore(from: persistedSnapshot)`.
   - Reconcile cleanly:
     - **Closed-app gap `[savedAt, now]`:**
       - Under `pauseWithSession`: bank `[savedAt, now]` as a `.systemAbsent` pause span (never counting closed/crashed time as work and never logging a phantom `.completed` round!). Expire Pomodoro cleanly if closed longer than `longAwayCap` while in `.workOvertime`, `.awaitingNextRound`, or paused.
       - Under `independentWallClock`: `[savedAt, now]` advances by wall clock; if it crossed `targetDuration`, enter `.workOvertime` without auto-starting a break unattended.
     - **`.onBreak`:** Verify `engine.activeBreak?.id == linkedBreakID`. If the break already ended or expired during restore, run `handleBreakEnded(..., byPerson: false, autoStartNext: false)`.
     - **Session state alignment (attached + `pauseWithSession`):** If `engine.state == .idle` and `onSessionStop == .endPomodoro`, clear Pomodoro; if `engine.state` restored paused or `.awaitingUserDecision`, keep Pomodoro paused with `.sessionPaused` so away resolution handles it consistently.

---

## 8. Menu Bar Design (`MenuBarLabelModel`, `MenuBarGlyph`, `MenuBarLabel`)

### 8.1 Formatting Rules
Create a pure `PomodoroCountdown` formatter in Core/App (mirroring `BreakCountdown`, shared by menu bar, popover, chrome pill, and VoiceOver so no two surfaces ever disagree):
- **Live `mm:ss` format (`.minutesAndSeconds`):**
  - While remaining `> 0`: `MM:SS` (`24:35`, `04:08`, `00:42`; if `>= 60m`, `H:MM:SS` e.g. `1:29:45`). Uses `ceil` on fractional seconds so `25:00` displays cleanly at start and `00:01` ticks smoothly to `00:00`.
  - When in `.workOvertime`:
    - `.countUp`: `Over` for the first 60s, then `+1m`, `+2m`, etc. (matching `BreakCountdown.text`).
    - `.holdAtZero`: `00:00` (menu bar) / `Done` (popover status).
- **Calm minutes format (`.calmMinutes`):**
  - Exact same rule as `BreakCountdown`: `25m` while `> 60s`, `45s` in the last minute, then `Over` / `+1m` (or `Done` when `.holdAtZero`).
- **VoiceOver (`PomodoroCountdown.spoken`):**
  - Whole minutes (`"24 minutes left"`, `"under a minute left"`, `"Pomodoro complete"`, `"Pomodoro over by 2 minutes"`), never ticking per-second speech.

### 8.2 Layout Matrix in `MenuBarLabel`

All menu bar lengths remain fixed (`// zoom: fixed`), template-tinted, monospaced digits:

| Active State | Display Mode | Goal Ring + Timer Mark *(default)* | Depleting Pomodoro Ring |
|---|---|---|---|
| No Pomodoro | Any | `◯ 1h 12m` *(unchanged)* | `◯ 1h 12m` *(unchanged)* |
| Pomodoro working + session | `Pomodoro only` | `◯ ⏱ 24:35` | `◔ 24:35` |
| Pomodoro working + session | `Pomodoro left · Session right` | `◯ ⏱ 24:35 · 1h 12m` | `◔ 24:35 · 1h 12m` |
| Pomodoro working + session | `Session left · Pomodoro right` | `◯ 1h 12m · ⏱ 24:35` | `◔ 1h 12m · ⏱ 24:35` |
| Pomodoro working + session | `Session only` | `◯ 1h 12m` | `◯ 1h 12m` |
| Standalone Pomodoro (idle) | Any except `Session only` | `◯ ⏱ 24:35` | `◔ 24:35` |
| Standalone Pomodoro (idle) | `Session only` | `◯` | `◯` |
| Pomodoro paused | Any visible | Dimmed (`.secondary`), pause mark in ring | Dimmed (`.secondary`), pause mark in ring |
| Pomodoro break (`.onBreak`) | Any | `☕ 4:42` *(uses Pomodoro format if `mm:ss`, respects `menuBarShowsBreakCountdown`)* | `☕ 4:42` |
| `.awaitingNextRound` | Any visible | `◯ ⏱ Next` (or session time beside it in side-by-side) | `◔ Next` |

- **Interaction with `Show the session time in the menu bar` (`menuBarShowsTime`):** If `menuBarShowsTime` is off in Settings → General, the session-time half is omitted in side-by-side and `Session only` modes, while the Pomodoro countdown still displays whenever `pomodoroMenuBarMode != .sessionOnly`.
- **Depleting Pomodoro Ring (`MenuBarGlyph`):** 16pt template ring whose arc sweeps down from `1.0` to `0.0` (quantised to 100 steps in `MenuBarDisplay` so `MenuBarGlyph`'s bounded `NSImage` cache stays tiny and redraws only on visible arc changes). Shows the pause glyph when paused, a dot for `needsAttention`, and a check mark in overtime.
- **Timer mark symbol:** SF Symbol `timer` at `Tokens.Typography.menuBar`, separated from the adjacent timer in side-by-side mode by `" · "`.

---

## 9. UI Surfaces (`Sources/Surfaces/`)

### 9.1 Menu Bar Popover (`PopoverView`)
Add a dedicated, compact `PopoverPomodoroSection` positioned directly below `HeroCard` (above `PopoverGoalsCard`), visually framed as a lightweight pacing strip rather than a competing hero:
- **When Pomodoro is off:**
  - Single compact row: `Start Pomodoro` button (starts with configured preset & settings, e.g. `25m`) + chevron dropdown menu (`FocusTakeBreakMenu` pattern) offering:
    - Presets: `Classic · 25/5`, `Extended · 50/10`, `Short sprint · 15/3`, `Custom (…)`
    - Cycle toggle for this run: `Repeating rounds` / `Single block`
    - Quick menu bar layout switcher (all 4 modes)
    - If idle and `idleStartBehavior != .requireRunningSession`: `Start Standalone Pomodoro` / `Start with Focus Session`
    - `Pomodoro Settings…`
- **When Pomodoro is active (`.working`, `.workOvertime`, `.awaitingNextRound`):**
  - Compact card displaying:
    - Header: `Pomodoro` + factual round badge (`Round 2 of 4` or `Single block`, plus `Standalone` pill if detached, or `Paused` / `Paused with session` / `Complete` status).
    - Live countdown (`24:35` or `+2m over`) in a dedicated leaf view observing `store.clock` so sibling popover sections don't recompute at 1 Hz.
    - Progress hairline bar across the card width.
    - Action row (distinct labels/icons from `HeroCard` session controls):
      - `.working`: `Pause` / `Resume`, `+5 min`, `Break Now`, `End` *(tooltip: "Ends Pomodoro; your focus session keeps running")*.
      - `.workOvertime`: `Start Break` *(prominent, e.g. "Start 5m Break" / "Start 15m Break")*, `+5 min`, `Skip Break`, `End`.
      - `.awaitingNextRound`: `Start Round N` *(prominent)*, `End`.
- **When Pomodoro is in `.onBreak`:**
  - `HeroCard` shows Daybook's native `FocusBreakBody` (`On a break`, countdown, `Pomodoro break` / `Long Pomodoro break`, `End Break`, `+5 min`). A subtle single-line footer in `PopoverPomodoroSection` shows `Pomodoro · Round 2 of 4 next` (or `Single block`) and a quiet `End Pomodoro` action without duplicating the break countdown.

### 9.2 Main Window Chrome (`StoryChromeBar` & `FocusHero`)
Keep the single-line chrome row height (`StoryChromeBar.controlRowHeight`) completely unchanged:
- **When Pomodoro is off:** A compact icon button (`timer` SF Symbol, matching the Settings gear button sizing and `AccessibilityMetrics.minimumTargetSize`) right beside the session controls. Clicking opens a lightweight SwiftUI `.popover` with one-click Start, preset/cycle picker, and quick menu bar layout toggle (so the toolbar never grows wider when off).
- **When Pomodoro is active:** The button morphs cleanly into a compact live countdown pill (`⏱ 24:35 · 1/4`) inside its own leaf view `LivePomodoroChromePill` observing `store.clock` (zero 1 Hz redraws on the rest of `StoryChromeBar`). Clicking opens the compact control popover (Pause/Resume, +5 min, Start Break / Skip, Menu bar mode quick-switch, End Pomodoro).

### 9.3 Keyboard Shortcuts (`SessionCommands`)
Add to the `Session` command menu (and tooltips):
- `Start Pomodoro` / `End Pomodoro`: `⌥⌘T` (`SessionShortcut.pomodoro`)
- `Pause Pomodoro` / `Resume Pomodoro`: `⌥⇧⌘T` (`SessionShortcut.pausePomodoro`, enabled only when Pomodoro is in `.working` or `.workOvertime`)

### 9.4 Settings → Pomodoro (`SettingsGroups+Pomodoro.swift`)
Add `SettingsPage.pomodoro` / `SettingsSection.pomodoro` under `SettingsSidebarGroup.focus`, right after `.breaks` (symbol: `"timer"`, title: `"Pomodoro"`, subtitle: `"Countdown pacing, presets, menu bar layout and session behaviour."`).

Four clean Tessera `SurfacePanel` cards:
1. **Timer & presets:**
   - `Preset` (`RowMenu`: `Classic · 25/5`, `Extended · 50/10`, `Short sprint · 15/3`, `Custom`)
   - When `Custom`: `Work` stepper (5–120 min, step 5), `Short break` stepper (1–30 min, step 1), `Long break every` menu (`Off`, `2–8 rounds`), `Long break length` stepper (5–60 min, step 5)
   - `Cycle mode` (segmented picker: `Repeating rounds` / `Single block`)
2. **Menu bar:** *(disabled with calm explanation when `Show the icon in the menu bar` is off)*
   - `Show in menu bar` (`RowMenu`: `Pomodoro only`, `Pomodoro left · Session right`, `Session left · Pomodoro right`, `Session only`)
   - `Countdown format` (segmented picker: `24:35` / `25m`)
   - `Menu bar icon` (segmented picker: `Goal ring + timer` / `Pomodoro ring`)
   - `When work finishes` (`RowMenu`: `Count overtime (+1m)` / `Hold at 00:00`)
3. **Sessions & pauses:**
   - `Starting while idle` (`RowMenu`: `Start a focus session`, `Run standalone`, `Require a running session`)
   - `When focus session stops` (`RowMenu`: `End Pomodoro`, `Keep Pomodoro running`, detail: *"Switching to another activity keeps Pomodoro running."*)
   - `When session pauses` (`RowMenu`: `Pause Pomodoro with session`, `Keep ticking independently`, detail: *"Covers manual Pause, Step Away, Idle/Lock, Watching and break apps."*)
   - `After returning from away` (`RowMenu`: `Follow your answer honestly`, `Keep away time out and resume`, `Wait for manual resume` — indented & disabled when `Keep ticking independently`)
   - `During Agent Hand-Off` (`RowMenu`: `Pause while handed off`, `Keep ticking` — indented & disabled when `Keep ticking independently`)
4. **Breaks & alerts:**
   - `Auto-start breaks` (toggle)
   - `Auto-start next round after break` (toggle)
   - `Play a sound when a round ends` (toggle + `Play` preview button, matching `SettingsGroups+Breaks`)
   - `Break reminders during Pomodoro` (`RowMenu`: `Mute main rhythm`, `Mute all reminders`, `Keep running`, detail: *"Eyes and the long-stretch guard stay on when only the main rhythm is muted."*)

Register every control key and label in `SettingsSection+Metadata.swift`, `SettingsModel.swift`, `SettingsModel+RestoreDefaults.swift`, and `SettingsSearchCatalog.swift` (with rich synonyms like `"pomodoro"`, `"countdown"`, `"25/5"`, `"timer"`, `"side by side"`, `"overtime"`, `"auto-start"`, `"hand-off"`).

### 9.5 Ask Daybook Integration
- **`AskDaybookGuide.swift`:** Include current Pomodoro configuration (preset, durations, menu bar mode, coupling, auto-start) and explain how Pomodoro layers over sessions.
- **`AskSettingCatalog.swift`:** Add safe, reversible one-click `proposeSettingChange` offers for key Pomodoro preferences (`pomodoroPreset`, `pomodoroMenuBarMode`, `pomodoroMenuBarFormat`, `pomodoroAutoStartBreak`, `pomodoroAutoStartNextRound`, `pomodoroPauseBehavior`, `pomodoroAwayBehavior`, etc.) plus `.openSettings(.pomodoro)` navigation card.
- **`AskFacts` / `SessionStore+Ask`:** Include factual Pomodoro counts (completed rounds, total Pomodoro focus time) for day and range lookups when non-zero.

---

## 10. Persistence, Story & History

### 10.1 `PomodoroLog` (`pomodoro-log.json`)
Append-only versioned JSON archive in `~/Library/Application Support/Daybook/pomodoro-log.json` (injected `directory` & `calendar` in tests; never touches live data in self-checks):
- Versioned JSON envelope (`version: 1`, `entries: [PomodoroRoundEntry]`), atomic write (`Data.write(to:options:.atomic)`), and `loadFailure` read-only guard (mirroring `BreakLog` / `SessionArchive`) so an unreadable/corrupt file is never silently overwritten.
- **Indefinite retention (no 400-day pruning):** Retains entries indefinitely like `sessions.json` so multi-year History Period summaries never silently drop older Pomodoro rounds. Backed by an in-memory day-bucketed cache invalidated on mutations/timezone changes (mirroring `ArchiveTotalsCache`) so `StoryRail`, `HistoryPeriodRail`, and `Ask` lookups never linearly scan multi-year logs on redraw.
- Schema:
  ```swift
  enum PomodoroRoundOutcome: String, Codable, Equatable {
      case completed
      case stoppedEarly
      case skipped
  }

  struct PomodoroRoundEntry: Codable, Equatable, Identifiable {
      let id: UUID
      let start: Date
      var end: Date
      let plannedDuration: TimeInterval
      var actualWorkSeconds: TimeInterval
      var outcome: PomodoroRoundOutcome
      let roundInCycle: Int
      let cycleMode: PomodoroCycleMode
      let preset: PomodoroPreset
      /// Provenance thread at completion (session cards join by time overlap so edits/splits never orphan counts).
      let threadID: UUID?
      let isStandalone: Bool
  }
  ```
- **Recording & overtime updating:** Completed blocks record `.completed` immediately on hitting `0:00` (crash-safe) and update `end` & `actualWorkSeconds` (excluding pauses) when exiting `.workOvertime` (`enterBreak`, `skipBreakAndStartNextRound`, `stop`) or completing a `+5 min` extension. Blocks ended or skipped early record `.stoppedEarly` / `.skipped` only if `actualWorkSeconds >= 60`.
- **Append-only independence:** `PomodoroLog` stays cleanly decoupled from `DecisionHistory` / `OwedWork` session mutations (no complex split/undo tombstones).
- **Backup & erase integration:** Automatically copied by `DataBackup.make`; cleared by `SessionStore.eraseAllData()`; guarded by `.claude/hooks/guard-live-data.py` (with explicit test cases mirroring `break-log.json`).
- **Day & range queries (`PomodoroStats`):** Pure Core helper keyed by `start` day in the supplied `Calendar`, computing `completedCount`, `stoppedEarlyCount`, `totalWorkSeconds`, and `daysWithPomodoro`.

### 10.2 Today's Story & Session Detail
- **Story Rail (`StoryTileKind.pomodoro`):**
  - Add `.pomodoro` ("Pomodoro") to `StoryTileKind` (stored rail order migrates safely via `StoryTileKind.order(from:)`).
  - Visibility rule: **shown only when `stats.totalEntries > 0` for that day** (or a Pomodoro is actively running on Today) — never a zero-valued placeholder.
  - Displays: completed rounds (`"4 rounds"`), Pomodoro focus time (`"1h 40m"`), and if any stopped early, a calm secondary line (`"1 ended early"`). Zero scores, zero red/green grading.
- **Session Entry Cards & Session Report (`StorySessionDetail`):**
  - Add optional `pomodoroSummary: String?` (e.g. `"3 Pomodoro rounds"`) derived from non-standalone `PomodoroLog` entries whose `[start, end]` overlaps the card's active stretch intervals — keeping badges intact across stretch renames/recategorisations (which detach `threadID`) and session splits.
- **Breaks in Story:**
  - Breaks launched from Pomodoro (or via `Take a Break` / `⌥⌘B` while Pomodoro is active) carry factual labels `"Pomodoro break"` or `"Long Pomodoro break"` on `ActiveBreak`, recording as honest `.breakTime` (`BreakOrigin.started`) `SessionRecord`s with their actual duration.

### 10.3 History Surfaces
- **Opened Day (`HistoryJournalRail` `.day`):** Reuses `StoryRail(..., day: day)` so it automatically displays the `.pomodoro` tile for days with Pomodoro activity.
- **Period Summary (`HistoryPeriodRail` for Week / Month / Year / All):** When `pomodoroStats(in: interval).totalEntries > 0`, displays a clean factual Pomodoro section showing completed rounds, total Pomodoro time, and active Pomodoro days (hidden when zero).
- **Session Detail (`HistorySessionRail`):** Displays linked Pomodoro round count (by stretch time overlap) when non-nil.

---

## 11. Edge Cases & Invariants

1. **Cross-midnight Pomodoro:** A round starting at 23:50 and finishing at 00:15 continues ticking smoothly across midnight without resetting; `PomodoroLog` attributes the round to its `start` day (consistent with `BreakLog` and `HistoryAppLens`), while `SessionEngine`'s day-clipping handles session focus time as today.
2. **Away question (`awaitingUserDecision`) & lock/sleep:** Under `pauseWithSession`, lock/sleep freezes Pomodoro at `awayStart` via `beginSystemAway` (even though `engine.state` stays `.running`), and answering the away prompt follows `pomodoroAwayBehavior` cleanly (`.mergeTime` crediting can even complete a round into `.workOvertime`).
3. **Extending work (`+5 min`) during work or overtime:** Extends `targetDuration` so remaining jumps by 5 minutes (or 5 minutes from now if in overtime), re-arms `workDoneNoticed = false`, and updates `currentRoundEntryID` in place rather than double-counting.
4. **Closed-app & sleep-wake honesty:** `savedAt` prevents closed/crashed time from producing phantom completed rounds under `pauseWithSession`; a Pomodoro break expired past `longAwayCap` (`!ended.byPerson`) never auto-starts a next round unattended.
5. **Menu bar redraw efficiency:** `MenuBarDisplay` stays `Equatable`. In `.calmMinutes` mode with `goalRingAndTimerMark`, the menu bar redraws at most once per minute (and once per second only in the final 60s). In `.minutesAndSeconds` mode, 1 Hz updates are isolated to `MenuBarLabelView` and live leaf views observing `SessionClockModel`.
6. **Multiple rapid clicks / guards:** Calling `startPomodoro` while already running is a no-op; `canStartPomodoro` is `false` while `isOnBreak` or `hasUnresolvedAwayDecision`.
7. **Erase All Data:** `eraseAllData()` clears `activePomodoro`, empties `PomodoroLog` (`pomodoro-log.json`), and restores all Pomodoro preferences to defaults.

---

## 12. Calls Made in This Spec (Please Check While Reading)

These minor/architectural calls were settled to resolve edge cases cleanly without changing your core choices — let me know if you want any flipped:
- **Default menu bar layout:** `Pomodoro only` (matching your initial prompt), with all 3 other layouts immediately switchable in Settings and the popover quick menu.
- **Closed-app time on relaunch:** Under `Pause Pomodoro with session`, time while Daybook was quit/crashed is banked as paused (via `savedAt`) so a quit/crash never logs an unattended completed round; under `Keep ticking independently`, closed-app wall clock advances normally.
- **Standalone HID idle & expiration:** When running standalone with `Pause Pomodoro with session`, Pomodoro also pauses on HID idle (`idlePauseThreshold`) and lock/sleep, and clears stale `.systemAbsent` / `.workOvertime` / `.awaitingNextRound` states past `longAwayCap`.
- **Standalone + later auto-session:** A Pomodoro deliberately started standalone stays standalone even if an automatic or Activity-Rule session later starts in the background.
- **Ending Pomodoro during its break:** Clears the Pomodoro cycle while letting the active break finish naturally via its own `End Break` button.
- **Overtime work accounting:** Active work during `.workOvertime` (excluding pauses) updates `PomodoroRoundEntry.actualWorkSeconds` & `end` on exit so logged Pomodoro focus time stays honest against the underlying session.
- **Append-only `PomodoroLog` with time-overlap join & indefinite retention:** Keeps `PomodoroLog` decoupled from `OwedWork` session edits/splits while matching non-standalone rounds to session cards by stretch time overlap (so renames/splits never orphan badges), and retains entries indefinitely (with day-bucketed caching) so multi-year History never drops older Pomodoro data.
- **Early-stop logging threshold:** Rounds stopped or skipped early log only after `>= 60 seconds` of active work so accidental clicks don't pollute history.
- **Main window chrome when off:** Single compact timer icon button opening a quick-start popover (keeps toolbar width unchanged at all zoom levels).
- **Keyboard shortcuts:** `⌥⌘T` for Start/End Pomodoro and `⌥⇧⌘T` for Pause/Resume Pomodoro.

---

## 13. Left to the Builder

- Exact Swift file breakdown under `Sources/Core/`, `Sources/App/`, `Sources/Design/`, `Sources/Surfaces/`, and `Sources/Verification/` (following Daybook's extension-per-concern style and `keep_internals` list in `build.sh`).
- Exact SwiftUI subview composition, token choices, micro-copy polish (Australian English), and reduced-motion transitions.
- Sound asset choice for `pomodoroWorkEndSound` (calm native `NSSound` matching Daybook's aesthetic).
- Self-check suite design (appended to the end of `registeredTests` in `SelfTest+Registry.swift`) covering: Core state machine & `PomodoroPauseSpan` / `.mergeTime` crediting, pause-reason precedence, `+5 min` extension without double-logging, overtime pausing & finalisation, single-block vs repeating + long-break wrap, session switch rebinding (`replaceSession` / `switchAutomatically` / rename detach), unified `Take a Break` / `⌥⌘B` linking, all 4 menu bar modes × 2 formats × 2 icons, VoiceOver labels, break-reminder suppression policies, relaunch `savedAt` & standalone idle recovery, `PomodoroLog` persistence/corruption/caching/backup/erase, Story rail visibility/hiding & time-overlap card badges, Settings metadata/search/defaults, and `TZ=Europe/Berlin ./build.sh --check`.
