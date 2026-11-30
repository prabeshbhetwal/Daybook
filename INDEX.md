# Daybook — Agent Index & Project Status

> **Read this file first.** It tracks the latest completed work (newest on top), verified test status, intentional design rules not to break, what is left to do, and links to every authoritative document in the repository.

---

## Current Snapshot

- **Branch:** `feat/ask-daybook-harness-polish` (PR #147 alongside PR #146 `feat/hybrid-nested-timeline-tree`, targeting **v1.5.0**; never push to `main` or overwrite `/Applications/Daybook.app` unless explicitly asked)
- **Latest released version:** **v1.4.2** (build `23`, published on GitHub Releases & Sparkle `appcast.xml`)
- **Last verified builds:**
  - `./build.sh --check` → **`2048/2048 passed`** across PR #146 (`+2`) + PR #147 (`+3`) (zero warnings, staged cleanly)
  - `./build.sh --release --check` → **passed, `7.2M` shipping binary** (zero warnings, strict `codesign`)
- **Live-data guard hook:** `python3 .claude/hooks/guard-live-data.py --check` → **`ok: 38 cases`**
- **MCP tooling:** [.mcp.json](.mcp.json) configured with `apple-docs` (`1.0.26`) and `context7` (`4.9.1`)
- **Quality status:** **v1.4.2 Released + Hybrid Nested Timeline Tree (PR #146) + Ask Daybook Deep Harness Overhaul (PR #147) Ready for v1.5.0**

---

## Latest Project Updates (Newest First)

### 2026-11-30 — Ask Daybook Deep Harness Overhaul & One-Click Setting Offers (PR #147)
- **Fixed duration-vs-end-time confusion:** `AskSessionLine` (`AskRequest.swift`) and `AskFacts.sessions` (`AskFacts.swift`) now emit explicit clock spans with duration labels (`from 12:46pm to 6:54pm (worked 4h 25m)`), stopping the on-device 3B model from reading durations like `4h 25m` as clock times like `4:25pm`.
- **Fixed live `appTime` contradiction & added visit timestamps:** `SessionStore.askAppTime` (`SessionStore+Ask.swift`) no longer appends the false running-session exclusion note, counts active running sessions in parity with `appLens`, splits `during focus` vs `outside sessions`, and includes exact timed `visits` for single-day queries.
- **Full Daybook knowledge, settings read, and safe setting-change offers:** Added `daybookGuide` (`AskDaybookGuide.swift`) and read-only `proposeSettingChange` (`AskSettingCatalog.swift`, `AskSettingOffer.swift`) + interactive `AskSettingOfferCard` (`AskTurnView.swift`) with Apply/Undo for 30+ safe reversible settings + per-app categories, and `.openSettings(section)` navigation cards for system/privacy/complex settings.
- **Hardened Daybook-only instructions & anti-repetition:** Updated `AskModel.instructions` to enforce Daybook-only scope, explicitly distinguish App time vs Focus time vs Goal credit, and forbid verbatim follow-up repetition. Added 3 checks in [AskHarnessPolishChecks.swift](Sources/Verification/AskHarnessPolishChecks.swift).

### 2026-11-30 — Hybrid Nested Timeline Tree on Today Spine (PR #146)
- Added pure `SessionChronologyTree` ([SessionChronologyTree.swift](Sources/Core/SessionChronologyTree.swift)) coalescing rapid `< 4m` category hops into expandable `quickHops` without losing seconds or crossing breaks/gaps, plus [SessionChronologyTreeView.swift](Sources/Surfaces/Today/SessionChronologyTreeView.swift) rendering clickable category filter pills on the session card and Claude-sidebar curved nested branches directly on the Today spine.
- Added pure presentation pass `DayStory.nestingMidSessionBreaks` in [DayStory.swift](Sources/Surfaces/Today/DayStory.swift) so mid-session Watching breaks sit in place inside the session's chronological tree while preserving full `StoryBreakRow` actions and Undo. Added 2 checks in [SessionChronologyTreeChecks.swift](Sources/Verification/SessionChronologyTreeChecks.swift).

### 2026-11-30 — Released Daybook 1.4.2 (Build 23)
- Merged **PR #143** (away-time credit Undo after stretch detach) and **PR #144** (inline title & category editor directly beneath session title), then published **v1.4.2** (`PR #145`, tag `v1.4.2`, `b30c106`, `Daybook-1.4.2.zip` `6.12 MiB`, live Sparkle build `23`).

### 2026-11-30 — Inline Title & Category Editor Directly Beneath Session Title
- Moved `SessionEntryCard`'s inline rename and category editor in [DayStory.swift](Sources/Surfaces/Today/DayStory.swift) out of the bottom `actions` row into `inlineEditor` directly beneath the session title header (above the divider and `Apps so far` / `Phases` breakdown), so clicking the pencil icon edits right next to the title.

### 2026-11-30 — Keep Away-Time Credit Undoable After Stretch-Scoped Detach (`2043/2043 passed`)
- **Root cause:** Detaching an archived stretch onto a fresh `effectiveThreadID` in `SessionStore.applyCorrection` (or re-attaching it on `undo(_:)`) left `SessionEngine.awayDecisions` (`receipt.threadID` and `receipt.expectedCreditRecord?.threadID`) on the old thread, causing `SessionEngine.undoAwayDecision` (`record.threadID == expected.threadID`) to refuse Undo on earlier counted away time.
- **Fix:** Added `SessionEngine.stageAwayDecisionThreadMove(for:from:to:)` in [SessionEngine+Corrections.swift](Sources/Core/SessionEngine+Corrections.swift) and called it atomically before `commitCorrection` on both detach and re-attach in [SessionStore+History.swift](Sources/App/SessionStore+History.swift), keeping away-credit Undo, multi-credit `linkCreditRecords`, re-answering, and `OriginText` aligned with the moved stretch.
- **Verification:** Added check `#2043` in [StretchIsolationAndWatchingChecks.swift](Sources/Verification/StretchIsolationAndWatchingChecks.swift) covering single-credit detach + Undo, reverse-order category Undo + multi-credit detach + Undo, and live-detach → stop → Undo-rename → Undo-credit.

### 2026-11-30 — Released Daybook 1.4.1 (Build 22)
- Merged **PR #141** and **PR #142** onto `main` (`611aec5`), tagged `v1.4.1`, and verified live GitHub Release (`Daybook-1.4.1.zip` `6.11 MiB`, `Daybook.dmg` `6.34 MiB`) and live Sparkle `appcast.xml` serving build `22`.

### 2026-11-30 — Stretch-Scoped Edits, Fresh-Session Thread Isolation, WatchDetector, Phases & Timeline Bounds Fixes (`2041/2041 passed`)
Fixed five real-world issues diagnosed from live Daybook 1.4.0 data on branch `fix/stretch-edits-and-session-isolation`:
- **Fresh-session `activeThreadID` leak fixed:** [SessionEngine+Pauses.swift](Sources/Core/SessionEngine+Pauses.swift) (`beginFreshSession`), [SessionEngine+Absence.swift](Sources/Core/SessionEngine+Absence.swift) (`endAbsentSession`, `completeLongAway`), [SessionEngine+SessionControl.swift](Sources/Core/SessionEngine+SessionControl.swift) (`stop`, `discard`), and [SessionEngine+Transitions.swift](Sources/Core/SessionEngine+Transitions.swift) now rotate `activeThreadID = UUID()` and clear stale `sessionName` on idle/automatic/long-away/reset starts (preserving explicit `start(threadID:)` continuations and explicit `"I'm back"` `.resumeOnSameThread` per `#109`, `#337`, `#339`).
- **Stretch-scoped rename & category edits with reversible Undo:** [SessionStore+History.swift](Sources/App/SessionStore+History.swift), [SessionStore+Corrections.swift](Sources/App/SessionStore+Corrections.swift), [SessionCorrectionState.swift](Sources/Core/SessionCorrectionState.swift), [SessionEngine+Corrections.swift](Sources/Core/SessionEngine+Corrections.swift), [CorrectionRetention.swift](Sources/Core/CorrectionRetention.swift), [SessionCorrectionRetry.swift](Sources/App/SessionCorrectionRetry.swift), and [DayStory.swift](Sources/Surfaces/Today/DayStory.swift) now edit only the clicked card's `recordIDs` (detaching onto a fresh `threadID` when other stretches share the old thread, with full Undo re-attaching `previousThreadID` and restoring original fields).
- **`WatchDetector` Electron/IDE false-positive fixed:** Added `AppPurpose.canBeWatched` in [AppPurpose.swift](Sources/Core/AppPurpose.swift) and `WatchDetector.classifiesAsWatching(bundleID:assertNames:overrides:)` in [WatchDetector.swift](Sources/App/WatchDetector.swift) (wired with `purposeOverrides` in [AppCoordinator.swift](Sources/App/AppCoordinator.swift)) so coding, AI, design, utility apps (Antigravity, VS Code, Cursor, Claude, etc.) and generic `"Electron"`/`"PowerSaveBlocker"` display-sleep assertions count as `keptAwake` rather than fake `"Watching"` breaks.
- **Phases uncounted gap icon fixed:** [ActivityCredit+Held.swift](Sources/Core/ActivityCredit+Held.swift) restricts `heldRun` and `watchPauses` purposes to `canBeWatched`, preventing coding/AI assertion holders from drawing `</>` inside uncounted grey Phases gaps (including retroactively on existing recorded beats).
- **Cross-midnight paused bookends trimmed:** [SessionDigest.swift](Sources/Core/SessionDigest.swift) (`activeBounds`) trims trusted (`exactPausedSpans`) leading/trailing pauses from clipped day windows (eliminating `12:00 am` pile-ups and empty leading/trailing break bookends while preserving `worked` seconds, untrusted-pause safety, and paused-only 0s days), and [SessionStore+StoryDetails.swift](Sources/App/SessionStore+StoryDetails.swift) matches correction notices by `targetRecordIDs`.
- **Live running card & chronological phase flow (Ponytail-lean):** Unified `SessionEntryCard.detail` in [DayStory.swift](Sources/Surfaces/Today/DayStory.swift) so running cards display live `"Apps so far"` (`StoryAppGroups`) alongside `Phases` and `Apps used`, added a calm `"Analysing your session…"` breathing indicator (`LiveAnalysingMark`, Reduce Motion + `rendersStill` safe) while an unnamed live session is gathering its first evidence, and added a compact chronological phase breakdown (time range, icon, name, duration, up to 5 inline rows) in [SessionEntryCard+Activity.swift](Sources/Surfaces/Today/SessionEntryCard+Activity.swift).
- **Ponytail review cleanups applied:** Reused `record.exactPausedSpans` in `SessionDigest`, unified `PurposeMap.knownPurpose` across `AppPurpose` and `WatchDetector`, and collapsed the duplicate `SessionCorrection` loop in `applyCorrection`.
- Added 6 regression checks (#2037–#2042) in [Sources/Verification/StretchIsolationAndWatchingChecks.swift](Sources/Verification/StretchIsolationAndWatchingChecks.swift).

### 2026-11-30 — Released Daybook 1.4.0 (Build 21)
- Merged **PR #137**, **PR #138**, and **PR #139** linearly onto `main`, then published **v1.4.0** (`PR #140`, tag `v1.4.0`, `Daybook-1.4.0.zip` `6.10 MiB`, `Daybook.dmg` `6.32 MiB`, signed Sparkle `appcast.xml`).

### 2026-11-29 — Lean Release Binary (`13M → 7.0M`), Dead `@Published` Removal & `SessionClockModel` Extraction (`2036/2036 passed`)
Implemented all three opt-in architectural & packaging improvements from [docs/reviews/2026-11-29-ponytail-audit.md](docs/reviews/2026-11-29-ponytail-audit.md) on `refactor/lean-binary-and-clock-model`:
- **#16 — Clean release binary (`13M → 7.0M`, `-46%`):**
  - Gated `--selftest`, `--gallery`, `--fixture-window`, and `--snapshot` in [Sources/App/DaybookApp.swift](Sources/App/DaybookApp.swift) behind `#if DAYBOOK_VERIFICATION`, moving the shared 13-line `rendersStill` environment key into [Sources/Design/RendersStillEnvironment.swift](Sources/Design/RendersStillEnvironment.swift).
  - Added `--release` mode to [build.sh](build.sh) (excluding `Sources/Verification/`, `SelfTest.swift`, and snapshot/gallery/fixture harnesses), updated [scripts/release.sh](scripts/release.sh) to run `./build.sh --check` then `./build.sh --release`, and added `./build.sh --release --check` to [.github/workflows/check.yml](.github/workflows/check.yml).
- **#15 — Dead legacy code & unused `@Published` broadcasts removed:**
  - Deleted zero-caller `Sources/Core/SummaryText.swift` (305 lines) and its dead test reference.
  - Removed `@Published` from 29 legacy Dashboard/Review properties on [Sources/App/SessionStore.swift](Sources/App/SessionStore.swift) that zero views in `Sources/Surfaces/` read, replacing `MainWindowView`'s `!store.rankedApps.isEmpty` check with `hasRecordedAppsForSelectedDay` and guarding `historyAppNames` equality in `SessionStore+Review.swift`.
- **#18b — `SessionClockModel` extracted out of `SessionStore`:**
  - Created [Sources/App/SessionClockModel.swift](Sources/App/SessionClockModel.swift) for the 9 live 1 Hz ticking properties (`elapsed`, `stretchToday`, `agentElapsed`, `agentTogether`, `threadElapsed`, `todayTotal`, `goal`, `breakCountdown`, `breakRemaining`), keeping API-compatible forwarding properties on `SessionStore` and adding `liveMinuteTick` for 1/60 Hz minute-resolution tile refreshes.
  - Wired only live-clock observers (`MenuBarLabelModel`, `StorySessionControl`, `FocusHero` live clock/goal leaves, `FocusBreakBody`/`FocusBreakRowLead`, `FocusBreakLine`, and `DayStory`'s single running-card `LiveSessionCardClockText`) to `store.clock` so History, Awards, Settings, ended Story cards, and `MainWindowView` suffer zero 1 Hz SwiftUI invalidations.
- Added 2 regression checks (#2035–#2036) in [Sources/Verification/LeanArchitectureChecks.swift](Sources/Verification/LeanArchitectureChecks.swift).

### 2026-11-29 — Ponytail Audit Remediation, Hot-Path Optimizations & Context7 MCP (`2035/2035 passed`)
Implemented and verified all safe, high-impact findings from [docs/reviews/2026-11-29-ponytail-audit.md](docs/reviews/2026-11-29-ponytail-audit.md) on branch `fix/ponytail-audit-optimizations` (preserving PR #137 cleanly on `fix/full-audit-and-alignment`):
- **Agent Hand-Off & `FocusedActiveTime` fixes (#1–#4):**
  - `SessionEngine+PausedTransitions.swift:184` now requires `seconds < FocusConstants.awayDebounce` to lift an `.idle` pause, and `SessionStore+Presence.swift` resets `quietSampler` when `observeHandOff` pauses at the unattended limit (plus passes the honest `.active(since:)` timestamp).
  - `SessionStore` tracks `lastAlongsidePing` (only updated when `front != agentApp`) and `SessionEngine.noteAgentAlongside` refuses to bridge across `lastAgentAppSeenAt`, preventing work in the agent's own app from bleeding into `"at once"` shared time.
  - `SessionEngine+Restore` & `SessionEngine+HandOff` no longer resume hand-off when `awayAtLaunch == true`, bank short restart gaps while handed off as pauses, preserve `declaredApp` on immediate relaunch, and protect declared hand-off ends via shared `pauseFloor` in both `enterPause` and `longAwayCap`.
  - `handOff` cancels `pendingDwell` (and `Transitions` guards `!isHandedOff` on distraction dwells); `startBreak` closes hand-off; `observeHandOff` checks `agentUnattendedLimit` before late input; `agentSpansSoFar` extends open declared spans (capped at limit); `stop()` clears hand-off state; `FocusedActiveTime` unions hands-on and `isAlongside` per record instead of summing.
- **Multi-year scaling & hot-path optimizations (#5–#7, #11):**
  - Added cached single-pass `insightRangeFacts(scope:anchoredAt:limit:calendar:)` used by `HistoryJournalRail` and `Ask`, eliminating 1,095 full `StoryDayProjection` builds when opening History.
  - Cached `(awardFacts, goalAwards)` in `SessionStore+Awards.swift` using a single day-bucketed pass over focus records and app usage.
  - Pre-indexed `moments` before looping `corrections` in `storyTimelineItems`, restricted `storyUsageBreakdown` to `interval`, reused one `dayTimeline` per `StoryDayProjection`, and cached `BeatArchive.dayNames()`.
  - Restricted `storyRailDay` usage to `day`, eliminated the 200k-UUID `Set` allocation in `AppUsageSnapshot.overlay`, added `endOrdered` reverse-scan fast paths to `BreakReminder.latestRun` and `AppCoordinator.recentCoverage`, and reused `store.goal` in `AppCoordinator.evaluateRewards`.
- **Data safety, HID & storage hardening (#8, #10, #12–#13):**
  - Separated file-read I/O errors from JSON decode errors in `AppUsageArchive`, `DecisionHistory`, `CorrectionsStore`, `AILabelStore`, and `LeisureStore` so transient read failures stay read-only instead of calling `UnreadableFile.setAside`.
  - Retained `self` in `MXMaster4Link`'s `IOHIDDeviceSetCancelHandler` and added `guard !isBusy` to `SpeechDictation.start()`.
  - Added raw-data-keyed `goalResultsByDay` caching & logged `encodeAndStore` / non-destructive `automaticActivityRecord` setter in `PersistenceStore`; O(1) `observationOwners` index & single-entry power commits in `SessionMetadataArchive`; O(1) in-order append + encoded-only append in `MachineEventLog`; binary-search overlap checks in `LeisureStore`; `loadFailure` guards before memory mutation in `BreakLog` and `AmbientPowerLog`.
- **Dead code, formatters, icon cache & MCP (#14, #17, #18a):**
  - Removed strictly zero-caller files (`ProcessLookup.swift`, `ScopePills.swift`, `ReviewView.swift`, `enum ReviewSection`), added cached `DateFormats.isoDay`, cached `AppIcon.icns` by SHA-256 in `build.sh`, and added `context7` (`@upstash/context7-mcp@4.9.1`) to [.mcp.json](.mcp.json).
- **Intentionally preserved:** `endDeclaredAway`'s two-step write (`pendingRests` retry, verified by `RecoveryRetryChecks` #600 & #602) and `retireAILabel`'s write order.
- Added 7 regression checks (#2029–#2035) in [Sources/Verification/PonytailAuditChecks.swift](Sources/Verification/PonytailAuditChecks.swift).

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

1. **Optional Future Cleanups (not bugs; do only when explicitly scoped):**
   - Move `awayDecisions` out of `fc.state` (`UserDefaults`) into an append/journal file to avoid 100 KB+ `cfprefsd` IPC on app activations.
   - Refresh `DESIGN.md` references to the old 5-group Preferences sheet and removed `Insights` workspace.
2. **Shipping (in progress per user request):**
   - Push updated **PR #141** (`fix/stretch-edits-and-session-isolation`), merge once CI passes, and publish **v1.4.1** via `scripts/release.sh 1.4.1`.

---

## Intentional Design Rules (Do Not Break)

- **`endDeclaredAway` `pendingRests` retry:** Archiving the work stretch before calling `saveRests(adding: Away)` is intentional (`RecoveryRetryChecks` #600 & #602): a refused `Away` rest must not block resuming or set `awayDecisionError`, and retries on the next `Stop` or relaunch.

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
| [docs/reviews/2026-11-29-ponytail-audit.md](docs/reviews/2026-11-29-ponytail-audit.md) | Ranked Ponytail audit (bugs, 1–3 year scale freezes, data-loss risks, lean/bloat & binary optimization, debt ledger) |
| [docs/reviews/2026-11-29-full-audit-and-remediation-log.md](docs/reviews/2026-11-29-full-audit-and-remediation-log.md) | Detailed Pass 1 + Cross-Surface + Pass 2 audit findings, file-by-file fixes, and verification log |
