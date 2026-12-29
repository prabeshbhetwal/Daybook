import AppKit
import SwiftUI

/// Pure presentation helpers for Daybook's compact agent status surfaces.
/// Keeps formatting testable and guarantees zero hard-coded provider switches.
enum AgentAttentionPresentation {
    struct VerifiedSessionLink: Equatable {
        let sessionKey: AgentSessionKey
        let url: URL
        let label: String
        let destination: String

        func confirmedURL(in items: [AgentAttentionItem]) -> URL? {
            guard let current = items.first(where: { $0.sessionKey == sessionKey }),
                  AgentAttentionPresentation.verifiedSessionLink(for: current) == self else { return nil }
            return url
        }
    }

    static func verifiedSessionLink(for item: AgentAttentionItem) -> VerifiedSessionLink? {
        guard AgentAdapterRegistry.isCustomAdapterID(item.adapterID),
              let link = item.sessionLink,
              let validated = AgentSessionLink(url: link.url, label: link.label),
              let url = URL(string: validated.url) else {
            return nil
        }
        return VerifiedSessionLink(
            sessionKey: item.sessionKey,
            url: url,
            label: validated.label ?? "Open",
            destination: validated.destinationSummary
        )
    }

    static func adapterBadge(for item: AgentAttentionItem) -> String? {
        AgentAdapterRegistry.isCustomAdapterID(item.adapterID) ? "Custom tool" : nil
    }

    static func adapterBadge(for item: AgentWorkingItem) -> String? {
        AgentAdapterRegistry.isCustomAdapterID(item.adapterID) ? "Custom tool" : nil
    }

    static func title(for item: AgentAttentionItem) -> String {
        if let workspace = item.workspaceName, !workspace.isEmpty {
            return "\(item.providerDisplayName) · \(workspace)"
        }
        return item.providerDisplayName
    }

    static func detail(for item: AgentAttentionItem, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(item.waitingSince))
        let waitText = elapsed >= 60 ? Tokens.duration(elapsed) : "just now"
        var parts = [item.primaryWaitKind.displayName, waitText]
        if item.pendingCount > 1 {
            parts.append("\(item.pendingCount) pending")
        }
        return parts.joined(separator: " · ")
    }

    /// Shown only when a host-app context disambiguates where the agent runs;
    /// omits raw CLI/RPC transport labels and never prints "Workspace unknown".
    static func sourceCaption(for item: AgentAttentionItem) -> String? {
        switch item.mode {
        case .ide, .desktop, .appServer, .remoteCloud:
            return item.mode.displayName
        case .cliInteractive, .cliHeadless, .rpc, .unknown:
            return nil
        }
    }

    static func workingSummary(_ items: [AgentWorkingItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let labels = items.prefix(2).map { item -> String in
            let badge = adapterBadge(for: item)
            let workspace = item.workspaceName.flatMap { $0.isEmpty ? nil : $0 }
            switch (badge, workspace) {
            case (let badge?, let ws?):
                return "\(item.providerDisplayName) (\(badge) · \(ws))"
            case (let badge?, nil):
                return "\(item.providerDisplayName) (\(badge))"
            case (nil, let ws?):
                return "\(item.providerDisplayName) (\(ws))"
            case (nil, nil):
                return item.providerDisplayName
            }
        }
        let remainder = items.count - labels.count
        let suffix = remainder > 0 ? " +\(remainder)" : ""
        let prefix = items.count == 1 ? "Working: " : "Working (\(items.count)): "
        return prefix + labels.joined(separator: ", ") + suffix
    }

    /// Separate summary of recorded agent waits today (never added to or
    /// subtracted from human coding time).
    static func todayWaitFootnote(_ accounting: AgentDayAccounting) -> String? {
        let confirmed = accounting.confirmedWaitSeconds
        let uncertain = accounting.uncertainWaitSeconds
        guard confirmed >= 60 || uncertain >= 60 else { return nil }
        var parts: [String] = []
        if confirmed >= 60 {
            parts.append("Confirmed agent waits today: \(Tokens.duration(confirmed))")
        }
        if uncertain >= 60 {
            if parts.isEmpty {
                parts.append("Unconfirmed agent waits after disconnect: \(Tokens.duration(uncertain))")
            } else {
                parts.append("unconfirmed after disconnect: \(Tokens.duration(uncertain))")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Compact operational status card shown inside the menu-bar popover ONLY when
/// opted-in adapters report waiting or active AI coding agents.
struct AgentAttentionCard: View {
    @ObservedObject var store: SessionStore
    var dense = false
    @State private var pendingLinkConfirmation: WaitingAgentTarget.VerifiedCustomLink?

    var body: some View {
        let _ = store.liveMinuteTick
        let now = store.now()
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if !store.agentAttentionItems.isEmpty {
                HStack(spacing: Tokens.Space.xs) {
                    Circle()
                        .fill(StoryStyle.attentionInk)
                        .frame(width: 7.zoomed, height: 7.zoomed)
                        .accessibilityHidden(true)
                    Text("Needs your attention")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.attentionInk)
                    Spacer(minLength: Tokens.Space.xs)
                    if store.agentAttentionItems.count > 1 {
                        Text("\(store.agentAttentionItems.count)")
                            .font(Tokens.Typography.caption.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                }
                ForEach(Array(store.agentAttentionItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    waitingRow(item, now: now)
                }
            }
            if let working = AgentAttentionPresentation.workingSummary(store.agentWorkingItems) {
                if !store.agentAttentionItems.isEmpty {
                    Divider()
                }
                Text(working)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(2)
                    .help(working)
            }
            if let footnote = AgentAttentionPresentation.todayWaitFootnote(store.agentTodayAccounting) {
                Text(durations: footnote)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: dense ? Tokens.Space.m : Tokens.Space.l,
              radius: Tokens.Radius.popoverCard)
        .confirmationDialog(
            "Open \(pendingLinkConfirmation?.destination ?? "link")?",
            isPresented: Binding(
                get: { pendingLinkConfirmation != nil },
                set: { if !$0 { pendingLinkConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = pendingLinkConfirmation {
                Button("Open \(pending.destination)") {
                    pendingLinkConfirmation = nil
                    _ = store.confirmOpenWaitingAgentLink(pending)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingLinkConfirmation = nil
            }
        } message: {
            if let pending = pendingLinkConfirmation {
                Text("This custom adapter link opens \(pending.destination).\n\(pending.url.absoluteString)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent activity")
    }

    private func openAgent(_ item: AgentAttentionItem) {
        if case .needsLinkConfirmation(let link) = store.openWaitingAgent(sessionKey: item.sessionKey) {
            pendingLinkConfirmation = link
        }
    }

    private func waitingRow(_ item: AgentAttentionItem, now: Date) -> some View {
        let title = AgentAttentionPresentation.title(for: item)
        let badge = AgentAttentionPresentation.adapterBadge(for: item)
        #if MAS_BUILD
        let target: WaitingAgentTarget = .none
        #else
        let target = store.waitingAgentTarget(for: item)
        #endif
        return HStack(alignment: .top, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: 2.zoomed) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Text(title)
                        .font(Tokens.Typography.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(title)
                    if let badge {
                        CustomAdapterBadge(text: badge)
                    }
                }
                Text(durations: AgentAttentionPresentation.detail(for: item, now: now))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                if let caption = AgentAttentionPresentation.sourceCaption(for: item) {
                    Text(caption)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                if case .sessionLink(let verified) = target {
                    Text(verified.destination)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(verified.url.absoluteString)
                }
            }
            Spacer(minLength: Tokens.Space.xs)
            if let buttonTitle = target.buttonTitle {
                Button(buttonTitle) {
                    openAgent(item)
                }
                .buttonStyle(StoryLinkStyle())
                .help(target.helpText ?? buttonTitle)
                .accessibilityHint(target.accessibilityHint(for: item.providerDisplayName) ?? "")
            }
        }
    }
}

/// Compact horizontal attention banner inside the main window's existing
/// `SessionUnderline` surface. Hidden completely when no agent waits on the user.
struct AgentAttentionStrip: View {
    @ObservedObject var store: SessionStore
    @State private var pendingLinkConfirmation: WaitingAgentTarget.VerifiedCustomLink?

    var body: some View {
        let _ = store.liveMinuteTick
        let now = store.now()
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Circle()
                    .fill(StoryStyle.attentionInk)
                    .frame(width: 7.zoomed, height: 7.zoomed)
                    .accessibilityHidden(true)
                Text("Needs your attention")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.attentionInk)
                Spacer(minLength: Tokens.Space.s)
                Text("Tracked separately from your coding time")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ForEach(store.agentAttentionItems) { item in
                let title = AgentAttentionPresentation.title(for: item)
                let badge = AgentAttentionPresentation.adapterBadge(for: item)
                #if MAS_BUILD
                let target: WaitingAgentTarget = .none
                #else
                let target = store.waitingAgentTarget(for: item)
                #endif
                HStack(spacing: Tokens.Space.m) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                        Text(title)
                            .font(Tokens.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(title)
                        if let badge {
                            CustomAdapterBadge(text: badge)
                        }
                    }
                    Text(durations: AgentAttentionPresentation.detail(for: item, now: now))
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: Tokens.Space.s)
                    if let caption = AgentAttentionPresentation.sourceCaption(for: item) {
                        Text(caption)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let buttonTitle = target.buttonTitle {
                        HStack(spacing: Tokens.Space.xs) {
                            if case .sessionLink(let verified) = target {
                                Text(verified.destination)
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(verified.url.absoluteString)
                            }
                            Button(buttonTitle) {
                                openAgent(item)
                            }
                            .buttonStyle(StoryLinkStyle())
                            .help(target.helpText ?? buttonTitle)
                            .accessibilityHint(target.accessibilityHint(for: item.providerDisplayName) ?? "")
                        }
                    }
                }
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
        .confirmationDialog(
            "Open \(pendingLinkConfirmation?.destination ?? "link")?",
            isPresented: Binding(
                get: { pendingLinkConfirmation != nil },
                set: { if !$0 { pendingLinkConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = pendingLinkConfirmation {
                Button("Open \(pending.destination)") {
                    pendingLinkConfirmation = nil
                    _ = store.confirmOpenWaitingAgentLink(pending)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingLinkConfirmation = nil
            }
        } message: {
            if let pending = pendingLinkConfirmation {
                Text("This custom adapter link opens \(pending.destination).\n\(pending.url.absoluteString)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents waiting for your attention")
    }

    private func openAgent(_ item: AgentAttentionItem) {
        if case .needsLinkConfirmation(let link) = store.openWaitingAgent(sessionKey: item.sessionKey) {
            pendingLinkConfirmation = link
        }
    }
}

private struct CustomAdapterBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Tokens.Typography.pill)
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Tokens.Space.xs)
            .padding(.vertical, 2.zoomed)
            .background(Tokens.Colour.elevated, in: Capsule())
            .overlay(Capsule().strokeBorder(StoryStyle.line))
            .accessibilityLabel("Source: \(text)")
    }
}
