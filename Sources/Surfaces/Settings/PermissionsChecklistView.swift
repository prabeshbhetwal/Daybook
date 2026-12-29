import AppKit
import SwiftUI

/// Reusable live checklist for every optional macOS permission Daybook uses.
/// Shown inside onboarding (`compact: true`) and in Settings › General
/// (`compact: false`) so new and updating users get the exact same checks,
/// live status and stale-grant recovery steps.
struct PermissionsChecklistView: View {
    @ObservedObject var permissions: PermissionsModel
    var compact = false
    @Environment(\.siteSignal) private var siteSignal
    @Environment(\.calendarAccess) private var calendarAccess

    var body: some View {
        PermissionsChecklistBody(permissions: permissions, siteSignal: siteSignal,
                                 calendarAccess: calendarAccess, compact: compact)
    }
}

private struct PermissionsChecklistBody: View {
    @ObservedObject var permissions: PermissionsModel
    @ObservedObject var siteSignal: SiteSignalModel
    @ObservedObject var calendarAccess: CalendarAccess
    let compact: Bool
    @Environment(\.openSettingsSection) private var openSettingsSection
    @State private var showInputFixSteps = false
    @State private var showAccessibilityFixSteps = false

    private var consentHost: SiteSignalModel.ConsentHost {
        .permissionsChecklist(compact: compact)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            Text(permissions.summaryText)
                .font(Tokens.Typography.body)
                .foregroundStyle(permissions.needsAttention
                                 ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: compact ? Tokens.Space.xs : Tokens.Space.s) {
                ForEach(Array(permissions.visiblePermissions.enumerated()), id: \.element.id) { index, permission in
                    if index > 0 { Divider() }
                    permissionRow(permission)
                }
            }
        }
        .sheet(isPresented: Binding(get: { siteSignal.isPresentingSheet(on: consentHost) },
                                    set: { if !$0 { siteSignal.cancelAppChoice() } })) {
            SiteSignalConsentSheet(model: siteSignal)
        }
        .onAppear {
            siteSignal.refreshTrust()
            calendarAccess.refreshAuthorization()
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            siteSignal.refreshTrust()
            calendarAccess.refreshAuthorization()
            permissions.refresh()
        }
        .onChange(of: siteSignal.trusted) { _, _ in
            permissions.refresh()
        }
        .onChange(of: siteSignal.isOn) { _, _ in
            permissions.refresh()
        }
        .onChange(of: calendarAccess.authorization) { _, _ in
            permissions.refresh()
        }
    }

    @ViewBuilder
    private func permissionRow(_ permission: DaybookPermission) -> some View {
        let status = permissions.status(for: permission)
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .center, spacing: Tokens.Space.s) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    HStack(spacing: Tokens.Space.xs) {
                        Text(permission.title)
                            .font(Tokens.Typography.settingsRow)
                        statusPill(status)
                    }
                    Text(detailLine(for: permission, status: status))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Tokens.Space.s)
                trailingControls(for: permission, status: status)
            }

            #if !MAS_BUILD
            if permission == .inputMonitoring {
                if let result = permissions.mouseVerifyResult {
                    Text(result.tryMessage)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(result == .ready ? StoryStyle.successInk
                                         : result == .notPermitted ? StoryStyle.attentionInk
                                         : StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if permissions.showsInputMonitoringFixGuide || showInputFixSteps {
                    InputMonitoringFixBox(
                        onOpenSettings: { permissions.openSettings(for: .inputMonitoring) },
                        onTestMouse: { permissions.verifyMouse(enableHapticsFirst: true) },
                        isTesting: permissions.isVerifyingMouse,
                        compact: compact)
                    if !permissions.showsInputMonitoringFixGuide && showInputFixSteps {
                        Button("Hide fix steps") { showInputFixSteps = false }
                            .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    }
                } else if status != .granted || permissions.mxMaster4Connected {
                    Button("Not working? How to fix") { showInputFixSteps = true }
                        .buttonStyle(StoryLinkStyle())
                }
            } else if permission == .accessibility {
                if (!compact && permissions.showsAccessibilityFixGuide) || showAccessibilityFixSteps {
                    AccessibilityFixBox(
                        onOpenSettings: { permissions.openSettings(for: .accessibility) },
                        compact: compact)
                    if compact && showAccessibilityFixSteps {
                        Button("Hide fix steps") { showAccessibilityFixSteps = false }
                            .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    }
                } else if permissions.showsAccessibilityFixGuide {
                    Button("Not working? How to fix") { showAccessibilityFixSteps = true }
                        .buttonStyle(StoryLinkStyle())
                }
            }
            #endif
        }
        .padding(.vertical, compact ? 2.zoomed : Tokens.Space.xs)
    }

    private func detailLine(for permission: DaybookPermission, status: PermissionStatus) -> String {
        #if !MAS_BUILD
        if permission == .inputMonitoring {
            let mouseNote = permissions.mxMaster4Connected
                ? "MX Master 4 detected over Bluetooth."
                : "Needed only for Logitech MX Master 4 mouse haptics."
            return compact ? mouseNote : "\(permission.feature). \(mouseNote)"
        }
        if permission == .accessibility {
            return compact
                ? "Reads only the kind of site in confirmed browsers (optional)."
                : permission.purpose
        }
        #endif
        return compact ? permission.feature : permission.purpose
    }

    private func statusPill(_ status: PermissionStatus) -> some View {
        let ink: Color
        switch status {
        case .granted: ink = StoryStyle.successInk
        case .denied, .needsApproval: ink = StoryStyle.attentionInk
        case .notRequested, .restricted, .notEnabled: ink = StoryStyle.supportingInk
        }
        return HStack(spacing: 3.zoomed) {
            if status == .granted {
                Image(systemName: "checkmark.circle.fill")
                    .font(Tokens.Typography.caption)
            } else if status.needsSystemSettings {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.caption)
            }
            Text(status.label)
                .font(Tokens.Typography.pill)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 7.zoomed)
        .padding(.vertical, 2.zoomed)
        .background(ink.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func trailingControls(for permission: DaybookPermission, status: PermissionStatus) -> some View {
        HStack(spacing: Tokens.Space.s) {
            #if !MAS_BUILD
            if permission == .inputMonitoring {
                if status == .granted {
                    Button(permissions.isVerifyingMouse ? "Testing…" : "Test Mouse") {
                        permissions.verifyMouse(enableHapticsFirst: true)
                    }
                    .buttonStyle(.zoomedBordered)
                    .disabled(permissions.isVerifyingMouse)
                } else if status == .notRequested {
                    Button("Allow") { permissions.request(.inputMonitoring) }
                        .buttonStyle(.zoomedBordered)
                } else {
                    Button("Open Settings") { permissions.openSettings(for: .inputMonitoring) }
                        .buttonStyle(.zoomedBordered)
                }
            } else if permission == .accessibility {
                switch status {
                case .granted:
                    if !compact && siteSignal.canChangeApps {
                        Button("Change Apps…") { siteSignal.changeApps(from: consentHost) }
                            .buttonStyle(.zoomedBordered)
                    }
                case .needsApproval, .denied:
                    Button("Turn Off") { siteSignal.isOn = false }
                        .buttonStyle(.zoomedBordered)
                    Button("Open Settings") { permissions.openSettings(for: .accessibility) }
                        .buttonStyle(.zoomedBordered)
                case .notEnabled, .notRequested:
                    Group {
                        Button("Set Up…") { siteSignal.beginTurnOn(from: consentHost) }
                            .buttonStyle(.zoomedBordered)
                            .disabled(!siteSignal.canChangeSwitch)
                    }
                    .help(siteSignal.canChangeSwitch
                          ? "Choose which browsers Daybook reads and allow Accessibility access"
                          : "Site signal is not yet available on this version of macOS")
                case .restricted:
                    EmptyView()
                }
            } else if permission == .calendar {
                calendarTrailingControls(status: status)
            } else {
                standardTrailingControls(for: permission, status: status)
            }
            #else
            if permission == .calendar {
                calendarTrailingControls(status: status)
            } else {
                standardTrailingControls(for: permission, status: status)
            }
            #endif
        }
        .fixedSize()
    }

    @ViewBuilder
    private func calendarTrailingControls(status: PermissionStatus) -> some View {
        // Never prompt macOS directly from onboarding or the permissions list:
        // opt-in goes through Settings › Sessions & Goals › Calendar.
        switch status {
        case .granted, .restricted:
            EmptyView()
        case .denied, .needsApproval:
            Button("Open Settings") { permissions.openSettings(for: .calendar) }
                .buttonStyle(.zoomedBordered)
        case .notEnabled, .notRequested:
            if !compact, let openSettingsSection {
                Button("Calendar Settings") { openSettingsSection(.focus) }
                    .buttonStyle(.zoomedBordered)
            }
        }
    }

    @ViewBuilder
    private func standardTrailingControls(for permission: DaybookPermission, status: PermissionStatus) -> some View {
        switch status {
        case .granted:
            EmptyView()
        case .notRequested:
            Button("Allow") { permissions.request(permission) }
                .buttonStyle(.zoomedBordered)
        case .notEnabled:
            Button("Turn On") { permissions.request(permission) }
                .buttonStyle(.zoomedBordered)
        case .denied, .needsApproval:
            Button("Open Settings") { permissions.openSettings(for: permission) }
                .buttonStyle(.zoomedBordered)
        case .restricted:
            EmptyView()
        }
    }
}

#if !MAS_BUILD
/// Step-by-step repair instructions for Input Monitoring, including removing
/// a stale entry left behind after an app update and reopening Daybook.
struct InputMonitoringFixBox: View {
    let onOpenSettings: () -> Void
    let onTestMouse: (() -> Void)?
    var isTesting = false
    var compact = false

    var body: some View {
        PermissionFixBox(
            title: "How to fix Input Monitoring",
            steps: DaybookPermission.inputMonitoring.fixSteps,
            openSettingsTitle: "Open Input Monitoring",
            onOpenSettings: onOpenSettings,
            compact: compact
        ) {
            if let onTestMouse {
                Button(isTesting ? "Testing…" : "Test Mouse", action: onTestMouse)
                    .buttonStyle(.zoomedBordered)
                    .disabled(isTesting)
            }
        }
    }
}

/// Step-by-step repair instructions for Accessibility when macOS keeps a stale
/// grant after an app update.
struct AccessibilityFixBox: View {
    let onOpenSettings: () -> Void
    var compact = false

    var body: some View {
        PermissionFixBox(
            title: "How to fix Accessibility",
            steps: DaybookPermission.accessibility.fixSteps,
            openSettingsTitle: "Open Accessibility Settings",
            onOpenSettings: onOpenSettings,
            compact: compact
        ) {
            EmptyView()
        }
    }
}

private struct PermissionFixBox<ExtraAction: View>: View {
    let title: String
    let steps: [String]
    let openSettingsTitle: String
    let onOpenSettings: () -> Void
    let compact: Bool
    @ViewBuilder let extraAction: () -> ExtraAction

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(title)
                .font(Tokens.Typography.settingsHeading)
                .foregroundStyle(StoryStyle.attentionInk)
            Text("If macOS still blocks access after switching builds or reinstalling, removing the old entry and adding Daybook again refreshes the grant.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4.zoomed) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: Tokens.Space.xs) {
                        Text("\(index + 1).")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .frame(width: 14.zoomed, alignment: .trailing)
                        Text(step)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: Tokens.Space.s) {
                Button(openSettingsTitle, action: onOpenSettings)
                    .buttonStyle(.zoomedBordered)
                extraAction()
            }
            .padding(.top, Tokens.Space.xs)
        }
        .padding(compact ? Tokens.Space.s : Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.attention.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(Tokens.Colour.attention.opacity(0.24), lineWidth: 1)
        )
    }
}
#endif
