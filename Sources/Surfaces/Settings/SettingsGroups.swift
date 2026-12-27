import SwiftUI

/// The selected Settings group. Every interactive row binds directly to the
/// coordinator-owned model; read-only rows come from its live diagnostics.
struct SettingsGroups: View {
    @ObservedObject var model: SettingsModel
    /// The app chooser of the Daily goals panel.
    @State var choosingGoalApp = false
    @State var choosingRuleCoverage = false
    let section: SettingsSection
    var sessionStore: SessionStore? = nil
    @State var showingSharing = false
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.permissions) var permissions
    @Environment(\.openSettingsSection) var openSettingsSection
    @Environment(\.highlightedSettingsPanel) var highlightedPanel
    @Environment(\.recentAppCategoryApps) var recentAppCategoryApps
    /// What the last Try reached, shown under its button until the next one.
    @State var hapticTryResult: MouseLinkStatus?
    @State var isTryingHaptics = false

    var layout: InterfaceDensity.Layout { density.layout }

    @ViewBuilder var body: some View {
        switch section {
        case .general: general
        case .permissions: permissionsSection
        case .keyboard: keyboard
        case .haptics: hapticsSection
        case .focus: focus
        case .categories: categories
        case .away: away
        case .breaks: breaks
        case .pomodoro: pomodoro
        case .automatic: automatic
        case .activities: activities
        case .appCategories: appCategoriesPanel
        case .aiAgents: aiAgentsSection
        case .tracking: tracking
        case .appearance: appearance
        case .story: storySection
        case .data: data
        case .updates: updates
        case .advanced: advanced
        case .labs: labs
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(title: "Menu bar, Dock and login", layout: layout) {
                toggleRow("Open at login", isOn: openAtLoginBinding)
                if let message = loginItemMessage {
                    explanation(message)
                }
                if model.loginItemNeedsApproval {
                    systemSettingsRow(Self.loginApproval, button: "Open Login Items") {
                        model.openLoginItemsSettings()
                    }
                }
                rowDivider
                toggleRow("Show the icon in the menu bar", isOn: $model.showsMenuBarIcon)
                rowDivider
                Group {
                    toggleRow("Show the session time in the menu bar", isOn: $model.menuBarShowsTime)
                        .disabled(!model.showsMenuBarIcon)
                }
                .help(model.showsMenuBarIcon ? "" : "Turn on Show the icon in the menu bar above first.")
                rowDivider
                preferenceRow("Dock icon", detail: dockIconDetail) {
                    RowMenu("Dock icon", selection: $model.dockIconMode,
                            options: [.whileWindowOpen, .always, .never]) { mode in
                        switch mode {
                        case .whileWindowOpen: return "While the window is open"
                        case .always: return "Always"
                        case .never: return "Never"
                        }
                    }
                    .disabled(!model.showsMenuBarIcon)
                }
            }
            .announcesChanges(to: loginItemMessage)
            .announcesChanges(to: model.loginItemNeedsApproval ? Self.loginApproval : nil)

            SurfacePanel(title: "Confirmations",
                         footnote: "Undo works either way. Permanent actions like clearing history or deleting rules always ask first.",
                         layout: layout) {
                toggleRow("Ask before changing how a break counts", isOn: asks(.changeBreak))
                rowDivider
                toggleRow("Ask before removing a session", isOn: asks(.removeSession))
            }

            if model.canReplayWelcome {
                SurfacePanel(title: "Getting started", layout: layout) {
                    explanation(model.interruptedWelcomeChapter.map {
                        "Stopped at chapter \($0.number), \($0.title)."
                    } ?? "Seven short chapters, a few minutes.")
                    HStack(spacing: Tokens.Space.s) {
                        if let chapter = model.interruptedWelcomeChapter {
                            Button("Continue the Tour") { model.resumeWelcome() }
                                .buttonStyle(.zoomedBorderedProminent)
                                .accessibilityHint("Brings the main window forward and picks the introduction up at chapter "
                                                   + "\(chapter.number), \(chapter.title)")
                        }
                        Button(model.interruptedWelcomeChapter == nil ? "Show the Tour Again"
                                                                      : "Start From the Beginning") {
                            model.replayWelcome()
                        }
                        .buttonStyle(.zoomedBordered)
                        .accessibilityHint("Brings the main window forward and runs the introduction over the story")
                    }
                }
            }
        }
        .onAppear {
            model.refreshSystemStatus()
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSystemStatus()
            permissions.refresh()
        }
        .onChange(of: permissions.status(for: .loginItem)) { _, _ in
            model.refreshSystemStatus()
        }
    }

    private var permissionsSection: some View {
        SurfacePanel(title: "Permissions", layout: layout) {
            PermissionsChecklistView(permissions: permissions, compact: false)
        }
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }

    private var hapticsSection: some View {
        hapticsPanel
            .onAppear { permissions.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                permissions.refresh()
            }
    }

    private var aiAgentsSection: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            agentsPanel
            askPanel
            SurfacePanel(title: "On-device AI", layout: layout) {
                if ModelGate.modelAvailable {
                    toggleRow("Use on-device AI",
                              detail: "For notes and suggestions. Nothing leaves this Mac.",
                              isOn: $model.useAppleIntelligence)
                    rowDivider
                }
                aiCategoryRows
            }
        }
        .onAppear {
            model.refreshSystemStatus()
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSystemStatus()
            permissions.refresh()
        }
    }

    private var openAtLoginBinding: Binding<Bool> {
        Binding(
            get: { model.opensAtLogin },
            set: {
                model.opensAtLogin = $0
                permissions.refresh()
            }
        )
    }

    private static let loginApproval = "Approve Daybook in System Settings › General › Login Items."

    private var loginItemMessage: String? {
        model.loginItemError.map { "The login item couldn't be changed. \($0.endingInFullStop) Try again, or use System Settings › General › Login Items." }
    }

    private var dockIconDetail: String? {
        guard model.showsMenuBarIcon else { return "Always shown while the menu bar icon is hidden." }
        return model.dockIconMode == .never ? "No Dock icon or app menus." : nil
    }

    private var away: some View {
        SurfacePanel(title: "Stepping away", footnote: awayExplanation, layout: layout) {
            preferenceRow("Pause after no input for",
                          detail: "Leave room for reading and thinking.") {
                ThresholdControl(label: "Pause after no input for", selection: $model.idlePauseThreshold,
                                 options: FocusConstants.idlePauseOptions, allowsNever: true)
            }
            rowDivider
            preferenceRow("Ask me after", detail: "Shorter absences are left out without asking.") {
                ThresholdControl(label: "Ask me after", selection: $model.breakThreshold,
                                 options: FocusConstants.thresholdOptions, allowsNever: true)
            }
            rowDivider
            preferenceRow("Stop session after") {
                ThresholdControl(label: "Stop session after", selection: $model.longAwayCap,
                                 options: FocusConstants.longAwayCapOptions, allowsNever: true)
            }
            rowDivider
            preferenceRow("Full-screen prompt after",
                          detail: "Until then the question waits in the menu bar.") {
                ThresholdControl(label: "Full-screen prompt after", selection: $model.fullPromptAfter,
                                 options: FocusConstants.fullPromptAfterOptions, allowsNever: true,
                                 neverValue: 0)
            }
        }
    }

    private var awayExplanation: String {
        var parts: [String] = []
        let capNever = FocusConstants.isNever(model.longAwayCap)
        let askNever = FocusConstants.isNever(model.breakThreshold)
        let idleNever = FocusConstants.isNever(model.idlePauseThreshold)
        if !capNever {
            parts.append("A pause past \(Tokens.duration(model.longAwayCap)) also ends the session.")
        }
        parts.append("Pressing Away never asks. Video, calls and presentations count as watching.")
        if idleNever && capNever {
            parts.append("With both idle pause and stop session set to Never, a running session will not pause or end while this Mac stays unlocked.")
        }
        if !askNever && !capNever && model.breakThreshold >= model.longAwayCap {
            parts.append("Ask me after will not appear because Stop session after ends the session first.")
        } else if model.fullPromptAfter > 0 && !askNever && model.fullPromptAfter <= model.breakThreshold {
            parts.append("The full-screen prompt appears as soon as Ask me after is reached.")
        }
        return parts.joined(separator: " ")
    }

    private var categories: some View {
        SurfacePanel(title: "Session categories", layout: layout) {
            CategoriesView(model: model)
        }
    }

    private var activities: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(title: "Activity rules", layout: layout) {
                toggleRow("Use my activity rules",
                          detail: "Rules start a named session when none is running. Switching apps keeps the session open.",
                          isOn: Binding(get: { model.activityRuleAutomationEnabled }, set: { enabled in
                              if enabled && model.autoSessionsEnabled {
                                  choosingRuleCoverage = true
                              } else {
                                  model.activityRuleAutomationEnabled = enabled
                              }
                          }))
                    .confirmationDialog("What should happen in apps without a rule?",
                                        isPresented: $choosingRuleCoverage, titleVisibility: .visible) {
                        Button("Keep guessing in other work apps") { model.enableActivityRules(guessOtherApps: true) }
                        Button("Use rules only") { model.enableActivityRules(guessOtherApps: false) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("With rules only, an app such as a code editor can record hours of use without starting a focus session.")
                    }
                if !model.isTrackingEnabled {
                    crossPageNotice(
                        "Record app use is off in Privacy & Data, so activity rules cannot observe apps to start sessions.",
                        linkTitle: "Open Privacy & Data",
                        destination: .tracking)
                }
            }
            ActivityRulesView(model: model)
        }
    }

    @ViewBuilder
    func crossPageNotice(_ text: String, linkTitle: String, destination: SettingsSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            explanation(text)
            Spacer(minLength: Tokens.Space.s)
            if let openSettingsSection {
                Button(linkTitle) { openSettingsSection(destination) }
                    .buttonStyle(StoryLinkStyle())
            }
        }
    }

    private func asks(_ confirmation: Confirmation) -> Binding<Bool> {
        Binding(get: { !model.skippedConfirmations.contains(confirmation) },
                set: { on in
                    var skipped = model.skippedConfirmations
                    if on { skipped.remove(confirmation) } else { skipped.insert(confirmation) }
                    model.skippedConfirmations = skipped
                })
    }
}
