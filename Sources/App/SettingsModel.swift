import ServiceManagement
import SwiftUI
import AppKit
import Combine

/// Exhaustive identifiers for rows that can mutate behaviour. Each case maps
/// to one real SettingsModel property below; section metadata reuses these keys
/// so search/navigation cannot advertise a control with no backing behaviour.
enum SettingsControlKey: String, CaseIterable, Hashable {
    case dailyGoal
    case categories
    case breakThreshold
    case longAwayCap
    case fullPromptAfter
    case reminders
    case breakRhythm
    case breakWeekdays
    case breakOverrides
    case workingHours
    case breakEyes
    case breakGuard
    case breakOverSound
    case menuBarShowsBreakCountdown
    case pomodoroPreset
    case pomodoroCycleMode
    case pomodoroMenuBarMode
    case pomodoroMenuBarFormat
    case pomodoroMenuBarIcon
    case pomodoroOvertimeDisplay
    case pomodoroIdleStartBehavior
    case pomodoroOnSessionStop
    case pomodoroPauseBehavior
    case pomodoroAwayBehavior
    case pomodoroHandOffBehavior
    case pomodoroAutoStartBreak
    case pomodoroAutoStartNextRound
    case pomodoroWorkEndSound
    case pomodoroBreakReminderPolicy
    case automaticSessions
    case guessUnassignedApps
    case automaticStartDwell
    case automaticQuietReading
    case activityRuleAutomation
    case activityRules
    case appCategories
    case automaticGap
    case rewards
    case haptics
    case hapticStrength
    case hapticStyle
    case hapticDuration
    case appleIntelligence
    case sessionsPerApp
    case usageRecording
    case appearance
    case density
    case zoom
    case timelineLabels
    case askButton
    case askPlacement
    case entryDetails
    case idlePause
    case agentQuiet
    case agentLimit
    #if !MAS_BUILD
    case appsAtWork
    #endif
    case handOff
    case handOffLock
    case streakMinimum
    case minimumSession
    case finishLine
    case defaultCategory
    case useCalendar
    case openAtLogin
    case menuBarTime
    case menuBarIcon
    case dockIcon
    #if !MAS_BUILD
    case updateChecks
    case updateFrequency
    case updateInstall
    #endif
    case railApps
    case paceWindow
    case suggestionWindow
    case quietFold
    case looseGapBridge
    case confirmations
    case backupSchedule
    case backupRetention
    case backupDestination

    var modelKeyPath: PartialKeyPath<SettingsModel> {
        switch self {
        case .dailyGoal: return \SettingsModel.dailyGoal
        case .categories: return \SettingsModel.workTypeDefinitions
        case .breakThreshold: return \SettingsModel.breakThreshold
        case .longAwayCap: return \SettingsModel.longAwayCap
        case .fullPromptAfter: return \SettingsModel.fullPromptAfter
        case .reminders: return \SettingsModel.remindersEnabled
        case .breakRhythm: return \SettingsModel.breakRhythm
        case .breakWeekdays: return \SettingsModel.breakWeekdayPlans
        case .breakOverrides: return \SettingsModel.breakOverrides
        case .workingHours: return \SettingsModel.workingHoursEnabled
        case .breakEyes: return \SettingsModel.breakEyes
        case .breakGuard: return \SettingsModel.breakGuardEnabled
        case .breakOverSound: return \SettingsModel.breakOverSound
        case .menuBarShowsBreakCountdown: return \SettingsModel.menuBarShowsBreakCountdown
        case .pomodoroPreset: return \SettingsModel.pomodoroPreset
        case .pomodoroCycleMode: return \SettingsModel.pomodoroCycleMode
        case .pomodoroMenuBarMode: return \SettingsModel.pomodoroMenuBarMode
        case .pomodoroMenuBarFormat: return \SettingsModel.pomodoroMenuBarFormat
        case .pomodoroMenuBarIcon: return \SettingsModel.pomodoroMenuBarIcon
        case .pomodoroOvertimeDisplay: return \SettingsModel.pomodoroOvertimeDisplay
        case .pomodoroIdleStartBehavior: return \SettingsModel.pomodoroIdleStartBehavior
        case .pomodoroOnSessionStop: return \SettingsModel.pomodoroOnSessionStop
        case .pomodoroPauseBehavior: return \SettingsModel.pomodoroPauseBehavior
        case .pomodoroAwayBehavior: return \SettingsModel.pomodoroAwayBehavior
        case .pomodoroHandOffBehavior: return \SettingsModel.pomodoroHandOffBehavior
        case .pomodoroAutoStartBreak: return \SettingsModel.pomodoroAutoStartBreak
        case .pomodoroAutoStartNextRound: return \SettingsModel.pomodoroAutoStartNextRound
        case .pomodoroWorkEndSound: return \SettingsModel.pomodoroWorkEndSound
        case .pomodoroBreakReminderPolicy: return \SettingsModel.pomodoroBreakReminderPolicy
        case .automaticSessions: return \SettingsModel.autoSessionsEnabled
        case .guessUnassignedApps: return \SettingsModel.guessUnassignedApps
        case .automaticStartDwell: return \SettingsModel.autoStartDwell
        case .automaticQuietReading: return \SettingsModel.autoSessionsIncludeQuietReading
        case .activityRuleAutomation: return \SettingsModel.activityRuleAutomationEnabled
        case .activityRules: return \SettingsModel.activityRules
        case .appCategories: return \SettingsModel.purposeOverrides
        case .automaticGap: return \SettingsModel.autoSessionPauseLimit
        case .rewards: return \SettingsModel.rewardsEnabled
        case .haptics: return \SettingsModel.hapticsEnabled
        case .hapticStrength: return \SettingsModel.hapticStrength
        case .hapticStyle: return \SettingsModel.hapticStyle
        case .hapticDuration: return \SettingsModel.hapticDuration
        case .appleIntelligence: return \SettingsModel.useAppleIntelligence
        case .sessionsPerApp: return \SettingsModel.menuSessionCount
        case .usageRecording: return \SettingsModel.isTrackingEnabled
        case .appearance: return \SettingsModel.appearancePreference
        case .density: return \SettingsModel.interfaceDensity
        case .zoom: return \SettingsModel.interfaceZoom
        case .timelineLabels: return \SettingsModel.showsTimelineLabels
        case .askButton: return \SettingsModel.showsAskButton
        case .askPlacement: return \SettingsModel.askPlacement
        case .entryDetails: return \SettingsModel.expandsEntryDetails
        case .idlePause: return \SettingsModel.idlePauseThreshold
        case .agentQuiet: return \SettingsModel.agentQuietPolicy
        case .agentLimit: return \SettingsModel.agentUnattendedLimit
        #if !MAS_BUILD
        case .appsAtWork: return \SettingsModel.noticesAppsAtWork
        #endif
        case .handOff: return \SettingsModel.offersHandOff
        case .handOffLock: return \SettingsModel.handOffSurvivesScreenLock
        case .streakMinimum: return \SettingsModel.streakMinimum
        case .minimumSession: return \SettingsModel.minimumRecordedSession
        case .finishLine: return \SettingsModel.finishLineEnabled
        case .defaultCategory: return \SettingsModel.defaultWorkType
        case .useCalendar: return \SettingsModel.useCalendar
        case .openAtLogin: return \SettingsModel.opensAtLogin
        case .menuBarTime: return \SettingsModel.menuBarShowsTime
        case .menuBarIcon: return \SettingsModel.showsMenuBarIcon
        case .dockIcon: return \SettingsModel.dockIconMode
        #if !MAS_BUILD
        case .updateChecks: return \SettingsModel.checksForUpdatesAutomatically
        case .updateFrequency: return \SettingsModel.updateFrequency
        case .updateInstall: return \SettingsModel.updateInstallMode
        #endif
        case .railApps: return \SettingsModel.railAppCount
        case .paceWindow: return \SettingsModel.paceWindowDays
        case .suggestionWindow: return \SettingsModel.suggestionWindowDays
        case .quietFold: return \SettingsModel.quietFold
        case .looseGapBridge: return \SettingsModel.looseGapBridge
        case .confirmations: return \SettingsModel.skippedConfirmations
        case .backupSchedule: return \SettingsModel.backupSchedule
        case .backupRetention: return \SettingsModel.backupRetention
        case .backupDestination: return \SettingsModel.backupDestination
        }
    }
}

/// Read-only facts shown in Data and Advanced. The live constructor receives
/// the already-open archive, avoiding a second read/migration pass merely to
/// populate Settings.
struct SettingsDiagnostics {
    let usageAccuracyEpoch: Date?
    let legacyBackupURL: URL?
    let recoverySummary: String
    let version: String
    let build: String
    var goalClosureNotice: String? = nil
    /// Whether set-aside copies are waiting that Daybook can bring back what it can from.
    var canBringBack = false

    var recoveryDescription: String {
        [recoverySummary, goalClosureNotice].compactMap { $0 }.joined(separator: " ")
    }

    static let cleanRecoverySummary = "Nothing needed recovering."

    /// True when a real archive recovery or read-only warning needs attention.
    var hasRecoveryWarning: Bool {
        recoverySummary != Self.cleanRecoverySummary
            && recoverySummary != Self.unavailable.recoverySummary
            && recoverySummary != "Older app use was upgraded only after a copy of the original file was kept."
    }

    /// Clean human-readable version subtitle for Settings hero header.
    var versionSubtitle: String {
        switch (version.isEmpty, build.isEmpty) {
        case (false, false): return "Version \(version) (Build \(build))"
        case (false, true): return "Version \(version)"
        default: return "Local build"
        }
    }

    /// Plain-text diagnostics report copied by "Copy Diagnostics".
    func copyReport(dataFolderName: String) -> String {
        var lines = [
            "Daybook \(versionSubtitle)",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Data folder: \(dataFolderName)",
            "Recovery: \(recoveryDescription)"
        ]
        if let epoch = usageAccuracyEpoch {
            lines.append("App use measured precisely since: \(Self.accuracyEpochLabel(epoch))")
        }
        if let backup = legacyBackupURL {
            lines.append("Backup of older app use: \(backup.lastPathComponent)")
        }
        return lines.joined(separator: "\n")
    }

    /// `troubles` are the reasons other records are not being kept right now.
    static func live(usage: AppUsageArchive, sessions: SessionArchive? = nil, troubles: [String] = [],
                     bundle: Bundle = .main,
                     dataDirectory: URL = SessionArchive.defaultDirectory,
                     fileManager: FileManager = .default) -> SettingsDiagnostics {
        let backup = usage.legacyBackupURL
            ?? latestLegacyBackup(in: dataDirectory, fileManager: fileManager)
        let names = (try? fileManager.contentsOfDirectory(atPath: dataDirectory.path)) ?? []
        let otherCopies = otherSetAsideCopies.filter { copy in names.contains { $0.hasPrefix(copy.prefix) } }.map(\.holds)
        var notes: [String] = []
        var goalClosureNotice: String?
        // Session history first: when it is missing, it is what the reader
        // notices, and the only explanation is here.
        let reveal = "Reveal Data Folder in Settings › Privacy & Data finds it."
        if sessions?.isLinkBroken == true {
            notes.append("The sessions file is on a disk that isn't connected, so earlier sessions aren't shown "
                + "and new ones aren't saved. Connect the disk, then reopen Daybook.")
        } else if sessions?.isReadOnly == true {
            notes.append("Session history is read-only because it couldn't be read or set aside. "
                + "It was left as it is. " + reveal)
        } else if let aside = latestSetAside(prefix: SessionArchive.setAsidePrefix, in: dataDirectory,
                                             fileManager: fileManager) {
            // This build keeps every record that reads, so only the rest are missing.
            let name = aside.lastPathComponent
            if (try? fileManager.attributesOfItem(atPath: aside.path))?[.size] as? Int == 0 {
                // Left by `SessionArchive` to mark a file that was not there.
                notes.append("The sessions file was missing when Daybook opened, so earlier sessions aren't shown. "
                    + "To get them back, quit Daybook, put sessions.json back from a backup, then open Daybook again. "
                    + "Otherwise choose Bring Back What Can Be Read to go on without them.")
            } else if let counts = SessionArchive.unreadableRecords(inSetAside: aside),
               counts.unreadable < counts.total {
                notes.append("\(counts.unreadable) of \(counts.total) sessions couldn't be read. "
                    + "The rest are shown, and the original history was kept as \(name). " + reveal)
            } else {
                notes.append("Session history couldn't be read, so it isn't shown. "
                    + "It was kept as \(name). " + reveal)
            }
        } else if let aside = latestSetAside(prefix: "sessions-corrupt-", in: dataDirectory,
                                             fileManager: fileManager) {
            // Set aside by an earlier build, which kept none of it.
            notes.append("Session history that couldn't be read was kept as "
                + "\(aside.lastPathComponent) and isn't shown. " + reveal)
        }
        if sessions?.isHistoryIncomplete == true {
            if notes.isEmpty {
                notes.append("Session history has unresolved set-aside copies or couldn't be verified whole, "
                    + "so closing past goal days and pending recovery wait until it is resolved. " + reveal)
            } else if !usage.isHistoryIncomplete {
                goalClosureNotice = "Closing past goal days is paused until session history can be verified."
            }
        }
        if usage.isReadOnly {
            notes.append("App use is read-only because its saved history couldn't be read "
                + "or safely rewritten. Closing past goal days is paused until it is resolved. " + reveal)
        } else if usage.recoveryFailure == .compaction {
            notes.append("Daybook couldn't save older app use to the current history. The original copy was kept. "
                + "Closing past goal days is paused until recovery succeeds. " + reveal)
        } else if usage.recoveryFailure == .rename {
            notes.append("App use recovered older history, but couldn't finish renaming a set-aside copy, "
                + "so closing past goal days is paused until it is resolved. " + reveal)
        } else if usage.isDegraded || usage.hasSetAsideCopies {
            let corruptJournalName = ((try? fileManager.contentsOfDirectory(
                at: dataDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .map(\.lastPathComponent)
                .filter { $0.hasPrefix(AppUsageArchive.corruptJournalPrefix) && $0.hasSuffix(".jsonl") }
                .sorted()
                .last
            if let aside = latestSetAside(prefix: AppUsageArchive.corruptSnapshotPrefix, in: dataDirectory,
                                          fileManager: fileManager) {
                notes.append("App use history had unreadable data that was kept as \(aside.lastPathComponent), "
                    + "so closing past goal days is paused until it is resolved. " + reveal)
            } else if let corruptJournalName {
                notes.append("App use history had unreadable journal data that was kept as \(corruptJournalName), "
                    + "so closing past goal days is paused until it is resolved. " + reveal)
            } else {
                notes.append("App use history had unreadable or set-aside data, "
                    + "so closing past goal days is paused until it is resolved. " + reveal)
            }
        } else if backup != nil {
            notes.append("Older app use was upgraded only after a copy of the original file was kept.")
        }
        if !otherCopies.isEmpty {
            notes.append("Some " + SessionShape.listed(otherCopies)
                + " couldn't be read. The rest are in use, and the original was kept. " + reveal)
        }
        notes += troubles
        let canBringBack = sessions?.isReadOnly == false && !usage.isReadOnly
            && (sessions?.hasSetAsideCopies == true || usage.hasSetAsideCopies || !otherCopies.isEmpty)
        let recovery = notes.isEmpty ? Self.cleanRecoverySummary : notes.joined(separator: " ")
        return SettingsDiagnostics(
            usageAccuracyEpoch: usage.metadata.accurateFrom,
            legacyBackupURL: backup,
            recoverySummary: recovery,
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String ?? "",
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion")
                as? String ?? "",
            goalClosureNotice: goalClosureNotice,
            canBringBack: canBringBack)
    }

    /// Damaged files beside the history that were read as far as they could be, then kept whole.
    static let otherSetAsideCopies: [(prefix: String, holds: String)] = [
        (SessionMetadataArchive.journalAsidePrefix, "session notes"),
        (BreakLog.setAsidePrefix, "breaks"),
        (PomodoroLog.setAsidePrefix, "Pomodoro rounds"),
        (AmbientPowerLog.setAsidePrefix, "power readings"),
    ]

    /// Migration backups intentionally remain ordinary files beside the live
    /// archive. Rediscovering them makes the Data pane truthful after relaunch
    /// without opening, rewriting or otherwise touching their evidence.
    static func latestLegacyBackup(in directory: URL,
                                   fileManager: FileManager = .default) -> URL? {
        latestSetAside(prefix: "app-usage-v1-backup-", in: directory, fileManager: fileManager)
    }

    /// The newest `<prefix><stamp>.json` beside the archive. A second file in
    /// the same second is `<prefix><stamp>-2.json`, and so on; any other name
    /// is not one of ours.
    private static func latestSetAside(prefix: String, in directory: URL,
                                       fileManager: FileManager) -> URL? {
        let suffix = ".json"
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]) else { return nil }
        return entries.compactMap { url -> (order: (Int, Int), url: URL)? in
            let name = url.lastPathComponent
            var isDirectory: ObjCBool = false
            guard name.hasPrefix(prefix), name.hasSuffix(suffix),
                  fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return nil }
            let start = name.index(name.startIndex, offsetBy: prefix.count)
            let end = name.index(name.endIndex, offsetBy: -suffix.count)
            guard let order = setAsideOrder(name[start..<end]) else { return nil }
            return (order, url)
        }
        .max { $0.order < $1.order }?.url
    }

    /// `<stamp>`, or `<stamp>-<n>` with n from 2, as `UnreadableFile` names them.
    private static func setAsideOrder(_ stem: Substring) -> (Int, Int)? {
        if let stamp = Int(stem) { return (stamp, 1) }
        guard let dash = stem.lastIndex(of: "-"), let stamp = Int(stem[..<dash]),
              let ordinal = Int(stem[stem.index(after: dash)...]), ordinal > 1 else { return nil }
        return (stamp, ordinal)
    }

    static let unavailable = SettingsDiagnostics(
        usageAccuracyEpoch: nil,
        legacyBackupURL: nil,
        recoverySummary: "Recovery details aren't available here.",
        version: "",
        build: "")

    static func accuracyEpochLabel(_ date: Date) -> String {
        DateFormats.localized("EEEEdMMMMy").string(from: date)
    }
}

/// Explicitly separates passive app-usage observation from text the user
/// chooses to enter into Daybook. A single structured disclosure feeds both
/// Tracking, Data and self-checks so those surfaces cannot drift into
/// contradictory claims.
struct SettingsPrivacyDisclosure {
    enum FocusInput: Hashable {
        case sessionName
        case intent
        case note
        case power
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let lead: String?
        let text: String
    }

    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String?
        let items: [Item]
    }

    let appUsageMonitoringCapturesTextInOtherApps: Bool
    let locallyStoredFocusInputs: Set<FocusInput>

    static let current = SettingsPrivacyDisclosure(
        appUsageMonitoringCapturesTextInOtherApps: false,
        locallyStoredFocusInputs: [.sessionName, .intent, .note, .power])

    var appUsageDetail: String {
        "App-usage monitoring does not capture text in other apps. It stores app names "
        + "and activity times locally."
    }

    /// Scannable disclosure groups shown under Settings › Privacy & Data.
    /// `storageDetail` is built from these exact items so prose and layout never drift.
    var sections: [Section] {
        var result: [Section] = [
            Section(
                id: "stored-locally",
                title: "Stored on this Mac",
                subtitle: nil,
                items: [
                    Item(id: "app-use", lead: "App use", text: appUsageDetail),
                    Item(
                        id: "sessions",
                        lead: "Sessions",
                        text: "Session names, intent and notes entered into Daybook are stored locally, "
                            + "with the power source, battery level, charging state and charger wattage "
                            + "seen during each session."),
                    sessionOriginItem
                ]
            ),
            Section(
                id: "learning-and-files",
                title: "Learning and automatic files",
                subtitle: nil,
                items: learningAndAutomaticItems
            )
        ]

        result.append(
            Section(
                id: "leaves-this-mac",
                title: "What can leave this Mac",
                subtitle: PrivacyWords.leavingSubtitle,
                items: PrivacyWords.leaving.map { Item(id: $0.id, lead: $0.lead, text: $0.text) }
            )
        )
        result.append(calendarSection)
        #if !MAS_BUILD
        result.append(contentsOf: [
            Section(
                id: "site-signal",
                title: "Site signal",
                subtitle: "Optional, off by default",
                items: Self.siteSignalItems
            ),
            Section(
                id: "ai-coding-tools",
                title: "AI coding tools",
                subtitle: "Optional, off by default",
                items: [
                    Item(
                        id: "agent-activity",
                        lead: "Local tool tracking",
                        text: Self.agentActivityDetail.trimmingCharacters(in: .whitespaces))
                ]
            )
        ])
        #endif
        return result
    }

    var storageDetail: String {
        sections.flatMap(\.items).map(\.text).joined(separator: " ")
    }

    static let agentActivityDetail = " Optional AI coding tool tracking is off by default; when you connect a tool,"
        + " Daybook adds a small read-only observer to that tool's local config (removed when turned off), listens"
        + " privately on this Mac, and stores only the tool name, times, project names and scrambled markers in place"
        + " of session IDs and folder paths, for 90 days (excluded from backups). It discards prompts, commands, tool"
        + " inputs or outputs, transcripts, screenshots and credentials."
}

/// Preferences projected into the SwiftUI surface tree. Keeping the density
/// itself in the environment lets each consumer derive its own appropriate
/// layout metrics without adding a parallel global style object.
private struct FocusInterfaceDensityKey: EnvironmentKey {
    static let defaultValue = InterfaceDensity.comfortable
}

private struct FocusTimelineLabelsKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var focusInterfaceDensity: InterfaceDensity {
        get { self[FocusInterfaceDensityKey.self] }
        set { self[FocusInterfaceDensityKey.self] = newValue }
    }

    var focusShowsTimelineLabels: Bool {
        get { self[FocusTimelineLabelsKey.self] }
        set { self[FocusTimelineLabelsKey.self] = newValue }
    }
}

/// The Settings window's model. Wraps the `PersistenceStore` properties the
/// window edits and tells the session store to refresh after each write, so a
/// changed goal moves the ring and a changed threshold moves the away ladder
/// without either surface holding a reference to the other.
///
/// Properties are plain computed settables rather than `@Published`: the truth
/// lives in `UserDefaults`, and `ObservedObject`'s projected bindings work on
/// any settable property. `objectWillChange` is sent by hand before each write.
final class SettingsModel: ObservableObject {

    let store: PersistenceStore
    /// Absent outside the running application, so nothing pulses in checks that build a model without one.
    private let haptics: HapticPlayer?
    private let onChange: () -> Void
    /// The moment and the calendar the break rows work dates out in, read on
    /// each use so a changed time zone is followed. Checks hand in their own.
    let currentDate: () -> Date
    let currentCalendar: () -> Calendar
    private let onTrackingChanged: (Bool) -> Void
    private let onAppearanceChanged: (AppearancePreference) -> Void
    private let onPresenceChanged: () -> Void
    private let onActivityRulesChanged: () -> Void
    private let onLoginItemChanged: () -> Void
    private let readLoginItemStatus: () -> SMAppService.Status
    private let setLoginItemEnabled: (Bool) throws -> Void
    private let onRevealDataFolder: (() -> Void)?
    private let onReplayWelcome: (() -> Void)?
    private let onOpenAsk: (() -> Void)?
    /// Opens What's New in the main window; nil outside the running app.
    var onShowWhatsNew: (() -> Void)?
    private let onResumeWelcome: ((FirstRunChapter) -> Void)?
    private let openDataFolder: ((URL) -> Bool)?
    @Published private(set) var diagnostics: SettingsDiagnostics
    /// Reads the diagnostics as they are now, and brings back what set-aside copies still hold, saying what
    /// came of it. Wired by the app coordinator; nil when Settings runs standalone.
    var readDiagnostics: (() -> SettingsDiagnostics)?
    var bringBackSetAside: (() -> String)?
    @Published private(set) var recoveryResult: String?
    /// The archive directory displayed and revealed by Privacy. Fixtures pass
    /// their own temporary directory so this surface cannot reach live data.
    let dataDirectoryURL: URL
    /// Explicit iCloud Drive folder override passed by checks/fixtures. Nil in
    /// the live app so Mac App Store builds resolve their ubiquity container
    /// asynchronously off the main thread.
    private let explicitBackupRoot: URL?
    private var resolvedICloudRoot: URL?
    /// iCloud Drive's folder, where backups go unless the reader chose another. Checks pass a scratch folder.
    var backupRoot: URL {
        explicitBackupRoot ?? resolvedICloudRoot ?? DataBackup.iCloudDriveRoot
    }
    /// What Back Up Now did, shown under its button and announced.
    @Published private(set) var backupStatus: String?
    /// Read when the Privacy & Data page shows and after each backup, not watched.
    @Published private(set) var iCloudDriveIsOn = false
    /// Whether the last backup has reached iCloud; nil when there is none.
    @Published private(set) var backupUploadState: DataBackup.UploadState?
    /// Read-only preview of the backup the reader chose. Never applied.
    @Published var backupPreview: BackupIntegrity.Preview?
    /// Folder last previewed, so Recover and Export use the same one.
    var previewedBackupFolder: URL?
    /// Local data-folder health, read without writing or setting files aside.
    @Published var localDataHealth: BackupIntegrity.Health?
    /// What preview, recovery or export last did, announced under those buttons.
    @Published var backupIntegrityStatus: String?
    /// True while a preview, health read, recovery or export is running.
    @Published var backupIntegrityBusy = false
    /// In-flight integrity operations. A finished health check must not clear
    /// this while recovery is still running.
    var backupIntegrityOperations = 0
    /// Moves an expired automatic backup to the Trash. Checks pass a scratch folder, so nothing reaches the Trash.
    private let trashBackup: (URL) throws -> Void
    /// Runs a backup's copy: off the main thread in the app, in place in checks.
    let backupWork: (@escaping () -> Void) -> Void
    private var backupRunning = false
    /// Back Up Now was pressed while a backup ran.
    private var backUpAgain = false
    /// Mirrored here because the tracker — not the preference — is the truth
    /// about whether recording is on, and the tracker lives with the store.
    private var trackingEnabled: Bool
    /// Fills in the background after Activities opens. Its changes are
    /// republished as the model's own: the pages read it through the model,
    /// and unrepublished they kept dashed icons and bundle ids until
    /// something else redrew them.
    let installedAppCatalog: InstalledAppCatalog
    private var catalogChanges: AnyCancellable?
    /// The break rows read today from the clock; this republishes when it
    /// jumps (a new zone, a new day), which nothing else would announce.
    private var clockChanges: AnyCancellable?
    /// The rule and category forms Settings and the category panel draw.
    let openForms = OpenForms()
    /// The AI category row's switch and label file, handed in by the app (`SettingsModel+AICategories.swift`).
    var aiCategories: AICategorySource?
    /// Privacy-safe learned app-category suggestions from `SessionStore.appCategorySuggestions()`.
    /// Wired by the app coordinator; empty when Settings runs standalone.
    var readAppCategorySuggestions: () -> [AppCategorySuggestion] = { [] }
    var appCategorySuggestions: [AppCategorySuggestion] { readAppCategorySuggestions() }
    /// Notified when Use my calendar or calendar filters change so CalendarAccess
    /// starts/stops observing and refreshes Focus without a timer.
    var onCalendarChanged: ((Bool) -> Void)?

    init(store: PersistenceStore,
         isTrackingEnabled: Bool,
         onChange: @escaping () -> Void,
         onTrackingChanged: @escaping (Bool) -> Void,
         onAppearanceChanged: @escaping (AppearancePreference) -> Void = { _ in },
         onPresenceChanged: @escaping () -> Void = {},
         onActivityRulesChanged: @escaping () -> Void = {},
         onLoginItemChanged: @escaping () -> Void = {},
         readLoginItemStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
         setLoginItemEnabled: @escaping (Bool) throws -> Void = {
             if $0 { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
         },
         revealDataFolder: (() -> Void)? = nil,
         replayWelcome: (() -> Void)? = nil,
         resumeWelcome: ((FirstRunChapter) -> Void)? = nil,
         openAsk: (() -> Void)? = nil,
         diagnostics: SettingsDiagnostics = .unavailable,
         dataDirectory: URL = SessionArchive.defaultDirectory,
         openDataFolder: ((URL) -> Bool)? = nil,
         backupRoot: URL? = nil,
         trashBackup: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
         backupWork: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .utility).async(execute: $0) },
         installedAppCatalog: InstalledAppCatalog = InstalledAppCatalog(),
         haptics: HapticPlayer? = nil,
         now: @escaping () -> Date = Date.init,
         calendar: @escaping () -> Calendar = { Calendar.current.forPeriods }) {
        self.store = store
        self.currentDate = now
        self.currentCalendar = calendar
        self.haptics = haptics
        self.trackingEnabled = isTrackingEnabled
        self.onChange = onChange
        self.onTrackingChanged = onTrackingChanged
        self.onAppearanceChanged = onAppearanceChanged
        self.onPresenceChanged = onPresenceChanged
        self.onActivityRulesChanged = onActivityRulesChanged
        self.onLoginItemChanged = onLoginItemChanged
        self.readLoginItemStatus = readLoginItemStatus
        self.setLoginItemEnabled = setLoginItemEnabled
        self.onRevealDataFolder = revealDataFolder
        self.onReplayWelcome = replayWelcome
        self.onResumeWelcome = resumeWelcome
        self.onOpenAsk = openAsk
        self.openDataFolder = openDataFolder
        self.diagnostics = diagnostics
        self.dataDirectoryURL = dataDirectory
        self.explicitBackupRoot = backupRoot
        #if MAS_BUILD
        self.resolvedICloudRoot = backupRoot
        #else
        self.resolvedICloudRoot = backupRoot ?? DataBackup.iCloudDriveRoot
        #endif
        self.trashBackup = trashBackup
        self.backupWork = backupWork
        self.installedAppCatalog = installedAppCatalog
        catalogChanges = installedAppCatalog.objectWillChange // and the categories and the AI label file's tally
            .merge(with: WorkTypeCatalog.shared.objectWillChange,
                   NotificationCenter.default.publisher(for: AILabelStore.didSave).map { _ in },
                   NotificationCenter.default.publisher(for: SessionStore.appPurposesDidChange)
                       .filter { [weak self] note in (note.object as AnyObject?) !== self }
                       .map { _ in })
            .sink { [weak self] _ in self?.objectWillChange.send() }
        clockChanges = NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: NotificationCenter.default.publisher(for: .NSCalendarDayChanged))
            // The zone is not reset here: that would move every
            // `Calendar.current` mid-run while the archive keeps the calendar
            // it captured at launch, and two "today" figures would disagree.
            .sink { [weak self] _ in self?.announceClockChange() }
    }

    func refreshDiagnostics() {
        if let readDiagnostics { diagnostics = readDiagnostics() }
    }

    func bringBackWhatCanBeRead() {
        guard let bringBackSetAside else { return }
        recoveryResult = bringBackSetAside()
        refreshDiagnostics()
        onChange()
    }

    private func announceClockChange() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
            return
        }
        objectWillChange.send()
    }

    /// Whether the welcome can be shown again. Absent outside the running
    /// application, so the row is never offered where it could do nothing.
    var canReplayWelcome: Bool { onReplayWelcome != nil }

    /// Whether Settings can hand over to Ask. Absent outside the running
    /// application, like the tour's row.
    var canOpenAsk: Bool { onOpenAsk != nil }

    func openAsk() { onOpenAsk?() }

    /// Run the welcome again. It is the app's only explanation of itself, and
    /// a one-off that cannot be recovered is a manual nobody can reopen.
    func replayWelcome() {
        onReplayWelcome?()
    }

    /// The chapter a tour was left on by a quit or a crash, if one was.
    var interruptedWelcomeChapter: FirstRunChapter? {
        onResumeWelcome == nil ? nil : store.welcomeLeftAt
    }

    /// Picks the tour up at the chapter it was left on.
    func resumeWelcome() {
        guard let chapter = interruptedWelcomeChapter else { return }
        onResumeWelcome?(chapter)
    }

    func write(_ body: () -> Void) {
        objectWillChange.send()
        body()
        onChange()
    }

    var dailyGoal: TimeInterval {
        get { store.dailyGoal }
        set { write { store.dailyGoal = newValue } }
    }

    var useCalendar: Bool {
        get { store.useCalendar }
        set {
            write { store.useCalendar = newValue }
            onCalendarChanged?(newValue)
        }
    }

    var excludedCalendarIDs: Set<String> {
        get { store.excludedCalendarIDs }
        set {
            write { store.excludedCalendarIDs = newValue }
        }
    }

    func isCalendarIncluded(_ id: String) -> Bool {
        !store.excludedCalendarIDs.contains(id)
    }

    func setCalendarIncluded(_ included: Bool, id: String) {
        var excluded = store.excludedCalendarIDs
        if included { excluded.remove(id) } else { excluded.insert(id) }
        excludedCalendarIDs = excluded
    }

    var autoSessionsEnabled: Bool {
        get { store.autoSessionsEnabled }
        set {
            write { store.autoSessionsEnabled = newValue }
            onActivityRulesChanged()
        }
    }

    var guessUnassignedApps: Bool {
        get { store.guessUnassignedApps }
        set {
            write { store.guessUnassignedApps = newValue }
            onActivityRulesChanged()
        }
    }

    func enableActivityRules(guessOtherApps: Bool) {
        write {
            store.guessUnassignedApps = guessOtherApps
            store.activityRuleAutomationEnabled = true
        }
        onActivityRulesChanged()
    }

    var activityRuleAutomationEnabled: Bool {
        get { store.activityRuleAutomationEnabled }
        set {
            write { store.activityRuleAutomationEnabled = newValue }
            onActivityRulesChanged()
        }
    }

    /// The user's half of the category catalogue. Writing it re-resolves every
    /// category name, icon and colour in the app.
    var workTypeDefinitions: [WorkTypeDefinition] {
        get { store.workTypeDefinitions }
        set { write { store.workTypeDefinitions = newValue } }
    }

    /// The goal list, as stored; every change goes through here so the card and
    /// the catalogue follow.
    var dailyGoalItems: [DailyGoalItem] {
        get { store.dailyGoalItems }
        set { write { store.dailyGoalItems = newValue } }
    }

    /// Adds a goal if it is valid and the list has room. False when it did not fit.
    @discardableResult
    func addGoal(_ item: DailyGoalItem) -> Bool {
        let items = dailyGoalItems
        guard DailyGoalList.canAdd(item, to: items) else { return false }
        dailyGoalItems = items + [item]
        return true
    }

    func setGoalSeconds(_ id: UUID, _ seconds: TimeInterval) {
        var items = dailyGoalItems
        guard let index = items.firstIndex(where: { $0.id == id }), seconds > 0 else { return }
        items[index].seconds = seconds
        dailyGoalItems = items
    }

    func setGoalPaused(_ id: UUID, _ paused: Bool) {
        var items = dailyGoalItems
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPaused = paused
        dailyGoalItems = items
    }

    func removeGoal(_ id: UUID) {
        dailyGoalItems = dailyGoalItems.filter { $0.id != id }
    }

    /// Keeps one entry per category: an edited built-in or a made category is
    /// replaced in place, a new one is appended.
    /// False, with nothing saved, when the goal list is full and cannot take a
    /// new goal: the editor says so rather than closing on a goal that vanishes.
    @discardableResult
    func saveCategory(_ definition: WorkTypeDefinition) -> Bool {
        // The goal lives in the goal list; the definition no longer carries it.
        // Not its own write: the definitions' write below is the one refresh.
        // Only when the editor changed the goal: a paused goal reads as none, so an
        // unrelated edit (a rename, a colour) must not remove it.
        if definition.dailyGoal != WorkType(rawValue: definition.id).dailyGoal,
           !store.setCategoryGoal(definition.id, seconds: definition.dailyGoal) { return false }
        var definition = definition
        if store.goalsMigrated { definition.dailyGoal = nil }
        if WorkTypeCatalog.shared.allDefinitions.contains(where: { $0.id == definition.id }) {
            let previous = WorkType(rawValue: definition.id).definition
            definition = definition.keepingLinkedPurpose(of: previous)
                .keepingFocusRule(of: previous, changedOn: Calendar.current.startOfDay(for: currentDate()))
        } else {
            definition = definition.keepingLinkedPurpose(of: definition)
        }
        var definitions = workTypeDefinitions
        if let index = definitions.firstIndex(where: { $0.id == definition.id }) {
            definitions[index] = definition
        } else {
            definitions.append(definition)
        }
        workTypeDefinitions = definitions
        return true
    }

    /// A made category leaves every picker but keeps describing its records.
    /// Retires or restores any category but Break. The last startable
    /// category cannot go: a session has to be filed somewhere.
    func setCategoryRetired(id: String, _ retired: Bool) {
        let type = WorkType(rawValue: id)
        guard type != .breakTime else { return }
        if retired, WorkType.startable.filter({ $0 != type }).isEmpty { return }
        var definitions = workTypeDefinitions
        if let index = definitions.firstIndex(where: { $0.id == id }) {
            definitions[index].isRetired = retired
        } else if var base = WorkTypeCatalog.builtInDefinitions.first(where: { $0.id == id }) {
            base.isRetired = retired
            definitions.append(base)
        } else { return }
        workTypeDefinitions = definitions
    }

    /// Drops the edit to a built-in, returning it to its shipped name, icon
    /// and colour.
    func resetCategory(id: String) {
        guard WorkType(rawValue: id).isBuiltIn else { return }
        // Its goal goes too: the confirmation promises it, and the list would
        // otherwise put the goal back.
        store.setCategoryGoal(id, seconds: nil)
        let reset = WorkTypeCatalog.builtInDefinitions.first { $0.id == id }?
            .keepingFocusRule(of: WorkType(rawValue: id).definition,
                              changedOn: Calendar.current.startOfDay(for: currentDate()))
        // Days before a focus setting changed keep the rule they had, even once the category is as shipped.
        workTypeDefinitions = workTypeDefinitions.filter { $0.id != id }
            + [reset].compactMap { $0?.focusRuleChanges == nil ? nil : $0 }
    }

    /// Whether a built-in differs from how it shipped, for "Reset to Default".
    func isEditedBuiltIn(_ id: String) -> Bool {
        guard let base = WorkTypeCatalog.builtInDefinitions.first(where: { $0.id == id }),
              var kept = workTypeDefinitions.first(where: { $0.id == id }) else { return false }
        guard kept.focusRuleChanges != nil else { return true }
        kept.focusRuleChanges = nil
        return kept != base || WorkType(rawValue: id).dailyGoal != nil
    }

    var activityRules: [ActivityRule] {
        get { store.activityRules }
        set {
            write { store.activityRules = newValue }
            onActivityRulesChanged()
        }
    }

    /// The person's app categories, bundle id → `AppPurpose` raw value. The
    /// session store re-derives every card and total from them on change.
    var purposeOverrides: [String: String] {
        get { store.purposeOverrides }
        set {
            write { store.savePurposeOverrides(newValue, at: currentDate()) }
            NotificationCenter.default.post(name: SessionStore.appPurposesDidChange, object: self)
        }
    }

    func saveActivityRule(_ rule: ActivityRule) {
        var rules = activityRules
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule }
        else { rules.append(rule) }
        activityRules = rules
    }

    func removeActivityRule(id: UUID) {
        activityRules = activityRules.filter { $0.id != id }
    }

    var rewardsEnabled: Bool {
        get { store.rewardsEnabled }
        set { write { store.rewardsEnabled = newValue } }
    }

    var hapticsEnabled: Bool {
        get { store.hapticsEnabled }
        set {
            write { store.hapticsEnabled = newValue }
            haptics?.setEnabled(newValue)
        }
    }

    var hapticStrength: HapticStrength {
        get { store.hapticStrength }
        set { write { store.hapticStrength = newValue } }
    }

    var hapticStyle: HapticStyle {
        get { store.hapticStyle }
        set { write { store.hapticStyle = newValue } }
    }

    var hapticDuration: HapticDuration {
        get { store.hapticDuration }
        set { write { store.hapticDuration = newValue } }
    }

    func playHaptic(_ moment: HapticMoment) {
        haptics?.play(moment)
    }

    /// Nil without a player, so Settings has nothing to report.
    func tryHaptics() async -> MouseLinkStatus? {
        guard let haptics else { return nil }
        return await withCheckedContinuation { continuation in
            haptics.tryPulse(for: .breakDue) { continuation.resume(returning: $0) }
        }
    }

    var remindersEnabled: Bool {
        get { store.remindersEnabled }
        set { write { store.remindersEnabled = newValue } }
    }

    var breakOverSound: Bool {
        get { store.breakOverSound }
        set { write { store.breakOverSound = newValue } }
    }

    var menuBarShowsBreakCountdown: Bool {
        get { store.menuBarShowsBreakCountdown }
        set { write { store.menuBarShowsBreakCountdown = newValue } }
    }

    // MARK: - Pomodoro

    var pomodoroPreset: PomodoroPreset {
        get { store.pomodoroPreset }
        set { write { store.pomodoroPreset = newValue } }
    }

    var pomodoroCustom: PomodoroCustomConfig {
        get { store.pomodoroCustom }
        set { write { store.pomodoroCustom = newValue } }
    }

    var pomodoroCycleMode: PomodoroCycleMode {
        get { store.pomodoroCycleMode }
        set { write { store.pomodoroCycleMode = newValue } }
    }

    var pomodoroMenuBarMode: PomodoroMenuBarMode {
        get { store.pomodoroMenuBarMode }
        set { write { store.pomodoroMenuBarMode = newValue } }
    }

    var pomodoroMenuBarFormat: PomodoroMenuBarFormat {
        get { store.pomodoroMenuBarFormat }
        set { write { store.pomodoroMenuBarFormat = newValue } }
    }

    var pomodoroMenuBarIcon: PomodoroMenuBarIcon {
        get { store.pomodoroMenuBarIcon }
        set { write { store.pomodoroMenuBarIcon = newValue } }
    }

    var pomodoroOvertimeDisplay: PomodoroOvertimeDisplay {
        get { store.pomodoroOvertimeDisplay }
        set { write { store.pomodoroOvertimeDisplay = newValue } }
    }

    var pomodoroIdleStartBehavior: PomodoroIdleStartBehavior {
        get { store.pomodoroIdleStartBehavior }
        set { write { store.pomodoroIdleStartBehavior = newValue } }
    }

    var pomodoroOnSessionStop: PomodoroOnSessionStop {
        get { store.pomodoroOnSessionStop }
        set { write { store.pomodoroOnSessionStop = newValue } }
    }

    var pomodoroPauseBehavior: PomodoroPauseBehavior {
        get { store.pomodoroPauseBehavior }
        set { write { store.pomodoroPauseBehavior = newValue } }
    }

    var pomodoroAwayBehavior: PomodoroAwayBehavior {
        get { store.pomodoroAwayBehavior }
        set { write { store.pomodoroAwayBehavior = newValue } }
    }

    var pomodoroHandOffBehavior: PomodoroHandOffBehavior {
        get { store.pomodoroHandOffBehavior }
        set { write { store.pomodoroHandOffBehavior = newValue } }
    }

    var pomodoroAutoStartBreak: Bool {
        get { store.pomodoroAutoStartBreak }
        set { write { store.pomodoroAutoStartBreak = newValue } }
    }

    var pomodoroAutoStartNextRound: Bool {
        get { store.pomodoroAutoStartNextRound }
        set { write { store.pomodoroAutoStartNextRound = newValue } }
    }

    var pomodoroWorkEndSound: Bool {
        get { store.pomodoroWorkEndSound }
        set { write { store.pomodoroWorkEndSound = newValue } }
    }

    var pomodoroBreakReminderPolicy: PomodoroBreakReminderPolicy {
        get { store.pomodoroBreakReminderPolicy }
        set { write { store.pomodoroBreakReminderPolicy = newValue } }
    }

    var useAppleIntelligence: Bool {
        get { store.useAppleIntelligence }
        set { write { store.useAppleIntelligence = newValue } }
    }

    var breakThreshold: TimeInterval {
        get { store.breakThreshold }
        set { write { store.breakThreshold = newValue } }
    }

    var longAwayCap: TimeInterval {
        get { store.longAwayCap }
        set { write { store.longAwayCap = newValue } }
    }

    /// 0 means Never, so the picker has a concrete tag to bind to.
    var fullPromptAfter: TimeInterval {
        get { store.fullPromptAfter ?? 0 }
        set { write { store.fullPromptAfter = newValue > 0 ? newValue : nil } }
    }

    var autoSessionPauseLimit: TimeInterval {
        get { store.autoSessionPauseLimit }
        set { write { store.autoSessionPauseLimit = newValue } }
    }

    var autoStartDwell: TimeInterval {
        get { store.autoStartDwell }
        set { write { store.autoStartDwell = newValue } }
    }

    var autoSessionsIncludeQuietReading: Bool {
        get { store.autoSessionsIncludeQuietReading }
        set { write { store.autoSessionsIncludeQuietReading = newValue } }
    }

    var idlePauseThreshold: TimeInterval {
        get { store.idlePauseThreshold }
        set { write { store.idlePauseThreshold = newValue } }
    }

    /// Labs: Hand off to agent beside Step Away.
    var offersHandOff: Bool {
        get { store.offersHandOff }
        set { write { store.offersHandOff = newValue } }
    }

    /// Opt-in: declared hand-off continues through a screen lock, up to the
    /// finite unattended limit. Off by default.
    var handOffSurvivesScreenLock: Bool {
        get { store.handOffSurvivesScreenLock }
        set { write { store.handOffSurvivesScreenLock = newValue } }
    }

    var agentQuietPolicy: AgentQuietPolicy {
        get { store.agentQuietPolicy }
        set { write { store.agentQuietPolicy = newValue } }
    }

    var agentUnattendedLimit: TimeInterval {
        get { store.agentUnattendedLimit }
        set { write { store.agentUnattendedLimit = newValue } }
    }

    var noticesAppsAtWork: Bool {
        get { store.noticesAppsAtWork }
        set { write { store.noticesAppsAtWork = newValue } }
    }

    /// The message that sets an agent up to tell Daybook when it works.
    func copyAgentSetupMessage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AgentPresence.setupMessage, forType: .string)
    }

    var streakMinimum: TimeInterval {
        get { store.streakMinimum }
        set { write { store.streakMinimum = newValue } }
    }

    var minimumRecordedSession: TimeInterval {
        get { store.minimumRecordedSession }
        set { write { store.minimumRecordedSession = newValue } }
    }

    var defaultWorkType: WorkType {
        get { store.defaultWorkType }
        set { write { store.defaultWorkType = newValue } }
    }

    /// Registered with the system, not stored here: launchd is the truth.
    /// Cached across SwiftUI layout passes and refreshed on explicit status
    /// checks and writes so rendering General never blocks the main thread on
    /// repeated `SMAppService.mainApp.status` XPC roundtrips.
    private var cachedLoginItemStatus: SMAppService.Status?

    private var currentLoginItemStatus: SMAppService.Status {
        if let cached = cachedLoginItemStatus { return cached }
        let fresh = readLoginItemStatus()
        cachedLoginItemStatus = fresh
        return fresh
    }

    var opensAtLogin: Bool {
        get { currentLoginItemStatus == .enabled }
        set {
            objectWillChange.send()
            do {
                try setLoginItemEnabled(newValue)
                loginItemError = nil
                write { store.loginOfferPending = false }
            } catch {
                loginItemError = error.localizedDescription
            }
            cachedLoginItemStatus = readLoginItemStatus()
            onLoginItemChanged()
        }
    }
    @Published var loginItemError: String?

    /// Whether Control-Option-Space is working, as the coordinator's hot key
    /// reports it. Settings is the one place that says why it might not be.
    @Published var globalShortcutStatus: HotKeyMonitor.Status = .off
    /// Why the last recorded chord was not taken, until one is.
    @Published var globalShortcutMessage: String?
    /// The coordinator's hot key takes the chord; false when macOS refused it.
    var applyGlobalShortcut: ((GlobalShortcut?) -> Bool)?

    /// Registration status for the optional "Open the agent that needs you" shortcut.
    @Published var openWaitingAgentShortcutStatus: HotKeyMonitor.Status = .off
    /// Why the last recorded waiting-agent chord was refused, until one is taken.
    @Published var openWaitingAgentShortcutMessage: String?
    /// The coordinator's waiting-agent hot key takes the chord; false when macOS refused it.
    var applyOpenWaitingAgentShortcut: ((GlobalShortcut?) -> Bool)?

    var globalShortcut: GlobalShortcut? { store.globalShortcut }

    /// Records a chord, or nil to turn the shortcut off. A chord that could
    /// not be global or conflicts with another global action is refused here;
    /// one another app holds is refused by macOS through `applyGlobalShortcut`,
    /// and the one held is kept.
    func setGlobalShortcut(_ shortcut: GlobalShortcut?) {
        if let shortcut, let reason = refusal(of: shortcut, for: .session) {
            globalShortcutMessage = reason
            return
        }
        if let shortcut, let apply = applyGlobalShortcut, !apply(shortcut) {
            let kept = store.globalShortcut.map { "\($0.glyphs) is kept." } ?? "The shortcut stays off."
            globalShortcutMessage = "\(shortcut.glyphs) is taken by another app. \(kept)"
            return
        }
        if shortcut == nil { _ = applyGlobalShortcut?(nil) }
        globalShortcutMessage = nil
        write { store.globalShortcut = shortcut }
    }

    /// Whether the optional Park global shortcut is active.
    @Published var parkGlobalShortcutStatus: HotKeyMonitor.Status = .off
    @Published var parkGlobalShortcutMessage: String?
    var applyParkGlobalShortcut: ((GlobalShortcut?) -> Bool)?

    var parkGlobalShortcut: GlobalShortcut? { store.parkGlobalShortcut }

    /// Records an optional global shortcut for parking running work, or nil
    /// to turn it off. Unset by default.
    func setParkGlobalShortcut(_ shortcut: GlobalShortcut?) {
        if let shortcut, let reason = refusal(of: shortcut, for: .park) {
            parkGlobalShortcutMessage = reason
            return
        }
        if let shortcut, let apply = applyParkGlobalShortcut, !apply(shortcut) {
            let kept = store.parkGlobalShortcut.map { "\($0.glyphs) is kept." } ?? "The shortcut stays off."
            parkGlobalShortcutMessage = "\(shortcut.glyphs) is taken by another app. \(kept)"
            return
        }
        if shortcut == nil { _ = applyParkGlobalShortcut?(nil) }
        parkGlobalShortcutMessage = nil
        write { store.parkGlobalShortcut = shortcut }
    }

    /// Registered, but macOS will not open the app at login until the user
    /// approves it. The switch reads off then, since that is the truth, and
    /// the page says where to approve it rather than flipping back silently.
    var loginItemNeedsApproval: Bool { currentLoginItemStatus == .requiresApproval }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// The one-time offer to open at login, made after the first session.
    var loginOfferPending: Bool {
        store.loginOfferPending && !opensAtLogin && !loginItemNeedsApproval
    }

    /// A registration that fails leaves the offer up, with the reason.
    func answerLoginOffer(open: Bool) {
        if open {
            opensAtLogin = true
            guard loginItemError == nil else { return }
            if loginItemNeedsApproval { openLoginItemsSettings() }
        }
        write { store.loginOfferPending = false }
    }

    /// Reads again what only System Settings changes: login-item approval.
    /// Called when the page opens and whenever the app comes back to the front.
    func refreshSystemStatus() {
        cachedLoginItemStatus = readLoginItemStatus()
        objectWillChange.send()
    }

    var menuBarShowsTime: Bool {
        get { store.menuBarShowsTime }
        set { write { store.menuBarShowsTime = newValue } }
    }

    var showsMenuBarIcon: Bool {
        get { store.showsMenuBarIcon }
        set {
            write {
                store.showsMenuBarIcon = newValue
                // Hidden, the menu bar icon leaves the Dock as the only way
                // back in, so the picker says so rather than claim otherwise.
                if !newValue { store.dockIconModeRawValue = DockIconMode.always.rawValue }
            }
            onPresenceChanged()
        }
    }

    #if !MAS_BUILD
    /// The updater, in the running app only: fixtures and the self-test
    /// leave it nil, and the Updates page then says updates are off here.
    var updater: (any UpdateControlling)? {
        didSet {
            updaterChanges = updater?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
    }
    private var updaterChanges: AnyCancellable?

    var checksForUpdatesAutomatically: Bool {
        get { updater?.automaticallyChecks ?? false }
        set { updater?.automaticallyChecks = newValue }
    }

    var updateFrequency: UpdateFrequency {
        get { updater?.frequency ?? .weekly }
        set { updater?.frequency = newValue }
    }

    var updateInstallMode: UpdateInstallMode {
        get { updater?.installMode ?? .askFirst }
        set { updater?.installMode = newValue }
    }
    #endif

    var dockIconMode: DockIconMode {
        get { DockIconMode(rawValue: store.dockIconModeRawValue) ?? .whileWindowOpen }
        set {
            write { store.dockIconModeRawValue = newValue.rawValue }
            onPresenceChanged()
        }
    }

    var railAppCount: Int {
        get { store.menuAppCount }
        set { write { store.menuAppCount = newValue } }
    }

    var paceWindowDays: Int {
        get { store.paceWindowDays }
        set { write { store.paceWindowDays = newValue } }
    }

    var suggestionWindowDays: Int {
        get { store.suggestionWindowDays }
        set { write { store.suggestionWindowDays = newValue } }
    }

    /// The rhythm, weekday plans, overrides and working hours as one value;
    /// `SettingsModel+Breaks` reads and writes the parts. Here because the
    /// store is private to this file.
    var breakSchedule: BreakSchedule {
        get { store.breakSchedule }
        set { write { store.breakSchedule = newValue } }
    }

    var breakEyes: Bool {
        get { store.breakEyes }
        set { write { store.breakEyes = newValue } }
    }

    var breakGuardEnabled: Bool {
        get { store.breakGuardEnabled }
        set { write { store.breakGuardEnabled = newValue } }
    }

    var breakGuardMinutes: Int {
        get { store.breakGuardMinutes }
        set { write { store.breakGuardMinutes = newValue } }
    }

    var quietFold: Int {
        get { store.quietFold }
        set { write { store.quietFold = newValue } }
    }

    var looseGapBridge: TimeInterval {
        get { store.looseGapBridge }
        set { write { store.looseGapBridge = newValue } }
    }

    /// The confirmations "Don't ask again" turned off; Settings turns each
    /// one back on.
    var skippedConfirmations: Set<Confirmation> {
        get { store.skippedConfirmations }
        set { write { store.skippedConfirmations = newValue } }
    }

    /// What the windows hand their dialogs. Made once: a value rebuilt on
    /// every redraw would read as changed and redraw each row that holds it,
    /// and a menu redrawn while open loses the item under the pointer.
    private(set) lazy var confirmationPolicy = ConfirmationPolicy(
        asks: { [weak self] confirmation in !(self?.skippedConfirmations.contains(confirmation) ?? false) },
        stopAsking: { [weak self] confirmation in self?.skippedConfirmations.insert(confirmation) })

    var defaultAppTab: AppTab {
        get { AppTab(rawValue: store.defaultAppTabRawValue) ?? .focus }
        set { write { store.defaultAppTabRawValue = newValue.rawValue } }
    }


    /// Whether a session entry opens with its detail already showing. Local
    /// reading preference: it changes how the story is first drawn, never what
    /// it says.
    var expandsEntryDetails: Bool {
        get { store.expandsEntryDetails }
        set { write { store.expandsEntryDetails = newValue } }
    }

    /// How the rail's tiles are arranged. Stored as names so the order
    /// survives a release that adds or removes a tile.
    var storyTileOrder: [StoryTileKind] {
        get { StoryTileKind.order(from: store.storyTileOrderRawValue) }
        set { write { store.storyTileOrderRawValue = StoryTileKind.raw(from: newValue) } }
    }

    var interfaceDensity: InterfaceDensity {
        get { InterfaceDensity(rawValue: store.interfaceDensityRawValue) ?? .comfortable }
        set { write { store.interfaceDensityRawValue = newValue.rawValue } }
    }

    /// The interface zoom as a scale, 1.2 for 120%. A new value snaps to a
    /// step, is stored, and is handed to the one model every window reads.
    var interfaceZoom: Double {
        get { Double(store.interfaceZoomPercent) / 100 }
        set {
            let percent = InterfaceZoom.nearestPercent(toScale: newValue)
            write { store.interfaceZoomPercent = percent }
            ZoomModel.shared.apply(percent: percent)
        }
    }

    var appearancePreference: AppearancePreference {
        get { AppearancePreference(rawValue: store.appearanceRawValue) ?? .system }
        set {
            write { store.appearanceRawValue = newValue.rawValue }
            onAppearanceChanged(newValue)
        }
    }

    var showsTimelineLabels: Bool {
        get { store.showsTimelineLabels }
        set { write { store.showsTimelineLabels = newValue } }
    }

    var showsAskButton: Bool {
        get { store.showsAskButton }
        set { write { store.showsAskButton = newValue } }
    }

    var askPlacement: AskPlacement {
        get { store.askPlacement }
        set { write { store.askPlacement = newValue } }
    }

    var interfaceLayout: InterfaceDensity.Layout { interfaceDensity.layout }

    var menuSessionCount: Int {
        get { store.menuSessionCount }
        set { write { store.menuSessionCount = newValue } }
    }

    var isTrackingEnabled: Bool {
        get { trackingEnabled }
        set {
            objectWillChange.send()
            trackingEnabled = newValue
            onTrackingChanged(newValue)
        }
    }

    /// Read-only: reveals local history without mutating a preference or
    /// asking Finder for any additional permission.
    func revealDataFolder() {
        if let onRevealDataFolder {
            onRevealDataFolder()
        } else if let openDataFolder {
            Self.revealDataFolder(at: dataDirectoryURL, open: openDataFolder)
        } else {
            Self.revealDataFolder(at: dataDirectoryURL)
        }
    }

    // MARK: - Backups

    /// Choosing a schedule answers the one-time offer too.
    var backupSchedule: BackupSchedule {
        get { store.backupSchedule }
        set {
            write {
                store.backupSchedule = newValue
                store.backupOfferPending = false
            }
        }
    }

    var backupRetention: BackupRetention {
        get { store.backupRetention }
        set { write { store.backupRetention = newValue } }
    }

    /// A new destination has no backup in it yet, so the last result is
    /// cleared and the next check backs up there.
    var backupDestination: BackupDestination {
        get { store.backupDestination }
        set {
            guard newValue != store.backupDestination else { return }
            write {
                store.backupDestination = newValue
                if newValue == .iCloudDrive {
                    store.backupFolderBookmark = nil
                }
                store.backupLog = BackupLog()
            }
            refreshBackupState()
        }
    }

    /// The one-time offer an install from before automatic backups sees.
    var backupOfferPending: Bool { store.backupOfferPending }

    func answerBackupOffer(backUpDaily: Bool) {
        write {
            if backUpDaily { store.backupSchedule = .daily }
            store.backupOfferPending = false
        }
    }

    /// When the last backup was made, and why the latest attempt failed.
    var backupLog: BackupLog { store.backupLog }

    enum NextBackup: Equatable {
        case off
        /// The next half-hourly check makes it.
        case due
        case at(Date)
    }

    func nextBackup(now: Date = Date()) -> NextBackup {
        guard let next = backupSchedule.nextDue(after: store.backupLog.lastSuccess, now: now) else { return .off }
        return next <= now ? .due : .at(next)
    }

    /// Where a backup goes, and what to tell the reader when it cannot. A
    /// saved bookmark that no longer resolves never falls back to the stored
    /// plain path: the folder at that path may not be the one that was
    /// chosen, so the reader is asked to choose again. The stored path is
    /// used only when no bookmark was ever saved, and every destination is
    /// revalidated by `DataBackup.validateDestination` before anything is
    /// written into it.
    private struct ResolvedBackupRoot {
        let root: URL?
        let refreshedBookmark: Data?
        let failure: DataBackup.Failure?
    }

    private static func resolveBackupRoot(
        for destination: BackupDestination,
        explicitICloudRoot: URL?,
        bookmarkData: Data?
    ) -> ResolvedBackupRoot {
        switch destination {
        case .iCloudDrive:
            let root = explicitICloudRoot ?? DataBackup.resolveICloudDriveRoot()
            return ResolvedBackupRoot(root: root, refreshedBookmark: nil, failure: nil)
        case .folder(let fallback):
            if let bookmarkData {
                guard let resolved = DataBackup.resolveBookmark(bookmarkData) else {
                    return ResolvedBackupRoot(root: nil, refreshedBookmark: nil,
                                              failure: .folderUnreachable)
                }
                return ResolvedBackupRoot(root: resolved.url,
                                          refreshedBookmark: resolved.refreshedData,
                                          failure: nil)
            }
            return ResolvedBackupRoot(root: fallback, refreshedBookmark: nil, failure: nil)
        }
    }

    /// A stale bookmark may now point to the same folder under a new name.
    /// Refresh its path without clearing backup history, and never replace
    /// a choice made while the background work was in flight.
    @discardableResult
    private func saveRefreshedBookmark(_ resolved: ResolvedBackupRoot, for destination: BackupDestination,
                                       replacing bookmark: Data?) -> BackupDestination {
        guard let refreshed = resolved.refreshedBookmark, let root = resolved.root,
              destination == store.backupDestination, bookmark == store.backupFolderBookmark else {
            return destination
        }
        do {
            try DataBackup.withScopedAccess(to: root) { scoped in
                _ = try DataBackup.validateDestination(scoped, liveDataDirectory: dataDirectoryURL)
            }
        } catch {
            Diagnostics.log("ignored a refreshed bookmark for an unsafe backup folder: \(error)")
            return destination
        }
        objectWillChange.send()
        store.backupFolderBookmark = refreshed
        store.backupDestination = .folder(root)
        return .folder(root)
    }

    /// Copies the data folder and preferences to a new dated folder, then
    /// moves automatic backups past their keeping period to the Trash.
    ///
    /// Every write to the data folder happens on the main thread, so the
    /// clone taken here is whole, and on APFS near-instant. The slow part,
    /// copying into iCloud Drive or onto another disk, runs on `backupWork`,
    /// so a stalled disk or network share never freezes the app. One backup
    /// runs at a time.
    func backUp(at date: Date = Date(), automatic: Bool = false) {
        // Back Up Now pressed while one runs follows it, to wherever backups
        // go by then; a scheduled check that finds one running has nothing to add.
        guard !backupRunning else {
            if !automatic {
                backUpAgain = true
                backupStatus = "A backup is running; this one starts when it finishes."
            }
            return
        }
        backupRunning = true
        let destination = backupDestination, retention = backupRetention, schedule = backupSchedule
        let explicitRoot = explicitBackupRoot, bookmarkData = store.backupFolderBookmark
        let preferences = store.backupSnapshot, trash = trashBackup
        let liveDataDirectory = dataDirectoryURL
        let source: URL?
        do {
            source = try DataBackup.clone(of: dataDirectoryURL)
        } catch {
            finishBackup(.failure(error), destination: destination, at: date, automatic: automatic)
            return
        }
        backupWork { [weak self] in
            let resolved = Self.resolveBackupRoot(
                for: destination,
                explicitICloudRoot: explicitRoot,
                bookmarkData: bookmarkData
            )
            let result: Result<URL, Error>
            if let failure = resolved.failure {
                result = .failure(failure)
            } else if let root = resolved.root {
                result = DataBackup.withScopedAccess(to: root) { scopedRoot in
                    let made = Result {
                        // No data folder yet: a nil source makes an empty backup
                        // and never reads a folder beside the destination.
                        try DataBackup.make(from: source,
                                            preferences: preferences, into: scopedRoot, at: date, automatic: automatic,
                                            isICloudDrive: destination == .iCloudDrive,
                                            liveDataDirectory: liveDataDirectory)
                    }
                    // Only the schedule's own keeping period prunes: a manual
                    // Back Up Now while automatic backups are turned off must
                    // not remove the automatic backups already there.
                    if case .success = made, schedule != .off,
                       let cutoff = retention.cutoff(at: date, calendar: .current) {
                        DataBackup.pruneAutomatic(in: scopedRoot, before: cutoff,
                                                  liveDataDirectory: liveDataDirectory, trash: trash)
                    }
                    return made
                }
            } else {
                result = .failure(DataBackup.Failure.noDestination)
            }
            // The clone is this backup's own scratch copy, not the reader's data.
            if let source { try? FileManager.default.removeItem(at: source) }
            let finish: () -> Void = {
                guard let self else { return }
                if destination == .iCloudDrive, let root = resolved.root, self.explicitBackupRoot == nil {
                    self.resolvedICloudRoot = root
                }
                let current = self.saveRefreshedBookmark(resolved, for: destination, replacing: bookmarkData)
                self.finishBackup(result, destination: current, at: date, automatic: automatic)
            }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
    }

    private func finishBackup(_ result: Result<URL, Error>, destination: BackupDestination,
                              at date: Date, automatic: Bool) {
        var log = store.backupLog
        switch result {
        case .success(let folder):
            log = BackupLog(lastSuccess: date, folderPath: folder.path)
            if !automatic {
                backupStatus = "Backed up to \(destination.name) › \(DataBackup.folderName) › \(folder.lastPathComponent)."
            }
        case .failure(let error):
            // The schedule retries every half hour; the same failure is logged once.
            if log.failure != error.localizedDescription {
                Diagnostics.log("backup to \(destination.name) failed: \(error)")
            }
            log.failure = error.localizedDescription
            log.failedAt = date
            if !automatic { backupStatus = error.localizedDescription }
        }
        objectWillChange.send()
        // A destination changed while this one ran keeps its own cleared log.
        if destination == store.backupDestination { store.backupLog = log }
        backupRunning = false
        refreshBackupState()
        if backUpAgain {
            backUpAgain = false
            backUp()
        }
    }

    /// The schedule's check, run by the app every half hour, at launch and
    /// on wake: a Mac asleep at the due time backs up soon after it wakes.
    func backUpIfDue(now: Date = Date()) {
        guard backupSchedule.isDue(lastBackup: store.backupLog.lastSuccess, now: now) else { return }
        backUp(at: now, automatic: true)
    }

    /// Rereads whether iCloud Drive is on and whether the last backup has
    /// reached iCloud. Uploads finish in their own time, so it reads again
    /// shortly after a backup.
    func refreshBackupState(rereading: Bool = true) {
        let explicitRoot = explicitBackupRoot
        #if !MAS_BUILD
        iCloudDriveIsOn = DataBackup.iCloudDriveIsOn(root: backupRoot)
        #else
        if let explicitRoot {
            iCloudDriveIsOn = DataBackup.iCloudDriveIsOn(root: explicitRoot)
        }
        #endif
        let destination = backupDestination
        let bookmarkData = store.backupFolderBookmark
        // Read off the main thread: the backup may sit on a share that has
        // stopped answering, and MAS ubiquity resolution must run off-main.
        let folder = store.backupLog.folderPath
        let live = dataDirectoryURL
        #if !MAS_BUILD
        guard folder != nil else {
            backupUploadState = nil
            return
        }
        #else
        if explicitRoot != nil, folder == nil {
            backupUploadState = nil
            return
        }
        #endif
        backupWork { [weak self] in
            let cloudRoot = explicitRoot ?? DataBackup.resolveICloudDriveRoot()
            let cloudIsOn = cloudRoot.map { DataBackup.iCloudDriveIsOn(root: $0) } ?? false
            let resolved: ResolvedBackupRoot = destination == .iCloudDrive
                ? ResolvedBackupRoot(root: cloudRoot, refreshedBookmark: nil, failure: nil)
                : Self.resolveBackupRoot(for: destination, explicitICloudRoot: explicitRoot, bookmarkData: bookmarkData)
            let state: DataBackup.UploadState? = folder.map { path in
                guard resolved.failure == nil, let root = resolved.root else { return .missing }
                // A move can leave the original path occupied by a different
                // folder. For both destinations use only the logged leaf.
                return DataBackup.withScopedAccess(to: root) { scoped in
                    let name = (path as NSString).lastPathComponent
                    guard DataBackup.backupFolderName(name) != nil,
                          let pin = try? DataBackup.validateDestination(scoped, liveDataDirectory: live),
                          let parent = try? pin.child(DataBackup.folderName),
                          let backup = try? parent.child(name) else { return .missing }
                    return DataBackup.uploadState(of: backup.url)
                }
            }
            let publish: () -> Void = {
                guard let self else { return }
                if explicitRoot == nil {
                    self.resolvedICloudRoot = cloudRoot
                    self.iCloudDriveIsOn = cloudIsOn
                }
                guard self.store.backupDestination == destination, self.store.backupFolderBookmark == bookmarkData,
                      self.store.backupLog.folderPath == folder else { return }
                self.saveRefreshedBookmark(resolved, for: destination, replacing: bookmarkData)
                self.backupUploadState = state
                guard rereading, state == .waiting || state == .uploading else { return }
                for delay in [10.0, 60.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.refreshBackupState(rereading: false)
                    }
                }
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
    }

    /// Asks for a folder to back up to. Cancel keeps the current choice.
    func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Back Up Here"
        panel.message = "Backups go into a “\(DataBackup.folderName)” folder inside the folder you choose."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chooseBackupFolder(url)
    }

    /// Preserve the previous choice if the new folder cannot be safely reopened.
    func chooseBackupFolder(_ url: URL, createBookmark: (URL) throws -> Data = DataBackup.createBookmark(for:)) {
        do {
            let pin = try DataBackup.validateDestination(url, liveDataDirectory: dataDirectoryURL)
            if let cloud = explicitBackupRoot ?? resolvedICloudRoot, BackupIntegrity.sameFolder(url, cloud) {
                backupStatus = nil
                store.backupFolderBookmark = nil
                backupDestination = .iCloudDrive
                return
            }
            let bookmark: Data
            do {
                bookmark = try createBookmark(url)
            } catch {
                backupStatus = "Daybook could not save access to this folder. Choose it again or choose another folder."
                return
            }
            try pin.verify()
            backupStatus = nil
            store.backupFolderBookmark = bookmark
            if store.backupDestination == .folder(url) {
                refreshBackupState()
            } else {
                backupDestination = .folder(url)
            }
        } catch {
            backupStatus = error.localizedDescription
        }
    }

    /// Opens the backups folder in Finder, or its parent while it is empty.
    func revealBackups(open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        let destination = backupDestination
        switch destination {
        case .iCloudDrive:
            if let root = explicitBackupRoot ?? resolvedICloudRoot {
                openBackups(in: root, open: open)
            } else {
                backupWork { [weak self] in
                    let resolved = DataBackup.resolveICloudDriveRoot()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.backupDestination == destination, let resolved else { return }
                        self.resolvedICloudRoot = resolved
                        self.openBackups(in: resolved, open: open)
                    }
                }
            }
        case .folder:
            let bookmark = store.backupFolderBookmark
            let resolved = Self.resolveBackupRoot(for: destination, explicitICloudRoot: explicitBackupRoot,
                                                  bookmarkData: bookmark)
            guard let root = resolved.root else {
                backupStatus = (resolved.failure ?? .folderUnreachable).localizedDescription
                return
            }
            saveRefreshedBookmark(resolved, for: destination, replacing: bookmark)
            DataBackup.withScopedAccess(to: root) { openBackups(in: $0, open: open) }
        }
    }

    private func openBackups(in root: URL, open: (URL) -> Bool) {
        do {
            let pin = try DataBackup.validateDestination(root, liveDataDirectory: dataDirectoryURL)
            let folder = try pin.child(DataBackup.folderName) ?? pin
            try folder.verify()
            if !open(folder.url) { backupStatus = "Finder could not open the backup folder." }
        } catch {
            backupStatus = error.localizedDescription
        }
    }

    /// Ensures a pristine install has something Finder can reveal. Returning a
    /// Bool and injecting open/log keeps both failure branches deterministic in
    /// the headless suite while the default path uses the real local services.
    @discardableResult
    static func revealDataFolder(
        at directory: URL,
        fileManager: FileManager = .default,
        open: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        log: (String) -> Void = { Diagnostics.log($0) }
    ) -> Bool {
        do {
            try fileManager.createDirectory(at: directory,
                                            withIntermediateDirectories: true)
        } catch {
            log("could not create data folder at \(directory.path): \(error)")
            return false
        }
        guard open(directory) else {
            log("could not reveal data folder at \(directory.path): Finder refused to open it")
            return false
        }
        return true
    }

}
