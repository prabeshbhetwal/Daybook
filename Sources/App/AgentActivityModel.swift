import AppKit
import Combine
import Foundation

/// App-layer owner for AI Agent Activity & Human Handoffs.
///
/// Owns the Core engine, daily archive, per-adapter opt-in preferences, local
/// Unix socket receiver, and optional reversible auto-installer for supported
/// AI coding tools.
///
/// When every adapter is off (default):
/// - The Unix socket is not created or bound.
/// - Zero background activity runs.
/// - No external tool configuration files are touched until the user explicitly
///   confirms in the Connect AI Tools sheet.
final class AgentActivityModel: ObservableObject {

    enum SetupPurpose: Equatable {
        case turnOn
        case chooseTools

        var title: String {
            switch self {
            case .turnOn: return "Connect AI coding tools"
            case .chooseTools: return "Choose AI coding tools"
            }
        }

        var confirmTitle: String {
            switch self {
            case .turnOn: return "Connect"
            case .chooseTools: return "Save"
            }
        }
    }

    /// Which window opened the Connect AI Tools sheet so the Main Window
    /// (Welcome tour) and Settings never present duplicate sheets at once.
    enum SetupHost: Equatable {
        case settings
        case mainWindow
    }

    struct SetupCandidate: Identifiable, Equatable {
        let id: String
        let title: String
        let capability: String
        let detectedOnMac: Bool
        var ticked: Bool
        let alreadyConfigured: Bool
    }

    struct SetupSession: Equatable {
        let purpose: SetupPurpose
        let host: SetupHost
        var candidates: [SetupCandidate]
    }

    #if MAS_BUILD
    static let unavailable = AgentActivityModel(
        preferences: AgentActivityPreferences(defaults: MemoryDefaults.suite(named: "fc-agent-unavailable") ?? .standard),
        archive: AgentActivityArchive(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("daybook-agent-unavailable", isDirectory: true)),
        socketURL: nil,
        startsReceiver: false,
        allowsAdapters: false,
        observesCalendarChanges: false,
        prunesOnInit: false)
    #else
    static let unavailable = AgentActivityModel(
        preferences: AgentActivityPreferences(defaults: MemoryDefaults.suite(named: "fc-agent-unavailable") ?? .standard),
        archive: AgentActivityArchive(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("daybook-agent-unavailable", isDirectory: true)),
        socketURL: nil,
        startsReceiver: false)
    #endif

    let preferences: AgentActivityPreferences
    let archive: AgentActivityArchive
    let engine: AgentActivityEngine
    let socketURL: URL?
    #if !MAS_BUILD
    let installer: AgentAdapterInstaller?
    #endif

    private let now: () -> Date
    private let monotonicNow: () -> TimeInterval
    private let calendar: () -> Calendar
    private let startsReceiver: Bool
    #if MAS_BUILD
    private let allowsAdapters: Bool
    #else
    private var receiver: AgentEventReceiver?
    private var t3ReadPending = false
    private var t3ReadStartedAt: Date?
    private var t3ReadToken = 0
    private let t3ReadStaleTimeout: TimeInterval = 15
    private var t3ActiveHandle: T3AgentPresenceReader.ActiveReadHandle?
    private lazy var t3ReadQueues: [DispatchQueue] = [
        DispatchQueue(label: "com.prabesh.daybook.t3-presence.0", qos: .utility),
        DispatchQueue(label: "com.prabesh.daybook.t3-presence.1", qos: .utility),
    ]
    private var t3ReadLaneBusy = [false, false]
    private var t3InFlightCount = 0
    private let maxConcurrentT3Reads = 2
    private var t3TrackingGeneration = 0
    private var t3LastAttempt: Date?
    private var t3LastConfirmation: Date?
    private var t3WorkSince: Date?
    /// Tolerance for transient SQLite WAL lock contention during parallel
    /// multi-project runs; an explicit `.idle` reading still clears at once.
    private let t3FreshnessWindow: TimeInterval = 30
    private let t3PollInterval: TimeInterval = 5
    /// Periodic checkpoint length so long background runs survive crashes.
    private let t3CheckpointInterval: TimeInterval = 5 * 60

    private struct T3ActiveRun {
        var id = UUID()
        let turnID: String
        /// The tool doing the work, which T3 Code only hosts.
        var adapterID = AgentAdapterRegistry.t3CodeID
        var workspace: AgentWorkspace?
        var startedAt: Date
        var segmentStart: Date
        var lastConfirmed: Date
    }
    private var t3ActiveRuns: [String: T3ActiveRun] = [:]
    /// Runs whose reads have failed for longer than `t3FreshnessWindow`. Each
    /// is saved up to its last confirmation. If T3 Code still lists the same
    /// turn as running once it can be read, the time between was work too.
    private var t3UnreadRuns: [String: T3ActiveRun] = [:]
    /// When T3 Code last answered, working or idle. Nil once a read fails.
    private var t3LastReading: Date?
    private let t3UnreadLimit: TimeInterval = 30 * 60

    var t3InFlightReadCount: Int { t3InFlightCount }
    #endif
    private let clearGenerationLock = NSLock()
    private var clearGeneration = 0
    private var lastPruneDay: Date?
    private var lastPruneFailureDay: Date?
    private var consecutivePruneFailures = 0
    private var nextPruneRetryMonotonic: TimeInterval?
    private(set) var pruneAttemptCount = 0
    private var lastTickSecond: Int = 0
    private var publishedArchiveRevision = -1
    private var publishedT3Enabled = false

    /// Agent work seen while no session runs, one stretch per source.
    private struct OutsideRun {
        let id = UUID()
        let name: String
        let start: Date
        var last: Date
    }
    /// Files the setup message's simple pings, which don't name their tool.
    static let pingAdapterID = "agent-ping"
    private var outsideRuns: [String: OutsideRun] = [:]
    /// When the current time without a session began; pings before it were the session's.
    private var outsideSince: Date?
    private var calendarObserver: NSObjectProtocol?

    @Published private(set) var enabledAdapterIDs: Set<String>
    @Published private(set) var attentionItems: [AgentAttentionItem] = []
    @Published private(set) var workingItems: [AgentWorkingItem] = []
    @Published private(set) var todayAccounting: AgentDayAccounting = .empty
    @Published private(set) var isListening: Bool = false
    @Published private(set) var rejectedEventCount: Int = 0
    #if !MAS_BUILD
    @Published private(set) var detectedTools: [AgentAdapterInstaller.DetectedTool] = []
    #endif
    @Published private(set) var installErrors: [String: String] = [:]
    @Published var setupSession: SetupSession?
    /// True while asking for confirmation before clearing recorded agent history.
    @Published private(set) var pendingClearHistoryConfirmation = false
    /// Shown when clearing recorded agent history could not delete every file on disk.
    @Published private(set) var clearHistoryError: String?
    /// Bumped when live or archived agent state changes so `SessionStore` observers
    /// (MenuBarLabelModel, SessionUnderline, PopoverView) stay in sync.
    var onStateChanged: (() -> Void)?
    var onOutsideEvidenceChanged: (() -> Void)?

    #if MAS_BUILD
    init(preferences: AgentActivityPreferences,
         archive: AgentActivityArchive,
         socketURL: URL?,
         startsReceiver: Bool = false,
         allowsAdapters: Bool = true,
         observesCalendarChanges: Bool = false,
         prunesOnInit: Bool = true,
         policy: AgentActivityEngine.Policy = .default,
         now: @escaping () -> Date = Date.init,
         calendar: @escaping () -> Calendar = { Calendar.current },
         monotonicNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.preferences = preferences
        self.archive = archive
        self.socketURL = nil
        self.startsReceiver = false
        self.allowsAdapters = allowsAdapters
        self.now = now
        self.monotonicNow = monotonicNow
        self.calendar = calendar

        let enabled: Set<String> = allowsAdapters ? preferences.enabledAdapterIDs : []
        self.enabledAdapterIDs = enabled
        self.engine = AgentActivityEngine(
            now: now,
            policy: policy,
            enabledAdapterIDs: enabled.subtracting([AgentAdapterRegistry.t3CodeID]))
        self.engine.onIntervalRecorded = { [weak self] interval in
            guard let self else { return }
            do {
                try self.archive.append(interval)
            } catch {
                Diagnostics.log("failed to persist agent activity interval: \(error)")
            }
        }
        if let clearedAt = archive.readClearedAt() {
            engine.restoreClearBoundary(clearedAt)
        }
        if prunesOnInit {
            pruneOncePerDayIfNeeded()
        }
        if let bounds = SessionRecord.dayBounds(now(), calendar: calendar()) {
            let todayClosed = archive.intervals(in: DateInterval(start: bounds.start, end: bounds.end))
            engine.loadRecordedIntervals(todayClosed)
        }
        publishState()

        if observesCalendarChanges {
            calendarObserver = NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
                self?.refresh(pruneIfNeeded: true)
            }
        }
    }
    #else
    init(preferences: AgentActivityPreferences,
         archive: AgentActivityArchive,
         socketURL: URL?,
         installer: AgentAdapterInstaller? = nil,
         startsReceiver: Bool = true,
         policy: AgentActivityEngine.Policy = .default,
         now: @escaping () -> Date = Date.init,
         calendar: @escaping () -> Calendar = { Calendar.current },
         monotonicNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.preferences = preferences
        self.archive = archive
        self.socketURL = socketURL
        self.installer = installer
        self.startsReceiver = startsReceiver
        self.now = now
        self.monotonicNow = monotonicNow
        self.calendar = calendar

        let enabled = preferences.enabledAdapterIDs
        self.enabledAdapterIDs = enabled
        self.engine = AgentActivityEngine(now: now, policy: policy, enabledAdapterIDs: enabled.subtracting([AgentAdapterRegistry.t3CodeID]))

        self.engine.onIntervalRecorded = { [weak self] interval in
            guard let self else { return }
            do {
                try self.archive.append(interval)
            } catch {
                Diagnostics.log("failed to persist agent activity interval: \(error)")
            }
        }

        // Restore any durable clear boundary before enforcing retention or
        // loading intervals so delayed pre-clear events stay fenced after relaunch.
        if let clearedAt = archive.readClearedAt() {
            engine.restoreClearBoundary(clearedAt)
        }

        // Enforce retention on launch even when all adapters are turned off,
        // before loading today's intervals.
        pruneOncePerDayIfNeeded()

        // Load today's already-recorded intervals so historical agent/wait totals survive relaunch
        // without restoring stale live alerts.
        if let bounds = SessionRecord.dayBounds(now(), calendar: calendar()) {
            let todayClosed = archive.intervals(in: DateInterval(start: bounds.start, end: bounds.end))
            engine.loadRecordedIntervals(todayClosed)
        }

        if let installer {
            if !enabled.subtracting([AgentAdapterRegistry.t3CodeID]).isEmpty,
               case .success = installer.stageBundledHelpers() {
                for descriptor in AgentAdapterRegistry.descriptors
                where descriptor.supportsAutomaticSetup && enabled.contains(descriptor.id) {
                    if case .failure(let error) = installer.upgradeEarlierHooks(adapterID: descriptor.id) {
                        Diagnostics.log("could not update the \(descriptor.id) hooks: \(error)")
                    }
                }
            }
            self.detectedTools = installer.detectAll()
        }

        syncReceiverState()
        publishState()

        if startsReceiver {
            calendarObserver = NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
                self?.refresh(pruneIfNeeded: true)
            }
        }
    }
    #endif

    deinit {
        if let observer = calendarObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #if !MAS_BUILD
        t3ActiveHandle?.cancel()
        receiver?.stop()
        #endif
    }

    #if MAS_BUILD
    static func live(defaults: UserDefaults = .standard,
                     dataDirectory: URL = SessionArchive.defaultDirectory,
                     isSelfTest: Bool = ProcessInfo.processInfo.arguments.contains("--selftest")) -> AgentActivityModel {
        let isSelfTestOnDefaultDirectory =
            isSelfTest
            && JournalFile.cleanPath(for: dataDirectory.standardizedFileURL)
                == JournalFile.cleanPath(for: SessionArchive.defaultDirectory.standardizedFileURL)
        if isSelfTestOnDefaultDirectory {
            return .unavailable
        }
        return AgentActivityModel(
            preferences: AgentActivityPreferences(defaults: defaults),
            archive: AgentActivityArchive(directory: dataDirectory.appendingPathComponent(AgentActivityArchive.folderName)),
            socketURL: nil,
            startsReceiver: false,
            allowsAdapters: false,
            observesCalendarChanges: true,
            prunesOnInit: true)
    }
    #else
    static func live(defaults: UserDefaults = .standard,
                     dataDirectory: URL = SessionArchive.defaultDirectory) -> AgentActivityModel {
        let installer = AgentAdapterInstaller(
            adaptersRoot: dataDirectory.appendingPathComponent(AgentAdapterInstaller.folderName, isDirectory: true))
        return AgentActivityModel(
            preferences: AgentActivityPreferences(defaults: defaults),
            archive: AgentActivityArchive(directory: dataDirectory.appendingPathComponent(AgentActivityArchive.folderName)),
            socketURL: dataDirectory.appendingPathComponent(AgentAdapterRegistry.socketFileName),
            installer: installer,
            startsReceiver: true)
    }
    #endif

    // MARK: - Plain-English Read Models (Settings & Onboarding)

    var isMasterEnabled: Bool { !enabledAdapterIDs.isEmpty }

    /// True when any recorded agent activity remains on disk or in memory,
    /// including when all adapters are currently turned off.
    var hasStoredHistory: Bool {
        archive.hasStoredDays
            || !engine.intervals(at: now()).isEmpty
            || todayAccounting.agentWorkingSeconds > 0
            || todayAccounting.uncertainWorkingSeconds > 0
            || todayAccounting.confirmedWaitSeconds > 0
            || todayAccounting.uncertainWaitSeconds > 0
    }

    var connectedDescriptors: [AgentAdapterDescriptor] {
        AgentAdapterRegistry.descriptors.filter { enabledAdapterIDs.contains($0.id) }
    }

    var manualDescriptors: [AgentAdapterDescriptor] {
        AgentAdapterRegistry.descriptors.filter { !$0.supportsAutomaticSetup }
    }

    var detectedAutomaticDescriptors: [AgentAdapterDescriptor] {
        #if MAS_BUILD
        return []
        #else
        let installedIDs = Set(detectedTools.filter { $0.installed && $0.supportsAutomaticSetup }.map(\.id))
        return AgentAdapterRegistry.descriptors.filter { installedIDs.contains($0.id) }
        #endif
    }

    /// Plain comma-separated list of supported tools detected on this Mac.
    var detectedNamesSummary: String? {
        let names = detectedAutomaticDescriptors.map(\.plainTitle)
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    var masterStatusText: String {
        if !attentionItems.isEmpty {
            return attentionItems.count == 1
                ? "1 tool needs your attention"
                : "\(attentionItems.count) tools need your attention"
        }
        guard isMasterEnabled else {
            if let names = detectedNamesSummary {
                return "Off. Found on this Mac: \(names)."
            }
            return "Off. See when an AI coding tool is working or waiting for you."
        }
        let autoCount = connectedDescriptors.filter(\.supportsAutomaticSetup).count
        let manualCount = connectedDescriptors.count - autoCount
        let total = connectedDescriptors.count
        if autoCount > 0 && manualCount == 0 {
            return total == 1 ? "Connected to 1 tool" : "Connected to \(total) tools"
        }
        if autoCount == 0 && manualCount > 0 {
            return manualCount == 1 ? "Listening for 1 manual tool" : "Listening for \(manualCount) manual tools"
        }
        return "Connected to \(total) tools"
    }

    func plainStatusText(for id: String, at moment: Date? = nil) -> String {
        guard isAdapterEnabled(id) else { return "Off" }
        if installErrors[id] != nil {
            return "Needs manual setup"
        }
        #if !MAS_BUILD
        if id == AgentAdapterRegistry.t3CodeID {
            let activeT3 = activeT3TurnCount(at: moment ?? now())
            if activeT3 > 0 { return activeT3 == 1 ? "Working" : "\(activeT3) working" }
            return "Ready"
        }
        #endif
        let waiting = engine.waitingSessionCount(forAdapterID: id)
        if waiting > 0 {
            let needsInput = attentionItems.contains { $0.adapterID == id && $0.primaryWaitKind == .input }
            return needsInput ? "Waiting for reply" : "Waiting for approval"
        }
        let active = engine.activeSessionCount(forAdapterID: id)
        if active > 0 {
            return active == 1 ? "Working" : "\(active) working"
        }
        if let last = engine.lastEventDate(forAdapterID: id) {
            let age = max(0, (moment ?? now()).timeIntervalSince(last))
            if age < 60 { return "Connected" }
            return "Ready"
        }
        return "Ready"
    }

    // MARK: - One-Click Setup Sheet Flow

    #if !MAS_BUILD
    func refreshDetectedTools() {
        guard let installer else { return }
        let fresh = installer.detectAll()
        if fresh != detectedTools {
            detectedTools = fresh
        }
    }

    func beginSetup(purpose: SetupPurpose, from host: SetupHost = .settings) {
        refreshDetectedTools()
        let detectedByID = Dictionary(uniqueKeysWithValues: detectedTools.map { ($0.id, $0) })
        let candidates = AgentAdapterRegistry.descriptors
            .filter(\.supportsAutomaticSetup)
            .map { desc -> SetupCandidate in
                let info = detectedByID[desc.id]
                let installed = info?.installed ?? false
                let configured = info?.configuredInTool ?? false
                let ticked: Bool
                if purpose == .turnOn && enabledAdapterIDs.isEmpty {
                    ticked = installed
                } else {
                    ticked = enabledAdapterIDs.contains(desc.id)
                }
                return SetupCandidate(
                    id: desc.id,
                    title: desc.plainTitle,
                    capability: desc.plainCapabilitySummary,
                    detectedOnMac: installed,
                    ticked: ticked,
                    alreadyConfigured: configured)
            }
        setupSession = SetupSession(purpose: purpose, host: host, candidates: candidates)
    }

    func isPresentingSheet(on host: SetupHost) -> Bool {
        setupSession?.host == host
    }

    func setCandidateTicked(_ id: String, _ ticked: Bool) {
        guard var session = setupSession,
              let idx = session.candidates.firstIndex(where: { $0.id == id }) else { return }
        session.candidates[idx].ticked = ticked
        setupSession = session
    }

    var canConfirmSetup: Bool {
        guard let session = setupSession else { return false }
        if session.purpose == .turnOn {
            return session.candidates.contains(where: \.ticked)
        }
        return true
    }

    func cancelSetup() {
        setupSession = nil
    }

    func cancelSetup(from host: SetupHost) {
        guard setupSession?.host == host else { return }
        setupSession = nil
    }

    /// Applies the user's explicit selection in the Connect sheet: automatically
    /// installs Daybook's read-only observer for ticked tools and cleanly removes
    /// it from unticked tools.
    func confirmSetup() {
        guard let session = setupSession else { return }
        var errors = installErrors

        for candidate in session.candidates {
            if candidate.ticked {
                if let installer {
                    switch installer.install(adapterID: candidate.id) {
                    case .success:
                        errors.removeValue(forKey: candidate.id)
                    case .failure(let err):
                        errors[candidate.id] = err.plainMessage
                    }
                }
                preferences.setEnabled(true, for: candidate.id)
            } else {
                let wasActive = enabledAdapterIDs.contains(candidate.id) || candidate.alreadyConfigured
                    || errors[candidate.id] != nil
                errors[candidate.id] = wasActive ? removeObserver(from: candidate.id) : nil
                preferences.setEnabled(false, for: candidate.id)
                engine.clearLiveState(forAdapterID: candidate.id)
            }
        }

        installErrors = errors
        let updated = preferences.enabledAdapterIDs
        if !updated.contains(AgentAdapterRegistry.t3CodeID) { resetT3Presence() }
        enabledAdapterIDs = updated
        engine.enabledAdapterIDs = updated.subtracting([AgentAdapterRegistry.t3CodeID])
        setupSession = nil
        refreshDetectedTools()
        syncReceiverState()
        publishState()
    }

    /// Turns off every AI tool observer, cleanly removing Daybook's entries from
    /// all auto-configured tools and unlinking the local Unix socket.
    func turnOffAll() {
        let autoIDs = AgentAdapterRegistry.descriptors.filter(\.supportsAutomaticSetup).map(\.id)
        var errors: [String: String] = [:]
        for id in autoIDs {
            if let installer, enabledAdapterIDs.contains(id) || installErrors[id] != nil
                || installer.isConfigured(adapterID: id) {
                errors[id] = removeObserver(from: id)
            }
        }
        for id in enabledAdapterIDs {
            preferences.setEnabled(false, for: id)
            engine.clearLiveState(forAdapterID: id)
        }
        installErrors = errors
        resetT3Presence()
        enabledAdapterIDs = []
        engine.enabledAdapterIDs = []
        setupSession = nil
        refreshDetectedTools()
        syncReceiverState()
        publishState()
    }

    /// Turns one tool off. Daybook stops listening either way; what it could
    /// not take out of the tool's own settings stays in `installErrors`.
    func disconnect(_ id: String) {
        let failure = AgentAdapterRegistry.descriptor(for: id)?.supportsAutomaticSetup == true
            ? removeObserver(from: id) : nil
        setAdapterEnabled(false, id: id)
        installErrors[id] = failure
        refreshDetectedTools()
    }

    /// Why Daybook's entry is still in the tool's settings, or nil once it is gone.
    private func removeObserver(from id: String) -> String? {
        guard let installer, case .failure(let error) = installer.uninstall(adapterID: id),
              installer.mentionsHelper(id) else { return nil }
        Diagnostics.log("could not disconnect \(id): \(error)")
        return error.plainDisconnectMessage
    }

    /// Tools that are off but still hold Daybook's entry.
    var failedDisconnects: [AgentAdapterDescriptor] {
        AgentAdapterRegistry.descriptors.filter { installErrors[$0.id] != nil && !enabledAdapterIDs.contains($0.id) }
    }
    #endif

    // MARK: - Opt-in Adapter Controls (Direct & Manual Tools)

    func isAdapterEnabled(_ id: String) -> Bool {
        enabledAdapterIDs.contains(id)
    }

    func setAdapterEnabled(_ enabled: Bool, id: String) {
        #if MAS_BUILD
        guard allowsAdapters else { return }
        #endif
        preferences.setEnabled(enabled, for: id)
        let updated = preferences.enabledAdapterIDs
        if !updated.contains(AgentAdapterRegistry.t3CodeID) { resetT3Presence() }
        enabledAdapterIDs = updated
        engine.enabledAdapterIDs = updated.subtracting([AgentAdapterRegistry.t3CodeID])
        if !enabled {
            engine.clearLiveState(forAdapterID: id)
            installErrors.removeValue(forKey: id)
        }
        syncReceiverState()
        publishState()
    }

    #if !MAS_BUILD
    /// Enables or disables a manual-setup adapter (`codex-app-server`, `pi`, `custom`),
    /// staging bundled helpers onto disk immediately so copied commands work right away.
    func setManualAdapterEnabled(_ enabled: Bool, id: String) {
        if enabled {
            _ = installer?.stageBundledHelpers()
        }
        setAdapterEnabled(enabled, id: id)
    }
    #endif

    #if !MAS_BUILD
    func manualCommand(for id: String) -> String {
        let resolvedInstaller = installer ?? AgentAdapterInstaller()
        return AgentAdapterRegistry.descriptor(for: id)?.manualCopyCommand(installer: resolvedInstaller) ?? ""
    }

    func manualSteps(for id: String) -> [String] {
        let resolvedInstaller = installer ?? AgentAdapterInstaller()
        return AgentAdapterRegistry.descriptor(for: id)?.plainManualSteps(installer: resolvedInstaller) ?? []
    }

    func copyManualCommand(for id: String) {
        _ = installer?.stageBundledHelpers()
        let command = manualCommand(for: id)
        guard !command.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
    #endif

    func requestClearRecordedActivity() {
        // A previous error may be the only reason the confirmation host is mounted.
        pendingClearHistoryConfirmation = true
    }

    func cancelClearRecordedActivity() {
        pendingClearHistoryConfirmation = false
    }

    func confirmClearRecordedActivity() {
        guard pendingClearHistoryConfirmation else { return }
        pendingClearHistoryConfirmation = false
        _ = clearRecordedActivity()
    }

    @discardableResult
    func clearRecordedActivity() -> Bool {
        pendingClearHistoryConfirmation = false
        let clearMoment = now()
        let effectiveClearMoment = max(engine.historyClearedAt ?? .distantPast, clearMoment)
        bumpClearGeneration()
        outsideRuns = [:]
        outsideSince = nil
        #if !MAS_BUILD
        t3TrackingGeneration &+= 1
        t3UnreadRuns = [:]
        t3LastReading = nil
        if hasFreshT3Work(at: clearMoment) {
            for (turnID, var run) in t3ActiveRuns {
                run.id = UUID()
                run.startedAt = max(run.startedAt, effectiveClearMoment)
                run.segmentStart = max(run.segmentStart, effectiveClearMoment)
                run.lastConfirmed = max(run.lastConfirmed, effectiveClearMoment)
                t3ActiveRuns[turnID] = run
            }
            if let since = t3WorkSince {
                t3WorkSince = max(since, effectiveClearMoment)
            }
            if let confirmed = t3LastConfirmation {
                t3LastConfirmation = max(confirmed, effectiveClearMoment)
            }
        } else {
            t3ActiveRuns = [:]
            t3LastConfirmation = nil
            t3WorkSince = nil
        }
        #endif

        engine.clearRecordedIntervals(at: effectiveClearMoment)
        defer {
            objectWillChange.send()
            publishState()
        }

        do {
            try archive.clearAll(clearedAt: effectiveClearMoment)
        } catch {
            Diagnostics.log("failed to clear agent activity history: \(error)")
            if case AgentActivityArchiveError.deletionFailed = error {
                clearHistoryError = "Could not delete all recorded agent history. Some files remain on disk."
            } else {
                clearHistoryError = "Could not finish clearing recorded agent history on disk."
            }
            if let bounds = SessionRecord.dayBounds(clearMoment, calendar: calendar()) {
                engine.loadRecordedIntervals(archive.intervals(in: DateInterval(start: bounds.start, end: bounds.end)))
            }
            return false
        }

        clearHistoryError = nil
        lastPruneFailureDay = nil
        consecutivePruneFailures = 0
        nextPruneRetryMonotonic = nil
        return true
    }

    // MARK: - Event Ingestion & Lifecycle

    /// Dispatches decoded receiver events onto the main thread fenced by the
    /// clear generation captured at receive time so in-flight callbacks queued
    /// before a clear cannot resurrect cleared history.
    func dispatchReceiverEvents(_ events: [AgentActivityEvent]) {
        guard !events.isEmpty else { return }
        let generation = currentClearGeneration()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentClearGeneration() == generation else { return }
            var changed = false
            for event in events {
                if self.engine.ingest(event) == .applied { changed = true }
            }
            if changed { self.publishState() }
        }
    }

    @discardableResult
    func ingest(_ event: AgentActivityEvent) -> AgentActivityEngine.IngestOutcome {
        let outcome = engine.ingest(event)
        if outcome == .applied {
            publishState()
        }
        return outcome
    }

    /// Called from Daybook's single existing 1 Hz ticker (`SessionStore.runTick`).
    /// Never spawns its own repeating timer.
    func tick(step: Int) {
        pruneOncePerDayIfNeeded()
        guard !enabledAdapterIDs.isEmpty else { return }
        if step - lastTickSecond >= 5 || step < lastTickSecond {
            lastTickSecond = step
            let current = now()
            let expired = engine.expireStale(at: current)
            #if !MAS_BUILD
            let expiredT3 = expireStaleT3Runs(at: current)
            if expired > 0 || expiredT3 { publishState() }
            #else
            if expired > 0 { publishState() }
            #endif
        }
    }

    /// Follows agent work while no session runs, so Agent History can show it.
    /// Sessions keep their own agent lane, so this waits while one runs.
    /// Connected tools already record themselves; a ping beside one is the same work.
    func noteWorkOutsideSession(ping: Date?, t3Working: Bool, recording: Bool, at moment: Date) {
        guard recording else {
            closeOutsideRuns()
            outsideSince = nil
            return
        }
        let since = outsideSince ?? moment
        outsideSince = since
        closeOutsideRuns { moment.timeIntervalSince($0.last) > AgentPresence.window }
        #if !MAS_BUILD
        let trackedT3Turns = !t3ActiveRuns.isEmpty
        let unreadT3Turns = t3UnreadRuns.values.contains {
            (0...t3UnreadLimit).contains(moment.timeIntervalSince($0.lastConfirmed))
        }
        #else
        let trackedT3Turns = false
        let unreadT3Turns = false
        #endif
        if t3Working && !trackedT3Turns {
            extendOutsideRun(AgentAdapterRegistry.t3CodeID, name: "T3 Code", to: moment)
        }
        let toolAtWork = t3Working || (engine.latestWorkingObservation.map {
            (0...AgentPresence.window).contains(moment.timeIntervalSince($0))
        } ?? false)
        if let ping, ping >= since,
           (0...AgentPresence.window).contains(moment.timeIntervalSince(ping)), !toolAtWork {
            // While a T3 Code turn cannot be read the ping may be that turn's, so
            // it is not filed until the next reading says.
            extendOutsideRun(Self.pingAdapterID, name: "Agent", to: ping, filing: !unreadT3Turns)
        }
    }

    private func extendOutsideRun(_ id: String, name: String, to signal: Date, filing: Bool = true) {
        if var run = outsideRuns[id], signal.timeIntervalSince(run.last) <= AgentPresence.window {
            guard signal > run.last else { return }
            let cal = calendar()
            let previousMinute = cal.dateInterval(of: .minute, for: run.last)?.start
            if filing, signal.timeIntervalSince(run.start) >= 5 * 60 {
                var checkpoint = run
                checkpoint.last = signal
                engine.record(interval(of: checkpoint, id: id))
                outsideRuns[id] = OutsideRun(name: name, start: signal, last: signal)
                publishState()
                onOutsideEvidenceChanged?()
                return
            }
            run.last = signal
            outsideRuns[id] = run
            if cal.dateInterval(of: .minute, for: signal)?.start != previousMinute {
                onOutsideEvidenceChanged?()
            }
        } else {
            outsideRuns[id] = OutsideRun(name: name, start: signal, last: signal)
            onOutsideEvidenceChanged?()
        }
    }

    private func closeOutsideRuns(where isOver: (OutsideRun) -> Bool = { _ in true }) {
        let over = outsideRuns.filter { isOver($0.value) }
        guard !over.isEmpty else { return }
        for (id, run) in over {
            outsideRuns[id] = nil
            engine.record(interval(of: run, id: id))
        }
        publishState()
        onOutsideEvidenceChanged?()
    }

    private func interval(of run: OutsideRun, id: String) -> AgentActivityInterval {
        AgentActivityInterval(
            id: run.id,
            sessionKey: AgentSessionKey(adapterID: id, provider: id, mode: .unknown,
                                        sourceInstance: "daybook", sessionID: "outside-session"),
            providerDisplayName: run.name, adapterID: id, kind: .working, certainty: .confirmed,
            start: run.start, end: run.last, workspace: nil)
    }

    /// Everything known about agents up to `moment`, named the way the archive
    /// names it so live and stored work in one project add up together.
    func liveIntervals(at moment: Date) -> [AgentActivityInterval] {
        let open = outsideRuns.filter { $0.value.last > $0.value.start }.map { interval(of: $0.value, id: $0.key) }
        #if !MAS_BUILD
        let openT3: [AgentActivityInterval]
        if hasFreshT3Work(at: moment) {
            openT3 = t3ActiveRuns.values.compactMap { run in
                let end = min(run.lastConfirmed, moment)
                guard end > run.segmentStart else { return nil }
                return t3Interval(for: run, end: end, certainty: .confirmed)
            }
        } else {
            openT3 = []
        }
        return archive.anonymized(engine.intervals(at: moment) + open + openT3)
        #else
        return archive.anonymized(engine.intervals(at: moment) + open)
        #endif
    }

    /// The timeline needs the observed portion of a run. The other surfaces'
    /// live intervals project open work and waits all the way to the clock.
    func storyAgentIntervals(in bounds: DateInterval) -> [AgentActivityInterval] {
        let outside = outsideRuns.map { interval(of: $0.value, id: $0.key) }
        #if !MAS_BUILD
        let activeT3 = t3ActiveRuns.values.compactMap { run -> AgentActivityInterval? in
            guard run.lastConfirmed > run.segmentStart else { return nil }
            return t3Interval(for: run, end: run.lastConfirmed, certainty: .confirmed)
        }
        #else
        let activeT3: [AgentActivityInterval] = []
        #endif
        var byID: [UUID: AgentActivityInterval] = [:]
        for item in engine.closedIntervals + outside + activeT3 where item.start < bounds.end && item.end > bounds.start {
            byID[item.id] = item
        }
        for item in archive.intervals(in: bounds) { byID[item.id] = item }
        return Array(byID.values)
    }

    var hasOpenOutsideAgentWork: Bool {
        #if !MAS_BUILD
        return !outsideRuns.isEmpty || !t3ActiveRuns.isEmpty
        #else
        return !outsideRuns.isEmpty
        #endif
    }

    var storyOutsideStarts: [AgentTimeline.Activity] {
        outsideRuns.map { item in
            AgentTimeline.Activity(tool: .init(adapterID: item.key), kind: .working,
                                   start: item.value.start, end: nil, ongoing: true)
        }.sorted { ($0.start, $0.tool.adapterID) < ($1.start, $1.tool.adapterID) }
    }

    /// Samples on the existing presence tick, during a session or outside
    /// one. SQLite is read off the main thread and a late answer cannot
    /// revive evidence cleared by sleep or a disabled connection.
    func t3WorkingSince(at moment: Date, observe: Bool) -> Date? {
        #if !MAS_BUILD
        guard observe, enabledAdapterIDs.contains(AgentAdapterRegistry.t3CodeID) else {
            resetT3Presence()
            return nil
        }
        if expireStaleT3Runs(at: moment) {
            publishState()
            onOutsideEvidenceChanged?()
        }
        guard let directory = installer?.t3DataDirectory else {
            return t3WorkSince
        }
        if t3ReadPending {
            let elapsed = t3ReadStartedAt.map { moment.timeIntervalSince($0) }
            if elapsed == nil || elapsed! >= t3ReadStaleTimeout || elapsed! < 0 {
                t3ActiveHandle?.cancel()
                t3ActiveHandle = nil
                t3ReadPending = false
                t3ReadStartedAt = nil
                t3ReadToken &+= 1
            }
        }
        let age = t3LastAttempt.map { moment.timeIntervalSince($0) } ?? .infinity
        if (age < 0 || age >= t3PollInterval), !t3ReadPending, t3InFlightCount < maxConcurrentT3Reads,
           let lane = t3ReadLaneBusy.firstIndex(of: false) {
            let handle = T3AgentPresenceReader.ActiveReadHandle()
            t3ActiveHandle = handle
            t3ReadLaneBusy[lane] = true
            t3InFlightCount += 1
            t3ReadPending = true
            t3ReadStartedAt = moment
            t3ReadToken &+= 1
            let token = t3ReadToken
            t3LastAttempt = moment
            let generation = t3TrackingGeneration
            t3ReadQueues[lane].async { [weak self] in
                let reading = T3AgentPresenceReader.readSnapshot(in: directory, handle: handle)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.t3ReadLaneBusy[lane] = false
                    self.t3InFlightCount = max(0, self.t3InFlightCount - 1)
                    guard self.t3ReadToken == token else { return }
                    self.t3ReadPending = false
                    self.t3ReadStartedAt = nil
                    self.t3ActiveHandle = nil
                    guard self.t3TrackingGeneration == generation,
                          (0...self.t3ReadStaleTimeout).contains(self.now().timeIntervalSince(moment)) else { return }
                    self.applyT3Snapshot(reading, at: moment)
                }
            }
        }
        return t3WorkSince
        #else
        return nil
        #endif
    }

    #if !MAS_BUILD
    func applyT3Snapshot(_ reading: T3AgentPresenceReader.SnapshotReading, at moment: Date) {
        guard enabledAdapterIDs.contains(AgentAdapterRegistry.t3CodeID) else {
            resetT3Presence()
            return
        }
        let cal = calendar()
        let currentMinute = cal.dateInterval(of: .minute, for: moment)?.start
        switch reading {
        case .active(let turns):
            let activeIDs = Set(turns.map(\.id))
            var evidenceChanged = false
            for (turnID, run) in t3ActiveRuns where !activeIDs.contains(turnID) {
                t3ActiveRuns[turnID] = nil
                archiveT3Run(run)
                evidenceChanged = true
            }
            let clearFloor = engine.historyClearedAt ?? .distantPast
            for turn in turns {
                let workspace = AgentWorkspace(path: turn.workspacePath)
                let adapterID = AgentAdapterRegistry.adapterID(forT3Driver: turn.driver)
                if var existing = t3ActiveRuns[turn.id] {
                    if let workspace, existing.workspace != workspace {
                        existing.workspace = workspace
                        evidenceChanged = true
                    }
                    if turn.driver != nil, existing.adapterID != adapterID {
                        existing.adapterID = adapterID
                        evidenceChanged = true
                    }
                    if moment > existing.lastConfirmed {
                        let previousMinute = cal.dateInterval(of: .minute, for: existing.lastConfirmed)?.start
                        if moment.timeIntervalSince(existing.segmentStart) >= t3CheckpointInterval {
                            engine.record(t3Interval(for: existing, end: moment, certainty: .confirmed))
                            existing.id = UUID()
                            existing.segmentStart = moment
                            evidenceChanged = true
                        }
                        existing.lastConfirmed = moment
                        if currentMinute != previousMinute { evidenceChanged = true }
                    }
                    t3ActiveRuns[turn.id] = existing
                } else {
                    let unread = t3UnreadRuns[turn.id].flatMap { run in
                        (0...t3UnreadLimit).contains(moment.timeIntervalSince(run.lastConfirmed)) ? run : nil
                    }
                    let start = max(unread?.lastConfirmed ?? firstSeenStart(of: turn, at: moment), clearFloor)
                    t3ActiveRuns[turn.id] = T3ActiveRun(
                        turnID: turn.id,
                        adapterID: turn.driver == nil ? unread?.adapterID ?? adapterID : adapterID,
                        workspace: workspace ?? unread?.workspace,
                        startedAt: max(unread?.startedAt ?? start, clearFloor),
                        segmentStart: start,
                        lastConfirmed: max(moment, start))
                    // A simple ping from this turn can arrive before the first
                    // reading of it. It is the same work, under its real name.
                    // What came before the time this turn is given stays.
                    if let began = turn.startedAt, var ping = outsideRuns[Self.pingAdapterID], ping.start >= began {
                        outsideRuns[Self.pingAdapterID] = nil
                        ping.last = min(ping.last, start)
                        if ping.last > ping.start {
                            engine.record(interval(of: ping, id: Self.pingAdapterID))
                        }
                    }
                    evidenceChanged = true
                }
            }
            t3LastConfirmation = moment
            t3LastReading = moment
            t3UnreadRuns = [:]
            let earliest = t3ActiveRuns.values.map(\.startedAt).min() ?? max(moment, clearFloor)
            setT3WorkSince(earliest)
            publishState()
            if evidenceChanged { onOutsideEvidenceChanged?() }
        case .idle:
            let hadRuns = !t3ActiveRuns.isEmpty || t3WorkSince != nil
            for run in t3ActiveRuns.values { archiveT3Run(run) }
            t3ActiveRuns = [:]
            t3UnreadRuns = [:]
            t3LastReading = moment
            t3LastConfirmation = nil
            setT3WorkSince(nil)
            if hadRuns {
                publishState()
                onOutsideEvidenceChanged?()
            }
        case .unavailable:
            // A writer can briefly lock the projection. Only a confirmed idle
            // result clears fresh work immediately; staleness expires after
            // `t3FreshnessWindow`. A turn first seen after it has no known start.
            t3LastReading = nil
        }
    }

    /// A turn that began after the last answer can be believed back to its
    /// own start. An older one missing from that answer was waiting for the
    /// person, and only the time from now is known, as it is after reads that
    /// failed, when it may have waited, or the Mac slept, in between.
    private func firstSeenStart(of turn: T3AgentPresenceReader.ActiveTurn, at moment: Date) -> Date {
        guard let began = turn.startedAt, let last = t3LastReading, began > last,
              (0...t3FreshnessWindow).contains(moment.timeIntervalSince(last)) else { return moment }
        return min(moment, began)
    }

    /// Keep confirmed work even if a later poll fails or the Mac sleeps.
    private func archiveT3Run(_ run: T3ActiveRun) {
        engine.record(t3Interval(for: run, end: run.lastConfirmed, certainty: .confirmed))
    }

    private func t3SessionKey(turnID: String) -> AgentSessionKey {
        AgentSessionKey(
            adapterID: AgentAdapterRegistry.t3CodeID,
            provider: AgentAdapterRegistry.t3CodeID,
            mode: .appServer,
            sourceInstance: "t3-local",
            sessionID: turnID)
    }

    private func t3Interval(for run: T3ActiveRun, end: Date,
                            certainty: AgentIntervalCertainty) -> AgentActivityInterval {
        AgentActivityInterval(
            id: run.id,
            sessionKey: t3SessionKey(turnID: run.turnID),
            providerDisplayName: Self.toolName(run.adapterID),
            adapterID: run.adapterID,
            kind: .working,
            certainty: certainty,
            start: run.segmentStart,
            end: end,
            workspace: run.workspace)
    }

    private static func toolName(_ adapterID: String) -> String {
        AgentAdapterRegistry.descriptor(for: adapterID)?.plainTitle ?? "T3 Code"
    }

    private func activeT3TurnCount(at moment: Date) -> Int {
        guard hasFreshT3Work(at: moment) else { return 0 }
        return t3ActiveRuns.count
    }

    private func t3WorkingItems(at moment: Date) -> [AgentWorkingItem] {
        guard hasFreshT3Work(at: moment) else { return [] }
        let clearFloor = engine.historyClearedAt ?? .distantPast
        return t3ActiveRuns.values.map { run in
            let key = t3SessionKey(turnID: run.turnID)
            return AgentWorkingItem(
                id: key.storageKey,
                sessionKey: key,
                adapterID: run.adapterID,
                providerDisplayName: Self.toolName(run.adapterID),
                mode: .appServer,
                workspaceName: run.workspace?.displayName,
                workingSince: max(run.startedAt, clearFloor),
                sessionLink: nil)
        }
    }

    @discardableResult
    private func expireStaleT3Runs(at moment: Date) -> Bool {
        guard !hasFreshT3Work(at: moment) else { return false }
        guard !t3ActiveRuns.isEmpty || t3WorkSince != nil else { return false }
        for run in t3ActiveRuns.values { archiveT3Run(run) }
        t3UnreadRuns = t3ActiveRuns
        t3ActiveRuns = [:]
        t3LastConfirmation = nil
        setT3WorkSince(nil)
        return true
    }
    #endif

    func hasFreshT3Work(at moment: Date) -> Bool {
        #if !MAS_BUILD
        guard enabledAdapterIDs.contains(AgentAdapterRegistry.t3CodeID),
              let t3LastConfirmation, t3WorkSince != nil else { return false }
        return (0...t3FreshnessWindow).contains(moment.timeIntervalSince(t3LastConfirmation))
        #else
        return false
        #endif
    }

    #if !MAS_BUILD
    private func setT3WorkSince(_ since: Date?) {
        let changed = (since != nil) != (t3WorkSince != nil)
        t3WorkSince = since
        if changed { objectWillChange.send() }
    }
    #endif

    func resetT3Presence() {
        #if !MAS_BUILD
        t3ActiveHandle?.cancel()
        let hadPendingRead = t3ReadPending || t3ReadStartedAt != nil || t3ActiveHandle != nil
        t3ActiveHandle = nil
        t3ReadPending = false
        t3ReadStartedAt = nil
        t3ReadToken &+= 1
        t3UnreadRuns = [:]
        t3LastReading = nil
        let hadRuns = !t3ActiveRuns.isEmpty
        for run in t3ActiveRuns.values { archiveT3Run(run) }
        t3ActiveRuns = [:]
        guard t3LastAttempt != nil || hadPendingRead || t3LastConfirmation != nil || t3WorkSince != nil || hadRuns else { return }
        t3LastAttempt = nil
        t3LastConfirmation = nil
        t3TrackingGeneration &+= 1
        setT3WorkSince(nil)
        if hadRuns {
            publishState()
            onOutsideEvidenceChanged?()
        }
        #endif
    }

    func handleSleepWake() {
        resetT3Presence()
        closeOutsideRuns()
        outsideSince = nil
        guard !enabledAdapterIDs.isEmpty else { return }
        engine.handleSleepWake(at: now())
        publishState()
    }

    func refresh(pruneIfNeeded: Bool = false) {
        if pruneIfNeeded { pruneOncePerDayIfNeeded() }
        publishState()
    }

    func shutdown() {
        // A receiver delivery already on the main queue must not reopen a
        // session after its final write. Leave the saved opt-ins intact.
        engine.enabledAdapterIDs = []
        #if !MAS_BUILD
        resetT3Presence()
        receiver?.stop()
        receiver = nil
        #endif
        if isListening { isListening = false }
        engine.clearLiveState()
        closeOutsideRuns()
        publishState()
    }

    // MARK: - Day Summary (strictly separate from human totals)

    /// Returns agent work and wait totals for `day`, keeping human coding spans
    /// strictly separate and never altering Daybook's human accounting.
    func accounting(on day: Date, humanSpans: [HumanCodingSpan] = []) -> AgentDayAccounting {
        guard let bounds = SessionRecord.dayBounds(day, calendar: calendar()) else { return .empty }
        let window = DateInterval(start: bounds.start, end: bounds.end)
        let archived = archive.intervals(in: window)
        let live = liveIntervals(at: now()).filter { $0.start < window.end && $0.end > window.start }
        var byID: [UUID: AgentActivityInterval] = [:]
        for item in archived { byID[item.id] = item }
        for item in live { byID[item.id] = item }
        return AgentAttribution.summarize(in: window, humanSpans: humanSpans, agentIntervals: Array(byID.values))
    }

    // MARK: - Private

    private func syncReceiverState() {
        #if MAS_BUILD
        if isListening { isListening = false }
        #else
        guard startsReceiver, let socketURL else {
            if isListening { isListening = false }
            return
        }
        if enabledAdapterIDs.subtracting([AgentAdapterRegistry.t3CodeID]).isEmpty {
            receiver?.stop()
            receiver = nil
            if isListening { isListening = false }
            return
        }
        if receiver == nil {
            let created = AgentEventReceiver(
                socketURL: socketURL,
                now: now,
                onEvents: { [weak self] events in
                    self?.dispatchReceiverEvents(events)
                },
                onRejected: { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        self?.rejectedEventCount += 1
                    }
                })
            let started = created.start()
            receiver = started ? created : nil
            isListening = started
        }
        #endif
    }

    private func currentClearGeneration() -> Int {
        clearGenerationLock.lock()
        defer { clearGenerationLock.unlock() }
        return clearGeneration
    }

    private func bumpClearGeneration() {
        clearGenerationLock.lock()
        clearGeneration &+= 1
        clearGenerationLock.unlock()
    }

    private func pruneOncePerDayIfNeeded() {
        let current = now()
        let cal = calendar()
        let today = cal.startOfDay(for: current)
        guard lastPruneDay != today else { return }
        if lastPruneFailureDay != nil && lastPruneFailureDay != today {
            consecutivePruneFailures = 0
            nextPruneRetryMonotonic = nil
        }
        let monoNow = monotonicNow()
        if let retryAt = nextPruneRetryMonotonic {
            if retryAt - monoNow > 3_600 {
                nextPruneRetryMonotonic = nil
            } else if monoNow < retryAt {
                return
            }
        }
        pruneAttemptCount += 1
        let outcome = archive.prune(
            olderThan: ActivityConstants.defaultBeatRetentionDays,
            now: current)
        let cutoff = cal.startOfDay(
            for: cal.date(byAdding: .day, value: -max(1, ActivityConstants.defaultBeatRetentionDays), to: current) ?? current)
        let memoryRemoved = engine.pruneRecordedIntervals(olderThan: cutoff)
        if let error = outcome.error {
            lastPruneFailureDay = today
            consecutivePruneFailures += 1
            let exponent = min(consecutivePruneFailures - 1, 6)
            let cooldown = min(3_600.0, 60.0 * pow(2.0, Double(exponent)))
            nextPruneRetryMonotonic = monoNow + cooldown
            Diagnostics.log("failed to prune agent activity archive: \(error)")
        } else {
            lastPruneDay = today
            lastPruneFailureDay = nil
            consecutivePruneFailures = 0
            nextPruneRetryMonotonic = nil
        }
        if outcome.removed > 0 || memoryRemoved > 0 {
            objectWillChange.send()
            publishState()
        }
    }

    private func publishState() {
        let current = now()
        let nextAttention = engine.attentionItems
        #if !MAS_BUILD
        let nextWorking = (engine.workingItems + t3WorkingItems(at: current)).sorted { lhs, rhs in
            if lhs.workingSince != rhs.workingSince { return lhs.workingSince > rhs.workingSince }
            return lhs.id < rhs.id
        }
        #else
        let nextWorking = engine.workingItems
        #endif
        let nextToday = accounting(on: current)

        let t3Enabled = enabledAdapterIDs.contains(AgentAdapterRegistry.t3CodeID)
        var changed = publishedArchiveRevision != archive.revision || publishedT3Enabled != t3Enabled
        publishedArchiveRevision = archive.revision
        publishedT3Enabled = t3Enabled
        if attentionItems != nextAttention {
            attentionItems = nextAttention
            changed = true
        }
        if workingItems != nextWorking {
            workingItems = nextWorking
            changed = true
        }
        if todayAccounting != nextToday {
            todayAccounting = nextToday
            changed = true
        }
        if changed {
            onStateChanged?()
        }
    }
}
