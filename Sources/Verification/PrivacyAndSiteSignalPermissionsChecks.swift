import AppKit
import Foundation
import SwiftUI

/// Regression checks for the structured Privacy disclosure, Site signal status
/// polish, optional Accessibility permissions in onboarding/Settings and gated
/// Settings search.
enum PrivacyAndSiteSignalPermissionsChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Privacy disclosure exposes four structured sections that stay in lockstep with storageDetail",
         structuredPrivacyDisclosure),
        ("Accessibility permission hides when gated off, stays calm when off, and guides repair when awaiting approval",
         accessibilityPermissionLifecycle),
        ("Accessibility Settings search follows Site signal availability and updated Privacy/Permissions views render cleanly",
         gatedSearchAndSurfacesRender),
    ]

    private static func structuredPrivacyDisclosure() -> [String] {
        var problems: [String] = []
        let disclosure = SettingsPrivacyDisclosure.current
        let sections = disclosure.sections
        expect(sections.map(\.id) == ["stored-locally", "learning-and-files", "leaves-this-mac", "site-signal", "ai-coding-tools"],
               "expected five ordered privacy disclosure sections, got \(sections.map(\.id))", &problems)
        for section in sections {
            expect(!section.title.isEmpty && !section.items.isEmpty,
                   "privacy section \(section.id) must have a title and at least one item", &problems)
            for item in section.items {
                expect(item.lead?.isEmpty == false && !item.text.isEmpty,
                       "privacy item \(item.id) must have a lead and text", &problems)
            }
        }
        expect(sections.first(where: { $0.id == "leaves-this-mac" })?.subtitle == "Three things only",
               "What can leave this Mac must state Three things only", &problems)
        expect(sections.first(where: { $0.id == "site-signal" })?.subtitle == "Optional, off by default",
               "Site signal section must state Optional, off by default", &problems)
        let joined = sections.flatMap(\.items).map(\.text).joined(separator: " ")
        expect(disclosure.storageDetail == joined,
               "storageDetail must derive directly from sections without drift", &problems)
        return problems
    }

    private static func accessibilityPermissionLifecycle() -> [String] {
        var problems: [String] = []
        let suite = "fc-selftest-accessibility-perm-\(UUID().uuidString)"
        defer { MemoryDefaults.remove(named: suite) }
        guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no memory suite"] }
        var trusted = false
        var prompts = 0
        var openedURLs: [String] = []

        // 1. Gated off (unprobed macOS major): Accessibility is hidden and never blocks all-granted summary.
        let hiddenModel = PermissionsModel(
            checkInputMonitoring: { .granted },
            requestInputMonitoring: { true },
            checkMicrophone: { .granted },
            requestMicrophone: { $0() },
            checkSpeech: { .granted },
            requestSpeech: { $0() },
            checkLoginItem: { .granted },
            registerLoginItem: {},
            checkSiteSignalState: { .unavailable },
            isMouseConnected: { false },
            isHapticsEnabled: { false },
            enableHaptics: {},
            verifyMousePulse: { $0(.noMouse) },
            openURL: { openedURLs.append($0.absoluteString) },
            openLoginItemsPane: {})
        expect(!hiddenModel.visiblePermissions.contains(.accessibility),
               "Accessibility must stay hidden when Site signal is unavailable", &problems)
        expect(!hiddenModel.accessibilityNeedsAttention && !hiddenModel.showsAccessibilityFixGuide,
               "unavailable Site signal must not request attention", &problems)
        expect(hiddenModel.summaryText == "Every optional permission is allowed.",
               "hidden Accessibility must not prevent all-allowed summary, got \"\(hiddenModel.summaryText)\"",
               &problems)

        // 2. Gate open: wire real SiteSignalModel (with fakes) into PermissionsModel.
        let settings = SiteSignalSettings(defaults: defaults)
        let siteSignal = SiteSignalModel(
            settings: settings,
            gateOn: true,
            isTrusted: { trusted },
            promptForTrust: { prompts += 1 },
            open: { openedURLs.append($0.absoluteString) },
            webLinkApps: { [("com.apple.Safari", "Safari")] })
        let livePermissions = PermissionsModel(
            checkInputMonitoring: { .notRequested },
            requestInputMonitoring: { false },
            checkMicrophone: { .notRequested },
            requestMicrophone: { $0() },
            checkSpeech: { .notRequested },
            requestSpeech: { $0() },
            checkLoginItem: { .notEnabled },
            registerLoginItem: {},
            checkSiteSignalState: { siteSignal.state },
            isMouseConnected: { false },
            isHapticsEnabled: { false },
            enableHaptics: {},
            verifyMousePulse: { $0(.noMouse) },
            openURL: { openedURLs.append($0.absoluteString) },
            openLoginItemsPane: {})
        siteSignal.onSignalConfigurationChanged = { livePermissions.refresh() }

        // Starts .off: visible, calm, and request(.accessibility) never prompts or opens System Settings blindly.
        expect(livePermissions.visiblePermissions.contains(.accessibility)
               && livePermissions.status(for: .accessibility) == .notEnabled
               && !livePermissions.accessibilityNeedsAttention
               && !livePermissions.showsAccessibilityFixGuide,
               "optional Site signal off must stay visible and calm", &problems)
        livePermissions.request(.accessibility)
        expect(prompts == 0 && openedURLs.isEmpty,
               "request(.accessibility) while off must not prompt or open Settings without consent", &problems)

        // Consent via consent sheet (Turn On) while untrusted -> awaitingPermission, fix guide & Settings link.
        siteSignal.isOn = true
        siteSignal.confirmApps()
        expect(prompts == 1
               && livePermissions.status(for: .accessibility) == .needsApproval
               && livePermissions.accessibilityNeedsAttention
               && livePermissions.needsAttention
               && livePermissions.showsAccessibilityFixGuide
               && livePermissions.summaryText.contains("Accessibility"),
               "consented Site signal without trust must surface Accessibility attention and fix guide", &problems)
        expect(DaybookPermission.accessibility.fixSteps.count == 4
               && DaybookPermission.accessibility.fixSteps.joined(separator: " ").contains("−"),
               "Accessibility fix steps must include the 4-step remove-and-re-add recovery", &problems)
        livePermissions.request(.accessibility)
        expect(openedURLs == [DaybookPermission.accessibility.settingsURLString],
               "request(.accessibility) while awaiting approval must open Privacy_Accessibility, got \(openedURLs)",
               &problems)

        // Withdrawing consent ("Turn Off") immediately clears attention and fix guide.
        siteSignal.isOn = false
        expect(livePermissions.status(for: .accessibility) == .notEnabled
               && !livePermissions.accessibilityNeedsAttention
               && !livePermissions.showsAccessibilityFixGuide,
               "turning Site signal off must immediately clear Accessibility attention", &problems)

        // Re-enabling with macOS trust granted moves cleanly to .granted with no attention warning.
        trusted = true
        siteSignal.isOn = true
        siteSignal.confirmApps()
        expect(livePermissions.status(for: .accessibility) == .granted
               && !livePermissions.accessibilityNeedsAttention
               && !livePermissions.showsAccessibilityFixGuide,
               "trusted consented Site signal must report granted with no warning", &problems)

        return problems
    }

    private static func gatedSearchAndSurfacesRender() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            expect(SettingsSection.matching("Accessibility", siteSignalAvailable: false).isEmpty,
                   "Accessibility must not match any Settings section while Site signal is unavailable", &problems)
            let enabledMatches = SettingsSection.matching("Accessibility", siteSignalAvailable: true)
            expect(enabledMatches.contains(.permissions) && enabledMatches.contains(.data),
                   "Accessibility must match Permissions and Privacy & Data when Site signal is available, got \(enabledMatches)",
                   &problems)

            let suite = "fc-selftest-privacy-render-\(UUID().uuidString)"
            defer { MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no memory suite"] }
            let persistence = PersistenceStore(defaults: defaults)
            let siteSettings = SiteSignalSettings(defaults: defaults)
            siteSettings.turnOn(apps: ["com.apple.Safari"])
            let siteSignal = SiteSignalModel(
                settings: siteSettings,
                gateOn: true,
                isTrusted: { false },
                promptForTrust: {},
                open: { _ in },
                webLinkApps: { [("com.apple.Safari", "Safari")] })
            let permissions = PermissionsModel(
                checkInputMonitoring: { .notRequested },
                requestInputMonitoring: { false },
                checkMicrophone: { .granted },
                requestMicrophone: { $0() },
                checkSpeech: { .granted },
                requestSpeech: { $0() },
                checkLoginItem: { .granted },
                registerLoginItem: {},
                checkSiteSignalState: { siteSignal.state },
                isMouseConnected: { false },
                isHapticsEnabled: { false },
                enableHaptics: {},
                verifyMousePulse: { $0(.noMouse) },
                openURL: { _ in },
                openLoginItemsPane: {})

            let apps = InstalledAppCatalog(discoverStandard: { [] }, discoverSpotlight: { [] }, observed: { [] })
            let settingsModel = SettingsModel(store: persistence, isTrackingEnabled: true,
                                              onChange: {}, onTrackingChanged: { _ in },
                                              installedAppCatalog: apps)

            let disclosureHost = NSHostingView(rootView: PrivacyDisclosureView(
                sections: SettingsPrivacyDisclosure.current.sections
            ).frame(width: SettingsLayout.detailMeasure))
            disclosureHost.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 600)
            disclosureHost.layoutSubtreeIfNeeded()
            expect(disclosureHost.fittingSize.height > 0, "PrivacyDisclosureView failed to lay out", &problems)

            let dataHost = NSHostingView(rootView: SettingsGroups(model: settingsModel, section: .data)
                .environment(\.siteSignal, siteSignal)
                .environment(\.permissions, permissions)
                .frame(width: SettingsLayout.detailMeasure))
            dataHost.frame = NSRect(x: 0, y: 0, width: SettingsLayout.detailMeasure, height: 900)
            dataHost.layoutSubtreeIfNeeded()
            expect(dataHost.fittingSize.height > 0, "Settings › Privacy & Data failed to lay out", &problems)

            for compact in [true, false] {
                let checklistHost = NSHostingView(rootView: PermissionsChecklistView(
                    permissions: permissions, compact: compact
                )
                    .environment(\.siteSignal, siteSignal)
                    .frame(width: compact ? 380 : SettingsLayout.detailMeasure))
                checklistHost.frame = NSRect(x: 0, y: 0, width: compact ? 380 : SettingsLayout.detailMeasure, height: 600)
                checklistHost.layoutSubtreeIfNeeded()
                expect(checklistHost.fittingSize.height > 0,
                       "PermissionsChecklistView (compact=\(compact)) failed to lay out", &problems)
            }

            return problems
        }
    }
}
