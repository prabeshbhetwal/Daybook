# Daybook — Ponytail Audit & Optimization Report (2026-11-29)

> Generated using **Ponytail** (`DietrichGebert/ponytail`, installed in `~/.agents/skills/ponytail*`).  
> **Scope:** Full repository on `fix/full-audit-and-alignment` (rebased onto `origin/main` `e1d546b`, including newly merged PRs #133–#135: Agent Hand-Off & Together Lane).  
> **Assumed load:** 1 person running Daybook 10–14 hours/day on one Mac for 1–3 years (~3,000–5,000 sessions, ~50,000–200,000 app-usage records, ~100,000+ 30s beats, ~500–1,500 corrections, 1 Hz live ticker).  
> **Baseline:** 493 production Swift files (72,632 LOC) + 436 verification files (71,614 LOC) = 144,246 Swift LOC; 13 MB shipping binary; `2028/2028` self-checks passing.

---

## Must Fix (Bugs, Data Loss & Real-Load Freezes)

### 1. Hand-off's unattended limit immediately unpauses itself on the exact same tick (`PRs #133–#135`)
- **Locations:** `Sources/App/SessionStore+Presence.swift:142,179-182`, `Sources/Core/SessionEngine+HandOff.swift:41-49`, `Sources/Core/QuietSampler.swift:58-74`, `Sources/Core/SessionEngine+PausedTransitions.swift:184-189`
- **What this is:** When you hand a session to your AI agent, it is supposed to stop automatically when the unattended limit (default 1h) is reached.
- **Problem:** `observeHandOff` enters `.paused(reason: .idle)` at the limit, and on that **exact same 1-second tick** `quietSampler` emits `.idleObserved(seconds: ...)` (e.g., 60s since the last agent ping, or 1800s if `idlePauseThreshold = Never`). Because `SessionEngine+PausedTransitions.swift:184` checks `seconds < store.idlePauseThreshold` instead of `seconds < FocusConstants.awayDebounce`, it immediately calls `endIdlePause()` and resumes `.running` in the **You** lane with nobody at the Mac.
- **Fix:** Change `seconds < store.idlePauseThreshold` to `seconds < FocusConstants.awayDebounce` at `PausedTransitions.swift:184`, and reset `quietSampler` (`quietSampler.noteInput()`) when `observeHandOff` transitions to `.paused(.idle)`.
- **If we skip it:** Under default settings (or `idlePauseThreshold = Never`), the unattended hand-off cap never actually stops the session.

### 2. Switching back into the agent's own app gets miscounted as `"at once"` shared time (`PRs #133–#135`)
- **Locations:** `Sources/App/AppCoordinator.swift:598`, `Sources/App/SessionStore+AgentLane.swift:22-27`, `Sources/Core/SessionEngine+AgentLane.swift:63-74`
- **What this is:** Tracks when an AI agent works in the background while you work in a *different* app (`alongside` / `"at once"`).
- **Problem:** If you work in VS Code (the agent's app) for 4 minutes while hooks ping, then glance at Safari for 2 seconds, `noteAgentAlongside` bridges the 4-minute gap from before and marks all 4 minutes spent inside VS Code as `"at once"` shared time — contradicting Daybook's rule that time in the agent's own app is yours.
- **Fix:** Record `lastAlongsidePing` only when a ping arrives while `front != agentApp`, and refuse to extend an `alongside` span across a period where `front == agentApp`.
- **If we skip it:** Normal coding with occasional browser glances inflates the `"Agent · at once"` lane with your own hands-on coding time.

### 3. Relaunching while handed off breaks locks, raises mid-hand-off away prompts, and drops app/floor state (`PRs #133–#135`)
- **Locations:** `Sources/Core/SessionEngine+Restore.swift:53-54,220-239`, `Sources/Core/SessionEngine+HandOff.swift:85-101`, `Sources/Core/SessionEngine+AgentLane.swift:47-49`, `Sources/Core/SessionEngine+Transitions.swift:116-123`
- **What this is:** Restores a handed-off session after a quit or crash, and protects declared hand-off time from idle backdating.
- **Problem:**
  1. `restore(from:awayAtLaunch: true)` calls `restoreHandOff` even when the Mac is locked, leaving `isHandedOff == true` behind the lock screen and blocking `resolveAway()`.
  2. An unlocked relaunch with `breakThreshold <= gap <= 5m` raises `.awaitingUserDecision` mid-hand-off with `handOffSince != nil`.
  3. Immediate relaunch (`start == end == savedAt`) clips away the zero-length declared span before `restoreHandOff` reads its `app`; and `handOffClosedAt` isn't restored (nor included in `Transitions.swift:121`'s `longAwayCap` floor), so a subsequent idle pause/cap can erase the declared hand-off.
- **Fix:** Don't resume hand-off when `awayAtLaunch == true`; bank short restart gaps during hand-off as pauses instead of `resolve(away:)`; read `app` from `snapshot.agentSpans` before clipping; include `handOffClosedAt` and declared span ends in the `floor` computation.
- **If we skip it:** A crash, update restart, or lock during hand-off either freezes away resolution or erases declared agent work.

### 4. Hand-off lifecycle leaks across `pendingDwell`, `stop()`, `startBreak()`, `resetSession`, delayed ticks & `FocusedActiveTime` (`PRs #133–#135`)
- **Locations:** `SessionEngine+HandOff.swift:13-49`, `SessionEngine+Transitions.swift:26-33,84-95`, `SessionEngine+SessionControl.swift:73-94`, `SessionEngine+Break.swift:29-60`, `SessionEngine+AgentLane.swift:37-43`, `SessionStore+Presence.swift:114-142`, `FocusedActiveTime.swift:96-106`
- **What this is:** Starting, ticking, pausing, archiving, and goal-crediting a handed-off or `isAlongside` session.
- **Problem:**
  - A pending distraction dwell isn't cancelled on `handOff`, killing the hand-off 20s later.
  - `stop()`/`startBreak()`/`resetSession` don't close/extend the open declared span before archiving (losing recent seconds and leaving `handOffSince != nil` while idle).
  - Delayed ticks check `lastInput` before `agentUnattendedLimit`, crediting time past the cap; `applyPresenceObservation` discards `.active(since:)`, trimming the 30s grace window to 25s.
  - `FocusedActiveTime.swift:97-104` sums `handsOn` + `isAlongside` instead of taking their union, letting a record's cap donate phantom credit to another record's untrusted pause.
- **Fix:** Cancel dwell & guard `!isHandedOff` on break dwells; extend declared span in `agentSpansSoFar` and clear `handOffSince` on `.idle`/`startBreak`/`resetSession`; check `agentUnattendedLimit` before `lastInput`; pass `observation`'s `since` into `observeHandOff`; union `handsOn` and `agentPart` in `FocusedActiveTime`.
- **If we skip it:** Hand-off can unexpectedly cancel, lose seconds on stop/break, over-credit past its limit, or inflate daily goals.

### 5. Opening History at 1–3 years freezes the main thread (219M+ usage scans + 2.7B correction iterations)
- **Locations:** `Sources/Surfaces/History/HistoryJournalRail.swift:148-167`, `Sources/App/SessionStore+InsightRange.swift:92-121,178-187`, `Sources/App/StoryDayProjection.swift:196`, `Sources/Core/AppUsage.swift:263`
- **What this is:** Builds the History inspector rail's summary facts (categories, best window, goal rates, top apps) when History opens.
- **Problem:** `insightReading` builds a full `StoryDayProjection` for up to **1,095 days** even though the rail only needs summary facts. That thrashes the 96-day projection cache and 8-day `DayIndex`, scanning 200k usage records 1,095+ times and scanning all sessions × all corrections for every day — repeating every minute and every app switch while History is open.
- **Fix:** Compute `InsightRangeFacts` directly from one day-bucketed pass over records and usage within the range instead of building full `StoryDayProjection`s for every historical day.
- **If we skip it:** After 1–3 years of daily use, opening History hangs the UI for multiple seconds on every open, app switch, and minute tick.

### 6. Opening Awards while a session is running freezes at 1 Hz (~400M ops/sec on main thread)
- **Locations:** `Sources/Surfaces/Awards/AwardsView.swift:115`, `Sources/App/SessionStore+Awards.swift:13-55`, `Sources/App/SessionStore+Goals.swift:117-121,155-170`
- **What this is:** Computes badges (`awardFacts`, `goalAwards`) shown in the Awards sheet.
- **Problem:** `store.awards` has no cache, and `currentAwardDays` requires `engine.state == .idle`. Every single second while a session runs, `AwardsView` re-runs `HistoryStats.build` over 200k usage records, calls `focusedActiveSeconds` 1,095+ times (thrashing the 8-day `DayIndex`), and re-decodes `fc.goalResultsByDay` from `UserDefaults`.
- **Fix:** Cache `(awardFacts, goalAwards)` keyed on `(evidenceRevision, dailyGoal, agentGoalRule, goalResultsVersion, minuteIfRunning)`, compute per-day credit in one single bucketed pass, and pass that map into `GoalDayResults.awards`.
- **If we skip it:** Opening Awards mid-session pegs a CPU core and makes the sheet unresponsive on multi-year history.

### 7. Today Story does O(C × N) correction scans, 400k usage scans & 2× disk `readdir` every second
- **Locations:** `Sources/App/SessionStore+StoryDetails.swift:225-234`, `Sources/App/SessionStore+Story.swift:136-175`, `Sources/Core/BeatArchive.swift:94-104`, `Sources/App/StoryDayProjection.swift:156-174`
- **What this is:** The primary screen users keep open all day while working.
- **Problem:** Every 1 second while a session runs: (1) `storyTimelineItems` loops over all historical corrections × all 5,000 sessions before checking whether a correction belongs to today; (2) `storyUsageBreakdown(on:)` scans the unrestricted 200k usage array twice; (3) an open running card calls `contentsOfDirectory` on 90 beat files twice/sec; (4) `StoryDayProjection` rebuilds `stats.timeline(for: day)` once per session instead of once per day.
- **Fix:** Pre-filter corrections by today's `moment` thread IDs; restrict `storyUsageBreakdown` to `interval`; cache `BeatArchive.dayNames`; compute `stats.timeline(for: day)` once per projection and cache running `sessionActivity` on `BeatArchive.revision`.
- **If we skip it:** Continuous background battery drain and sluggishness on Today as history grows.

### 8. Transient file-read I/O error destructively moves healthy history aside as "corrupt" (5 stores)
- **Locations:** `Sources/Core/AppUsage.swift:449-453`, `Sources/Core/DecisionHistory.swift:83-98`, `Sources/App/CorrectionsStore.swift:20-33`, `Sources/App/AILabelStore.swift:21-29`, `Sources/App/LeisureStore.swift:24-39`
- **What this is:** Startup loading of local JSON history files.
- **Problem:** Unlike `SessionArchive` (which opens read-only when `Data(contentsOf:)` fails), these 5 stores catch read errors and JSON corruption together and call `UnreadableFile.setAside`, moving an intact file to `*-corrupt-*.json` and resetting the store to empty. Four of the five have no recovery path, so subsequent writes replace the file with an empty store.
- **Fix:** Separate `Data(contentsOf:)` from `JSONDecoder().decode` in all 5 stores (matching `SessionArchive.swift:244-253`); on read error, stay read-only without calling `setAside`.
- **If we skip it:** A temporary permission glitch or filesystem hiccup at launch hides intact history from the app.

### 9. `endDeclaredAway` writes stretch and `"Away"` rest in two separate writes (crash loses `"Away"` rest)
- **Location:** `Sources/Core/SessionEngine+Pauses.swift:120-125`
- **What this is:** Returning from a long `Step Away` archives the prior stretch and records an `"Away"` rest.
- **Problem:** Writes the stretch first, then writes the `"Away"` rest in a second archive write. A crash between the two writes leaves `activeRecordID` in `sessions.json`, so relaunch goes `.idle` and permanently drops the `"Away"` rest.
- **Fix:** Pass `alongside: awayRestRecord` into `archiveCurrentSession(endingAt: began, alongside: rest)` (matching `SessionEngine+Break.swift:102`).
- **If we skip it:** A crash right when clicking `"I'm Back"` loses the recorded Away break.

### 10. `MXMaster4Link` async HID cancel use-after-free hazard + `SpeechDictation.start()` missing `isBusy` guard
- **Locations:** `Sources/App/MXMaster4Link.swift:127-140`, `Sources/App/SpeechDictation.swift:58-64`
- **What this is:** Mouse haptic HID listener teardown and voice dictation start.
- **Problem:** `MXMaster4Link` registers `Unmanaged.passUnretained(self)` for HID callbacks without retaining `self` in `IOHIDDeviceSetCancelHandler`, risking a dangling-pointer crash if deallocated while a report is queued. `SpeechDictation.start()` lacks `guard !isBusy else { return }`.
- **Fix:** Capture `self` in the cancel handler (`let kept = self; ... { _ = kept; ... }`), and add `guard !isBusy else { return }`.
- **If we skip it:** Potential crash on HID teardown or leaked audio tap if `start()` is called directly while listening.

---

## Should Fix (Hot-Path Efficiency, Data-Safety Polish, Growth Cliffs & Dead/Duplicate Code)

### 11. App-switch / 5-second background CPU spikes (`storyRailDay`, `AppUsageSnapshot`, `BreakReminder`, `evaluateRewards`)
- **Locations:** `SessionStore+StoryRailDay.swift:44`, `AppUsage.swift:170-206,352-354`, `BreakReminder.swift:123-136`, `AppCoordinator.swift:249,374`
- **Problem:** `storyRailDay` passes unrestricted 200k usage 8+K times on every app switch; `AppUsageSnapshot` re-filters and re-hashes 200k UUIDs on every app switch; `BreakReminder` scans 200k records every 5s; `evaluateRewards` recomputes full `DailyGoal.progress()` on app switches.
- **Fix:** Restrict `storyRailDay` snapshot to `day`; update `AppUsageSnapshot` incrementally; scan backwards from the end in `BreakReminder`/`recentCoverage`; reuse `store.goal` in `evaluateRewards`.

### 12. Multi-year storage & per-tick mutation cliffs (`goalResultsByDay`, `SessionMetadataArchive`, `MachineEventLog`, `correction-history.json`, `LeisureStore`)
- **Locations:** `PersistenceStore.swift:400-406`, `SessionMetadataArchive.swift:82-101,249-278`, `MachineEventLog.swift:87-101`, `DecisionHistory.swift:54-63,146-163`, `LeisureStore.swift:17-57`
- **Problem:** `fc.goalResultsByDay` grows unbounded in `UserDefaults` with zero in-memory cache; every 1-min battery tick deep-copies & deep-compares all 5,000 `SessionMetadata` entries; `MachineEventLog.append` does O(N log N) sort + 2× `reach` rebuild on every lock/wake; `DecisionHistory` embeds 4 copies of full `awayDecisions` per edit.
- **Fix:** Cache `goalResultsByDay` in memory (and later move off `UserDefaults`); maintain `observationOwners` index in `SessionMetadataArchive`; O(1) append fast-path in `MachineEventLog`; binary-search `LeisureStore`; store deltas in `DecisionHistory.Transaction`.

### 13. Remaining write-order & silent-error gaps (`PersistenceStore`, `retireAILabel`, `MachineEventLog`, `BreakLog`/`AmbientPowerLog`)
- **Locations:** `PersistenceStore.swift:184-913`, `SessionStore+AILabels.swift:172-182`, `MachineEventLog.swift:62-93`, `BreakLog.swift:126-243`, `AmbientPowerLog.swift:44-68`
- **Problem:** `automaticActivityRecord` deletes stored data if encoding a non-nil value throws (14 other setters silently swallow encode errors); `retireAILabel` writes `ai-labels.json` without rolling back if `sessions.json` rewrite fails; `MachineEventLog.append` adds unencoded events to memory; `BreakLog`/`AmbientPowerLog` mutate memory when permanently read-only (`loadFailure != nil`).
- **Fix:** Add logged `encode` helper in `PersistenceStore`; roll back `labels.book` on `rewrite` failure; append only encoded events in `MachineEventLog`; guard `loadFailure == nil` and prune local copy before write in `BreakLog`.

### 14. Strictly zero-caller dead code (~210 prod lines deletable with zero risk)
- **Locations:** `Sources/App/ProcessLookup.swift` (22 lines), `Sources/Design/Components/ScopePills.swift` (49 lines), `Sources/Surfaces/Review/ReviewView.swift` + `enum ReviewSection` in `MainWindowModel.swift:61-65` (17 lines), write-only `@Published` vars & dead methods in `SessionStore+Dashboard.swift`, `SessionStore+History.swift`, `SessionStore+Review.swift`, `SessionStore+Insights.swift`, `HistoryDayList.swift`, `PersistenceStore.swift:42` (~120 lines).
- **Fix:** Delete outright. Zero callers anywhere in `Sources/`, `Verification/`, `build.sh`, or `scripts/`.

### 15. Dead legacy `Review`, `Dashboard`, and `SummaryText` production read-models (~1,085 prod lines + 28 unused `@Published` vars) *(Product/Test confirmation recommended)*
- **Locations:** `Sources/App/SessionStore+Review.swift` (~310 lines), `Sources/App/SessionStore+History.swift` (`rebuildDashboard` legacy fields), `Sources/Core/TimelineLayout.swift` (136 lines), `Sources/Core/SummaryText.swift` (305 lines), plus ~110 lines of verification-only helpers.
- **Problem:** Zero views in `Sources/Surfaces/` read these 28 `@Published` properties, yet `rebuildReview` and `rebuildDashboard(liveOnly: true)` still compute `PeriodStats.rollup`, `TimelineLayout`, `focusQuality`, and `insights` on refreshes/ticks.
- **Fix:** Stop computing dead fields in `rebuildDashboard`/`rebuildReview` immediately, and (with user approval) delete the dead models and their legacy tests.

### 16. 50.4% of the shipping 13 MB release binary is compiled test/snapshot/fixture code *(Packaging confirmation recommended)*
- **Locations:** `build.sh:232-265`, `scripts/release.sh:99-130`, `Sources/App/DaybookApp.swift:10-26`
- **Problem:** All 435 files in `Sources/Verification/` (71,505 LOC), `Sources/SelfTest.swift` (109 LOC), and 13 snapshot/gallery/fixture files (2,040 LOC) — **73,654 lines total (50.4% of the binary)** — are compiled into the public release `.dmg`/`.zip`.
- **Fix:** Gate `--selftest`/`--snapshot`/`--gallery` behind `-DDAYBOOK_VERIFICATION` for `--check`/`--test`/`--dev` builds, and ship clean production binaries in `scripts/release.sh` (**~13 MB → ~6–7 MB**, ~2× faster non-test builds).

### 17. Repeated helper boilerplate & raw `DateFormatter()` allocations (~330 lines mergeable)
- **Locations:** 7 duplicate `AppRank` accumulation/sort loops; 2 verbatim floating `NSPanel` controllers (`ActivityEditorPanel` / `CategoryEditorPanel`); 4 raw `DateFormatter()` allocations bypassing `DateFormats` (`HistoryStats.swift:104-115`, `SessionStore+HistoryFind.swift:52-54`); duplicate `forEachHour` (`HistoryAppLens.swift:289`); 3 identical versioned JSON sidecar stores (`CorrectionsStore`, `LeisureStore`, `AILabelStore`); 20+ repeated day-cursor loops.
- **Fix:** Consolidate into shared helpers (`AppRank.ranked`, `FloatingEditorPanel`, `DateFormats.isoDay`, `HourlyWork.forEachHour`, `VersionedJSONFile`, `Calendar.forEachDay`).

---

## Nice to Have

### 18. Cache `AppIcon.icns` in `build.sh` & split 1 Hz `SessionClockModel` out of `SessionStore`
- **Locations:** `build.sh:288-315`, `Sources/App/SessionStore.swift` (86 `@Published` vars)
- **Problem:** `build.sh` runs 11 `sips` + `iconutil` calls on every build (even `--check`, which deletes the staged bundle); `SessionStore` mixes 1 Hz timer ticks with archive/UI state, invalidating every main-window view once per second.
- **Fix:** Cache `.build/AppIcon.icns` keyed on `Assets/AppIcon.png` hash; eventually extract `SessionClockModel: ObservableObject` for the 6 ticking properties.

---

## Ponytail Debt Ledger (`/ponytail-debt`)

13 existing `shortcut:` / `ponytail:` markers found in code (`1` in `docs/plans/` excluded):
- `Sources/App/NameSuggester.swift:64` — cache never trimmed. *ceiling:* 2 days of sessions. *no-trigger*
- `Sources/App/NoteWriter.swift:26,32,36` (3 markers) — caches never trimmed. *ceiling:* ~0.5 KB/request. *upgrade:* cap if memory ever matters.
- `Sources/Core/DailyGoalList+Site.swift:9` — site limits not offered/counted. *upgrade:* add when gate opens.
- `Sources/Core/NoteFactsBuilder.swift:9` — true 00:00 start indistinguishable from midnight-clipped start. *upgrade:* carry unclipped start on `DaySession`.
- `Sources/Core/NoteNumberWords.swift:6` — `"and"`, `"dozen"`, ordinals unread. *no-trigger*
- `Sources/Core/SearchQueryGrammar.swift:133` — `"thus"` treated as word, not Thursdays. *no-trigger*
- `Sources/Core/UnreadableFile.swift:11` — 100 same-second collision cap. *no-trigger*
- `Sources/Surfaces/FixtureFactory+HistoryFront.swift:8` — fixture clipping note. *no-trigger*
- `Sources/Surfaces/History/HistoryDayChart.swift:26` — 1 bar/day thins past 1 year. *ceiling:* 1 year of record. *no-trigger*
- `build.sh:412,414` (2 markers) — SIGKILL lockfile & per-checkout lock. *no-trigger*

*(13 code markers, 8 with no explicit upgrade trigger.)*

---

## Verdict & Remediation Status

- **Implemented & Verified (`fix/ponytail-audit-optimizations`, `2035/2035 passed`, 0 warnings):**
  - **#1–#4** (Agent Hand-Off unattended limit pause stability, agent-app `alongside` isolation, `awayAtLaunch`/short-gap/immediate-relaunch/`pauseFloor` restore, dwell/break/delayed-tick/stop lifecycle & `FocusedActiveTime` union).
  - **#5–#7, #11** (single-pass `insightRangeFacts`, cached bucketed `awardFacts`/`goalAwards`, pre-filtered Today Story corrections & restricted usage intervals, shared `dayTimeline` in `StoryDayProjection`, cached `BeatArchive.dayNames()`, zero-200k-Set `AppUsageSnapshot.overlay`, `endOrdered` reverse scans in `BreakReminder` / `recentCoverage`, reused `store.goal` in `evaluateRewards`).
  - **#8, #10, #12–#13** (read-only transient I/O across all 5 stores without calling `setAside`, `MXMaster4Link` cancel-handler `self` retention, `SpeechDictation.start()` `isBusy` guard, raw-data-keyed `goalResultsByDay` cache, O(1) `observationOwners` & single-entry power commits in `SessionMetadataArchive`, O(1) in-order `MachineEventLog` append + encoded-only append, binary-search `LeisureStore`, `loadFailure` guards on `BreakLog`/`AmbientPowerLog`, logged `encodeAndStore` & non-destructive `automaticActivityRecord` setter).
  - **#14, #17, #18a** (deleted strictly zero-caller files `ProcessLookup.swift`, `ScopePills.swift`, `ReviewView.swift`, `enum ReviewSection`; cached `DateFormats.isoDay`; SHA-256 cached `AppIcon.icns` in `build.sh`).
  - Added 7 regression checks (`#2029–#2035`) in `Sources/Verification/PonytailAuditChecks.swift`.
- **Intentionally Preserved (Not Changed):**
  - **#9 (`endDeclaredAway` two-step rest write):** Verified intentional — `RecoveryRetryChecks` (#600 & #602) explicitly requires that a refused `Away` rest still archives the work stretch without setting `awayDecisionError` and retries via `pendingRests` on the next `Stop` / relaunch.
  - **`retireAILabel` write order (#13 sub-item):** Verified intentional per inline comment (`SessionStore+AILabels.swift:170-171`) so retrying after a failed `rewrite` passes the label guard.
- **Implemented & Verified in Follow-Up Pass (`refactor/lean-binary-and-clock-model`, `2036/2036 passed`, release binary `7.0M`):**
  - **#15:** Deleted dead `SummaryText.swift` (305 lines) and removed `@Published` from 29 legacy Dashboard/Review properties on `SessionStore` (retaining read-only access for legacy verification tests while eliminating all dead SwiftUI broadcasts).
  - **#16:** Gated `--selftest`/`--snapshot`/`--gallery`/`--fixture-window` behind `-DDAYBOOK_VERIFICATION`, added `--release` to `build.sh`, wired `scripts/release.sh` and `.github/workflows/check.yml` (`13M → 7.0M`, `-46%`).
  - **#18b:** Extracted `SessionClockModel: ObservableObject` for all 9 live 1 Hz clock/countdown properties, keeping forwarding accessors on `SessionStore` and wiring only live-clock leaves (`MenuBarLabelModel`, `StorySessionControl`, `FocusHero`, `FocusBreakViews`, `FocusBreakLine`, `DayStory` running card). Added 2 regression checks (`#2035–#2036`) in `Sources/Verification/LeanArchitectureChecks.swift`.
- **Not checked:** Runtime Instruments (`Time Profiler` / `Allocations`) profiling on a live 3-year dataset; UI snapshot visual diffs; Sparkle signing/notarization flow with real Keychain credentials.
