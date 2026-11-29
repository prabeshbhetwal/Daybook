# Daybook — Agent Index & Project Status

> **Read this file first.** It tracks the latest completed work (newest on top), verified test status, intentional design rules not to break, what is left to do, and links to every authoritative document in the repository.

---

## Current Snapshot

- **Branch:** `fix/full-audit-and-alignment` (rebased onto `origin/main`; never push to `main` or overwrite `/Applications/Daybook.app` unless explicitly asked)
- **Last verified build:** `./build.sh --check` → **`2028/2028 passed`** (zero warnings, staged cleanly)
- **Live-data guard hook:** `python3 .claude/hooks/guard-live-data.py --check` → **`ok: 38 cases`**
- **Quality status:** **Pass 1 (Stages 1–3) + Cross-Surface High-Severity Alignment + Pass 2 Full-Codebase Audit & Diff Re-Audit ALL COMPLETE AND VERIFIED**

---

## Latest Project Updates (Newest First)

### 2026-11-29 — Pass 2 Full-Codebase Audit, Diff Review & Remediation Complete (`2019/2019 passed`)
Re-audited the entire uncommitted diff, all 18 remaining Medium/Low cross-surface items (triaged against `PRODUCT.md` and `Sources/Verification/`), and ran a fresh Core/App/UI/Privacy/Tooling pass. Preserved intentional Daybook designs (closed-day frozen activity-goal snapshots, start-day `HistoryAppLens` attribution, minimum break-length floor) and fixed **26 verified issues**:
- **Pass 1B diff edge cases fixed (7):**
  - `SessionReport` live stretch now keys notes & row identity on stable `activeRecordID` and uses pause-aware `elapsedInStretch` (fixing non-focus `.unsorted` live stretches).
  - `liveReportSession(matching:)` preserves single-stretch vs. merged-thread scope and resolves to the latest running stretch on disjoint multi-stretch threads.
  - `yesterdayPerfectCache` now keys on `(day, dailyGoal, evidenceRevision, agentGoalRule, runningStart)`.
  - `currentStreak` / `bestStreak` now include pre-midnight days of cross-midnight live sessions so `store.streak` agrees with `streakDays`.
  - `historySearchHits` emits deterministic continuation hit IDs and `nil` (never `0.0`) `focusWorked` on paused-only continuation days.
  - `.running` `idleObserved >= longAwayCap` clamps `leftAt` above `sessionStartDate` and banked pauses so pauses are never double-subtracted.
- **Additional Core state-machine, DST & timezone bugs fixed (5):**
  - `archiveCurrentSession` holds any open second absence past `longAwayCap` before archiving on `stop()`/`.resetSession`.
  - `restore(.paused)` with `awayAtLaunch == false` preserves an earlier `snapshot.awayStart < pauseStart`.
  - `Rhythm.blocks` uses `SessionRecord.dayBounds` so midnight-skipping DST days (e.g. `America/Havana`) never spill 1h into tomorrow.
  - `(.paused, .overrideApplied)` now enforces `longAwayCap` and dispatches per-reason exit handlers.
  - `SessionArchive` & `AppUsageArchive` default to dynamic `Calendar.current` with live timezone-change cache invalidation (while honoring injected test calendars).
- **App, UI, caches, window navigation & midnight rollover fixed (6):**
  - Settings `"Open Ask"` now reopens/reveals the main window (`AppCoordinator.openAskFromSettings`).
  - Toolbar Settings gear & category editor always surface an already-open Settings window via `settingsOpenRequest` (`MainWindowModel` / `MainWindowView`).
  - `storyRailDayCache`, `focusByPurposeCache`, and `insightReadingCache` now include `liveSessionKey`, `agentGoalRule`, and `purposeOverridesDigest`.
  - `threadElapsed` clips running stretch to today, `updateTimeDrivenFigures` calls `refreshThread()` on day rollover, `sessionsToday` skips 0s-today overnight paused stretches, and `SessionStore` subscribes to `.NSCalendarDayChanged` for idle tracking-off rollovers.
  - `AwayFullPrompt.dismiss()` now guards its fade-out completion handler with a `generation` counter.
  - `refreshHistory(fully: false)` clears `historyTreeCache` when a cross-midnight live patch updates a non-today day (without bumping `historyIndexGeneration`).
- **Remaining verified cross-surface & UX-honesty bugs fixed (8):**
  - `Ask` `dayEvents` now includes active timed breaks (`engine.activeBreak`), and `askFirstStart` excludes non-focus and 0s-today paused sessions.
  - `recordLeisure` and `recordsBeats` now check `automationMode != .off` instead of raw masked `autoSessionsEnabled`.
  - `On this Mac` (`macTile`) and `Time of day` (`rhythmBlocks`) use hands-on `agent: .youOnly` focus so quiet agent time never corrupts app-use breakdowns.
  - `PopoverGoalsCard` uses `Tokens.duration` (matching `StoryRail`).
  - `FirstRun` welcome tour aligned with actual Step Away, auto-starts, 7-page Settings, and idle finish state.
  - `Settings › Breaks` `"When a break ends"` stays enabled for manual breaks when automatic reminders are off.
  - `Settings` help/labels updated for `Use on-device AI`, `Confirmations`, `Privacy › Storage` (manual iCloud backups), `SplitOffer.sentence` (non-focus categories), and `correctionScopeNote` (restructure Undo).
  - `endWatchingPause` now enforces `minimumRecordedSession` alongside `breakThreshold`.
- Added 8 regression checks (#2012–#2019) in [Sources/Verification/Pass2AuditChecks.swift](Sources/Verification/Pass2AuditChecks.swift) and updated [README.md](README.md).

### 2026-11-29 — Cross-Surface Logic & UX-Coherence High-Severity Fixes (`2011/2011 passed`)
- Fixed all 12 High-severity cross-surface contradictions while preserving intentional designs (Story card `"I'm Back"` calling `endAway()`, expired pause automation gate, `Step Away`/Break beat & tab-read privacy, `Stop session after` when idle-pause is `Never` + Settings conflict notes, honest `Record app use` notes, `Awards` before History, live streak bars, live & day-clipped `SessionReport`, focus session counts excluding non-focus, `wasPerfectDay` / `Perfect week` requiring `dailyGoal`, deduplicated multi-day thread counts, day-clipped History Search & Ask clips).
- Added 8 regression checks (#2004–#2011) in [Sources/Verification/CrossSurfaceAlignmentChecks.swift](Sources/Verification/CrossSurfaceAlignmentChecks.swift).

### 2026-11-29 — Full Codebase Audit Stages 1–3 Completed (`2003/2003 passed`)
- **Stage 1 (#1989–#1995):** Core state-machine, concurrency, retain cycle, lifecycle & redraw fixes ([AuditStage1Checks.swift](Sources/Verification/AuditStage1Checks.swift)).
- **Stage 2 (#1996–#1997):** `AppUsageArchive` O(N+M) replay/checkpointing, `DayIndex` usage, `@Published` equality guards, bounded `NSCache`, hot-path deduplication ([AuditStage2Checks.swift](Sources/Verification/AuditStage2Checks.swift)).
- **Stage 3 (#1998–#2003):** `.agent` counterfactual fixes, `Int(exactly:)` guards, timezone invalidation, `removeAll()`, cache keys, `build.sh`/scripts/`guard-live-data.py`/`check.yml` hardening, and docs sync ([AuditStage3Checks.swift](Sources/Verification/AuditStage3Checks.swift)).

### 2026-11-29 — Initial Focus Timer & Stretch Accounting Fixes (`1988/1988 passed`)
- Restored live `com.prabesh.daybook` away thresholds (`900` / `14400`); fixed pause-aware day clipping and per-stretch detail isolation ([StretchAccountingChecks.swift](Sources/Verification/StretchAccountingChecks.swift)).

---

## What Is Left To Do

1. **Optional Non-Host Timezone Verification (recommended before shipping):**
   - Run `TZ=Europe/Berlin ./build.sh --check` or `TZ=UTC ./build.sh --check` to mirror GitHub CI's UTC runner.
2. **Deferred Larger Architectural Improvements (not bugs; do only when explicitly scoped):**
   - Split 1 Hz clock properties (`elapsed`, `todayTotal`, `breakCountdown`, `breakRemaining`) out of `SessionStore` into a dedicated `SessionClockModel` to eliminate 1 Hz main-window SwiftUI invalidation.
   - Move `awayDecisions` out of `fc.state` (`UserDefaults`) into an append/journal file to avoid 100 KB+ `cfprefsd` IPC on app activations.
   - Refresh `DESIGN.md` references to the old 5-group Preferences sheet and removed `Insights` workspace.
   - Product decision (if ever revisited): whether closed past-day `activityTargets` (currently frozen in `goalResultsByDay`) should ever reconcile with live post-midnight category edits.
3. **Shipping (only when explicitly requested by the user):**
   - Review `git diff`, create clean commits on the feature branch, open PR / merge to `main`, and run `scripts/release.sh` only when asked.

---

## Intentional Design Rules (Do Not Break)

- **D5 work-app pause resume:** Switching to a `.work` app intentionally resumes `.paused(.manual)` and `.paused(.away)` within `longAwayCap` (`SelfTest+WakeActivation.swift`). Only auto-starting a *new* session past `longAwayCap` requires `automationMode == .legacyHeuristic`.
- **Break beats:** During `.paused(.onBreak)`, 30s beats intentionally continue with `.paused` presence while app switches are deferred (`ActivityEvidenceRecordingChecks.resumeMovesToTheFrontApp`). Only browser-tab reads are suppressed during breaks; `Step Away` stops both.
- **Honest goal credit:** Daily/category goals intentionally require recorded app use (`FocusedActiveTime`).
- **Start-day `HistoryAppLens` attribution:** Documented and enforced by `HistoryAppLensChecks.lensEdges` & `HistoryLensFactChecks.calendarFacts`.
- **Minimum recorded break length:** `SessionStore+BreakActions` intentionally floors custom breaks to `minimumRecordedSession` (`BreakRhythmLengthChecks.buttonAgreesWithStart`).
- **Frozen closed-day activity goals:** `activityTargets(on:)` intentionally reads saved `goalResultsByDay` for past days (`ReleaseReviewChecks`, `GoalDayResultsChecks.recorderAcrossMidnight`).
- **Self-check registry numbering:** Always append new suites to the **end** of `registeredTests` in [SelfTest+Registry.swift](Sources/Verification/SelfTest/SelfTest+Registry.swift).
- **Live data & `/Applications/Daybook.app`:** Never touch `~/Library/Application Support/Daybook/`, `com.prabesh.daybook`, or `/Applications/Daybook.app` without explicit user permission.

---

## Repository Map

| Document | Purpose |
|---|---|
| [INDEX.md](INDEX.md) | **Start here** — latest progress log, verified status, remaining tasks |
| [CLAUDE.md](CLAUDE.md) | Build commands, layer rules (`Core → App → Design/Surfaces`), self-check conventions |
| [PRODUCT.md](PRODUCT.md) | Product purpose, user promise, design principles, anti-references |
| [DESIGN.md](DESIGN.md) | Visual design tokens, layout, and interaction guidance |
| [README.md](README.md) | Architecture overview, feature map, storage layout |
| [docs/usage.md](docs/usage.md) | User-facing reference for every surface, shortcut, and setting |
| [docs/reviews/2026-11-29-full-audit-and-remediation-log.md](docs/reviews/2026-11-29-full-audit-and-remediation-log.md) | Detailed Pass 1 + Cross-Surface + Pass 2 audit findings, file-by-file fixes, and verification log |
