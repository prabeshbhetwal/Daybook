import SwiftUI
import AppKit
import Combine

/// The one bridge between `Core` and SwiftUI. Subscribes to the engine's
/// callbacks and republishes them as `@Published` values; views never touch the
/// engine directly. Uses `ObservableObject` rather than `@Observable` so the
/// build stays free of Swift macro plugins under Command Line Tools.
final class SessionStore: ObservableObject {

    let metadataArchive: SessionMetadataArchive
    /// Readings taken while idle. A quiet block of the story reads its span.
    let ambientPower: AmbientPowerLog
    var storyPowerCache: (key: StoryPowerKey, trace: StoryPowerTrace)?
    /// Every break reminder shown and what became of it, and each day's rhythm.
    let breakLog: BreakLog
    /// Completed and early-stopped Pomodoro rounds (`pomodoro-log.json`).
    let pomodoroLog: PomodoroLog
    /// Pure Core state machine for the optional Pomodoro layer.
    let pomodoroEngine: PomodoroEngine
    lazy var categoryCorrections = CorrectionsStore(directory: engine.archive.dataDirectoryURL)
    /// Optional project history beside the session archive. One archive per store.
    lazy var projectHistoryArchive = ProjectHistoryArchive(directory: engine.archive.dataDirectoryURL, now: now)
    let dayReadingCache = DayReadingCache()
    /// What personal sync must remember about sessions that are gone.
    lazy var sharingMemory = SharingMemory(directory: engine.archive.dataDirectoryURL)
    /// Imported removals whose retention period is still running, across all imports.
    lazy var sharingRemovals: SharingRemovals? = readSharingRemovals()
    /// Which app had the hands and the screen, beat by beat, while a session ran.
    let activityEvidence: ActivityEvidence
    let powerMonitor: PowerSourceMonitoring?
    @Published var sessionNoteDrafts: [UUID: String] = [:]
    @Published var sessionNoteErrors: [UUID: String] = [:]
    @Published var expandedNoteEditorIDs: Set<UUID> = []
    @Published var focusedNoteEditorID: UUID?
    @Published var powerMetadataError: String?
    /// Whether the window's strip has unfolded the automatic session's
    /// naming row. The row and the bar are two views of one store, so the
    /// bar's Name button and the underline's row meet here. Adopt, Undo and
    /// Stop fold it again.
    @Published var isNamingAutomaticSession = false
    /// The pinned-activity panel's form and the break-name fields.
    let openForms = OpenForms()
    /// Text being written in the day's rows (`InlineDrafts`).
    let inlineDrafts = InlineDrafts()
    /// What is being written in Projects, kept while the sheet is closed.
    let projectHistoryForm = ProjectHistoryFormDraft()
    var lastPowerState: SessionState = .idle
    var lastPowerRecordID: UUID?
    /// Set at launch and on wake, consumed by the next power reconcile. Sleep is the
    /// one thing that stops the power monitor while the app is alive; a pause,
    /// an Away answer or a lock does not, and the sidecar must not say it did.
    var powerCoverageLapsed = true
    var pendingPowerObservations: [PendingPowerObservation] = []
    var pendingPowerTransfers: [PendingPowerTransfer] = []
    var pendingPowerTransferError: String?

    /// High-frequency (1 Hz) ticking clock and countdown figures. Views that
    /// display ticking clocks observe `store.clock` directly so the rest of the
    /// main window is not invalidated every second.
    let clock = SessionClockModel()

    @Published var state: SessionState = .idle
    var elapsed: TimeInterval {
        get { clock.elapsed }
        set { clock.elapsed = newValue }
    }
    var stretchToday: TimeInterval {
        get { clock.stretchToday }
        set { clock.stretchToday = newValue }
    }
    /// The Agent lane's part of `elapsed`: shown beneath the clock as
    /// `You … · Agent …`.
    var agentElapsed: TimeInterval {
        get { clock.agentElapsed }
        set { clock.agentElapsed = newValue }
    }
    /// The part of `agentElapsed` the person also worked, in another app.
    var agentTogether: TimeInterval {
        get { clock.agentTogether }
        set { clock.agentTogether = newValue }
    }
    /// The running session is handed to the person's agent (Labs).
    @Published var isHandedOff = false
    /// Hand off to agent is turned on in Settings › Labs.
    @Published var offersHandOff = false
    /// Live AI agent handoffs waiting for human approval, input or review.
    /// Empty when every adapter is off; strictly separate from human coding totals.
    @Published var agentAttentionItems: [AgentAttentionItem] = []
    /// Stored host processes confirmed exited or reused at click time, hiding stale buttons.
    @Published var staleWaitingAgentProcesses: Set<AgentProcessIdentity> = []
    /// Injectable environment for single-PID probing and opening a waiting agent.
    var waitingAgentEnvironment: WaitingAgentEnvironment = .live
    /// Live AI agent sessions actively working (shown separately from human coding).
    @Published var agentWorkingItems: [AgentWorkingItem] = []
    /// Today's recorded agent work and wait intervals, never folded into human totals.
    @Published var agentTodayAccounting: AgentDayAccounting = .empty
    /// Optional owner for structured agent adapters; nil in tests that do not attach one.
    var agentActivity: AgentActivityModel?
    /// Optional memory-only calendar reader for free time before meetings.
    var calendarAccess: CalendarAccess?
    /// Cached 60-day focus-session typical lengths, keyed by archive revision,
    /// category catalog generation, local calendar day and time zone.
    var beforeMeetingHistoryCache: (revision: Int, catalogue: UInt64, day: Date, timeZone: String, history: BeforeMeeting.TypicalHistory)?
    /// Count of typical-history rebuilds (for verification that minute ticks and
    /// meeting-less refreshes do not rescan history).
    var beforeMeetingHistoryBuildCount = 0
    /// Idle Focus card for a meeting within 3 hours; nil otherwise or when calendar is off.
    @Published var beforeMeetingCard: BeforeMeetingCard?
    /// Quiet line shown in the existing session area from 30 minutes before a meeting.
    @Published var beforeMeetingSessionLine: String?
    /// Minutes until the next meeting for the menu bar, in its last 5 minutes only.
    @Published var beforeMeetingMenuMinutes: Int?
    /// What the calendar says about today and tomorrow; nil while it is off or can't be read.
    @Published var calendarGlance: CalendarGlance?
    /// Keeps a turned-off calendar off when macOS changes its identifier. In memory only.
    var calendarExclusionMemory = CalendarExclusionMemory()
    /// The clock the user sees: this piece of work today, across its
    /// stretches. A break or an absence splits the record — the timeline stays
    /// honest — but not the clock, so coming back from the kitchen picks up at
    /// 2h 14m rather than at zero. `elapsed` is the current stretch alone.
    var threadElapsed: TimeInterval {
        get { clock.threadElapsed }
        set { clock.threadElapsed = newValue }
    }
    /// How many stretches today's work has had, the running one included.
    @Published var threadSegments = 0
    /// When the first of them began.
    @Published var threadStartedAt: Date?
    var todayTotal: TimeInterval {
        get { clock.todayTotal }
        set { clock.todayTotal = newValue }
    }
    @Published var streak = 0
    /// The best run on record, for the Awards streak panel.
    @Published var streakBest = 0
    /// The day the goals' results were last brought up to date for.
    var goalResultsDayKey = ""
    /// Today's goals as last written to the day's snapshot, so the snapshot is
    /// rewritten only when the goals change.
    var goalSnapshotToday: (key: String, items: [DailyGoalItem])?
    var awardClosingGoalDay: Date?
    /// Whether yesterday was a perfect day, kept so the rail's per-second redraws do
    /// not read the recorded results; cleared when results are written.
    var yesterdayPerfectCache: (day: String, dailyGoal: TimeInterval, evidence: EvidenceRevision, agentGoalRule: AgentGoalRule, runningStart: Date?, perfect: Bool)?
    @Published var quickStarts: [QuickStart] = []
    /// The activities the user pinned, in their order. Refreshed with the
    /// quick starts; edited through the methods below.
    @Published var savedActivities: [SavedActivity] = []
    /// Archive-wide summaries for Focus and Continue Today. Eligibility is
    /// sampled afresh from the paired index when a surface reads them.
    @Published var continuationCandidates: [ThreadSummary] = []
    var goal: GoalProgress {
        get { clock.goal }
        set { clock.goal = newValue }
    }
    @Published var sessionsToday = 0
    @Published var pendingAway: TimeInterval?
    /// When that absence was, for the card's header and the prompts.
    @Published var pendingAwayRange: (start: Date, end: Date)?
    /// Counted up when the toolbar asks the story to show its away question.
    @Published private(set) var awayQuestionRevealRequest = 0
    private var awayQuestionWantsFocus = false

    func revealAwayQuestion() {
        awayQuestionWantsFocus = true
        awayQuestionRevealRequest += 1
    }

    /// True once after each ask, for the card to take the cursor: a card that
    /// scrolls back into view later must not take it again.
    func takeAwayQuestionFocus() -> Bool {
        defer { awayQuestionWantsFocus = false }
        return awayQuestionWantsFocus
    }

    /// Two-way bound by the popover's intent field and work-type picker.
    @Published var intent: String = ""
    @Published var workType: WorkType = .deepWork
    /// The "New sessions start as" value last applied, so only a change to it
    /// replaces the category picked for the next session.
    var appliedDefaultWorkType: WorkType = .deepWork
    /// Mirrors the preference so the menu bar label, which observes the
    /// store, redraws when it changes.
    @Published var menuBarShowsTime = true
    /// The same for the break countdown beside the menu bar's cup.
    @Published var menuBarShowsBreakCountdown = true
    /// Active Pomodoro run layered on top of (or standalone from) focus sessions.
    @Published var activePomodoro: ActivePomodoro?
    /// Runtime mirrors of Pomodoro preferences so menu bar, popover and chrome
    /// redraw immediately when Settings change.
    @Published var pomodoroMenuBarMode: PomodoroMenuBarMode = .pomodoroOnly
    @Published var pomodoroMenuBarFormat: PomodoroMenuBarFormat = .minutesAndSeconds
    @Published var pomodoroMenuBarIcon: PomodoroMenuBarIcon = .goalRingAndTimerMark
    @Published var pomodoroOvertimeDisplay: PomodoroOvertimeDisplay = .countUp
    @Published var pomodoroPreset: PomodoroPreset = .classic
    @Published var pomodoroCycleMode: PomodoroCycleMode = .repeating
    @Published var pomodoroIdleStartBehavior: PomodoroIdleStartBehavior = .startFocusSession

    @Published var isTrackingEnabled = true
    @Published var isPastFinishLine = false
    @Published var canFinishEarlyToday = false
    @Published var pendingActivityChoice: ActivityQuietChoice?
    @Published var automaticActivityRecord: AutomaticActivityRecord?
    @Published var activityAutomationError: String?
    var onActivityChoiceSelected: ((UUID) -> Void)?

    // MARK: Dashboard & Review legacy read models
    // Plain properties (not `@Published`): Story and History render from
    // `StoryDayProjection`, `StoryRailDay`, and `HistoryTree` rather than these
    // legacy fields, so rebuilding them must not invalidate SwiftUI at 1 Hz.
    // `hasRecordedAppsForSelectedDay` and `liveMinuteTick` carry the minimal
    // view-facing signals instead.

    @Published var hasRecordedAppsForSelectedDay = false
    /// Advances once per local minute while a session or usage tracker is live,
    /// refreshing minute-resolution Story tiles without 1 Hz invalidation.
    @Published var liveMinuteTick = 0

    var rankedApps: [AppRank] = []
    var timelineSegments: [TimelineSegment] = []
    var insights: [Insight] = []
    var focusQuality = FocusQuality(byWorkType: [],
                                    insideSessionShare: 0,
                                    switchesPerSession: 0,
                                    sessionCount: 0)
    var trackedForSelectedDay: TimeInterval = 0
    /// Cached with the selected-day rebuild; views read this without walking
    /// or allocating the usage archive during body evaluation.
    var selectedDayIntegrityNote: String?
    /// Baselines for the stat band's context lines: the day before the selected
    /// day, and the period before the selected period.
    var trackedYesterday: TimeInterval = 0
    var previousPeriodTracked: TimeInterval = 0
    /// Minutes at the Mac per hour of the selected day, and the busiest run.
    var rhythm: [RhythmHour] = []
    var rhythmPeak: String?
    /// Work-type split for the donut — the day's, or the period's summed.
    var workTypeShares: [WorkTypeShare] = []
    /// The focus-session figures for a browsed day.
    var focusedForSelectedDay: TimeInterval = 0
    /// Goal credit for the selected day: declared focus intersected with the
    /// authoritative usage snapshot.
    var focusedActiveForSelectedDay: TimeInterval = 0
    /// 0 = today, 1 = yesterday, and so on back through history.
    @Published var dayOffset = 0
    /// Which way the last day change went: 1 to the next day, -1 to the one
    /// before, 0 for a jump. Set before `dayOffset` publishes, so the view
    /// that draws the new day already knows which side it arrives from.
    var dayStep = 0

    /// Timeline inspection. Both are single optionals, so hovering allocates nothing.
    var hoveredSegment: TimelineSegment?
    var selectedSegment: TimelineSegment?
    /// The selected day's sessions and rests, as the Sessions card shows them.
    var daySessions: [DayEntry] = []
    /// A session the user clicked: the page narrows to it (Focused, Tracked,
    /// App share) until cleared.
    var selectedSession: DaySession?
    /// Owns every timeline coordinate. Views ask it for positions.
    var timelineLayout: TimelineLayout?

    // MARK: Periods
    var periodAppGroups: [LogAppGroup] = []
    var periodSummary = PeriodSummary(tracked: 0, activeDays: 0,
                                      totalDays: 0,
                                      averagePerActiveDay: 0,
                                      longest: nil)

    // MARK: Review
    // Review owns an independent period anchor. Browsing a previous week or
    // month must not quietly move Today away from its selected calendar day.
    var reviewAnchor: Date?
    var reviewPeriod: TrackingPeriod = .week
    var reviewDays: [PeriodDay] = []
    var reviewLog: [LogEntry] = []
    /// Full, day-scoped Review evidence for the selected-day detail. The
    /// chronological review log remains independently bounded for rendering.
    var reviewEntriesByDay: [Date: [LogEntry]] = [:]
    var reviewLogTotalEntries = 0
    var reviewAppGroups: [LogAppGroup] = []
    var reviewDayTotals: [Date: TimeInterval] = [:]
    var reviewSummary = PeriodSummary(tracked: 0, activeDays: 0,
                                      totalDays: 0,
                                      averagePerActiveDay: 0,
                                      longest: nil)
    var reviewLongestFocusSeconds: TimeInterval = 0
    var reviewLongestFocusName: String?
    var reviewFocusSessions: [ReviewFocusEntry] = []
    var reviewWorkTypeShares: [WorkTypeShare] = []

    // MARK: Insights
    // Week and Month remain separate read models so local range selection never
    // mutates Review's independently selected period.
    @Published var insightDaySurface = InsightSurface.empty(range: .day)
    @Published var insightWeekSurface = InsightSurface.empty(range: .week)
    @Published var insightMonthSurface = InsightSurface.empty(range: .month)

    /// Canonical History is derived from the authoritative usage snapshot and
    /// the archive. Filter/range state lives beside it because this toolchain
    /// cannot use SwiftUI's macro-backed local state.
    @Published var historyDays: [HistoryDay] = []
    @Published var historyFilter = HistoryFilter()
    // The search field's text is the one source: the phrases and the filter
    // are derived from it by `setHistoryQuery` (SessionStore+HistoryQuery.swift),
    // which writes these. Internal rather than private(set) because that is
    // another file; `build.sh` keeps views from assigning them.
    @Published var historySearchText = ""
    @Published var historyParsedSearch = ParsedSearch(leftover: "", phrases: [])
    /// What the app and category menus picked; a name typed in the field wins
    /// while it is there.
    var historyMenuApp: String?
    var historyMenuWorkType: WorkType?
    @Published var historyRangeStart: Date?
    @Published var historyRangeEnd: Date?
    /// A name typed before the names loaded is read again once it has.
    @Published var historyAppNames: [String: String] = [:] {
        didSet {
            if historyAppNames != oldValue {
                awardsCache = nil
                refoldHistorySearch()
            }
        }
    }
    /// Source qualifications shown before History's derived filters and rows.
    /// Legacy evidence remains visible; defensive span omissions remain in the
    /// source archive and are counted explicitly rather than disappearing.
    @Published var historyIntegrityNotices: [String] = []

    /// A failed correction stays visible and retryable. The archive is not
    /// refreshed until its candidate was atomically persisted.
    @Published var correctionError: String?
    @Published var canUndoCorrection = false
    private(set) var correctionRetryRevision: UInt64 = 0
    var correctionRetry: SessionCorrectionRetry? {
        didSet { correctionRetryRevision &+= 1 }
    }

    /// Undo for an auto-started session: it stops and its record is discarded,
    /// because the app inventing a session is not a thing worth keeping.
    /// Set by the coordinator, which learns from it.
    var onAutoSessionUndone: (() -> Void)?
    /// Something changed by itself with no card to show it: the sentence a
    /// screen reader should say. Set by the coordinator.
    var onAnnounce: ((String) -> Void)?

    /// Time until the next break nudge, and whether one is overdue.
    var breakCountdown: TimeInterval {
        get { clock.breakCountdown }
        set { clock.breakCountdown = newValue }
    }
    @Published var isBreakDue = false
    /// Which kind of break is coming next, so the countdown can name it.
    @Published var nextBreakTier: BreakTier?
    /// The length Start break begins with: the rhythm's break, Flow's
    /// suggestion for the work behind it, or the long break when it is next.
    @Published var suggestedBreakLength: TimeInterval = BreakLength.standard
    /// Reminders are quiet only because the clock is outside the working hours.
    @Published var isOutsideWorkingHours = false
    /// Raised when a break becomes due. The coordinator shows the HUD; the
    /// prompt already carries its own words. True when
    /// the reminder reached the screen, which is the only kind the log keeps.
    var onBreakDue: ((BreakPrompt) -> Bool)?
    /// Time left on the break under way; negative once it is up, which is how
    /// far over it has gone. Zero when none is.
    var breakRemaining: TimeInterval {
        get { clock.breakRemaining }
        set { clock.breakRemaining = newValue }
    }
    var pomodoroRemaining: TimeInterval {
        get { clock.pomodoroRemaining }
        set { clock.pomodoroRemaining = newValue }
    }
    var pomodoroOvertime: TimeInterval {
        get { clock.pomodoroOvertime }
        set { clock.pomodoroOvertime = newValue }
    }
    var pomodoroRemainingShare: Double {
        get { clock.pomodoroRemainingShare }
        set { clock.pomodoroRemainingShare = newValue }
    }
    var pomodoroProgress: Double {
        get { clock.pomodoroProgress }
        set { clock.pomodoroProgress = newValue }
    }
    /// Raised when a Pomodoro work block reaches 0:00 in prompt mode. Returns
    /// true when the HUD reached the screen.
    var onPomodoroWorkDone: ((ActivePomodoro) -> Bool)?
    /// Fired when auto-start breaks transitions straight into a break, so the
    /// coordinator can play the optional work-end sound and haptic cue.
    var onPomodoroWorkDoneAutoBreak: (() -> Void)?
    /// Fired when Pomodoro ends or starts a break, letting the coordinator dismiss
    /// any visible Pomodoro completion HUD.
    var onPomodoroHUDDismiss: (() -> Void)?
    /// A round ended with nobody at the Mac, so its automatic break waits.
    var pomodoroAutoBreakHeld = false
    /// Fired when Pomodoro preferences mutate from a quick menu (e.g. popover/chrome)
    /// so an open Settings window redraws in sync.
    var onPomodoroPreferenceChanged: (() -> Void)?
    /// Internal tracking for Pomodoro coordination across session switches and transitions.
    var isReplacingSessionForPomodoro = false
    var skipAdvancingBreakToNextRound = false
    var previousSessionStateForPomodoro: SessionState = .idle
    var previousHandedOffForPomodoro = false
    var previousSessionThreadForPomodoro: UUID?
    /// Bounded undo snapshots keyed by away decision ID so `undoAwayDecision`
    /// rolls back Pomodoro work credit, round resets, and log mutations cleanly.
    var pomodoroAwayUndoSnapshots: [UUID: PomodoroAwayUndoSnapshot] = [:]
    var pomodoroAwayUndoOrder: [UUID] = []
    /// The reminder last shown, while its break is still due and it has no
    /// answer. Its card leaves by itself; the menu bar goes on offering the
    /// same answers.
    @Published var pendingBreakPrompt: BreakPrompt?
    /// It was answered somewhere, so its card can go.
    var onBreakPromptAnswered: (() -> Void)?
    /// The planned time is up. True when the break-over HUD reached the
    /// screen; until then it is offered again each second.
    var onBreakOver: ((ActiveBreak) -> Bool)?
    /// A break began or ended, however it did.
    var onBreakBegan: (() -> Void)?
    var onBreakEnded: (() -> Void)?
    /// Input since the planned end, told apart from a glance at the screen.
    /// Only `tickBreak` feeds it.
    var sustained = SustainedActivity()
    /// The last break whose end was settled (credited, announced), so each is
    /// settled once however many ways there are to end one.
    var lastSettledBreak: UUID?
    /// Set when the ticker could not save the end of a break: it does not try
    /// again before then.
    var breakEndRetryAfter: Date?
    /// The user declared themselves away. The coordinator suspends the usage
    /// tracker, which the engine cannot reach from `Core`.
    var onAwayBegan: (() -> Void)?
    /// They came back by hand rather than by touching an app.
    var onAwayEnded: (() -> Void)?

    // Internal for SessionStore+Dashboard.swift.
    var cachedWindow: (start: Date, end: Date)?
    var earliestDayCache: (revision: EvidenceRevision, day: Date?)?
    /// Archive callbacks rebuild the dashboard only while its window is on
    /// screen. Hidden changes are coalesced until the next appearance.
    var dashboardVisible = false
    var dashboardArchiveRefreshPending = false
    var dashboardLiveTailRefreshPending = false
    var dashboardReadModelDay: Date?
    var dashboardEvidenceRevision: EvidenceRevision?
    /// History's recent readings: the rail asks for one at a time, but a
    /// reader who opens a week, then its month, then the week again should
    /// not pay for the week twice. Bounded; the oldest goes first.
    var insightReadingCache: [InsightReadingKey: InsightReading] = [:]
    var insightReadingCacheOrder: [InsightReadingKey] = []
    var insightFactsCache: [InsightReadingKey: InsightRangeFacts] = [:]
    var insightFactsCacheOrder: [InsightReadingKey] = []
    var awardsCache: (evidence: EvidenceRevision, dailyGoal: TimeInterval,
                      agentGoalRule: AgentGoalRule, streakMinimum: TimeInterval,
                      goalItems: [DailyGoalItem], goalResults: [String: [DailyGoalResult]],
                      appPurposeGeneration: UInt64, historyAppNamesCount: Int,
                      minute: Int, live: LiveSessionKey, includingRunning: Bool, calendar: Calendar,
                      facts: AwardFacts, goalAwards: [Award])?
    lazy var earnedAwardArchive = AwardArchive(directory: engine.archive.dataDirectoryURL, now: now())
    var awardObservation: AwardObservation?
    /// A day's holes before its away answers split them, from the last time
    /// its story was built: a piece of one is named by the whole hole.
    var storyHoles: [Date: [DateInterval]] = [:]
    /// How many times a hole had to be found by building the day again.
    /// Verification reads it to prove a redraw does not.
    var storyHoleSearchCount = 0
    /// The awards' finished days, held apart so new app use today works out
    /// today alone, and how many times they were worked out.
    var awardPastCache: AwardPast?
    var awardPastComputeCount = 0
    /// How many times the reading was actually built. Verification reads it to
    /// prove a ticking clock no longer rebuilds an unchanged page.
    var insightReadingComputeCount = 0
    /// How many times the Insights surfaces were built. Verification reads it
    /// to prove a page that does not show them does not build them.
    var insightsComputeCount = 0
    /// The journal a search narrows to, kept while the search and the archive
    /// behind it stay the same; its matches walk every record.
    var searchJournalCache: (key: SearchJournalKey, entries: [JournalEntry])?
    /// History's tree: its index, its rows per parent place and its
    /// summaries per place, held until the archive changes.
    var historyTreeCache: HistoryTreeCache?
    /// Lightweight signature of the live session so minute-scoped caches
    /// invalidate immediately when a live session starts, pauses, stops, or
    /// changes category within the same clock minute.
    struct LiveSessionKey: Hashable {
        let isIdle: Bool
        let isRunning: Bool
        let stateName: String
        let isHandedOff: Bool
        let workType: WorkType
        let start: Date?
        let threadID: UUID?

        static let idle = LiveSessionKey(
            isIdle: true, isRunning: false, stateName: SessionState.idle.displayName,
            isHandedOff: false, workType: .deepWork, start: nil, threadID: nil)
    }

    var liveSessionKey: LiveSessionKey {
        LiveSessionKey(
            isIdle: engine.state == .idle,
            isRunning: engine.state.isRunning,
            stateName: engine.state.displayName,
            isHandedOff: engine.isHandedOff,
            workType: engine.activeWorkType,
            start: engine.state == .idle ? nil : engine.sessionStartDate,
            threadID: engine.state == .idle ? nil : engine.activeThreadID)
    }

    var lastTaxonomyStamp: String?
    /// One day of figures shared by the Today and History rails.
    var storyRailDayCache: (day: Date, revision: EvidenceRevision, minute: Int,
                            dailyGoal: TimeInterval, agentGoalRule: AgentGoalRule,
                            live: LiveSessionKey, taxonomy: String, reading: StoryRailDay)?
    /// A day's focus by purpose for activity goals, held like the rail's figures.
    var focusByPurposeCache: (day: Date, revision: EvidenceRevision, minute: Int, overrides: String,
                              live: LiveSessionKey, value: [String: TimeInterval])?
    var historyTreeComputeCount = 0
    /// The find bar's app list, sorted by name once per archive state; it
    /// was sorted afresh on every render, once a second.
    var historyAppListCache: (key: JournalKey, ids: [String])?
    var historyAppListComputeCount = 0
    /// How many times a search's matches were walked.
    var searchJournalComputeCount = 0
    /// App use sorted by start, so a search finds a session's apps by
    /// bisection; held until the evidence changes or the minute that open app
    /// use has reached moves on.
    var historySortedUsageCache: (revision: EvidenceRevision, liveMinute: Int?, usage: SortedUsage)?
    var historySortedUsageComputeCount = 0
    /// The picked app as History tells it, held until the app or the
    /// evidence changes.
    var historyAppLensCache: (key: HistoryLensKey, lens: HistoryAppLens)?
    /// The apps in a search's matched sessions, held as the journal is.
    var historySearchAppsCache: HistorySearchAppsCache?
    /// Every session-day a search looks through, prepared once and held until
    /// the record changes, so a letter typed only looks for words.
    var historySearchIndex: HistorySearchIndex?
    /// The names in the record, so typed words that are one are searched as words.
    var historySearchNames: (revision: Int, names: Set<String>)?
    var historySearchMatchesCache: HistorySearchMatchesCache?
    /// How many times the session-days were gathered, how many had their words
    /// and their apps read, and how many times a search looked through them.
    /// Verification reads these to prove typing and a ticking clock repeat none of it.
    var historySearchIndexBuildCount = 0
    var historySearchTextBuildCount = 0
    var historySearchAppReadCount = 0
    var historySearchMatchCount = 0
    /// How many session-days those searches looked at, and how many days' apps were added up.
    var historySearchLookCount = 0
    var historySearchDayUseCount = 0
    /// How many days' and months' figures were put into those apps' totals.
    var historySearchTotalsAddCount = 0
    /// The newest run of `warmHistorySearch`; an older one stops when it sees another.
    var historySearchWarmPass = 0
    var reviewEvidenceRevision: EvidenceRevision?
    /// Explicit-date Story projections are immutable read models. Historical
    /// values survive ticker frames; current or running dates deliberately
    /// bypass this bounded cache.
    var storyProjectionCache: [StoryDayProjectionCacheKey: StoryDayProjection] = [:]
    var storyProjectionCacheOrder: [StoryDayProjectionCacheKey] = []
    let agentTimelineCache = StoryAgentTimelineCache()
    var agentTimelineArchiveRevision = -1
    var reviewVisible = false
    var reviewRefreshPending = true
    /// Marks a ticker-only Review update: patch the current live day instead
    /// of rebuilding stable all-history evidence.
    var reviewLiveTailRefreshPending = false
    var fullInsightsVisible = false
    var historyMonthInsightClaims: Set<UUID> = []
    var insightsVisible: Bool { fullInsightsVisible || !historyMonthInsightClaims.isEmpty }
    var insightsRefreshPending = true
    var insightMonthStamp: InsightMonthStamp?
    var insightWeekStamp: InsightMonthStamp?
    /// Read-model generations change only after a real rebuild. They support
    /// coalescing diagnostics and keep unchanged ticker frames observable.
    var dashboardReadModelGeneration = 0
    var dashboardArchiveReadModelGeneration = 0
    var reviewReadModelGeneration = 0
    var historyIndexGeneration = 0
    /// Nested archive callbacks join the outer refresh and are consumed once
    /// when its final frame exits.
    var refreshTransactionDepth = 0
    /// The "usual pace" median. Recomputed on refresh rather than every tick:
    /// it walks fourteen days of history and moves at local minute boundaries.
    var cachedTypical: TimeInterval?
    var cachedTypicalMinute: Date?
    var lastLiveFrame: LiveFrame?
    /// Worked seconds of the running thread's earlier stretches today. Rebuilt
    /// on refresh; the ticker adds the live stretch each second.
    // Internal for SessionStore+Dashboard.swift, which rebuilds it.
    var threadBaseSeconds: TimeInterval = 0
    /// Counts ticks so the periodic archive flush can run at its own cadence.
    var tick = 0
    /// Reads one integer per tick. No new timer: the engine is event-driven and
    /// this is the only signal it cannot be told about, because nothing posts a
    /// notification when you *stop* using a machine.
    /// Real HID idle in the product; tests inject `.disabled` so a fixture's
    /// open stretch is not trimmed by however long the build Mac sat untouched.
    let idle: IdleMonitor
    /// The app in front, read when a break ends: the engine drops app
    /// activations during one, and the session that goes on has to be told.
    /// Self-tests hand the store a fixed answer.
    let frontmostApplication: () -> (bundleID: String?, name: String)?
    /// Whether the display is awake, which decides if a low idle reading is a person at the Mac.
    /// Self-tests hand the store a fixed answer.
    let readDisplayAwake: () -> Bool
    /// Who holds the display awake right now: something watched — a video, a
    /// call, a presentation — or a keep-awake app. Set by the coordinator from
    /// powerd's assertion list; the default is neither.
    var readWatching: () -> WatchDetector.Reading = { WatchDetector.Reading() }
    /// Whether the person is in a call. Set by the coordinator from the
    /// microphones and cameras in use; the default is no.
    var readCall: () -> Bool = { false }
    var callCache: (at: Date, value: Bool)?
    /// One reading for `workTraffic` and `workLoad`. Set by the coordinator;
    /// the default reads nothing, so checks never run `nettop`.
    var readWorkTraffic: (@escaping @MainActor (WorkTrafficReader.Reading?) -> Void) -> Void = { _ in }
    /// Set by the coordinator from the lock notifications. While the screen is
    /// locked, no HID reading counts as presence.
    var screenLocked = false
    /// Set by the coordinator on system sleep/wake. Unlike a screen lock or dark
    /// display, true machine sleep suspends background agents too.
    var machineSleeping = false
    /// Raised while the screen is thought locked and there is input. The unlock
    /// notice can go missing, and nothing else would count until the next lock.
    var onInputWhileLocked: (() -> Void)?
    /// All the Mac's clocks at this instant. Set by the coordinator; nil, as in
    /// checks that move only the wall clock, compares nothing.
    var readClocks: (() -> ClockReading)?
    var clockWatch = ClockWatch()
    var watchingCache: (at: Date, value: WatchDetector.Reading)?
    var quietSampler = QuietSampler()
    var workTraffic = WorkTraffic.sending
    var workLoad = WorkTraffic.computing
    var trafficReadPending = false
    var lastTrafficRead: Date?
    /// When an agent's hook last pinged (`AgentPresence.pingName`). Set by
    /// the coordinator; nil until one does.
    var lastAgentPing: Date? {
        didSet {
            guard let ping = lastAgentPing else { lastAlongsidePing = nil; return }
            noteAgentPing(ping, after: oldValue)
        }
    }
    /// Last hook ping that arrived while the person was working in another app
    /// (not inside the agent's own app), so a ping inside the agent's app never
    /// bleeds into `"at once"` shared time on a later app switch.
    var lastAlongsidePing: Date?
    /// The first agent signal since the last input: where an Agent lane span
    /// opens (`SessionStore+AgentLane`).
    var firstAgentSignal: Date?
    /// The latest one, so a silence longer than the presence window starts a new run.
    var latestAgentSignal: Date?
    /// The app each connected agent session runs in, and the one the hook
    /// pings come from: the work app in front when its run began.
    var agentHosts: [AgentSessionKey: String] = [:]
    var agentPingHost: String?
    /// Owns confirmed-active time and suppresses the HID reset caused by wake.
    /// Kept pure so wake versus human input can be exercised with an injected
    /// clock and no CoreGraphics permissions.
    var presenceGate = PresenceGate()
    var pendingWakeActivation: (bundleID: String?, name: String)?
    var deferredAutomationPending = false
    /// The coordinator evaluates automation through this callback only after a
    /// wake has been matched to genuine presence.
    var onDeferredAutomationReady: (() -> Void)?
    var onAutomationStateChanged: (() -> Void)?
    /// Periodic heartbeat from the existing 1 Hz ticker so single-app stretches
    /// and auto-pause timeouts evaluate without waiting for an app switch.
    var onAutomationHeartbeat: (() -> Void)?
    var onRewardHeartbeat: (() -> Void)?

    // Internal for SessionStore+Dashboard.swift; views still never touch this.
    let engine: SessionEngine
    /// Shared clock for live figures and calendar navigation. Production uses
    /// wall time; self-tests advance it without a run loop.
    let now: () -> Date
    /// Owns the work-patterns snapshot and decoded sidecar so redraws do not
    /// share a process-wide cache or re-read the file.
    let workPatternsCache = WorkPatternsCache()
    /// The calendar `periodCalendar` is made from; nil reads the Mac's own each
    /// time. Self-tests hand the store a region or calendar here.
    var periodCalendarBase: Calendar? {
        didSet { refoldHistorySearch() }
    }
    let applicationIsRunning: (String) -> Bool
    let activateApplication: (String, Bool) -> Void
    /// Rebuilt with `continuationCandidates` after archive mutations, so Focus
    /// does not repeatedly scan history while composing its headings and rows.
    var continuationIndex: ContinuationPolicy.Index?
    var continuationRevision = -1
    var continuationExpiry: Timer?
    /// Only an explicit, recorded Stop offers the optional prompt. Saved steps
    /// are projected from session metadata, never preferences or the name field.
    @Published var nextStepPromptID: UUID?
    var featuredStepID: UUID?
    /// Active "Where were you?" field editing a session that has just been parked.
    @Published var parkDraft: ParkWorkDraft?
    var parkedWorkCache: ParkedWorkCache?
    var parkedWorkCacheBuildCount = 0
    var yesterdayStampCache: (day: Date, end: Date, usageID: ObjectIdentifier,
                              revision: Int, overlay: Int, stamp: Int)?
    var tracker: AppUsageTracker?
    var usage: AppUsageArchive?
    /// Sleeps, locks, quits and crashes, which name the holes in a day.
    var machineEventLog: MachineEventLog?
    var ticker: Timer?
    let schedulesTicker: Bool
    /// How many snapshots were actually built. Verification reads it.
    var usageSnapshotComputeCount = 0
    var usageSnapshotCache: (usageID: ObjectIdentifier, revision: Int, second: Int,
                             snapshot: AppUsageSnapshot)?

    /// Live hardware probes (`CGDisplayIsAsleep`, `IdleMonitor`) are enabled
    /// in the shipping app. `SelfTest.run()` sets this to `false` so checks
    /// that omit `idle:` or `readDisplayAwake:` stay deterministic even when a
    /// build Mac or headless CI runner sits untouched past display-sleep time.
    static var usesSystemHardwareDefaults = true

    init(engine: SessionEngine,
         schedulesTicker: Bool = true,
         metadataArchive: SessionMetadataArchive? = nil,
         ambientPower: AmbientPowerLog? = nil,
         breakLog: BreakLog? = nil,
         pomodoroLog: PomodoroLog? = nil,
         pomodoroEngine: PomodoroEngine? = nil,
         activityEvidence: ActivityEvidence? = nil,
         powerMonitor: PowerSourceMonitoring? = nil,
         applicationIsRunning: @escaping (String) -> Bool = {
             !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
         },
         activateApplication: @escaping (String, Bool) -> Void = { bundleID, ignoringOtherApps in
             // `.activateIgnoringOtherApps` is deprecated in macOS 14 (documented as having
             // no effect). Its raw value keeps this call exactly as it was, without the warning.
             let ignoreOtherApps = NSApplication.ActivationOptions(rawValue: 1 << 1)
             NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?
                 .activate(options: ignoringOtherApps ? ignoreOtherApps : [])
         },
         now: @escaping () -> Date = Date.init,
         idle: IdleMonitor? = nil,
         readDisplayAwake: (() -> Bool)? = nil,
         frontmostApplication: @escaping () -> (bundleID: String?, name: String)? = {
             NSWorkspace.shared.frontmostApplication.map {
                 (bundleID: $0.bundleIdentifier, name: $0.localizedName ?? "Unknown")
             }
         }) {
        let useLiveHardware = Self.usesSystemHardwareDefaults && schedulesTicker
        self.idle = idle ?? (useLiveHardware ? IdleMonitor() : .disabled)
        self.readDisplayAwake = readDisplayAwake ?? (useLiveHardware
            ? { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }
            : { true })
        self.frontmostApplication = frontmostApplication
        self.engine = engine
        self.workType = engine.store.defaultWorkType
        self.appliedDefaultWorkType = engine.store.defaultWorkType
        engine.archive.streakMinimum = engine.store.streakMinimum
        engine.archive.quickStartWindowDays = engine.store.suggestionWindowDays
        self.menuBarShowsTime = engine.store.menuBarShowsTime
        self.menuBarShowsBreakCountdown = engine.store.menuBarShowsBreakCountdown
        self.metadataArchive = metadataArchive
            ?? SessionMetadataArchive(directory: engine.archive.dataDirectoryURL)
        self.ambientPower = ambientPower
            ?? AmbientPowerLog(directory: engine.archive.dataDirectoryURL)
        self.breakLog = breakLog
            ?? BreakLog(directory: engine.archive.dataDirectoryURL)
        let resolvedPomodoroLog = pomodoroLog
            ?? PomodoroLog(directory: engine.archive.dataDirectoryURL)
        self.pomodoroLog = resolvedPomodoroLog
        self.pomodoroEngine = pomodoroEngine
            ?? PomodoroEngine(store: engine.store, log: resolvedPomodoroLog, now: now)
        self.pomodoroMenuBarMode = engine.store.pomodoroMenuBarMode
        self.pomodoroMenuBarFormat = engine.store.pomodoroMenuBarFormat
        self.pomodoroMenuBarIcon = engine.store.pomodoroMenuBarIcon
        self.pomodoroOvertimeDisplay = engine.store.pomodoroOvertimeDisplay
        self.pomodoroPreset = engine.store.pomodoroPreset
        self.pomodoroCycleMode = engine.store.pomodoroCycleMode
        self.pomodoroIdleStartBehavior = engine.store.pomodoroIdleStartBehavior
        self.activityEvidence = activityEvidence ?? ActivityEvidence(
            archive: BeatArchive(directory: engine.archive.dataDirectoryURL.appendingPathComponent(BeatArchive.folderName)))
        self.powerMonitor = powerMonitor
        let recoveredObservations = engine.store.pendingPowerObservations
        let recoveredTransferError = engine.store.pendingPowerMetadataError
        self.pendingPowerObservations = recoveredObservations
        self.pendingPowerTransfers = engine.store.pendingPowerTransfers
        self.pendingPowerTransferError = recoveredTransferError
        self.powerMetadataError = recoveredObservations.lazy
            .compactMap(\.lastError).first ?? recoveredTransferError
        self.schedulesTicker = schedulesTicker
        self.now = now
        self.applicationIsRunning = applicationIsRunning
        self.activateApplication = activateApplication
        self.automaticActivityRecord = engine.activeAutomaticAction.map {
            AutomaticActivityRecord(action: $0, resultingRecordID: engine.activeRecordID)
        }
        engine.threadContextMatcher = { [weak self] app in
            self?.runningThreadUses(app) ?? true
        }
        engine.onStateChanged = { [weak self] state in
            DispatchQueue.main.async { self?.apply(state) }
        }
        engine.onNeedsDecision = { [weak self] away, _ in
            DispatchQueue.main.async {
                self?.pendingAwayRange = self?.engine.pendingAwayRange
                self?.pendingAway = away
            }
        }
        powerMonitor?.start { [weak self] observation in
            guard let self else { return }
            // A reading belongs to the running stretch, or to the day.
            if self.engine.state == .idle {
                self.ambientPower.append(observation, now: self.now())
            } else {
                self.enqueuePowerObservation(observation, for: self.engine.activeRecordID)
            }
            // The projection cache is not emptied here: a reading belongs to
            // today or the running stretch, and the cache never holds either.
            self.objectWillChange.send()
        }
        restorePomodoroOnInit()
        apply(engine.state)
        recoverSharingIfNeeded()
        if schedulesTicker {
            dayChangeObserver = NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged, object: nil, queue: .main
            ) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    private var dayChangeObserver: NSObjectProtocol?

    deinit {
        ticker?.invalidate()
        continuationExpiry?.invalidate()
        powerMonitor?.stop()
        if let dayChangeObserver { NotificationCenter.default.removeObserver(dayChangeObserver) }
    }
}
