# Daybook — Full Audit & Remediation Log (2026-11-29)

> Organized engineering record of every audit pass, finding, triage decision, fix, and verification run. **Latest updates are at the top.** See [INDEX.md](../../INDEX.md) for the high-level executive summary.

---

## Latest Verification Status

| Check | Result | Scope |
|---|---|---|
| `./build.sh --check` | **2028 / 2028 passed** | Full arm64 macOS 14.0 `-Osize -warnings-as-errors` build, Core-only typecheck, `keep_internals`/typography/zoom guards, all 2,028 headless self-checks (including 34 new audit checks `#1995–#2028`) |
| `python3 .claude/hooks/guard-live-data.py --check` | **ok: 38 cases** | Live-data protection hook (including `PlistBuddy` and unbalanced-quote defenses) |
| Active Pass | **All Passes Complete** | Pass 1 (Stages 1–3) + Pass 1B (Cross-Surface High) + Pass 2 (Diff, Core, App/UI/Privacy, and Part C Medium/Low) complete and verified |

---

## Completed Remediation Passes (Newest First)

### Pass 2 — Diff Re-Audit, Core/App/UI Deep Scan & Part C Verification (Checks #2012–#2019)
**Suite:** `Sources/Verification/Pass2AuditChecks.swift`

#### Verified Bugs Fixed (26)
| Category | Fix Summary | Files Changed |
|---|---|---|
| Pass 1B Diff (#1–3) | `SessionReport` live stretch uses stable `activeRecordID` (fixing live note lookup & 1 Hz row identity) and pause-aware `elapsedInStretch` (fixing non-focus live stretches); `liveReportSession` preserves single-stretch vs. merged-thread scope and prefers the latest running stretch | `Sources/Surfaces/Story/SessionReport.swift`, `Sources/App/SessionStore+Story.swift`, `Sources/Core/SessionEngine+Elapsed.swift` |
| Pass 1B Diff (#4) | `yesterdayPerfectCache` keyed on `(day, dailyGoal, evidenceRevision, agentGoalRule, runningStart)` | `Sources/App/SessionStore.swift`, `SessionStore+Goals.swift` |
| Pass 1B Diff (#5) | `currentStreak` / `bestStreak` include pre-midnight days of live cross-midnight sessions so `store.streak` agrees with `streakDays` | `Sources/Core/SessionEngine+Elapsed.swift`, `Sources/Core/SessionArchive.swift` |
| Pass 1B Diff (#6) | `historySearchHits` emits deterministic continuation hit IDs and `nil` `focusWorked` on paused-only continuation days | `Sources/App/SessionStore+HistoryFind.swift` |
| Pass 1B Diff (#7) | `.running` `idleObserved >= longAwayCap` clamps `leftAt` above `sessionStartDate` and banked pauses | `Sources/Core/SessionEngine+Transitions.swift` |
| Core (#8–11) | `archiveCurrentSession` calls `holdSecondAbsence()`; `restore(.paused)` keeps earlier `awayStart` when `awayAtLaunch == false`; `Rhythm.blocks` uses `SessionRecord.dayBounds` for midnight-skipping DST days; `(.paused, .overrideApplied)` enforces cap and pause-reason exit handlers; `endWatchingPause` enforces `minimumRecordedSession` | `SessionEngine+Sessions.swift`, `SessionEngine+Restore.swift`, `RhythmBlock.swift`, `SessionEngine+PausedTransitions.swift`, `SessionEngine+Pauses.swift` |
| Timezone (#10) | `SessionArchive` and `AppUsageArchive` default to dynamic `Calendar.current` with live timezone cache invalidation while honoring injected test calendars | `Sources/Core/SessionArchive.swift`, `Sources/Core/AppUsage.swift` |
| App/UI Navigation | `openAskFromSettings()` reopens/reveals main window; `settingsOpenRequest` surfaces already-open Settings window from toolbar gear / category editor; `AwayFullPrompt.dismiss()` guards completion with `generation` | `AppCoordinator.swift`, `MainWindowModel.swift`, `MainWindowView.swift`, `AwayFullPrompt.swift` |
| Caches & Rollover | Added `LiveSessionKey`, `agentGoalRule`, `purposeOverridesDigest` to `storyRailDayCache`, `focusByPurposeCache`, `insightReadingCache`; clipped `threadElapsed` to today; called `refreshThread()` on day rollover; subscribed to `.NSCalendarDayChanged`; guarded `sessionsToday` against 0s overnight pauses; cleared `historyTreeCache` when cross-midnight live patch changes past days | `SessionStore.swift`, `SessionStore+StoryRailDay.swift`, `SessionStore+ActivityGoals.swift`, `SessionStore+InsightRange.swift`, `SessionStore+Refresh.swift`, `SessionStore+Review.swift`, `SessionEngine+Elapsed.swift` |
| Ask, Leisure & Rail | Included `engine.activeBreak` in `Ask` `dayEvents`; filtered `askFirstStart` by `countsAsFocus` & `> 0`; switched `recordLeisure` & `recordsBeats` to `automationMode != .off`; used hands-on `agent: .youOnly` focus in `StoryRail.macTile` and `rhythmBlocks`; used `Tokens.duration` in `PopoverGoalsCard` | `SessionStore+AskDayEvents.swift`, `SessionStore+Ask.swift`, `SessionStore+Leisure.swift`, `SessionStore+ActivityEvidence.swift`, `SessionStore+Story.swift`, `StoryRail.swift`, `PopoverGoalsCard.swift` |
| UX Honesty & Copy | Aligned `FirstRun` tour (Step Away, auto-starts, 7-page Settings, finish card); enabled `"When a break ends"` independently of automatic break reminders; updated `Use on-device AI`, `Confirmations`, `Privacy › Storage` (manual iCloud backups), `SplitOffer.sentence` (non-focus categories), and `correctionScopeNote` (restructure Undo) | `FirstRun.swift`, `SettingsGroups+Breaks.swift`, `SettingsHelpText+Away.swift`, `SettingsGroups.swift`, `SettingsGroups+Data.swift`, `SplitOfferRow.swift`, `SessionStore+History.swift` |

#### Triaged as Intentional Design / False Positive (Preserved Untouched)
- `HistoryAppLens` start-day attribution (enforced by `HistoryAppLensChecks.lensEdges` & `HistoryLensFactChecks.calendarFacts`).
- `SessionStore+BreakActions` flooring custom breaks to `minimumRecordedSession` (enforced by `BreakRhythmLengthChecks.buttonAgreesWithStart`).
- `activityTargets(on:)` reading frozen `goalResultsByDay` on closed past days (enforced by `ReleaseReviewChecks` & `GoalDayResultsChecks.recorderAcrossMidnight`).
- `PopoverGoalsCard` daily-goal/lag claims (false positives: daily goal renders in `HeroCard` directly above, and both read `storyRailDay`).

---

### Pass 1B — Cross-Surface Logic & UX-Coherence High-Severity Fixes (Checks #2004–#2011)
**Suite:** `Sources/Verification/CrossSurfaceAlignmentChecks.swift`

| # | Area | Fix Summary | Files Changed |
|---|---|---|---|
| 1 | Story `"I'm Back"` | Wired Story card `onPause` to `store.isAway ? store.endAway() : store.togglePause()` so app-use tracking resumes | `Sources/Surfaces/Today/DayStory.swift` |
| 2 | Expired pause + work app | Past `longAwayCap`, `.appActivated` starts a fresh session only when `store.automationMode == .legacyHeuristic` (preserving D5 within cap) | `Sources/Core/SessionEngine+PausedTransitions.swift` |
| 3 | Step Away / Break recording | `recordsBeats` excludes `isAway`; `markAway()` flushes partial beat immediately; `requestSiteRead` & `noteSiteReading` exclude `isOnBreak` | `Sources/App/SessionStore+ActivityEvidence.swift`, `SessionStore+Away.swift`, `SessionStore+SiteSignal.swift` |
| 4 | Away threshold combinations | `.running` `.idleObserved` checks `seconds >= store.longAwayCap` when `idlePauseThreshold` doesn't fire first; Settings `awayExplanation` warns on conflicting thresholds | `Sources/Core/SessionEngine+Transitions.swift`, `Sources/Surfaces/Settings/SettingsGroups.swift` |
| 5 | `Record app use` OFF copy | Clarified in Privacy & Data, Breaks, and Activity rules that Daily goals, break reminders, and activity rules depend on recorded app use | `Sources/Surfaces/Settings/SettingsGroups+Sessions.swift`, `SettingsGroups+Breaks.swift`, `SettingsGroups.swift` |
| 6 | Awards before History | Added non-mutating `currentAwardDays` fallback in `awardFacts`, shared `ensureHistoryIndexUpToDate()`, and `AwardsView.onAppear` refresh | `Sources/App/SessionStore+Awards.swift`, `SessionStore+Ask.swift`, `Sources/Surfaces/Awards/AwardsView.swift` |
| 7 | Awards 14-day streak bars | Included `storyRunningFocusSeconds(on: day)` in `streakDays(limit:)` | `Sources/App/SessionStore+Awards.swift` |
| 8 | `SessionReport` live & midnight | Resolved live `DaySession` via `liveReportSession(matching:)`, included live stretch, clipped archived stretch `worked` to report's day | `Sources/Surfaces/Story/SessionReport.swift`, `SessionReportCard.swift`, `Sources/App/SessionStore+Story.swift` |
| 9 | Focus session counts | Filtered `focusSessionCount`, `focusSessions`, and `storyDaySummaryFacts` by `workType.countsAsFocus && worked > 0` | `Sources/App/StoryDayProjection.swift`, `SessionStore+Notes.swift`, `SessionStore+Summary.swift` |
| 10 | Perfect day & Perfect week | Required `meetsDailyFocusGoal(on:)` (when `usage != nil && dailyGoal > 0`) in `wasPerfectDay` and `goalAwards`; keyed `yesterdayPerfectCache` on `dailyGoal` | `Sources/App/SessionStore+Goals.swift`, `SessionStore.swift`, `Sources/Core/GoalDayResults.swift` |
| 11 | Multi-day thread counts | Stored `threadIDs: Set<UUID>` on `HistoryDay`, unioned in `HistoryTreeBuilder.row`, recomputed in `patching` when threads change | `Sources/Core/HistoryStats.swift`, `HistoryTree.swift`, `Sources/App/SessionStore+Story.swift` |
| 12 | Cross-midnight History Search | Split cross-midnight records across every local day touched in `historySearchHits` (preserving paused-tail visibility for app filter / `listingAll`), and clipped `askHits` to each hit's day bounds | `Sources/App/SessionStore+HistoryFind.swift`, `SessionStore+AskClips.swift` |

---

### Pass 1A — Full Codebase Audit Stages 1–3 (Checks #1989–#2003)

- **Stage 1 — Critical Correctness, Concurrency & Lifecycle (`AuditStage1Checks.swift`, #1989–#1995):**
  - `SessionEngine+Sessions.swift`: Backdated `archiveCurrentSession(endingAt:)` now computes `workSeconds` at `end` and excludes `shadowAway` / open `awayInterval`; `start(isAuto: true)` restores `activeIsAuto`.
  - `SessionEngine+SessionControl.swift`: `switchAutomatically` resets `agentSpans`.
  - `CorrectionRetention.swift`: Preserved `removedRecords` and `addedRecords` on surviving restructure entries.
  - `SessionThread.swift`: `ThreadStats.segmentRanges` uses the live stretch's `runningStart` instead of bridging across breaks.
  - `SearchQueryPeriods.swift`: Normalized `weekend(weeksAgo:)` via `calendar.forPeriods` so Sunday-first calendars resolve Saturday–Sunday.
  - `HistoryAppLens.swift`: Added DST forward-progress & iteration guards to `forEachHour` and `splitAtMidnight`.
  - `InstalledAppCatalog.swift`: Snapshotted `observed()` on main thread before dispatching to worker queue.
  - `AskOnDeviceTool.swift`: Replaced strong `AskModel` capture with weak Sendable box.
  - `MainWindowView.swift`: Removed erroneous `store.setReviewVisible(false)` from `StoryCanvas.onDisappear`.
  - `AwayQuickPanel.swift`: Guarded `dismiss()` animation completion with `generation` check inside `MainActor.assumeIsolated`.
  - `SessionCardSignature.swift`, `StoryBreakRow.swift`: Added `catalogueGeneration` so category edits redraw finished cards and breaks.

- **Stage 2 — Performance, Memory & Efficiency (`AuditStage2Checks.swift`, #1996–#1997):**
  - `AppUsage.swift`: Bumped `AppUsageSnapshot.replaceOverlay` revision; switched `checkpoint`/`persistMutation` to `lastIndex`/`last`; made `replayJournal()` O(N+M).
  - `DashboardStats.swift`, `SessionStore+Awards.swift`, `SessionStore+Review.swift`: Used `DayIndex` / restricted day snapshots instead of full archive scans.
  - `DailyGoal.swift`: Pre-sliced records in `typicalByNow()`.
  - `SessionStore+Review.swift`, `SessionStore+Breaks.swift`, `SessionStore+Dashboard.swift`, `SessionStore+Metadata.swift`: Added `@Published` equality guards and eliminated no-op UserDefaults writes.
  - `AppIcon.swift`: Replaced unbounded bitmap dictionary with bounded `NSCache`.
  - `StoryRail.swift`, `StoryShapeChart.swift`: Deduplicated repeated goal-row and app-name computations per draw.

- **Stage 3 — Edge Cases, Safety, Tooling & Docs (`AuditStage3Checks.swift`, #1998–#2003):**
  - `ActivityDerivation.swift`, `ActivityCredit+Site.swift`: Excluded `.agent` slices from person anchor/site credit.
  - `ContradictionLine.swift`, `NoteFigure.swift`: Added `Int(exactly:)` / finite-range guards against huge doubles.
  - `DateFormats.swift`, `HistoryStats.swift`: Invalidated formatters on `NSSystemTimeZoneDidChange`; applied `calendar.timeZone` in `HistoryFilter`.
  - `PersistenceStore.swift`: Included `recentActivities` and `onboarded` in `removeAll()`.
  - `StoryDayProjection.swift`, `SessionStore+StoryRailDay.swift`: Added `agentGoalRule`, `isTrackingEnabled`, `dailyGoal` to cache keys.
  - `SessionStore+SplitOffer.swift`, `SessionStore+SplitEvidence.swift`: Published `objectWillChange` on `declineSplit`; passed site signals to `endedShape`.
  - `HotKeyMonitor.swift`: Rejected failed Carbon registration (`status == .unavailable`) while allowing unregistered `.off` monitors.
  - `SessionStore+NameCategory.swift`: Excluded today's running session when tidying a past day.
  - `DayStory.swift`, `StoryRail.swift`, `AwardsView.swift`, `SessionReportView.swift`, `SettingsView.swift`: Fixed past-day empty state, `railGoal` check, `"1 day"` singularisation, and `max(0, ...)` frame clamps.
  - `build.sh`, `scripts/fetch-sparkle.sh`, `scripts/release.sh`, `.claude/hooks/guard-live-data.py`, `.github/workflows/check.yml`: Hardened guard checks, trap cleanup, `PlistBuddy`/quote checks, and CI PR trigger/parallelism.
  - `README.md`, `docs/usage.md`, `CLAUDE.md`, `ActivityRule.swift`: Synced documentation with current implementation.

---

### Initial Incident Fix — Focus Timer & Per-Stretch Accounting (Checks #1986–#1988)
**Suite:** `Sources/Verification/StretchAccountingChecks.swift`
- Restored live `com.prabesh.daybook` away thresholds (`fc.threshold = 900`, `fc.longAwayCap = 14400`) after they were found at `Never` (`34560000`).
- Implemented pause-aware day clipping across `SessionThread.swift`, `SessionDigest.swift`, `DayRecap.swift`, `SessionStore+History.swift`, `SessionStore+StoryPresentation.swift`.
- Isolated per-stretch detail (`stretchDetails` / `detail(for:)`) in `StoryDayProjection.swift` and `SessionStore+SessionActivity.swift`.

---

## Deferred Architectural Backlog (Out of Scope for Bug-Fix Passes)

1. **1 Hz `SessionClockModel` split:** Separate 1 Hz ticking properties from `SessionStore` so non-clock views (`StoryRail`, `HistoryTreeColumn`, `HistorySearchList`) don't re-evaluate every second.
2. **Externalize `awayDecisions` from `fc.state` (`UserDefaults`):** Move decision receipts into an append/journal file to avoid 100 KB+ `cfprefsd` writes on app activations.
3. **`DESIGN.md` refresh:** Update references to the old 5-group Preferences sheet and removed `Insights` workspace.
