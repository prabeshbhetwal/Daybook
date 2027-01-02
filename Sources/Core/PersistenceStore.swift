import Foundation

/// Codable wrapper over `UserDefaults` (C7). Holds the live session snapshot,
/// category overrides, threshold and the active session name.
/// Session history lives in `SessionArchive`, not here.
final class PersistenceStore {

    private enum Key {
        static let state = "fc.state"
        static let overrides = "fc.overrides"
        static let purposeOverrides = "fc.purposeOverrides"
        static let purposeOverrideChanges = "fc.purposeOverrideChanges"
        static let appPurposes = "fc.appPurposes"
        static let dismissedAppCategorySuggestions = "fc.dismissedAppCategorySuggestions"
        static let dailyGoal = "fc.dailyGoal"
        static let autoSessions = "fc.autoSessions"
        static let autoStartDwell = "fc.autoStartDwell"
        static let autoSessionsIncludeQuietReading = "fc.autoSessionsIncludeQuietReading"
        static let rewardsEnabled = "fc.rewardsEnabled"
        static let hapticsEnabled = "fc.hapticsEnabled"
        static let hapticStrength = "fc.hapticStrength"
        static let hapticStyle = "fc.hapticStyle"
        static let hapticDuration = "fc.hapticDuration"
        static let useAppleIntelligence = "fc.useAppleIntelligence"
        static let yesterdayNoteDismissedDay = "fc.yesterdayNoteDismissedDay"
        static let rewardLog = "fc.rewardLog"
        static let learning = "fc.learning"
        static let logGrouping = "fc.logGrouping"
        static let threshold = "fc.threshold"
        static let name = "fc.name"
        static let recentActivities = "fc.recentActivities"
        static let menuSessions = "fc.menuSessions"
        static let menuApps = "fc.menuApps"
        static let trackingDisabled = "fc.trackingDisabled"
        static let remindersDisabled = "fc.remindersDisabled"
        static let autoSessionPauseLimit = "fc.breakLength"
        static let breakOverSound = "fc.breakOverSound"
        static let menuBarShowsBreakCountdown = "fc.menuBarShowsBreakCountdown"
        static let lastBreakNotice = "fc.lastBreakNotice"
        static let lastBreakWork = "fc.lastBreakWork"
        /// The `fc.lastBreakNotice` the stored work length was written with.
        static let lastBreakWorkAt = "fc.lastBreakWorkAt"
        static let breakClock = "fc.breakClock"
        static let breakSchedule = "fc.breakSchedule"
        static let breakEyes = "fc.breakEyes"
        static let breakGuard = "fc.breakGuard"
        static let breakGuardMinutes = "fc.breakGuardMinutes"
        /// No longer read or written; erased so an older build's value goes.
        static let retiredWorkInterval = "fc.workInterval"
        static let lastBreakTier = "fc.lastBreakTier"
        static let longAwayCap = "fc.longAwayCap"
        static let fullPromptAfter = "fc.fullPromptAfter"
        static let period = "fc.period"
        /// No longer read: the window always opens on the day. Kept so erasing
        /// all data still clears a value an earlier version saved.
        static let defaultAppTabRawValue = "fc.defaultAppTab"
        static let storyTileOrderRawValue = "fc.storyTileOrder"
        static let expandsEntryDetails = "fc.expandsEntryDetails"
        static let interfaceDensityRawValue = "fc.interfaceDensity"
        static let interfaceZoom = "fc.interfaceZoom"
        static let appearanceRawValue = "fc.appearancePreference"
        static let showsTimelineLabels = "fc.showsTimelineLabels"
        static let showsAskButton = "fc.showsAskButton"
        static let askPlacement = "fc.askPlacement"
        static let pendingPowerObservations = "fc.pendingPowerObservations"
        static let pendingAmbientPowerOwners = "fc.pendingAmbientPowerOwners"
        static let pendingPowerTransfers = "fc.pendingPowerTransfers"
        static let pendingPowerMetadataError = "fc.pendingPowerMetadataError"
        static let activityRules = "fc.activityRules"
        static let dailyGoalItems = "fc.dailyGoalItems"
        static let goalsMigratedVersion = "fc.goalsMigratedVersion"
        static let goalResultsByDay = "fc.goalResultsByDay"
        static let goalSnapshotsByDay = "fc.goalSnapshotsByDay"
        static let goalResultsBeforeCorrection = "fc.goalResultsBeforeCorrection"
        static let guessUnassignedApps = "fc.guessUnassignedApps"
        static let activityRuleAutomationEnabled = "fc.activityRuleAutomationEnabled"
        static let activityRuleVersion = "fc.activityRuleVersion"
        static let automaticActivityRecord = "fc.automaticActivityRecord"
        static let retiredRuleCooldown = "fc.activityRuleCooldownUntil"
        static let automaticStartsHeldSince = "fc.automaticStartsHeldSince"
        static let workTypes = "fc.workTypes"
        static let savedActivities = "fc.savedActivities"
        static let categoryChoices = "fc.categoryChoices"
        static let idlePauseThreshold = "fc.idlePauseThreshold"
        static let agentQuietPolicy = "fc.agentQuietPolicy"
        static let agentUnattendedLimit = "fc.agentUnattendedLimit"
        static let labsHandOff = "fc.labs.handOffToAgent"
        static let labsHandOffSurvivesLock = "fc.labs.handOffSurvivesScreenLock"
        /// Retired: an agent window in front or a keep-awake app is no longer
        /// presence. Kept so a reset still clears an old value.
        static let countsAgentAppInFront = "fc.countsAgentAppInFront"
        static let noticesAppsAtWork = "fc.noticesAppsAtWork"
        static let countsKeepAwake = "fc.countsKeepAwake"
        static let streakMinimum = "fc.streakMinimum"
        static let minimumRecordedSession = "fc.minimumRecordedSession"
        static let retiredContinueWindow = "fc.continueWindow"
        static let defaultWorkType = "fc.defaultWorkType"
        static let menuBarShowsTime = "fc.menuBarShowsTime"
        static let showsMenuBarIcon = "fc.showsMenuBarIcon"
        static let dockIconMode = "fc.dockIconMode"
        static let paceWindowDays = "fc.paceWindowDays"
        static let suggestionWindowDays = "fc.suggestionWindowDays"
        // Phase 1's reminder switches. Read through `legacyDisabledBreakTiers`; nothing writes it.
        static let breakTiersDisabled = "fc.breakTiersDisabled"
        static let quietFold = "fc.quietFold"
        static let looseGapBridge = "fc.looseGapBridge"
        static let nameCategoryKept = "fc.nameCategoryKept"
        static let onboarded = "fc.onboarded"
        static let whatsNewReadVersion = "fc.whatsNewReadVersion"
        static let welcomeLeftAt = "fc.welcomeLeftAt"
        static let globalShortcut = "fc.globalShortcut"
        static let parkGlobalShortcut = "fc.parkGlobalShortcut"
        static let openWaitingAgentShortcut = "fc.openWaitingAgentShortcut"
        static let appShortcuts = "fc.appShortcuts"
        static let skippedConfirmations = "fc.skippedConfirmations"
        static let nameSuggestionKept = "fc.nameSuggestionKept"
        static let backupSchedule = "fc.backupSchedule"
        static let backupRetention = "fc.backupRetention"
        static let backupFolder = "fc.backupFolder"
        static let backupFolderBookmark = "fc.backupFolderBookmark"
        static let backupLog = "fc.backupLog"
        static let backupOfferPending = "fc.backupOfferPending"
        static let loginOfferPending = "fc.loginOfferPending"
        static let activePomodoro = "fc.activePomodoro"
        static let pomodoroPreset = "fc.pomodoroPreset"
        static let pomodoroCustom = "fc.pomodoroCustom"
        static let pomodoroCycleMode = "fc.pomodoroCycleMode"
        static let pomodoroMenuBarMode = "fc.pomodoroMenuBarMode"
        static let pomodoroMenuBarFormat = "fc.pomodoroMenuBarFormat"
        static let pomodoroMenuBarIcon = "fc.pomodoroMenuBarIcon"
        static let pomodoroOvertimeDisplay = "fc.pomodoroOvertimeDisplay"
        static let pomodoroIdleStartBehavior = "fc.pomodoroIdleStartBehavior"
        static let pomodoroOnSessionStop = "fc.pomodoroOnSessionStop"
        static let pomodoroPauseBehavior = "fc.pomodoroPauseBehavior"
        static let pomodoroAwayBehavior = "fc.pomodoroAwayBehavior"
        static let pomodoroHandOffBehavior = "fc.pomodoroHandOffBehavior"
        static let pomodoroAutoStartBreak = "fc.pomodoroAutoStartBreak"
        static let pomodoroAutoStartNextRound = "fc.pomodoroAutoStartNextRound"
        static let pomodoroWorkEndSound = "fc.pomodoroWorkEndSound"
        static let pomodoroBreakReminderPolicy = "fc.pomodoroBreakReminderPolicy"
        static let finishLineMinute = "fc.finishLineMinute"
        static let finishLineEarlyDay = "fc.finishLineEarlyDay"
        static let finishLineSettledDays = "fc.finishLineSettledDays"
        static let firstThingTomorrow = "fc.firstThingTomorrow"
        static let useCalendar = "fc.useCalendar"
        static let excludedCalendarIDs = "fc.excludedCalendarIDs"
    }

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Raw-data-keyed in-memory cache so repeated reads of `goalResultsByDay`
    /// avoid re-decoding multi-year JSON while staying coherent across stores
    /// sharing the same `UserDefaults`.
    private var cachedGoalResults: (raw: Data, value: [String: [DailyGoalResult]])?

    private func encodeAndStore<T: Encodable>(_ value: T, forKey key: String) -> Data? {
        do {
            let data = try encoder.encode(value)
            defaults.set(data, forKey: key)
            return data
        } catch {
            Diagnostics.log("failed to encode preference \(key): \(error)")
            return nil
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // The catalogue is process-wide and this store is its only writer, so
        // a new store installs what it holds — including nothing, which puts
        // every built-in back to its default.
        WorkTypeCatalog.shared.apply(customisations: workTypeDefinitions)
        AppPurposeCatalog.shared.apply(customisations: appPurposeDefinitions)
        AppShortcutCatalog.shared.apply(overrides: appShortcutOverrides)
        migrateCategoryGoals()
    }

    /// Before the Agent lane, agent time counted as work by default. A Mac
    /// that already ran the app keeps that (Count with my time), so its goals
    /// do not drop overnight; a new one starts on Track separately. Written
    /// once, so a later first run is never taken for an old install. The
    /// caller decides by the welcome's own rule, which also knows history.
    func settleAgentQuietPolicy(isExistingInstall: Bool) {
        guard defaults.string(forKey: Key.agentQuietPolicy) == nil else { return }
        let policy: AgentQuietPolicy = isExistingInstall ? .countAsWork : .trackSeparately
        defaults.set(policy.rawValue, forKey: Key.agentQuietPolicy)
    }

    // MARK: - First run

    /// Whether the welcome has been answered — read through, stepped past or
    /// skipped. Absent means this Mac has never met the app.
    var hasOnboarded: Bool {
        get { defaults.bool(forKey: Key.onboarded) }
        set { defaults.set(newValue, forKey: Key.onboarded) }
    }

    /// The version whose What's New was last read, or the one a new install
    /// began with. Nil on a Mac that has not met What's New yet.
    var whatsNewReadVersion: String? {
        get { defaults.string(forKey: Key.whatsNewReadVersion) }
        set { defaults.set(newValue, forKey: Key.whatsNewReadVersion) }
    }

    /// The chapter a welcome was on when the app last stopped mid-tour. Kept
    /// while the tour runs and cleared when it ends however it ends, so it is
    /// only ever present for a tour that was interrupted, by a quit or a crash.
    var welcomeLeftAt: FirstRunChapter? {
        get { defaults.string(forKey: Key.welcomeLeftAt).flatMap(FirstRunChapter.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: Key.welcomeLeftAt) }
    }

    // MARK: - Learned category choices

    /// The last few categories chosen when a session was started with each
    /// app in front, newest last. What the app suggests next time it sees
    /// that app, ahead of its fixed guesses.
    var categoryChoices: [String: [String]] {
        get { storedDictionary(Key.categoryChoices) }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Key.categoryChoices) }
            else { defaults.set(newValue, forKey: Key.categoryChoices) }
        }
    }

    static let categoryChoiceMemory = 3

    func rememberCategoryChoice(_ workType: WorkType, for bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty, !workType.isBreak else { return }
        var choices = categoryChoices
        var recent = choices[bundleID] ?? []
        recent.append(workType.rawValue)
        choices[bundleID] = Array(recent.suffix(PersistenceStore.categoryChoiceMemory))
        categoryChoices = choices
    }

    // MARK: - Saved activities

    /// The user's pinned activities, in their order.
    var savedActivities: [SavedActivity] {
        get {
            guard let decoded = decode([SavedActivity].self, forKey: Key.savedActivities) else { return [] }
            return SavedActivities.normalised(decoded)
        }
        set {
            let normalised = SavedActivities.normalised(newValue)
            if normalised.isEmpty {
                defaults.removeObject(forKey: Key.savedActivities)
            } else if let data = try? encoder.encode(normalised) {
                defaults.set(data, forKey: Key.savedActivities)
            }
        }
    }

    // MARK: - Categories

    /// The user's half of the category catalogue: edits to built-ins, stored
    /// under the built-in's identifier, and the categories they made. Writing
    /// here is what changes what every surface shows.
    var workTypeDefinitions: [WorkTypeDefinition] {
        get {
            guard let decoded = decode([WorkTypeDefinition].self, forKey: Key.workTypes) else { return [] }
            return decoded
        }
        set {
            var seen = Set<String>()
            let normalised = newValue.filter { !$0.isHidden && seen.insert($0.id).inserted }
            if normalised.isEmpty {
                defaults.removeObject(forKey: Key.workTypes)
            } else if let data = try? encoder.encode(normalised) {
                defaults.set(data, forKey: Key.workTypes)
            }
            installCatalogue()
        }
    }

    /// Whether the goal list has taken over from the categories' own goal field.
    var goalsMigrated: Bool { defaults.integer(forKey: Key.goalsMigratedVersion) >= 1 }

    /// The catalogue with the user's categories and, once the list is the one
    /// truth, each category's goal from it.
    private func installCatalogue() {
        WorkTypeCatalog.shared.apply(
            customisations: workTypeDefinitions,
            goals: goalsMigrated ? DailyGoalList.categorySeconds(dailyGoalItems) : nil)
    }

    /// Moves the goals set on categories into the goal list, once. The list is
    /// written before the flag, so a write that fails or a launch cut short
    /// leaves the flag unset and the next launch tries again; a goal already in
    /// the list is never added twice.
    private func migrateCategoryGoals() {
        guard !goalsMigrated else { return installCatalogue() }
        let existing = dailyGoalItems
        let migrated = DailyGoalList.migrated(from: WorkTypeCatalog.shared.allDefinitions, into: existing)
        if migrated != existing {
            guard let data = try? encoder.encode(migrated) else { return }
            defaults.set(data, forKey: Key.dailyGoalItems)
            guard decode([DailyGoalItem].self, forKey: Key.dailyGoalItems) == migrated else { return }
        }
        // Only when every goal moved: one that did not fit stays on its category,
        // and the next launch tries again.
        if !DailyGoalList.hasUnmoved(WorkTypeCatalog.shared.allDefinitions, in: migrated) {
            defaults.set(1, forKey: Key.goalsMigratedVersion)
        }
        installCatalogue()
    }

    /// Sets, changes or (for nil or zero) removes a category's daily goal in the
    /// list. Refused when the list is full.
    @discardableResult
    func setCategoryGoal(_ id: String, seconds: TimeInterval?) -> Bool {
        var items = dailyGoalItems
        let index = items.firstIndex { $0.target == .category(id) && $0.kind == .target }
        if let seconds, seconds > 0 {
            if let index { items[index].seconds = seconds; items[index].isPaused = false } else {
                let item = DailyGoalItem(target: .category(id), kind: .target, seconds: seconds)
                guard DailyGoalList.canAdd(item, to: items) else { return false }
                items.append(item)
            }
        } else if let index {
            items.remove(at: index)
        }
        dailyGoalItems = items
        return true
    }

    // MARK: - Live state

    func loadState() -> PersistedState? {
        guard let data = defaults.data(forKey: Key.state) else { return nil }
        do {
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            setAside(data, forKey: Key.state, "\(error)")
            return nil
        }
    }

    func saveState(_ state: PersistedState) {
        do {
            defaults.set(try encoder.encode(state), forKey: Key.state)
        } catch {
            Diagnostics.log("failed to persist state: \(error)")
        }
    }

    var pendingPowerObservations: [PendingPowerObservation] {
        get {
            decode([PendingPowerObservation].self, forKey: Key.pendingPowerObservations) ?? []
        }
        set {
            guard !newValue.isEmpty else {
                defaults.removeObject(forKey: Key.pendingPowerObservations)
                return
            }
            if let data = try? encoder.encode(newValue) {
                defaults.set(data, forKey: Key.pendingPowerObservations)
            }
        }
    }

    /// A discarded stretch still owns its readings until the idle log is durable.
    var pendingAmbientPowerOwners: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Key.pendingAmbientPowerOwners) ?? []).compactMap(UUID.init(uuidString:))) }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Key.pendingAmbientPowerOwners) }
            else { defaults.set(newValue.map(\.uuidString).sorted(), forKey: Key.pendingAmbientPowerOwners) }
        }
    }

    var pendingPowerTransfers: [PendingPowerTransfer] {
        get {
            decode([PendingPowerTransfer].self, forKey: Key.pendingPowerTransfers) ?? []
        }
        set {
            guard !newValue.isEmpty else {
                defaults.removeObject(forKey: Key.pendingPowerTransfers)
                return
            }
            if let data = try? encoder.encode(newValue) {
                defaults.set(data, forKey: Key.pendingPowerTransfers)
            }
        }
    }

    var pendingPowerMetadataError: String? {
        get { defaults.string(forKey: Key.pendingPowerMetadataError) }
        set {
            if let newValue { defaults.set(newValue, forKey: Key.pendingPowerMetadataError) }
            else { defaults.removeObject(forKey: Key.pendingPowerMetadataError) }
        }
    }

    /// A bounded recent-name list survives short sessions and relaunches. It
    /// stores only names the user submitted, never an unfinished text draft.
    var recentActivities: [QuickStart] {
        guard let items = decode([QuickStart].self, forKey: Key.recentActivities) else { return [] }
        return ActivityChoices.merging(items, [])
    }

    func rememberActivity(name: String, workType: WorkType) {
        let updated = ActivityChoices.merging(
            [QuickStart(id: "", name: name, workType: workType)], recentActivities)
        guard let data = try? encoder.encode(updated) else { return }
        defaults.set(data, forKey: Key.recentActivities)
    }

    // MARK: - Category overrides (D4)

    /// Bundle ID → `AppPurpose.rawValue`. Separate from `overrides`, which is
    /// the auto-pause category: one answers "what is this app", the other
    /// "should it pause me", and a single dictionary could not express both.
    /// Focused seconds targeted per day.
    var dailyGoal: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.dailyGoal)
            return stored > 0 ? stored : FocusConstants.defaultDailyGoal
        }
        set { defaults.set(max(600, newValue), forKey: Key.dailyGoal) }
    }

    /// Both default on. `object(forKey:)` distinguishes "never set" from "off",
    /// which `bool(forKey:)` alone cannot.
    var autoSessionsEnabled: Bool {
        get { defaults.object(forKey: Key.autoSessions) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoSessions) }
    }

    var activityRules: [ActivityRule] {
        get {
            guard let decoded = decode([ActivityRule].self, forKey: Key.activityRules) else { return [] }
            var seen = Set<UUID>()
            return decoded.filter { seen.insert($0.id).inserted }
        }
        set {
            var seen = Set<UUID>()
            let normalised = newValue.compactMap { rule -> ActivityRule? in
                guard seen.insert(rule.id).inserted else { return nil }
                return ActivityRule(id: rule.id, name: rule.name, workType: rule.workType,
                    bundleIDs: rule.bundleIDs, isEnabled: rule.isEnabled,
                    startAfter: rule.startAfter)
            }
            guard let data = try? encoder.encode(normalised) else { return }
            defaults.set(data, forKey: Key.activityRules)
            bumpActivityRuleVersion()
        }
    }

    /// The several goals of a day, in the person's order, exactly as stored:
    /// use `DailyGoalList.usable` to read it. Empty until the goal list becomes
    /// the one truth; the category goal field is still read.
    var dailyGoalItems: [DailyGoalItem] {
        get { decode([DailyGoalItem].self, forKey: Key.dailyGoalItems) ?? [] }
        set {
            guard let data = try? encoder.encode(newValue) else { return }
            defaults.set(data, forKey: Key.dailyGoalItems)
            installCatalogue()
        }
    }

    /// The goals that stood on each day, written while the day is current, so a
    /// closed day is judged by its own goals and never by ones added later.
    var goalSnapshotsByDay: [String: [DailyGoalItem]] {
        get { decodeDays([DailyGoalItem].self, forKey: Key.goalSnapshotsByDay) ?? [:] }
        set { _ = encodeAndStore(newValue, forKey: Key.goalSnapshotsByDay) }
    }

    /// The results of the days whose app limits were judged again, as they were before; empty once that was
    /// looked at and no day needed it, nil until then. Written once, and kept so the change can be undone.
    var goalResultsBeforeCorrection: [String: [DailyGoalResult]]? {
        get { decode([String: [DailyGoalResult]].self, forKey: Key.goalResultsBeforeCorrection) }
        set { _ = encodeAndStore(newValue ?? [:], forKey: Key.goalResultsBeforeCorrection) }
    }

    /// What each goal came to on each day, keyed by `DailyGoalList.dayKey`.
    /// A day's results are written with the day, and recomputed only for the focus a later change to its
    /// sessions moves (`SessionStore.keepingClosedGoals`, `rejudgingClosedGoals`).
    var goalResultsByDay: [String: [DailyGoalResult]] {
        get {
            guard let data = defaults.data(forKey: Key.goalResultsByDay) else {
                cachedGoalResults = nil
                return [:]
            }
            if let cached = cachedGoalResults, cached.raw == data { return cached.value }
            guard let decoded = decodeDays([DailyGoalResult].self, forKey: Key.goalResultsByDay) else {
                cachedGoalResults = nil
                return [:]
            }
            // What is stored now: days that did not read have been taken out of it.
            cachedGoalResults = (defaults.data(forKey: Key.goalResultsByDay) ?? data, decoded)
            return decoded
        }
        set {
            if let data = encodeAndStore(newValue, forKey: Key.goalResultsByDay) {
                cachedGoalResults = (data, newValue)
            }
        }
    }

    /// The old guessing switch was masked while rules were active. It is not
    /// consent to start sessions outside those rules after an update.
    var guessUnassignedApps: Bool {
        get { defaults.bool(forKey: Key.guessUnassignedApps) }
        set { defaults.set(newValue, forKey: Key.guessUnassignedApps) }
    }

    var usesFocusDetector: Bool {
        activityRuleAutomationEnabled ? guessUnassignedApps : autoSessionsEnabled
    }

    var activityRuleAutomationEnabled: Bool {
        get { defaults.bool(forKey: Key.activityRuleAutomationEnabled) }
        set {
            guard newValue != activityRuleAutomationEnabled else { return }
            defaults.set(newValue, forKey: Key.activityRuleAutomationEnabled)
            bumpActivityRuleVersion()
        }
    }

    var activityRuleVersion: UInt64 {
        UInt64(max(0, defaults.integer(forKey: Key.activityRuleVersion)))
    }

    private func bumpActivityRuleVersion() {
        defaults.set(Int(min(UInt64(Int.max), activityRuleVersion &+ 1)),
                     forKey: Key.activityRuleVersion)
    }

    var automationMode: AutomationMode {
        activityRuleAutomationEnabled ? .activityRules
            : (autoSessionsEnabled ? .legacyHeuristic : .off)
    }

    var automaticActivityRecord: AutomaticActivityRecord? {
        get {
            decode(AutomaticActivityRecord.self, forKey: Key.automaticActivityRecord)
        }
        set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.automaticActivityRecord)
                return
            }
            _ = encodeAndStore(newValue, forKey: Key.automaticActivityRecord)
        }
    }

    /// When Stop or Undo last asked for quiet; nil once the person has moved
    /// on (`AutomaticStartHold`). Kept across a relaunch, which is not moving on.
    var automaticStartsHeldSince: Date? {
        get { defaults.object(forKey: Key.automaticStartsHeldSince) as? Date }
        set { defaults.set(newValue, forKey: Key.automaticStartsHeldSince) }
    }

    var rewardsEnabled: Bool {
        get { defaults.object(forKey: Key.rewardsEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.rewardsEnabled) }
    }

    /// A pulse on the trackpad and an MX Master 4 with notices. Off until the
    /// person turns it on, so any macOS permission prompt comes then.
    var hapticsEnabled: Bool {
        get { defaults.object(forKey: Key.hapticsEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.hapticsEnabled) }
    }

    var hapticStrength: HapticStrength {
        get {
            (defaults.string(forKey: Key.hapticStrength).flatMap(HapticStrength.init(rawValue:))) ?? .medium
        }
        set { defaults.set(newValue.rawValue, forKey: Key.hapticStrength) }
    }

    var hapticStyle: HapticStyle {
        get {
            (defaults.string(forKey: Key.hapticStyle).flatMap(HapticStyle.init(rawValue:))) ?? .tap
        }
        set { defaults.set(newValue.rawValue, forKey: Key.hapticStyle) }
    }

    var hapticDuration: HapticDuration {
        get {
            (defaults.string(forKey: Key.hapticDuration).flatMap(HapticDuration.init(rawValue:))) ?? .short
        }
        set { defaults.set(newValue.rawValue, forKey: Key.hapticDuration) }
    }

    var hapticProfile: HapticProfile {
        HapticProfile(strength: hapticStrength, style: hapticStyle, duration: hapticDuration)
    }

    /// Notes and suggestions written by Apple's on-device model, where this Mac
    /// has one. On until the person turns it off; with no model it does nothing.
    var useAppleIntelligence: Bool {
        get { defaults.object(forKey: Key.useAppleIntelligence) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.useAppleIntelligence) }
    }

    /// The day whose Yesterday notice was dismissed, so it stays gone on a relaunch.
    var yesterdayNoteDismissedDay: Date? {
        get { defaults.object(forKey: Key.yesterdayNoteDismissedDay) as? Date }
        set {
            if let newValue { defaults.set(newValue, forKey: Key.yesterdayNoteDismissedDay) }
            else { defaults.removeObject(forKey: Key.yesterdayNoteDismissedDay) }
        }
    }

    /// `RewardKind.rawValue` → when it last fired. Persisted so a relaunch
    /// cannot reset the app into repeating itself.
    var rewardLog: [String: Date] {
        get { storedDictionary(Key.rewardLog) }
        set { defaults.set(newValue, forKey: Key.rewardLog) }
    }

    /// What the app has learned about its own guesses, per app. JSON rather
    /// than a plist dictionary because the value is a struct, and encoding it
    /// keeps the shape in one place.
    /// Grouped by app by default: the chronological list made the reader scroll
    /// and add up ten rows to answer "how long was I in this app".
    var logGrouping: LogGrouping {
        get {
            (defaults.string(forKey: Key.logGrouping)).flatMap(LogGrouping.init) ?? .byApp
        }
        set { defaults.set(newValue.rawValue, forKey: Key.logGrouping) }
    }

    var autoStartLearning: [String: LearnedSignal] {
        get {
            decode([String: LearnedSignal].self, forKey: Key.learning) ?? [:]
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.learning)
        }
    }

    var purposeOverrides: [String: String] {
        get { PurposeMap.canonicalOverrides(storedDictionary(Key.purposeOverrides)) }
        set { defaults.set(PurposeMap.canonicalOverrides(newValue), forKey: Key.purposeOverrides) }
    }

    /// Lowercased bundle identifiers whose learned App Category suggestions
    /// the user dismissed in Settings so they stay hidden across relaunches.
    var dismissedAppCategorySuggestions: Set<String> {
        get {
            Set((defaults.stringArray(forKey: Key.dismissedAppCategorySuggestions) ?? [])
                .map { $0.lowercased() }
                .filter { !$0.isEmpty })
        }
        set {
            let cleaned = Array(Set(newValue.map { $0.lowercased() }.filter { !$0.isEmpty })).sorted()
            if cleaned.isEmpty {
                defaults.removeObject(forKey: Key.dismissedAppCategorySuggestions)
            } else {
                defaults.set(cleaned, forKey: Key.dismissedAppCategorySuggestions)
            }
        }
    }

    /// Edited built-in app categories and user-created app categories.
    /// Built-ins without an entry here use `AppPurposeCatalog.builtInDefinitions`.
    var appPurposeDefinitions: [AppPurposeDefinition] {
        get { decode([AppPurposeDefinition].self, forKey: Key.appPurposes) ?? [] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Key.appPurposes)
            } else {
                _ = encodeAndStore(newValue, forKey: Key.appPurposes)
            }
            AppPurposeCatalog.shared.apply(customisations: newValue)
        }
    }

    /// When each app's category choice last changed (lowercased bundle id to seconds since 2001), so a
    /// summary kept from before the change is known to be stale and one kept after it is not.
    var purposeOverrideChanges: [String: Double] {
        get {
            let changes: [String: Double] = storedDictionary(Key.purposeOverrideChanges)
            return Dictionary(changes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: max)
        }
        set { defaults.set(newValue, forKey: Key.purposeOverrideChanges) }
    }

    /// Saves the category choices, noting when each app whose category changed did so.
    func savePurposeOverrides(_ choices: [String: String], at moment: Date) {
        let previous = purposeOverrides
        let next = PurposeMap.canonicalOverrides(choices)
        var changes = purposeOverrideChanges
        for app in Set(previous.keys).union(next.keys)
        where (previous[app] ?? "") != (next[app] ?? "") {
            changes[app] = moment.timeIntervalSinceReferenceDate
        }
        purposeOverrides = next
        purposeOverrideChanges = changes
    }

    var overrides: [String: String] {
        get { storedDictionary(Key.overrides) }
        set { defaults.set(newValue, forKey: Key.overrides) }
    }

    // MARK: - Preferences

    var breakThreshold: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.threshold)
            guard stored > 0 else { return FocusConstants.defaultThreshold }
            return stored
        }
        set { defaults.set(newValue, forKey: Key.threshold) }
    }

    /// Past this, an absence ends the session instead of asking about it. A
    /// preference rather than a constant because the honest answer differs by
    /// life: a school run is not a night, and where one ends and the other
    /// begins is not something this app can know.
    var longAwayCap: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.longAwayCap)
            guard stored > 0 else { return FocusConstants.defaultLongAwayCap }
            return stored
        }
        set { defaults.set(newValue, forKey: Key.longAwayCap) }
    }

    /// Past this an absence is asked about on a blurred screen; under it, from
    /// the menu bar. Nil is Never — stored as 0 so it survives as a choice,
    /// while a missing key reads as the default.
    var fullPromptAfter: TimeInterval? {
        get {
            guard let stored = defaults.object(forKey: Key.fullPromptAfter) as? Double else {
                return FocusConstants.defaultFullPromptAfter
            }
            return stored > 0 ? stored : nil
        }
        set { defaults.set(newValue ?? 0, forKey: Key.fullPromptAfter) }
    }

    var sessionName: String {
        get { defaults.string(forKey: Key.name) ?? "" }
        set { defaults.set(newValue, forKey: Key.name) }
    }

    /// How many newest grouped app sessions Today shows after an app is selected.
    /// The historical key name is retained for preference compatibility; a
    /// missing key means the default rather than zero.
    var menuSessionCount: Int {
        get {
            let stored = defaults.integer(forKey: Key.menuSessions)
            return stored > 0 ? stored : FocusConstants.defaultMenuSessions
        }
        set { defaults.set(max(1, newValue), forKey: Key.menuSessions) }
    }

    /// How many apps the menu bar lists.
    var menuAppCount: Int {
        get {
            let stored = defaults.integer(forKey: Key.menuApps)
            return stored > 0 ? stored : FocusConstants.defaultMenuApps
        }
        set { defaults.set(max(1, newValue), forKey: Key.menuApps) }
    }

    /// Background app-usage tracking. Defaults to on; stored inverted so that a
    /// missing key reads as enabled.
    var isUsageTrackingEnabled: Bool {
        get { !defaults.bool(forKey: Key.trackingDisabled) }
        set { defaults.set(!newValue, forKey: Key.trackingDisabled) }
    }

    /// Stored inverted so a missing key reads as enabled.
    var remindersEnabled: Bool {
        get { !defaults.bool(forKey: Key.remindersDisabled) }
        set { defaults.set(!newValue, forKey: Key.remindersDisabled) }
    }

    /// A sound with the break-over prompt. On unless turned off.
    var breakOverSound: Bool {
        get { defaults.object(forKey: Key.breakOverSound) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.breakOverSound) }
    }

    /// Whether the menu bar counts a break down beside the cup. On unless
    /// turned off; off, the cup alone says a break is under way.
    var menuBarShowsBreakCountdown: Bool {
        get { defaults.object(forKey: Key.menuBarShowsBreakCountdown) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.menuBarShowsBreakCountdown) }
    }

    // MARK: - Pomodoro

    var activePomodoro: ActivePomodoro? {
        get { decode(ActivePomodoro.self, forKey: Key.activePomodoro) }
        set {
            guard let newValue else {
                defaults.removeObject(forKey: Key.activePomodoro)
                return
            }
            _ = encodeAndStore(newValue, forKey: Key.activePomodoro)
        }
    }

    var pomodoroPreset: PomodoroPreset {
        get { defaults.string(forKey: Key.pomodoroPreset).flatMap(PomodoroPreset.init(rawValue:)) ?? .classic }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroPreset) }
    }

    var pomodoroCustom: PomodoroCustomConfig {
        get { (decode(PomodoroCustomConfig.self, forKey: Key.pomodoroCustom) ?? PomodoroCustomConfig()).clamped() }
        set { _ = encodeAndStore(newValue.clamped(), forKey: Key.pomodoroCustom) }
    }

    var pomodoroCycleMode: PomodoroCycleMode {
        get { defaults.string(forKey: Key.pomodoroCycleMode).flatMap(PomodoroCycleMode.init(rawValue:)) ?? .repeating }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroCycleMode) }
    }

    var pomodoroConfig: PomodoroConfig {
        PomodoroConfig(preset: pomodoroPreset, custom: pomodoroCustom, cycleMode: pomodoroCycleMode)
    }

    var pomodoroMenuBarMode: PomodoroMenuBarMode {
        get { defaults.string(forKey: Key.pomodoroMenuBarMode).flatMap(PomodoroMenuBarMode.init(rawValue:)) ?? .pomodoroOnly }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroMenuBarMode) }
    }

    var pomodoroMenuBarFormat: PomodoroMenuBarFormat {
        get { defaults.string(forKey: Key.pomodoroMenuBarFormat).flatMap(PomodoroMenuBarFormat.init(rawValue:)) ?? .minutesAndSeconds }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroMenuBarFormat) }
    }

    var pomodoroMenuBarIcon: PomodoroMenuBarIcon {
        get { defaults.string(forKey: Key.pomodoroMenuBarIcon).flatMap(PomodoroMenuBarIcon.init(rawValue:)) ?? .goalRingAndTimerMark }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroMenuBarIcon) }
    }

    var pomodoroOvertimeDisplay: PomodoroOvertimeDisplay {
        get { defaults.string(forKey: Key.pomodoroOvertimeDisplay).flatMap(PomodoroOvertimeDisplay.init(rawValue:)) ?? .countUp }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroOvertimeDisplay) }
    }

    var pomodoroIdleStartBehavior: PomodoroIdleStartBehavior {
        get { defaults.string(forKey: Key.pomodoroIdleStartBehavior).flatMap(PomodoroIdleStartBehavior.init(rawValue:)) ?? .startFocusSession }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroIdleStartBehavior) }
    }

    var pomodoroOnSessionStop: PomodoroOnSessionStop {
        get { defaults.string(forKey: Key.pomodoroOnSessionStop).flatMap(PomodoroOnSessionStop.init(rawValue:)) ?? .endPomodoro }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroOnSessionStop) }
    }

    var pomodoroPauseBehavior: PomodoroPauseBehavior {
        get { defaults.string(forKey: Key.pomodoroPauseBehavior).flatMap(PomodoroPauseBehavior.init(rawValue:)) ?? .pauseWithSession }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroPauseBehavior) }
    }

    var pomodoroAwayBehavior: PomodoroAwayBehavior {
        get { defaults.string(forKey: Key.pomodoroAwayBehavior).flatMap(PomodoroAwayBehavior.init(rawValue:)) ?? .followSessionHonestly }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroAwayBehavior) }
    }

    var pomodoroHandOffBehavior: PomodoroHandOffBehavior {
        get { defaults.string(forKey: Key.pomodoroHandOffBehavior).flatMap(PomodoroHandOffBehavior.init(rawValue:)) ?? .pauseWhileHandedOff }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroHandOffBehavior) }
    }

    var pomodoroAutoStartBreak: Bool {
        get { defaults.object(forKey: Key.pomodoroAutoStartBreak) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.pomodoroAutoStartBreak) }
    }

    var pomodoroAutoStartNextRound: Bool {
        get { defaults.object(forKey: Key.pomodoroAutoStartNextRound) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.pomodoroAutoStartNextRound) }
    }

    var pomodoroWorkEndSound: Bool {
        get { defaults.object(forKey: Key.pomodoroWorkEndSound) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.pomodoroWorkEndSound) }
    }

    var pomodoroBreakReminderPolicy: PomodoroBreakReminderPolicy {
        get { defaults.string(forKey: Key.pomodoroBreakReminderPolicy).flatMap(PomodoroBreakReminderPolicy.init(rawValue:)) ?? .muteMainRhythm }
        set { defaults.set(newValue.rawValue, forKey: Key.pomodoroBreakReminderPolicy) }
    }

    var autoSessionPauseLimit: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.autoSessionPauseLimit)
            return stored > 0 ? stored : FocusConstants.defaultAutoSessionPauseLimit
        }
        set { defaults.set(newValue, forKey: Key.autoSessionPauseLimit) }
    }

    /// How long sustained focused work must hold before heuristic automatic
    /// sessions begin (backdated to the start of the qualifying run).
    var autoStartDwell: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.autoStartDwell)
            return stored >= 60 ? stored : FocusConstants.autoStartDwell
        }
        set { defaults.set(max(60, newValue), forKey: Key.autoStartDwell) }
    }

    /// When on (default), fixed focused apps (Coding, Writing & AI, Design)
    /// keep qualifying during light-typing reading/AI-review stretches, and
    /// passive browser reading does not trigger a media veto unless a media
    /// playback assertion is active.
    var autoSessionsIncludeQuietReading: Bool {
        get { defaults.object(forKey: Key.autoSessionsIncludeQuietReading) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoSessionsIncludeQuietReading) }
    }

    /// Quiet at the keyboard for this long pauses a running session.
    var idlePauseThreshold: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.idlePauseThreshold)
            return stored > 0 ? stored : FocusConstants.idlePauseThreshold
        }
        set { defaults.set(newValue, forKey: Key.idlePauseThreshold) }
    }

    /// What quiet at the keyboard means while an AI agent works.
    var agentQuietPolicy: AgentQuietPolicy {
        get {
            defaults.string(forKey: Key.agentQuietPolicy).flatMap(AgentQuietPolicy.init(rawValue:))
                ?? .trackSeparately
        }
        set { defaults.set(newValue.rawValue, forKey: Key.agentQuietPolicy) }
    }

    /// How long after the last input an agent's time may still count toward
    /// goals under Count with my time. `FocusConstants.never` is no limit.
    var agentUnattendedLimit: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.agentUnattendedLimit)
            return stored > 0 ? stored : FocusConstants.defaultAgentUnattendedLimit
        }
        set { defaults.set(newValue, forKey: Key.agentUnattendedLimit) }
    }

    /// Labs: whether Hand off to agent sits beside Step Away. Off by default.
    var offersHandOff: Bool {
        get { defaults.bool(forKey: Key.labsHandOff) }
        set { defaults.set(newValue, forKey: Key.labsHandOff) }
    }

    /// Opt-in: a declared hand-off may continue through a screen lock, up to a
    /// finite unattended limit. Off by default. Sleep never uses this.
    var handOffSurvivesScreenLock: Bool {
        get { defaults.bool(forKey: Key.labsHandOffSurvivesLock) }
        set { defaults.set(newValue, forKey: Key.labsHandOffSurvivesLock) }
    }

    /// Lock survival is available only with Hand off on and a bounded cap.
    var handOffMaySurviveScreenLock: Bool {
        offersHandOff && handOffSurvivesScreenLock && !FocusConstants.isNever(agentUnattendedLimit)
    }

    /// Whether an app used in the session that keeps sending data or keeps
    /// the processor busy counts as work going on (`WorkTraffic`). On by
    /// default: it is the one way that needs no setup and works with any app.
    var noticesAppsAtWork: Bool {
        get { defaults.object(forKey: Key.noticesAppsAtWork) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.noticesAppsAtWork) }
    }

    /// A day joins the streak once its focus reaches this.
    var streakMinimum: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.streakMinimum)
            return stored > 0 ? stored : FocusConstants.streakMinimum
        }
        set { defaults.set(newValue, forKey: Key.streakMinimum) }
    }

    /// Stretches shorter than this are never written.
    var minimumRecordedSession: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.minimumRecordedSession)
            return stored > 0 ? stored : FocusConstants.minimumRecordedSession
        }
        set { defaults.set(newValue, forKey: Key.minimumRecordedSession) }
    }

    /// The chord that reaches the app from any other, or nil once turned
    /// off. Absent means the standard Control-Option-Space.
    var globalShortcut: GlobalShortcut? {
        get {
            guard defaults.object(forKey: Key.globalShortcut) != nil else { return .standard }
            return decode(GlobalShortcutPreference.self, forKey: Key.globalShortcut)?.shortcut
        }
        set {
            if let data = try? encoder.encode(GlobalShortcutPreference(shortcut: newValue)) {
                defaults.set(data, forKey: Key.globalShortcut)
            }
        }
    }

    /// Optional global shortcut to park running work from any app. Unset by default.
    var parkGlobalShortcut: GlobalShortcut? {
        get {
            guard defaults.object(forKey: Key.parkGlobalShortcut) != nil else { return nil }
            return decode(GlobalShortcutPreference.self, forKey: Key.parkGlobalShortcut)?.shortcut
        }
        set {
            if let data = try? encoder.encode(GlobalShortcutPreference(shortcut: newValue)) {
                defaults.set(data, forKey: Key.parkGlobalShortcut)
            }
        }
    }

    /// Optional global chord to jump to the longest-waiting coding agent.
    /// Absent means off (unset by default).
    var openWaitingAgentShortcut: GlobalShortcut? {
        get {
            guard defaults.object(forKey: Key.openWaitingAgentShortcut) != nil else { return nil }
            return decode(GlobalShortcutPreference.self, forKey: Key.openWaitingAgentShortcut)?.shortcut
        }
        set {
            if let newValue {
                _ = encodeAndStore(GlobalShortcutPreference(shortcut: newValue), forKey: Key.openWaitingAgentShortcut)
            } else {
                defaults.removeObject(forKey: Key.openWaitingAgentShortcut)
            }
        }
    }

    /// Per-action overrides for Daybook's in-app window shortcuts. Missing
    /// entries use each action's default chord.
    var appShortcutOverrides: [String: AppShortcutBinding] {
        get { decode([String: AppShortcutBinding].self, forKey: Key.appShortcuts) ?? [:] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Key.appShortcuts)
            } else {
                _ = encodeAndStore(newValue, forKey: Key.appShortcuts)
            }
            AppShortcutCatalog.shared.apply(overrides: newValue)
        }
    }

    /// Whether the menu bar shows the running time beside the ring.
    var menuBarShowsTime: Bool {
        get { defaults.object(forKey: Key.menuBarShowsTime) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.menuBarShowsTime) }
    }

    /// The scene reads this key directly so the status item comes and goes
    /// as it changes; it is published here so that read cannot drift.
    static let showsMenuBarIconKey = Key.showsMenuBarIcon

    var showsMenuBarIcon: Bool {
        get { defaults.object(forKey: Key.showsMenuBarIcon) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.showsMenuBarIcon) }
    }

    /// Stored raw so Core keeps no opinion on how the mode is shown.
    var dockIconModeRawValue: String {
        get { defaults.string(forKey: Key.dockIconMode) ?? DockIconMode.whileWindowOpen.rawValue }
        set { defaults.set(newValue, forKey: Key.dockIconMode) }
    }

    /// How many working days "your usual pace" compares today with.
    var paceWindowDays: Int {
        get {
            let stored = defaults.integer(forKey: Key.paceWindowDays)
            return stored > 0 ? stored : FocusConstants.goalMedianWindowDays
        }
        set { defaults.set(max(1, newValue), forKey: Key.paceWindowDays) }
    }

    /// How far back activity suggestions look.
    var suggestionWindowDays: Int {
        get {
            let stored = defaults.integer(forKey: Key.suggestionWindowDays)
            return stored > 0 ? stored : FocusConstants.quickStartWindowDays
        }
        set { defaults.set(max(1, newValue), forKey: Key.suggestionWindowDays) }
    }

    /// The confirmations "Don't ask again" turned off. Stored as the ones off,
    /// so a confirmation a later build adds starts on; a name this build does
    /// not know is ignored.
    var skippedConfirmations: Set<Confirmation> {
        get {
            Set((defaults.array(forKey: Key.skippedConfirmations) as? [String] ?? [])
                .compactMap(Confirmation.init(rawValue:)))
        }
        set { defaults.set(newValue.map(\.rawValue).sorted(), forKey: Key.skippedConfirmations) }
    }

    /// Threads, as UUID strings, whose unnamed session "Keep as is" left
    /// without a name suggestion.
    var nameSuggestionKept: Set<String> {
        get { Set(defaults.array(forKey: Key.nameSuggestionKept) as? [String] ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.nameSuggestionKept) }
    }

    // MARK: - Backups

    /// Unrecognised or missing values read as the default, every day.
    var backupSchedule: BackupSchedule {
        get { defaults.string(forKey: Key.backupSchedule).flatMap(BackupSchedule.init(rawValue:)) ?? .default }
        set { defaults.set(newValue.rawValue, forKey: Key.backupSchedule) }
    }

    /// Unrecognised or missing values read as the default, forever.
    var backupRetention: BackupRetention {
        get { defaults.string(forKey: Key.backupRetention).flatMap(BackupRetention.init(rawValue:)) ?? .default }
        set { defaults.set(newValue.rawValue, forKey: Key.backupRetention) }
    }

    var backupDestination: BackupDestination {
        get { BackupDestination(storedPath: defaults.string(forKey: Key.backupFolder) ?? "") }
        set { defaults.set(newValue.storedPath, forKey: Key.backupFolder) }
    }

    /// App-scoped security-scoped bookmark for a user-selected backup folder so
    /// sandboxed builds retain write access across relaunches.
    var backupFolderBookmark: Data? {
        get { defaults.data(forKey: Key.backupFolderBookmark) }
        set {
            if let newValue { defaults.set(newValue, forKey: Key.backupFolderBookmark) }
            else { defaults.removeObject(forKey: Key.backupFolderBookmark) }
        }
    }

    /// Whether the one-time offer to back up every day is still to be answered.
    var backupOfferPending: Bool {
        get { defaults.bool(forKey: Key.backupOfferPending) }
        set { defaults.set(newValue, forKey: Key.backupOfferPending) }
    }

    /// Decided once, at the first launch of a version with automatic backups.
    /// Every install, new or from before, starts with them off and is offered
    /// them once: nothing starts uploading the reader's history to iCloud
    /// without an explicit choice.
    func settleBackupSchedule(isExistingInstall: Bool) {
        guard defaults.object(forKey: Key.backupSchedule) == nil else { return }
        backupSchedule = .off
        backupOfferPending = true
    }

    /// Whether the one-time offer to open at login is still to be answered.
    var loginOfferPending: Bool {
        get { defaults.bool(forKey: Key.loginOfferPending) }
        set { defaults.set(newValue, forKey: Key.loginOfferPending) }
    }

    /// Decided once. Open at login stays off until the reader turns it on;
    /// the tour can be skipped, so it is offered once more on the Today page.
    func settleLoginOffer() {
        guard defaults.object(forKey: Key.loginOfferPending) == nil else { return }
        loginOfferPending = true
    }

    var backupLog: BackupLog {
        get { decode(BackupLog.self, forKey: Key.backupLog) ?? BackupLog() }
        set {
            if let data = try? encoder.encode(newValue) {
                defaults.set(data, forKey: Key.backupLog)
            }
        }
    }

    /// Quiet timeline rows fold once a run reaches this many; 0 never folds.
    /// The tidy-up the reader chose to keep as it is, by its signature: the
    /// goal tile stops offering it until a new session or rule joins.
    var nameCategoryKept: String {
        get { defaults.string(forKey: Key.nameCategoryKept) ?? "" }
        set { defaults.set(newValue, forKey: Key.nameCategoryKept) }
    }

    var quietFold: Int {
        get {
            guard let stored = defaults.object(forKey: Key.quietFold) as? Int else { return FocusConstants.defaultQuietFold }
            return max(0, stored)
        }
        set { defaults.set(max(0, newValue), forKey: Key.quietFold) }
    }

    /// Idle pauses up to this duration between outside-session app stretches
    /// group into a single Story card without inventing active seconds.
    var looseGapBridge: TimeInterval {
        get {
            let stored = defaults.double(forKey: Key.looseGapBridge)
            return stored >= 60 ? stored : FocusConstants.defaultLooseGapBridge
        }
        set { defaults.set(max(60, newValue), forKey: Key.looseGapBridge) }
    }

    /// The category a fresh session starts under before you choose one.
    var defaultWorkType: WorkType {
        get {
            guard let raw = defaults.string(forKey: Key.defaultWorkType) else { return .fallbackStartable }
            let type = WorkType(rawValue: raw)
            return WorkType.startable.contains(type) ? type : .fallbackStartable
        }
        set { defaults.set(newValue.rawValue, forKey: Key.defaultWorkType) }
    }

    /// Persisted so quitting does not re-fire the nudge on next launch. The tier
    /// travels with the timestamp: without it, a relaunch after a fifty-minute
    /// nudge cannot tell whether the next one would be an escalation (fire now)
    /// or a repeat (stay quiet).
    var lastBreakNotice: BreakNotice? {
        get {
            let stored = defaults.double(forKey: Key.lastBreakNotice)
            guard stored > 0 else { return nil }
            // `defaults.integer` cannot distinguish "absent" from zero, and
            // zero is a valid tier — so the obvious `?? .ultradian` fallback
            // never fired for a record written before tiers existed. `object`
            // is what actually reports absence.
            let tier = (defaults.object(forKey: Key.lastBreakTier) as? Int)
                .flatMap(BreakTier.init(rawValue:)) ?? .ultradian
            // Absent is "unknown" (a notice from a build that did not keep it).
            // The length counts only beside the notice it was written with: a
            // phase-1 build rewrites the notice and tier but never the length,
            // so after a downgrade and upgrade the stored one is an older
            // notice's, and pairing it with this one would skip a repeat hold.
            let writtenAt = defaults.object(forKey: Key.lastBreakWorkAt) as? Double
            return BreakNotice(tier: tier, at: Date(timeIntervalSince1970: stored),
                               work: writtenAt == stored ? defaults.object(forKey: Key.lastBreakWork) as? Double : nil)
        }
        set {
            defaults.set(newValue?.at.timeIntervalSince1970 ?? 0, forKey: Key.lastBreakNotice)
            if let notice = newValue, let work = notice.work {
                defaults.set(work, forKey: Key.lastBreakWork)
                defaults.set(notice.at.timeIntervalSince1970, forKey: Key.lastBreakWorkAt)
            } else {
                defaults.removeObject(forKey: Key.lastBreakWork)
                defaults.removeObject(forKey: Key.lastBreakWorkAt)
            }
            defaults.set(newValue?.tier.rawValue ?? BreakTier.ultradian.rawValue,
                         forKey: Key.lastBreakTier)
        }
    }

    /// What was skipped, taken or put off, so a relaunch does not undo it.
    var breakClock: BreakClock {
        get { decode(BreakClock.self, forKey: Key.breakClock) ?? BreakClock() }
        set {
            guard newValue != BreakClock() else {
                defaults.removeObject(forKey: Key.breakClock)
                return
            }
            if let data = try? encoder.encode(newValue) {
                defaults.set(data, forKey: Key.breakClock)
            }
        }
    }

    /// The tiers phase 1 turned off, as `fc.breakTiersDisabled` holds them. Read
    /// only: the rhythm settings below borrow from it until they are first
    /// written, and nothing here writes or removes it, so a build that still
    /// reads it after a downgrade sees its own last choice.
    var legacyDisabledBreakTiers: Set<BreakTier> {
        Set((defaults.array(forKey: Key.breakTiersDisabled) as? [Int] ?? []).compactMap(BreakTier.init(rawValue:)))
    }

    /// The rhythm, weekday plans, overrides and working hours. Until first
    /// written it is the default rhythm, with every weekday off if the
    /// cognitive tier was; an unreadable value is kept aside and reads the same.
    var breakSchedule: BreakSchedule {
        get {
            if let stored = decode(BreakSchedule.self, forKey: Key.breakSchedule) { return stored }
            var schedule = BreakSchedule()
            if legacyDisabledBreakTiers.contains(.cognitive) {
                schedule.weekdays = Array(repeating: .off, count: 7)
            }
            return schedule
        }
        set {
            if let data = try? encoder.encode(newValue) { defaults.set(data, forKey: Key.breakSchedule) }
        }
    }

    /// The Eyes glance. On unless the micro tier was off, until first written.
    var breakEyes: Bool {
        get { defaults.object(forKey: Key.breakEyes) as? Bool ?? !legacyDisabledBreakTiers.contains(.micro) }
        set { defaults.set(newValue, forKey: Key.breakEyes) }
    }

    /// The long-stretch guard. On unless the ultradian tier was off, until
    /// first written.
    var breakGuardEnabled: Bool {
        get { defaults.object(forKey: Key.breakGuard) as? Bool ?? !legacyDisabledBreakTiers.contains(.ultradian) }
        set { defaults.set(newValue, forKey: Key.breakGuard) }
    }

    /// Minutes of unbroken use before the guard speaks, kept inside
    /// `BreakPlan.guardRange` whatever is stored.
    var breakGuardMinutes: Int {
        get {
            guard defaults.object(forKey: Key.breakGuardMinutes) != nil else { return BreakPlan.defaultGuardMinutes }
            return Self.guardClamped(defaults.integer(forKey: Key.breakGuardMinutes))
        }
        set { defaults.set(Self.guardClamped(newValue), forKey: Key.breakGuardMinutes) }
    }

    private static func guardClamped(_ minutes: Int) -> Int {
        min(max(minutes, BreakPlan.guardRange.lowerBound), BreakPlan.guardRange.upperBound)
    }

    /// Day, Week or Month. Unrecognised or missing values read as Day.
    var trackingPeriod: TrackingPeriod {
        get {
            guard let raw = defaults.string(forKey: Key.period),
                  let period = TrackingPeriod(rawValue: raw) else { return .day }
            return period
        }
        set { defaults.set(newValue.rawValue, forKey: Key.period) }
    }

    // MARK: - Window and UI preferences

    /// Stored as raw values so Core does not depend on navigation enums.
    var defaultAppTabRawValue: String {
        get { defaults.string(forKey: Key.defaultAppTabRawValue) ?? "focus" }
        set { defaults.set(newValue, forKey: Key.defaultAppTabRawValue) }
    }


    var storyTileOrderRawValue: String {
        get { defaults.string(forKey: Key.storyTileOrderRawValue) ?? "" }
        set { defaults.set(newValue, forKey: Key.storyTileOrderRawValue) }
    }

    var expandsEntryDetails: Bool {
        get { defaults.bool(forKey: Key.expandsEntryDetails) }
        set { defaults.set(newValue, forKey: Key.expandsEntryDetails) }
    }

    /// Stored as raw values so Core does not depend on UI density enums.
    var interfaceDensityRawValue: String {
        get { defaults.string(forKey: Key.interfaceDensityRawValue) ?? "comfortable" }
        set { defaults.set(newValue, forKey: Key.interfaceDensityRawValue) }
    }

    /// The interface zoom as a step, 80 to 160. Stored as the scale (1.2 for
    /// 120%); a value that is not a number reads as 100%, and a number off a
    /// step as the nearest step.
    var interfaceZoomPercent: Int {
        get {
            guard let stored = defaults.object(forKey: Key.interfaceZoom) as? NSNumber else {
                return InterfaceZoom.defaultPercent
            }
            return InterfaceZoom.nearestPercent(toScale: stored.doubleValue)
        }
        set { defaults.set(Double(InterfaceZoom.snapped(newValue)) / 100, forKey: Key.interfaceZoom) }
    }

    /// Stored as raw values so Core does not depend on appearance enums.
    var appearanceRawValue: String {
        get { defaults.string(forKey: Key.appearanceRawValue) ?? "system" }
        set { defaults.set(newValue, forKey: Key.appearanceRawValue) }
    }

    /// Whether day ribbons show per-app time ranges.
    var showsTimelineLabels: Bool {
        get {
            guard let value = defaults.object(forKey: Key.showsTimelineLabels) as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
            return value.boolValue
        }
        set { defaults.set(newValue, forKey: Key.showsTimelineLabels) }
    }

    /// Whether the window's bar shows the Ask button. On by default: ⌘K alone
    /// is found only by someone who already knows it is there.
    var showsAskButton: Bool {
        get {
            guard let value = defaults.object(forKey: Key.showsAskButton) as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
            return value.boolValue
        }
        set { defaults.set(newValue, forKey: Key.showsAskButton) }
    }

    /// Where Ask opens: a sheet over the window, or a panel beside Story and
    /// History. A value this build cannot read opens the sheet.
    var askPlacement: AskPlacement {
        get { defaults.string(forKey: Key.askPlacement).flatMap(AskPlacement.init(rawValue:)) ?? .sheet }
        set { defaults.set(newValue.rawValue, forKey: Key.askPlacement) }
    }

    /// Decodes a stored value. Bytes this build cannot read are kept aside
    /// first: the caller falls back to a default, and its next save would
    /// otherwise write over the only copy.
    private func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do {
            return try decoder.decode(type, from: data)
        } catch {
            setAside(data, forKey: key, "\(error)")
            return nil
        }
    }

    /// Decodes a value kept per day. A day that does not read costs that day
    /// alone: the whole value is kept aside, and the days that read stay.
    private func decodeDays<Day: Codable>(_ type: Day.Type, forKey key: String) -> [String: Day]? {
        guard let data = defaults.data(forKey: key) else { return nil }
        if let all = try? decoder.decode([String: Day].self, from: data) { return all }
        guard let days = try? decoder.decode([String: ReadableOrNot<Day>].self, from: data) else {
            return decode([String: Day].self, forKey: key)
        }
        let readable = days.compactMapValues(\.value)
        setAside(data, forKey: key, "\(days.count - readable.count) of \(days.count) days do not read")
        _ = encodeAndStore(readable, forKey: key)
        return readable
    }

    private struct ReadableOrNot<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    /// A stored dictionary, or empty. A value of any other shape is kept aside
    /// first, for the same reason as `decode`.
    private func storedDictionary<Value>(_ key: String) -> [String: Value] {
        guard let object = defaults.object(forKey: key) else { return [:] }
        if let dictionary = object as? [String: Value] { return dictionary }
        setAside(object, forKey: key, "not a dictionary of \(Value.self)")
        return [:]
    }

    /// Moves an unreadable value to `<key>.unreadable.<time>`, once per value.
    /// With it kept, the key reads as absent, so later reads skip the failed
    /// decode and this scan.
    private func setAside(_ value: Any, forKey key: String, _ reason: String) {
        let prefix = key + ".unreadable."
        let stored = defaults.dictionaryRepresentation()
        let alreadyKept = stored.contains { $0.key.hasPrefix(prefix) && ($0.value as AnyObject).isEqual(value) }
        if !alreadyKept {
            var aside = prefix + String(Int(Date().timeIntervalSince1970))
            while stored[aside] != nil { aside += "+" }
            defaults.set(value, forKey: aside)
            Diagnostics.log("\(key) unreadable, kept as \(aside): \(reason)")
        }
        defaults.removeObject(forKey: key)
    }

    // MARK: - Finish line

    /// Minute of the local day when the workday finish line sits (`06:00` to
    /// `23:59`), or nil when Finish line is off (default).
    var finishLineMinute: Int? {
        get {
            guard let value = defaults.object(forKey: Key.finishLineMinute) as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return FinishLine.clampedMinute(value.intValue)
        }
        set {
            if let newValue {
                defaults.set(FinishLine.clampedMinute(newValue), forKey: Key.finishLineMinute)
            } else {
                defaults.removeObject(forKey: Key.finishLineMinute)
            }
        }
    }

    /// Local calendar day on which the user chose Finish Day early.
    var finishLineEarlyDay: CalendarDay? {
        get { decode(CalendarDay.self, forKey: Key.finishLineEarlyDay) }
        set {
            if let newValue { _ = encodeAndStore(newValue, forKey: Key.finishLineEarlyDay) }
            else { defaults.removeObject(forKey: Key.finishLineEarlyDay) }
        }
    }

    /// Exact local calendar days whose finish-line moment has already been
    /// settled, kept in settled order and capped at `FinishLine.settledDayLimit`.
    var finishLineSettledDays: [CalendarDay] {
        get { decode([CalendarDay].self, forKey: Key.finishLineSettledDays) ?? [] }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Key.finishLineSettledDays) }
            else { _ = encodeAndStore(newValue, forKey: Key.finishLineSettledDays) }
        }
    }

    /// Latest dated "First thing tomorrow" reminder written in Day Review after
    /// the finish line. Limited to the single latest entry and backed up with
    /// the rest of Daybook's `fc.` preferences.
    var firstThingTomorrow: TomorrowIntention? {
        get { decode(TomorrowIntention.self, forKey: Key.firstThingTomorrow) }
        set {
            if let newValue { _ = encodeAndStore(newValue, forKey: Key.firstThingTomorrow) }
            else { defaults.removeObject(forKey: Key.firstThingTomorrow) }
        }
    }

    // MARK: - Calendar

    /// Whether Focus may read upcoming meetings in memory. Off by default.
    var useCalendar: Bool {
        get { defaults.bool(forKey: Key.useCalendar) }
        set {
            if newValue { defaults.set(true, forKey: Key.useCalendar) }
            else { defaults.removeObject(forKey: Key.useCalendar) }
        }
    }

    /// Opaque EventKit calendar identifiers the user turned off. Never stores
    /// calendar titles, event titles or times, and never enters backups.
    var excludedCalendarIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.excludedCalendarIDs) ?? []) }
        set {
            let sorted = newValue.filter { !$0.isEmpty }.sorted()
            if sorted.isEmpty { defaults.removeObject(forKey: Key.excludedCalendarIDs) }
            else { defaults.set(sorted, forKey: Key.excludedCalendarIDs) }
        }
    }

    /// Every preference this app stores, for a backup: its own `fc.` keys and
    /// nothing from the shared global domain.
    var backupSnapshot: [String: Any] {
        defaults.dictionaryRepresentation().filter {
            $0.key.hasPrefix("fc.")
                && $0.key != Key.backupFolderBookmark
                && $0.key != Key.retiredContinueWindow
                && $0.key != Key.useCalendar
                && $0.key != Key.excludedCalendarIDs
                && !$0.key.hasPrefix(SiteSignalSettings.keyPrefix)
                && !AIAssignSetting.keys.contains($0.key)
        }
    }

    /// Used by the self-test harness to leave no residue behind.
    func removeAll() {
        let keys = [Key.state, Key.overrides, Key.threshold, Key.name,
                    Key.menuSessions, Key.menuApps, Key.trackingDisabled,
                    Key.purposeOverrides, Key.purposeOverrideChanges, Key.appPurposes, Key.dismissedAppCategorySuggestions, Key.dailyGoal, Key.autoSessions, Key.autoStartDwell, Key.autoSessionsIncludeQuietReading,
                    Key.rewardsEnabled, Key.hapticsEnabled, Key.hapticStrength, Key.hapticStyle, Key.hapticDuration, Key.rewardLog, Key.learning,
                    Key.useAppleIntelligence, Key.yesterdayNoteDismissedDay,
                    Key.logGrouping,
                    Key.remindersDisabled, Key.retiredWorkInterval, Key.autoSessionPauseLimit, Key.breakOverSound, Key.menuBarShowsBreakCountdown, Key.breakClock,
                    Key.lastBreakNotice, Key.lastBreakTier, Key.lastBreakWork, Key.lastBreakWorkAt,
                    Key.longAwayCap,
                    Key.breakSchedule, Key.breakEyes, Key.breakGuard, Key.breakGuardMinutes,
                    Key.fullPromptAfter, Key.period, Key.defaultAppTabRawValue,
                    Key.storyTileOrderRawValue,
                    Key.expandsEntryDetails,
                    Key.interfaceDensityRawValue, Key.interfaceZoom, Key.appearanceRawValue,
                    Key.showsTimelineLabels, Key.showsAskButton, Key.askPlacement, Key.pendingPowerObservations,
                    Key.pendingPowerTransfers,
                    Key.pendingAmbientPowerOwners,
                    Key.pendingPowerMetadataError, Key.activityRules,
                    Key.dailyGoalItems, Key.goalResultsByDay, Key.goalSnapshotsByDay, Key.goalResultsBeforeCorrection, Key.goalsMigratedVersion,
                    Key.activityRuleAutomationEnabled, Key.guessUnassignedApps, Key.activityRuleVersion,
                    Key.automaticActivityRecord, Key.retiredRuleCooldown, Key.automaticStartsHeldSince,
                    Key.workTypes, Key.savedActivities, Key.categoryChoices,
                    Key.idlePauseThreshold, Key.agentQuietPolicy, Key.agentUnattendedLimit, Key.labsHandOff, Key.labsHandOffSurvivesLock, Key.countsAgentAppInFront,
                    Key.noticesAppsAtWork, Key.countsKeepAwake,
                    Key.streakMinimum, Key.minimumRecordedSession,
                    Key.retiredContinueWindow, Key.defaultWorkType, Key.menuBarShowsTime,
                    Key.showsMenuBarIcon, Key.dockIconMode, Key.nameCategoryKept,
                    Key.paceWindowDays, Key.suggestionWindowDays, Key.breakTiersDisabled,
                    Key.quietFold, Key.looseGapBridge, Key.welcomeLeftAt, Key.globalShortcut, Key.parkGlobalShortcut, Key.openWaitingAgentShortcut, Key.appShortcuts, Key.skippedConfirmations,
                    Key.nameSuggestionKept, Key.backupSchedule, Key.backupRetention, Key.backupFolder, Key.backupFolderBookmark, Key.backupLog,
                    Key.backupOfferPending, Key.loginOfferPending, Key.recentActivities, Key.onboarded, Key.whatsNewReadVersion,
                    Key.activePomodoro, Key.pomodoroPreset, Key.pomodoroCustom, Key.pomodoroCycleMode,
                    Key.pomodoroMenuBarMode, Key.pomodoroMenuBarFormat, Key.pomodoroMenuBarIcon,
                    Key.pomodoroOvertimeDisplay, Key.pomodoroIdleStartBehavior, Key.pomodoroOnSessionStop,
                    Key.pomodoroPauseBehavior, Key.pomodoroAwayBehavior, Key.pomodoroHandOffBehavior,
                    Key.pomodoroAutoStartBreak, Key.pomodoroAutoStartNextRound, Key.pomodoroWorkEndSound,
                    Key.pomodoroBreakReminderPolicy,
                    Key.finishLineMinute, Key.finishLineEarlyDay, Key.finishLineSettledDays,
                    Key.firstThingTomorrow,
                    Key.useCalendar, Key.excludedCalendarIDs] + SiteSignalSettings.keys + AIAssignSetting.keys
        for key in keys { defaults.removeObject(forKey: key) }
        // And the unreadable values kept aside from those keys, but nothing else.
        for stored in defaults.dictionaryRepresentation().keys
        where keys.contains(where: { stored.hasPrefix($0 + ".unreadable.") }) {
            defaults.removeObject(forKey: stored)
        }
        cachedGoalResults = nil
        WorkTypeCatalog.shared.apply(customisations: [])
        AppPurposeCatalog.shared.apply(customisations: [])
        AppShortcutCatalog.shared.apply(overrides: [:])
    }
}
