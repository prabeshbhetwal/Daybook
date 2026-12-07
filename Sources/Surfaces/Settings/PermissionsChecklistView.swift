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

    var body: some View {
        PermissionsChecklistBody(permissions: permissions, siteSignal: siteSignal, compact: compact)
    }
}

private struct PermissionsChecklistBody: View {
    @ObservedObject var permissions: PermissionsModel
    @ObservedObject var siteSignal: SiteSignalModel
    let compact: Bool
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
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            siteSignal.refreshTrust()
            permissions.refresh()
        }
        .onChange(of: siteSignal.trusted) { _, _ in
            permissions.refresh()
        }
        .onChange(of: siteSignal.isOn) { _, _ in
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
                            .font(Tokens.Typography.rowTitle)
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
                } else if status != .granted || permissions.mxMaster4Connected {
                    Button("Not working? How to fix") { showInputFixSteps = true }
                        .buttonStyle(StoryLinkStyle())
                }
            } else if permission == .accessibility {
                if (!compact && permissions.showsAccessibilityFixGuide) || showAccessibilityFixSteps {
                    AccessibilityFixBox(
                        onOpenSettings: { permissions.openSettings(for: .accessibility) },
                        compact: compact)
                } else if permissions.showsAccessibilityFixGuide {
                    Button("Not working? How to fix") { showAccessibilityFixSteps = true }
                        .buttonStyle(StoryLinkStyle())
                }
            }
        }
        .padding(.vertical, compact ? 2.zoomed : Tokens.Space.xs)
    }

    private func detailLine(for permission: DaybookPermission, status: PermissionStatus) -> String {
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
                    .font(Tokens.Typography.micro)
            } else if status.needsSystemSettings {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.micro)
            }
            Text(status.label)
                .font(Tokens.Typography.micro)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, Tokens.Space.xs)
        .padding(.vertical, 2.zoomed)
        .background(StoryStyle.well, in: Capsule())
    }

    @ViewBuilder
    private func trailingControls(for permission: DaybookPermission, status: PermissionStatus) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            if permission == .inputMonitoring {
                if status == .granted {
                    Button(permissions.isVerifyingMouse ? "Testing…" : "Test Mouse") {
                        permissions.verifyMouse(enableHapticsFirst: true)
                    }
                    .controlSize(Tokens.Zoom.controlSize(.small))
                    .disabled(permissions.isVerifyingMouse)
                } else if status == .notRequested {
                    Button("Allow") { permissions.request(.inputMonitoring) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                } else {
                    Button("Open Settings") { permissions.openSettings(for: .inputMonitoring) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                }
            } else if permission == .accessibility {
                switch status {
                case .granted:
                    if !compact && siteSignal.canChangeApps {
                        Button("Change Apps…") { siteSignal.changeApps(from: consentHost) }
                            .controlSize(Tokens.Zoom.controlSize(.small))
                    }
                case .needsApproval, .denied:
                    Button("Turn Off") { siteSignal.isOn = false }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                    Button("Open Settings") { permissions.openSettings(for: .accessibility) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                case .notEnabled, .notRequested:
                    Button("Set Up…") { siteSignal.beginTurnOn(from: consentHost) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                        .disabled(!siteSignal.canChangeSwitch)
                case .restricted:
                    EmptyView()
                }
            } else {
                switch status {
                case .granted:
                    EmptyView()
                case .notRequested:
                    Button("Allow") { permissions.request(permission) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                case .notEnabled:
                    Button("Turn On") { permissions.request(permission) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                case .denied, .needsApproval:
                    Button("Open Settings") { permissions.openSettings(for: permission) }
                        .controlSize(Tokens.Zoom.controlSize(.small))
                case .restricted:
                    EmptyView()
                }
            }
        }
        .fixedSize()
    }
}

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
                    .controlSize(Tokens.Zoom.controlSize(.small))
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
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.attentionInk)
            Text("After a Daybook update, macOS can keep Daybook's switch looking on while still blocking the new build.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3.zoomed) {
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
                    .controlSize(Tokens.Zoom.controlSize(.small))
                extraAction()
            }
            .padding(.top, 2.zoomed)
        }
        .padding(compact ? Tokens.Space.s : Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
    }
}
