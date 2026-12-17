import AppKit
import SwiftUI

/// Settings → Privacy & Data and About & Updates: what is kept and where, its
/// backups, then updates and diagnostics.
extension SettingsGroups {
    var data: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(title: "Privacy", layout: layout) {
                readOnlyRow("Storage",
                            value: hasICloudBackup ? "On this Mac, backed up to iCloud" : "Local only")
                // The full disclosure, once, folded: the row above answers
                // the usual question; this opens cleanly into scannable groups.
                DisclosureGroup {
                    PrivacyDisclosureView(sections: SettingsPrivacyDisclosure.current.sections)
                        .padding(.top, Tokens.Space.s)
                } label: {
                    Text("What is stored, and what leaves this Mac")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                rowDivider
                HStack(spacing: Tokens.Space.s) {
                    Button("Privacy Policy…") {
                        NSWorkspace.shared.open(DaybookLinks.privacyPolicyURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens Daybook's privacy policy in your browser")
                    Button("Support…") {
                        NSWorkspace.shared.open(DaybookLinks.supportURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens Daybook's support page in your browser")
                    Spacer(minLength: 0)
                }
            }
            #if !MAS_BUILD
            SiteSignalSection(groups: self, onDeviceAI: ModelGate.modelAvailable && model.useAppleIntelligence)
            #endif

            backups

            SurfacePanel(title: "Data folder", layout: layout) {
                readOnlyRow("Location", value: dataFolderDisplayLabel)
                    .help(model.dataDirectoryURL.path)
                Button("Reveal Data Folder") { model.revealDataFolder() }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens the local Daybook data folder in Finder")
            }
        }
        .onAppear { model.refreshBackupState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshBackupState()
        }
    }

    /// The schedule, where backups go, how long automatic ones stay, and
    /// what the last one did, including whether it has reached iCloud.
    private var backups: some View {
        SurfacePanel(title: "Backups", layout: layout) {
            preferenceRow("Back up automatically", detail: "Data and preferences, to a dated folder.") {
                RowMenu("Back up automatically", selection: $model.backupSchedule,
                        options: BackupSchedule.allCases) { $0.title }
            }
            rowDivider
            preferenceRow("Back up to", detail: backupDestinationDetail) {
                HStack(spacing: Tokens.Space.s) {
                    if model.backupDestination != .iCloudDrive {
                        Button("Use iCloud Drive") { model.backupDestination = .iCloudDrive }
                            .buttonStyle(.bordered)
                    }
                    Button("Choose Folder…") { model.chooseBackupFolder() }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Picks another disk or folder for backups")
                }
            }
            if model.backupSchedule != .off {
                rowDivider
                preferenceRow("Keep automatic backups", detail: "Back Up Now copies are always kept.") {
                    RowMenu("Keep automatic backups", selection: $model.backupRetention,
                            options: BackupRetention.allCases) { $0.title }
                }
            }
            rowDivider
            readOnlyRow("Last backup", value: lastBackupValue, detail: lastBackupDetail)
            if model.backupSchedule != .off {
                rowDivider
                readOnlyRow("Next backup", value: nextBackupValue)
            }
            HStack(spacing: Tokens.Space.s) {
                Button("Back Up Now") { model.backUp() }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Copies your Daybook data and preferences to \(model.backupDestination.name)")
                Button("Show Backups") { model.revealBackups() }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens the backups folder in Finder")
            }
            if let status = model.backupStatus {
                explanation(status)
            }
        }
        // Whether Back Up Now worked appears under its button; say it too.
        .announcesChanges(to: model.backupStatus)
    }

    private var backupDestinationDetail: String {
        switch model.backupDestination {
        case .iCloudDrive:
            return model.iCloudDriveIsOn
                ? "iCloud Drive › \(DataBackup.folderName)"
                : "iCloud Drive is off on this Mac, so nothing is backed up. Turn it on or choose a folder."
        case .folder(let url):
            return "\(url.lastPathComponent) › \(DataBackup.folderName)"
        }
    }

    private var dataFolderDisplayLabel: String {
        let name = model.dataDirectoryURL.lastPathComponent
        return name.isEmpty ? "Stored on this Mac" : "On this Mac · \(name)"
    }

    private var hasICloudBackup: Bool {
        if model.backupSchedule != .off && model.backupDestination == .iCloudDrive && model.iCloudDriveIsOn {
            return true
        }
        switch model.backupUploadState {
        case .uploaded?, .uploading?, .waiting?: return true
        case .failed?, .missing?, .notInICloud?, nil: return false
        }
    }

    private var lastBackupValue: String {
        model.backupLog.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "None yet"
    }

    private var lastBackupDetail: String? {
        let log = model.backupLog
        var parts: [String] = []
        switch model.backupUploadState {
        case .uploaded?: parts.append("Uploaded to iCloud.")
        case .uploading?: parts.append("Uploading to iCloud.")
        case .waiting?: parts.append("Waiting to upload to iCloud.")
        case .failed(let reason)?: parts.append("Not uploaded to iCloud: \(reason)")
        case .missing?: parts.append("That backup is no longer where it was made. Back Up Now makes a new one.")
        case .notInICloud?, nil: break
        }
        if let failure = log.failure, let failedAt = log.failedAt, failedAt > (log.lastSuccess ?? .distantPast) {
            parts.append("The latest attempt, \(failedAt.formatted(date: .omitted, time: .shortened)), failed: \(failure) Check the backup folder, then choose Back Up Now.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var nextBackupValue: String {
        switch model.nextBackup() {
        case .off: return "Off"
        case .due: return "Within half an hour"
        case .at(let next): return next.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// Layout opens About with Daybook's version, What's New, Privacy Policy,
    /// Support and (in Direct Download builds) Sparkle update preferences.
    var updates: some View {
        #if MAS_BUILD
        MASAboutPanel(groups: self, model: model)
        #else
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(layout: layout, showsHeader: false) {
                HStack(spacing: Tokens.Space.m) {
                    DaybookAppIconView(dimension: 44.zoomed, cornerRadius: 10.zoomed)
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text("Daybook")
                            .font(Tokens.Typography.heading)
                        Text(model.diagnostics.versionSubtitle)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    Spacer(minLength: Tokens.Space.s)
                    Button("What's New…") {
                        NSWorkspace.shared.open(releaseNotesURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens Daybook's release notes in your browser")
                }
                rowDivider
                if model.updater == nil {
                    readOnlyRow("Last checked", value: "Local build")
                    explanation("Only the installed app checks for updates.")
                } else {
                    readOnlyRow("Last checked", value: lastUpdateCheckShort)
                    let checking = model.updater?.canCheckForUpdates != true
                    HStack {
                        Group {
                            Button(checking ? "Checking…" : "Check Now") { model.updater?.checkForUpdates() }
                                .buttonStyle(.bordered)
                                .disabled(checking)
                        }
                        .help(checking ? "Checking for updates or another update window is open." : "Checks for a newer version of Daybook now.")
                        Spacer(minLength: 0)
                    }
                }
                rowDivider
                HStack(spacing: Tokens.Space.s) {
                    Button("Privacy Policy…") {
                        NSWorkspace.shared.open(DaybookLinks.privacyPolicyURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens Daybook's privacy policy in your browser")
                    Button("Support…") {
                        NSWorkspace.shared.open(DaybookLinks.supportURL)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens Daybook's support page in your browser")
                    Spacer(minLength: 0)
                }
            }

            SurfacePanel(title: "Automatic updates",
                         footnote: "Sends only your version number.",
                         layout: layout) {
                Group {
                    toggleRow("Check for updates automatically",
                              isOn: $model.checksForUpdatesAutomatically)
                        .disabled(model.updater == nil)
                }
                .help(model.updater == nil ? "Only the installed app checks for updates." : "")
                rowDivider
                Group {
                    preferenceRow("How often") {
                        Picker("How often", selection: $model.updateFrequency) {
                            ForEach(UpdateFrequency.allCases) { freq in
                                Text(freq.title).tag(freq)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .disabled(model.updater == nil || !model.checksForUpdatesAutomatically)
                        .accessibilityLabel("How often to check for updates")
                    }
                }
                .help(model.updater == nil
                      ? "Only the installed app checks for updates."
                      : (!model.checksForUpdatesAutomatically ? "Turn on Check for updates automatically above first." : ""))
                rowDivider
                Group {
                    preferenceRow("When an update is found", detail: model.updateInstallMode.detail) {
                        RowMenu("When an update is found", selection: $model.updateInstallMode,
                                options: UpdateInstallMode.allCases) { $0.title }
                            .disabled(model.updater == nil)
                    }
                }
                .help(model.updater == nil ? "Only the installed app checks for updates." : "")
            }
        }
        #endif
    }

    #if !MAS_BUILD
    private var releaseNotesURL: URL {
        let base = "https://github.com/prabeshbhetwal/Daybook/releases"
        let version = model.diagnostics.version.trimmingCharacters(in: .whitespacesAndNewlines)
        if !version.isEmpty, let url = URL(string: "\(base)/tag/v\(version)") {
            return url
        }
        return URL(string: "\(base)/latest")!
    }

    private var lastUpdateCheckShort: String {
        guard let date = model.updater?.lastCheck else { return "Not checked yet" }
        let day = Tokens.dayLabel(date)
        let when = ["Today", "Yesterday"].contains(day) ? day.lowercased() : "on \(day)"
        return "\(when.capitalized) at \(Tokens.timeOfDayOnly(date))"
    }
    #endif

    var advanced: some View {
        DiagnosticsDisclosurePanel(groups: self, model: model)
    }
}

/// Local diagnostics folded behind a calm disclosure unless an archive recovery
/// warning needs attention (or Settings Smart Search jumped straight here).
private struct DiagnosticsDisclosurePanel: View {
    let groups: SettingsGroups
    @ObservedObject var model: SettingsModel
    @Environment(\.highlightedSettingsPanel) private var highlightedPanel
    @State private var isExpanded: Bool
    @State private var copiedDiagnostics = false

    init(groups: SettingsGroups, model: SettingsModel) {
        self.groups = groups
        self.model = model
        self._isExpanded = State(initialValue: model.diagnostics.hasRecoveryWarning)
    }

    private var summaryText: String {
        model.diagnostics.hasRecoveryWarning ? "Needs attention" : "All healthy"
    }

    var body: some View {
        SurfacePanel(title: "Diagnostics", layout: groups.layout) {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: groups.layout.sectionSpacing) {
                    groups.readOnlyRow("Recovery", value: model.diagnostics.recoverySummary,
                                       detail: "Unreadable files are set aside, never overwritten.",
                                       valueLayout: .statusBlock)
                    groups.rowDivider
                    groups.readOnlyRow("App use measured precisely since",
                                       value: model.diagnostics.usageAccuracyEpoch.map(
                                           SettingsDiagnostics.accuracyEpochLabel)
                                           ?? "Not established",
                                       detail: "Earlier records may include time away.")
                    if let backup = model.diagnostics.legacyBackupURL {
                        groups.rowDivider
                        groups.readOnlyRow("Backup of older app use", value: backup.lastPathComponent)
                            .help(backup.path)
                    }
                    groups.rowDivider
                    HStack {
                        Button(copiedDiagnostics ? "Copied Diagnostics" : "Copy Diagnostics") {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(
                                model.diagnostics.copyReport(
                                    dataFolderName: model.dataDirectoryURL.lastPathComponent),
                                forType: .string)
                            copiedDiagnostics = true
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Copies Daybook version and local recovery details to the clipboard")
                        .task(id: copiedDiagnostics) {
                            guard copiedDiagnostics else { return }
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            if !Task.isCancelled { copiedDiagnostics = false }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, Tokens.Space.s)
            } label: {
                HStack(spacing: Tokens.Space.s) {
                    Text("Troubleshooting & local diagnostics")
                        .font(Tokens.Typography.settingsRow)
                    Spacer(minLength: Tokens.Space.s)
                    Text(summaryText)
                        .font(Tokens.Typography.pill)
                        .foregroundStyle(model.diagnostics.hasRecoveryWarning
                                         ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                }
            }
        }
        .onChange(of: highlightedPanel, initial: true) { _, panel in
            if panel == "Diagnostics" { isExpanded = true }
        }
    }
}

/// Scannable multi-section privacy breakdown rendered inside Settings › Privacy & Data.
struct PrivacyDisclosureView: View {
    let sections: [SettingsPrivacyDisclosure.Section]

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                        Text(section.title)
                            .font(Tokens.Typography.settingsRow)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle = section.subtitle {
                            Text(subtitle)
                                .font(Tokens.Typography.pill)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .padding(.horizontal, 6.zoomed)
                                .padding(.vertical, 2.zoomed)
                                .background(StoryStyle.canvas, in: Capsule())
                        }
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.s) {
                        ForEach(section.items) { item in
                            HStack(alignment: .top, spacing: Tokens.Space.s) {
                                Text("•")
                                    .font(Tokens.Typography.body)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2.zoomed) {
                                    if let lead = item.lead {
                                        Text(lead)
                                            .font(Tokens.Typography.label)
                                            .foregroundStyle(.primary)
                                    }
                                    Text(item.text)
                                        .font(Tokens.Typography.body)
                                        .foregroundStyle(StoryStyle.supportingInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }
}

#if MAS_BUILD
/// About panel for Mac App Store builds: displays version, in-app release
/// notes (never linking to external `.dmg` downloads), Privacy Policy and
/// Support links.
private struct MASAboutPanel: View {
    let groups: SettingsGroups
    @ObservedObject var model: SettingsModel
    @State private var showingReleaseNotes = false

    var body: some View {
        SurfacePanel(layout: groups.layout, showsHeader: false) {
            HStack(spacing: Tokens.Space.m) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44.zoomed, height: 44.zoomed)
                    .clipShape(RoundedRectangle(cornerRadius: 10.zoomed, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text("Daybook")
                        .font(Tokens.Typography.heading)
                    Text(model.diagnostics.versionSubtitle)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: Tokens.Space.s)
                Button("What's New…") { showingReleaseNotes = true }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Shows Daybook's release notes inside the app")
            }
            groups.rowDivider
            groups.explanation("Updates are delivered through the Mac App Store.")
            groups.rowDivider
            HStack(spacing: Tokens.Space.s) {
                Button("Privacy Policy…") {
                    NSWorkspace.shared.open(DaybookLinks.privacyPolicyURL)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens Daybook's privacy policy in your browser")
                Button("Support…") {
                    NSWorkspace.shared.open(DaybookLinks.supportURL)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens Daybook's support page in your browser")
                Spacer(minLength: 0)
            }
        }
        .sheet(isPresented: $showingReleaseNotes) {
            MASReleaseNotesSheet(versionSubtitle: model.diagnostics.versionSubtitle) {
                showingReleaseNotes = false
            }
        }
    }
}

/// Self-contained in-app release notes sheet for Mac App Store builds.
private struct MASReleaseNotesSheet: View {
    let versionSubtitle: String
    let onDismiss: () -> Void

    private let highlights: [(title: String, detail: String)] = [
        ("Visual Appearance settings",
         "Choose System, Light or Dark using interactive preview cards alongside Comfortable and Compact density and live interface zoom."),
        ("Pomodoro countdown timer",
         "Layer a countdown over any focus session or run it stand-alone from the menu bar, Today toolbar or keyboard shortcuts."),
        ("Custom App and Session Categories",
         "Create your own categories with custom icons, colours, Focus Score rules and daily goals or app time limits."),
        ("Private on-device AI and local backups",
         "Ask Daybook, daily notes and category suggestions run on-device, with optional iCloud Drive or user-selected folder backups.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("What's New in Daybook")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                Text(versionSubtitle)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            Divider()
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                ForEach(highlights, id: \.title) { item in
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text(item.title)
                            .font(Tokens.Typography.settingsRow)
                        Text(item.detail)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button("Done", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Tokens.Space.xl)
        .frame(width: 440.zoomed, alignment: .leading)
        .zoomRoot()
    }
}
#endif
