#if !MAS_BUILD
import SwiftUI

/// Plain-English one-click setup sheet for AI coding tools.
///
/// Mirrors `SiteSignalConsentSheet`: nothing is modified on disk before the user
/// clicks Connect/Save. Ticked tools are wired automatically with Daybook's
/// bundled read-only observer; unticked tools are cleanly unwired.
/// Connect is deliberately not the Return key's button: consent takes a click.
struct AgentToolsSetupSheet: View {
    @ObservedObject var model: AgentActivityModel
    @State private var showUninstalled = false

    private var purpose: AgentActivityModel.SetupPurpose {
        model.setupSession?.purpose ?? .turnOn
    }

    private var candidates: [AgentActivityModel.SetupCandidate] {
        model.setupSession?.candidates ?? []
    }

    private var detectedCandidates: [AgentActivityModel.SetupCandidate] {
        candidates.filter(\.detectedOnMac)
    }

    private var otherCandidates: [AgentActivityModel.SetupCandidate] {
        candidates.filter { !$0.detectedOnMac }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(purpose.title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.top, Tokens.Space.xl)
                .padding(.bottom, Tokens.Space.m)

            ViewThatFits(in: .vertical) {
                sheetContent
                ScrollView {
                    sheetContent
                }
                .frame(height: 420.zoomed)
            }

            Divider()

            HStack(spacing: Tokens.Space.s) {
                Spacer(minLength: 0)
                Button("Cancel", action: model.cancelSetup)
                    .keyboardShortcut(.cancelAction)
                Group {
                    Button(purpose.confirmTitle, action: model.confirmSetup)
                        .disabled(!model.canConfirmSetup)
                        .accessibilityHint(model.canConfirmSetup ? "" : "Tick at least one tool first")
                }
                .help(model.canConfirmSetup ? "" : "Tick at least one tool first")
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.m)
        }
        .frame(width: 440.zoomed, alignment: .leading)
        .zoomRoot()
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            Text("See which AI coding tools are working and which are waiting for your approval or reply. Waiting time stays separate from your own coding time.")
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)

            Text("Daybook installs read-only observers for selected tools and removes them when you disconnect. For T3 Code, Daybook reads local run status without changing T3 Code settings.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text("Found on this Mac")
                    .font(Tokens.Typography.rowTitle)

                if detectedCandidates.isEmpty {
                    Text("No supported AI coding tools were found on this Mac yet. You can install one and connect later, or tick a tool below.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(detectedCandidates) { candidate in
                        candidateRow(candidate)
                    }
                }
            }

            if !otherCandidates.isEmpty {
                DisclosureGroup(isExpanded: $showUninstalled) {
                    VStack(alignment: .leading, spacing: Tokens.Space.s) {
                        ForEach(otherCandidates) { candidate in
                            candidateRow(candidate)
                        }
                    }
                    .padding(.top, Tokens.Space.xs)
                } label: {
                    Text("Other supported tools (\(otherCandidates.count))")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }

            Text("Tools launched by another app (Codex App Server, Pi and custom tools) can be added manually in Settings › AI & Agents.")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Tokens.Space.xl)
        .padding(.bottom, Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func candidateRow(_ candidate: AgentActivityModel.SetupCandidate) -> some View {
        Toggle(isOn: Binding(
            get: { candidate.ticked },
            set: { model.setCandidateTicked(candidate.id, $0) }
        )) {
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text(candidate.title)
                    .font(Tokens.Typography.rowTitle)
                Text(candidate.capability)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .toggleStyle(.checkbox)
    }
}
#endif
