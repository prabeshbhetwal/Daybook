import SwiftUI

private struct AgentActivityModelKey: EnvironmentKey {
    static let defaultValue = AgentActivityModel.unavailable
}

extension EnvironmentValues {
    /// Opt-in AI agent activity & handoff model injected by the app coordinator.
    var agentActivity: AgentActivityModel {
        get { self[AgentActivityModelKey.self] }
        set { self[AgentActivityModelKey.self] = newValue }
    }
}

/// Settings → Away → Apps working for you: what quiet means while
/// an agent, a render or a build works, and how Daybook can tell. Written for someone who has
/// never heard of a hook.
extension SettingsGroups {
    var agentsPanel: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            #if MAS_BUILD
            MASAgentHistoryCleanupSection(groups: self)
            #else
            AgentAdaptersSettingsSection(groups: self)
            #endif

            SurfacePanel(title: "Apps working for you", footnote: agentExplanation, layout: layout) {
                preferenceRow("Agent at work", detail: agentPolicyDetail) {
                    RowMenu("Agent at work", selection: $model.agentQuietPolicy,
                            options: AgentQuietPolicy.allCases) { $0.title }
                }
                rowDivider
                // Beside the choice it qualifies: it only matters when agent time counts.
                Group {
                    preferenceRow("Unattended agent time counts for",
                                  detail: "After this long with no input, agent time is still recorded but stops counting towards your goals.") {
                        ThresholdControl(label: "Unattended agent time counts for", selection: $model.agentUnattendedLimit,
                                         options: FocusConstants.agentUnattendedLimitOptions, allowsNever: true,
                                         neverTitle: "No limit")
                    }
                    .disabled(model.agentQuietPolicy != .countAsWork && !model.offersHandOff)
                }
                .help(model.agentQuietPolicy == .countAsWork || model.offersHandOff
                      ? "" : "Available for hand-offs or when agent time counts towards your goal.")
                #if !MAS_BUILD
                rowDivider
                Group {
                    toggleRow("Notice apps working for you by themselves",
                              detail: "Reads network and processor load of apps used this session, never content.",
                              isOn: $model.noticesAppsAtWork)
                        .disabled(model.agentQuietPolicy == .ignore)
                }
                .help(model.agentQuietPolicy == .ignore ? "Change Agent at work above from Ignore to turn this on." : "")
                #endif
            }
        }
    }

    private var agentPolicyDetail: String {
        switch model.agentQuietPolicy {
        case .trackSeparately:
            return "Your session keeps running. Agent time is shown on its own and leaves your goals to you."
        case .countAsWork:
            return "Your session keeps running, and agent time counts towards your goals alongside yours."
        case .pauseQuietly:
            return "The clock stops while an agent works, without asking about a break."
        case .ignore:
            return "Quiet time is time away, and you are asked about it when you come back."
        }
    }

    /// The limits, said plainly: the screen has to be on, and a run left
    /// going overnight is not a night's work.
    private var agentExplanation: String {
        #if MAS_BUILD
        var text = "Focus sessions count agent work only while the screen is on and unlocked."
        #else
        var text = "Connected T3 Code runs are recorded in Agent History while this Mac is awake, including when the screen is locked."
        #endif
        if !FocusConstants.isNever(model.longAwayCap) {
            text += " After \(Tokens.duration(model.longAwayCap)) without input, you count as gone."
        }
        return text
    }
}

/// Pure visibility predicate for the AI coding tools clear-history control so
/// stored data remains deletable even after all adapters are turned off.
enum AgentAdaptersPanelVisibility {
    static func showsClearHistory(isMasterEnabled: Bool,
                                  hasStoredHistory: Bool,
                                  hasClearError: Bool) -> Bool {
        isMasterEnabled || hasStoredHistory || hasClearError
    }

    static func showsClearHistory(for model: AgentActivityModel) -> Bool {
        showsClearHistory(
            isMasterEnabled: model.isMasterEnabled,
            hasStoredHistory: model.hasStoredHistory,
            hasClearError: model.clearHistoryError != nil)
    }

    static func showsMASClearHistory(hasStoredHistory: Bool, hasClearError: Bool) -> Bool {
        hasStoredHistory || hasClearError
    }

    static func showsMASClearHistory(for model: AgentActivityModel) -> Bool {
        showsMASClearHistory(
            hasStoredHistory: model.hasStoredHistory,
            hasClearError: model.clearHistoryError != nil)
    }
}

#if MAS_BUILD
/// Deletion-only MAS panel under Settings › AI & Agents.
/// Renders strictly when locally stored agent history or a clear error exists,
/// allowing the user to delete archived agent intervals with zero tool setup
/// controls.
private struct MASAgentHistoryCleanupSection: View {
    let groups: SettingsGroups
    @Environment(\.agentActivity) private var agentActivity

    var body: some View {
        MASAgentHistoryCleanupPanel(groups: groups, agentActivity: agentActivity)
    }
}

private struct MASAgentHistoryCleanupPanel: View {
    let groups: SettingsGroups
    @ObservedObject var agentActivity: AgentActivityModel
    @State private var clearHistoryRevision = 0

    private var hasRecordedAgentHistory: Bool {
        _ = clearHistoryRevision
        return agentActivity.hasStoredHistory
    }

    var body: some View {
        if AgentAdaptersPanelVisibility.showsMASClearHistory(for: agentActivity) {
            let canClear = hasRecordedAgentHistory || agentActivity.clearHistoryError != nil
            SurfacePanel(title: "Recorded agent history", layout: groups.layout) {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    Text("Locally saved agent work and wait history is stored on this Mac. Deleting it keeps your focus sessions untouched.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Group {
                            Button("Clear Agent History…") {
                                agentActivity.requestClearRecordedActivity()
                            }
                            .buttonStyle(.zoomedBordered)
                            .disabled(!canClear)
                            .accessibilityHint("Asks before deleting locally recorded agent work and wait intervals without affecting your focus sessions")
                        }
                        .help(canClear
                              ? "Deletes locally recorded agent work and wait history"
                              : "No recorded agent history to clear")
                        .confirmationDialog("Clear recorded agent history?",
                                            isPresented: Binding(
                                                get: { agentActivity.pendingClearHistoryConfirmation },
                                                set: { if !$0 { agentActivity.cancelClearRecordedActivity() } }
                                            ),
                                            titleVisibility: .visible) {
                            Button("Clear Agent History", role: .destructive) {
                                agentActivity.confirmClearRecordedActivity()
                                clearHistoryRevision &+= 1
                            }
                            Button("Cancel", role: .cancel) {
                                agentActivity.cancelClearRecordedActivity()
                            }
                        } message: {
                            Text("Deletes locally recorded agent work and wait intervals. Your focus sessions are kept. This cannot be undone.")
                        }
                        Spacer(minLength: 0)
                    }

                    if let clearError = agentActivity.clearHistoryError {
                        Text(clearError)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(Tokens.Colour.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
#else
/// Calm, one-click AI coding tools panel under Settings › Away.
/// Mirrors `SiteSignalSection`: one master switch opens the Connect sheet,
/// automatically wires ticked tools, and cleanly removes observers on turn-off.
private struct AgentAdaptersSettingsSection: View {
    let groups: SettingsGroups
    @Environment(\.agentActivity) private var agentActivity

    var body: some View {
        AgentAdaptersPanel(groups: groups, agentActivity: agentActivity)
    }
}

private struct AgentAdaptersPanel: View {
    let groups: SettingsGroups
    @ObservedObject var agentActivity: AgentActivityModel
    @State private var showManualTools = false
    @State private var copiedAdapterID: String?
    @State private var copiedAgentSetup = false
    @State private var clearHistoryRevision = 0

    private var hasRecordedAgentHistory: Bool {
        _ = clearHistoryRevision
        return agentActivity.hasStoredHistory
    }

    private var masterBinding: Binding<Bool> {
        Binding(
            get: { agentActivity.isMasterEnabled },
            set: { wantsOn in
                if wantsOn {
                    agentActivity.beginSetup(purpose: .turnOn, from: .settings)
                } else {
                    agentActivity.turnOffAll()
                }
            }
        )
    }

    var body: some View {
        SurfacePanel(title: "AI coding tools", layout: groups.layout) {
            groups.toggleRow(
                "Watch AI coding tools",
                detail: agentActivity.masterStatusText,
                isOn: masterBinding)
            ForEach(agentActivity.failedDisconnects) { descriptor in
                failedDisconnectRow(descriptor)
            }

            if agentActivity.isMasterEnabled {
                groups.rowDivider
                groups.preferenceRow(
                    "Connected tools",
                    detail: "Waiting time is always kept separate from your own coding time.") {
                    Button("Choose Tools…") {
                        agentActivity.beginSetup(purpose: .chooseTools, from: .settings)
                    }
                    .buttonStyle(.zoomedBordered)
                    .accessibilityHint("Choose which AI coding tools Daybook connects to automatically")
                }

                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    ForEach(agentActivity.connectedDescriptors) { descriptor in
                        connectedToolRow(descriptor)
                    }
                }
            }

            groups.rowDivider
            DisclosureGroup(isExpanded: $showManualTools) {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    Text("Some tools can't be connected automatically because another app launches them. Turn one on below and follow the short steps if you want to add it.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(Array(agentActivity.manualDescriptors.enumerated()), id: \.element.id) { index, descriptor in
                        if index > 0 { groups.rowDivider }
                        manualToolRow(descriptor)
                    }

                    groups.rowDivider
                    groups.preferenceRow(
                        "Let your agent tell Daybook when it works",
                        detail: "Legacy prompt fallback for Claude Code, Codex, Gemini CLI or Cursor. Paste the message into the agent instead of using automatic setup above.") {
                        IconButton(systemImage: copiedAgentSetup ? "checkmark" : "doc.on.doc",
                                   help: "Copy Setup Message",
                                   label: copiedAgentSetup ? "Copied" : "Copy Setup Message") {
                            groups.model.copyAgentSetupMessage()
                            copiedAgentSetup = true
                        }
                        .task(id: copiedAgentSetup) {
                            guard copiedAgentSetup else { return }
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            if !Task.isCancelled { copiedAgentSetup = false }
                        }
                    }
                }
                .padding(.top, Tokens.Space.s)
            } label: {
                Text("Manual setup & other tools")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }

            if AgentAdaptersPanelVisibility.showsClearHistory(for: agentActivity) {
                let canClear = hasRecordedAgentHistory || agentActivity.clearHistoryError != nil
                groups.rowDivider
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    HStack {
                        Group {
                            Button("Clear Agent History…") {
                                agentActivity.requestClearRecordedActivity()
                            }
                            .buttonStyle(.zoomedBordered)
                            .disabled(!canClear)
                            .accessibilityHint("Asks before deleting locally recorded AI tool work and wait intervals without affecting your coding history")
                        }
                        .help(canClear
                              ? "Deletes locally recorded AI tool work and wait times"
                              : "No recorded AI tool history to clear")
                        .confirmationDialog("Clear recorded agent history?",
                                            isPresented: Binding(
                                                get: { agentActivity.pendingClearHistoryConfirmation },
                                                set: { if !$0 { agentActivity.cancelClearRecordedActivity() } }
                                            ),
                                            titleVisibility: .visible) {
                            Button("Clear Agent History", role: .destructive) {
                                agentActivity.confirmClearRecordedActivity()
                                clearHistoryRevision &+= 1
                            }
                            Button("Cancel", role: .cancel) {
                                agentActivity.cancelClearRecordedActivity()
                            }
                        } message: {
                            Text("Deletes locally recorded AI tool work and wait intervals. Your coding sessions are kept. This cannot be undone.")
                        }
                        Spacer(minLength: 0)
                    }
                    if let clearError = agentActivity.clearHistoryError {
                        Text(clearError)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(Tokens.Colour.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { agentActivity.isPresentingSheet(on: .settings) },
            set: { if !$0 { agentActivity.cancelSetup(from: .settings) } }
        )) {
            AgentToolsSetupSheet(model: agentActivity)
        }
        .onAppear {
            agentActivity.refreshDetectedTools()
        }
    }

    private func connectedToolRow(_ descriptor: AgentAdapterDescriptor) -> some View {
        let status = agentActivity.plainStatusText(for: descriptor.id)
        let isWaiting = agentActivity.engine.waitingSessionCount(forAdapterID: descriptor.id) > 0
        let installError = agentActivity.installErrors[descriptor.id]

        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.m) {
                Text(descriptor.plainTitle)
                    .font(Tokens.Typography.settingsRow)
                Spacer(minLength: Tokens.Space.s)
                Text(status)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(isWaiting ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                Toggle("Watch \(descriptor.plainTitle)", isOn: Binding(
                    get: { agentActivity.isAdapterEnabled(descriptor.id) },
                    set: { enabled in
                        if !enabled {
                            agentActivity.disconnect(descriptor.id)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Tokens.Colour.focus)
                .controlSize(Tokens.Zoom.controlSize(.mini))
                .help("Disconnect \(descriptor.plainTitle)")
                .accessibilityLabel("Watch \(descriptor.plainTitle)")
            }
            if let installError {
                Text(installError)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
                manualStepsBlock(for: descriptor)
            }
        }
    }

    /// A tool that is off here but still holds Daybook's entry.
    private func failedDisconnectRow(_ descriptor: AgentAdapterDescriptor) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
            Text("\(descriptor.plainTitle): \(agentActivity.installErrors[descriptor.id] ?? "")")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.attentionInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.s)
            Button("Try Again") { agentActivity.disconnect(descriptor.id) }
                .buttonStyle(StoryLinkStyle())
                .help("Remove Daybook’s entry from \(descriptor.plainTitle) again")
        }
    }

    private func manualToolRow(_ descriptor: AgentAdapterDescriptor) -> some View {
        let enabledBinding = Binding<Bool>(
            get: { agentActivity.isAdapterEnabled(descriptor.id) },
            set: { agentActivity.setManualAdapterEnabled($0, id: descriptor.id) }
        )

        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            groups.toggleRow(
                descriptor.plainTitle,
                detail: "\(descriptor.plainCapabilitySummary). \(descriptor.plainManualReason)",
                isOn: enabledBinding)
            manualStepsBlock(for: descriptor)
        }
    }

    private func manualStepsBlock(for descriptor: AgentAdapterDescriptor) -> some View {
        let steps = agentActivity.manualSteps(for: descriptor.id)
        let command = agentActivity.manualCommand(for: descriptor.id)

        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                Text("\(idx + 1). \(step)")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !command.isEmpty {
                Text(command)
                    .font(Tokens.Typography.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(Tokens.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
                Button(copiedAdapterID == descriptor.id ? "Copied" : "Copy Command") {
                    agentActivity.copyManualCommand(for: descriptor.id)
                    copiedAdapterID = descriptor.id
                }
                .buttonStyle(.zoomedBordered)
                .task(id: copiedAdapterID) {
                    guard copiedAdapterID == descriptor.id else { return }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if !Task.isCancelled { copiedAdapterID = nil }
                }
            }
        }
    }
}

/// Compact inline onboarding card rendered inside Daybook's WelcomeCoach tour
/// so users discover AI coding tool awareness and can connect in one click.
struct OnboardingAgentSetupCard: View {
    @ObservedObject var agentActivity: AgentActivityModel

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if agentActivity.isMasterEnabled {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.focus)
                        .accessibilityHidden(true)
                    Text(agentActivity.masterStatusText)
                        .font(Tokens.Typography.rowTitle)
                }
            } else if let found = agentActivity.detectedNamesSummary {
                Text("Found on this Mac: \(found)")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("You can turn this on whenever you install a supported AI coding tool.")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Tokens.Space.s) {
                Button(agentActivity.isMasterEnabled ? "Choose Tools…" : "Connect AI Tools…") {
                    agentActivity.beginSetup(purpose: agentActivity.isMasterEnabled ? .chooseTools : .turnOn,
                                             from: .mainWindow)
                }
                .buttonStyle(.zoomedBordered)
                .accessibilityHint("Choose which AI coding tools on this Mac Daybook connects to automatically")
                Spacer(minLength: 0)
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
        .sheet(isPresented: Binding(
            get: { agentActivity.isPresentingSheet(on: .mainWindow) },
            set: { if !$0 { agentActivity.cancelSetup(from: .mainWindow) } }
        )) {
            AgentToolsSetupSheet(model: agentActivity)
        }
        .onAppear {
            agentActivity.refreshDetectedTools()
        }
    }
}
#endif
