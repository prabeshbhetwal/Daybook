#if !MAS_BUILD
import AppKit
#endif
import SwiftUI

private struct SiteSignalModelKey: EnvironmentKey {
    static let defaultValue = SiteSignalModel.unavailable
}

extension EnvironmentValues {
    /// The Settings window's Site signal model. Anywhere else (checks, stills)
    /// it is one that can do nothing, so the panel shows what every Mac shows
    /// until a probe report opens the gate.
    var siteSignal: SiteSignalModel {
        get { self[SiteSignalModelKey.self] }
        set { self[SiteSignalModelKey.self] = newValue }
    }
}

/// Settings › Privacy & Data › Site signal: the opt-in switch and its state, the apps
/// it reads, Remember sites with its list, and what Daybook can see on this Mac.
struct SiteSignalSection: View {
    let groups: SettingsGroups
    let onDeviceAI: Bool
    @Environment(\.siteSignal) private var model

    var body: some View { SiteSignalPanel(groups: groups, model: model, onDeviceAI: onDeviceAI) }
}

/// Pure visibility predicates for `SiteSignalPanel` so stored consent and
/// remembered sites always remain withdrawable and deletable even on macOS
/// versions where the live browser-tab signal is unavailable.
enum SiteSignalPanelVisibility {
    static func showsMainSwitch(for model: SiteSignalModel) -> Bool {
        #if MAS_BUILD
        return false
        #else
        return model.state != .unavailable || model.canChangeSwitch
        #endif
    }

    static func showsRememberToggle(for model: SiteSignalModel) -> Bool {
        #if MAS_BUILD
        return model.remembers
        #else
        return model.state != .unavailable || model.remembers
        #endif
    }

    static func showsRememberedSitesList(for model: SiteSignalModel) -> Bool {
        model.remembers || model.storedSiteCount > 0
    }

    static func showsForgetSitesAction(for model: SiteSignalModel) -> Bool {
        model.storedSiteCount > 0
    }

    static func showsForgetControls(for model: SiteSignalModel) -> Bool {
        model.remembers || model.storedSiteCount > 0
    }

    static func showsPanel(for model: SiteSignalModel) -> Bool {
        showsMainSwitch(for: model) || showsForgetControls(for: model)
    }

    static func unknownStoredSitesCaption(for model: SiteSignalModel) -> String? {
        let count = model.unknownStoredSiteCount
        guard count > 0 else { return nil }
        return count == 1
            ? "1 site saved in a newer version of Daybook."
            : "\(count) sites saved in a newer version of Daybook."
    }
}

/// Pure confirmation state for the "Forget Sites…" bulk-delete action, kept
/// independent from the Remember toggle confirmation (`model.pendingForgetCount`)
/// so deleting stored sites preserves the Remember toggle and can be tested
/// deterministically.
struct SiteSignalBulkForgetConfirmation: Equatable {
    private(set) var pendingCount: Int?

    var isPresented: Bool { pendingCount != nil }

    var dialogTitle: String {
        SiteSignalModel.forgetTitle(pendingCount ?? 0)
    }

    mutating func request(for model: SiteSignalModel) {
        let count = model.storedSiteCount
        pendingCount = count > 0 ? count : nil
    }

    mutating func cancel() {
        pendingCount = nil
    }

    /// Clears the entire stored sites dictionary (including unknown/newer kinds)
    /// while preserving `model.remembers`.
    @discardableResult
    mutating func confirm(on model: SiteSignalModel) -> Bool {
        guard pendingCount != nil else { return false }
        pendingCount = nil
        model.forgetAllStoredSites()
        return true
    }
}

private struct SiteSignalPanel: View {
    let groups: SettingsGroups
    @ObservedObject var model: SiteSignalModel
    let onDeviceAI: Bool
    @State private var bulkForget = SiteSignalBulkForgetConfirmation()

    var body: some View {
        // Hide completely on unsupported macOS versions and MAS builds unless stored
        // consent or remembered-site data exists to withdraw or delete.
        if SiteSignalPanelVisibility.showsPanel(for: model) {
            #if MAS_BUILD
            panelContent
            #else
            panelContent
                .sheet(isPresented: Binding(get: { model.isPresentingSheet(on: .siteSignalPanel) },
                                            set: { if !$0 { model.cancelAppChoice() } })) {
                    SiteSignalConsentSheet(model: model)
                }
                // Permission is granted in System Settings, so it is read again on return; no timer.
                .onAppear(perform: model.refreshTrust)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshTrust()
                }
                .announcesChanges(to: model.refused ? SiteSignalModel.refusal : nil)
            #endif
        }
    }

    private var panelContent: some View {
        let showMainSwitch = SiteSignalPanelVisibility.showsMainSwitch(for: model)
        #if MAS_BUILD
        let showRememberSection = SiteSignalPanelVisibility.showsForgetControls(for: model)
        #else
        let showRememberSection = model.state != .unavailable || SiteSignalPanelVisibility.showsForgetControls(for: model)
        #endif
        return SurfacePanel(title: "Site signal", layout: groups.layout) {
            #if !MAS_BUILD
            if showMainSwitch {
                groups.toggleRow("Read the kind of site in the front browser tab", detail: model.stateText,
                                 isOn: $model.isOn)
                    .disabled(!model.canChangeSwitch)
                if model.state == .awaitingPermission {
                    groups.explanation("Nothing is read until Daybook is allowed in Privacy & Security › Accessibility.")
                    AccessibilityFixBox(onOpenSettings: model.openAccessibilitySettings, compact: false)
                }
                if model.canChangeApps {
                    groups.rowDivider
                    let enabledNames = model.enabledAppNames
                    let detail = enabledNames.isEmpty ? nil : enabledNames.joined(separator: ", ")
                    groups.preferenceRow("Apps Daybook reads", detail: detail) {
                        Button("Change Apps…") { model.changeApps(from: .siteSignalPanel) }
                            .buttonStyle(.zoomedBordered)
                            .accessibilityHint("Chooses the apps whose front tab Daybook reads")
                    }
                }
            }
            #endif
            if showRememberSection {
                if showMainSwitch {
                    groups.rowDivider
                }
                if SiteSignalPanelVisibility.showsRememberToggle(for: model) {
                    groups.toggleRow("Remember sites", detail: SiteSignalConstants.rememberDisclosure, isOn: $model.remembers)
                        .disabled(!model.canChangeRemembers)
                        .confirmationDialog(SiteSignalModel.forgetTitle(model.pendingForgetCount ?? 0),
                                            isPresented: Binding(get: { model.pendingForgetCount != nil },
                                                                 set: { if !$0 { model.cancelForgetSites() } }),
                                            titleVisibility: .visible) {
                            Button("Delete", role: .destructive, action: model.confirmForgetSites)
                            Button("Cancel", role: .cancel, action: model.cancelForgetSites)
                        } message: {
                            Text("Turning off Remember sites deletes the list. This cannot be undone.")
                        }
                }
                if SiteSignalPanelVisibility.showsRememberedSitesList(for: model) {
                    rememberedSites
                }
                #if !MAS_BUILD
                if model.state != .unavailable {
                    groups.rowDivider
                    whatDaybookSees
                }
                #endif
            }
        }
    }

    @ViewBuilder private var rememberedSites: some View {
        ForEach(model.rememberedSites) { site in
            HStack(spacing: Tokens.Space.m) {
                Text(site.name)
                    .font(Tokens.Typography.settingsRow)
                    .textSelection(.enabled)
                Spacer(minLength: Tokens.Space.m)
                Text(site.kind.displayName)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                Button("Remove") { model.forget(site.name) }
                    .buttonStyle(.zoomedBordered)
                    .accessibilityLabel("Remove \(site.name)")
            }
        }
        if let unknownCaption = SiteSignalPanelVisibility.unknownStoredSitesCaption(for: model) {
            Text(unknownCaption)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        #if !MAS_BUILD
        if model.state != .unavailable && model.remembers {
            HStack(spacing: Tokens.Space.s) {
                TextField("Site, such as example.com", text: $model.newSite)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(model.addSite)
                    .onExitCommand {
                        if !model.newSite.isEmpty { model.newSite = "" }
                    }
                    .accessibilityLabel("Site to remember")
                RowMenu("Kind of site", selection: $model.newSiteKind, options: SiteKind.allCases) { $0.displayName }
                    .fixedSize()
                Group {
                    Button("Add", action: model.addSite)
                        .buttonStyle(.zoomedBordered)
                        .disabled(!model.canAdd)
                        .accessibilityHint("Remembers the site with the kind chosen beside it")
                }
                .help(model.canAdd
                      ? "Remembers the site with the kind chosen beside it"
                      : "Enter a site domain such as example.com")
            }
            if model.refused {
                Label(SiteSignalModel.refusal, systemImage: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Site refused: \(SiteSignalModel.refusal)")
            }
        }
        #endif
        if SiteSignalPanelVisibility.showsForgetSitesAction(for: model) {
            HStack {
                Button("Forget Sites…") {
                    bulkForget.request(for: model)
                }
                .buttonStyle(.zoomedBordered)
                .accessibilityHint("Asks before deleting all remembered sites stored on this Mac")
                .confirmationDialog(bulkForget.dialogTitle,
                                    isPresented: Binding(get: { bulkForget.isPresented },
                                                         set: { if !$0 { bulkForget.cancel() } }),
                                    titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        _ = bulkForget.confirm(on: model)
                    }
                    Button("Cancel", role: .cancel) {
                        bulkForget.cancel()
                    }
                } message: {
                    Text("Deletes all remembered sites stored on this Mac. This cannot be undone.")
                }
                Spacer(minLength: 0)
            }
        }
    }

    #if !MAS_BUILD
    private var whatDaybookSees: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("What Daybook can see now")
                .font(Tokens.Typography.settingsHeading)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                ForEach(model.tiers(onDeviceAI: onDeviceAI), id: \.title) { tier in
                    HStack(alignment: .center, spacing: Tokens.Space.m) {
                        Text(tier.title)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Tokens.Space.m)
                        HStack(spacing: 4.zoomed) {
                            if tier.on {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(Tokens.Typography.caption)
                            }
                            Text(tier.on ? "On" : "Off")
                                .font(Tokens.Typography.pill)
                        }
                        .foregroundStyle(tier.on ? StoryStyle.successInk : StoryStyle.supportingInk)
                        .fixedSize()
                    }
                    .padding(.vertical, 2.zoomed)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(tier.title), \(tier.on ? "On" : "Off")")
                }
            }
        }
    }
    #endif
}
