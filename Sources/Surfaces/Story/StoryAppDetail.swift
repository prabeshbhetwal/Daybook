import SwiftUI

/// The compact app row used in both the rail and an opened entry. The duration
/// stays on the name's baseline; the bar explains its share without becoming
/// a second numeric column.
struct StoryAppRow: View {
    let app: AppRank
    var onOpen: (() -> Void)?
    @StateObject private var hovered = BoolBox()

    var body: some View {
        Group {
            if let onOpen {
                Button(action: onOpen) { row }
                    .buttonStyle(StoryPressStyle())
                    .accessibilityLabel(spokenLabel)
                    .accessibilityHint("Inspect recorded app visits")
                    .onHover { hovered.value = $0 }
            } else {
                row.accessibilityElement(children: .ignore)
                    .accessibilityLabel(spokenLabel)
            }
        }
        .timingTip(app.appName, "\(Tokens.preciseDuration(app.total)) · \(DurationText.percent(app.share, spoken: false))"
            + (onOpen == nil ? "" : "\nInspect recorded visits"))
    }

    private var spokenLabel: String {
        "\(app.appName), \(Tokens.spent(app.total)), \(DurationText.percent(app.share, spoken: true))"
    }

    private var row: some View {
        VStack(spacing: Tokens.Space.xs) {
            HStack(spacing: 6.zoomed) {
                AppIcon(bundleID: app.bundleID, size: 14.zoomed, appName: app.appName)
                Text(app.appName).lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.total))
                    .monospacedDigit().foregroundStyle(StoryStyle.supportingInk)
                if onOpen != nil {
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
            .font(Tokens.Typography.body)
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Tokens.Palette.appUse)
                            .frame(width: geometry.size.width * min(1, max(0, app.share)))
                    }
            }
            .frame(height: 3.zoomed)
        }
        .padding(.vertical, 3.zoomed)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .background(hovered.value && onOpen != nil ? Tokens.Colour.hover : .clear,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.mark))
        .contentShape(Rectangle())
    }
}

/// A read-only app drill-in for the day its source tile shows. It honours
/// the backed recent-visit preference without truncating totals.
struct StoryAppDetail: View {
    @ObservedObject var store: SessionStore
    let bundleID: String
    /// History's open day; nil is the dashboard's.
    var day: Date?
    let onDismiss: () -> Void
    @StateObject private var showAll = BoolBox()
    @Environment(\.openAppCategories) private var openAppCategories

    var body: some View {
        let evidence = store.storyAppEvidence(for: bundleID, period: nil, day: day)
        let entries = evidence.visits
        let appName = entries.first?.appName ?? bundleID
        let purpose = store.appPurpose(bundleID)
        let shown = showAll.value ? entries.count : min(store.menuSessionCount, entries.count)
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: 10.zoomed) {
                AppIcon(bundleID: bundleID, size: 28.zoomed, appName: appName)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(appName).font(Tokens.Typography.heading)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(Tokens.longDate(day ?? store.selectedDay)) · \(purpose.displayName)")
                        .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer()
                Text(durations: Tokens.preciseDuration(evidence.total))
                    .font(Tokens.Typography.heading.monospacedDigit())
                CloseButton(label: "Close app detail", help: "Close App Detail",
                            action: onDismiss)
                    .padding(.leading, Tokens.Space.s)
            }
            if !entries.isEmpty {
                Text("Recorded app visits · newest first")
                    .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                ScrollView {
                    LazyVStack(spacing: Tokens.Space.s) {
                        ForEach(entries.prefix(shown)) { entry in
                            HStack(alignment: .firstTextBaseline) {
                                Text(Tokens.timeRange(entry.start, entry.end))
                                Spacer(minLength: Tokens.Space.m)
                                Text(durations: Tokens.preciseDuration(entry.seconds)).monospacedDigit()
                            }
                            .font(Tokens.Typography.body)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(height: min(260.zoomed, CGFloat(max(1, shown)) * 26.zoomed))
            } else {
                Text("No app use was recorded on this day.")
                    .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
            }
            HStack(spacing: Tokens.Space.m) {
                if shown < entries.count {
                    Button("Show All \(entries.count) Visits") { showAll.value = true }
                        .buttonStyle(StoryLinkStyle())
                }
                if let openAppCategories {
                    Button("Change Category in Settings…") {
                        onDismiss()
                        openAppCategories(appName)
                    }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .help("Open Settings › App categories for \(appName)")
                }
            }
            Text(shown < entries.count
                 ? "The list shows the newest \(shown) visits, set by Recent app visits in Settings › Today & History. "
                    + "The total counts every visit."
                 : "The total counts every visit.")
                .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.xl)
        .frame(width: 380.zoomed)
        .background(StoryStyle.card)
        .onExitCommand(perform: onDismiss)
    }
}

/// Observed Mac use still belongs in the story when no focus session covers
/// it. It is not called a break or productivity, and it never earns goal credit.
struct StoryLooseAppUse: View {
    @ObservedObject var store: SessionStore
    let span: DateInterval
    let seconds: TimeInterval
    let power: PowerContextSummary?
    /// History is read-only for creating sessions; app categories stay editable everywhere.
    var isHistory = false
    /// The day's shared open set drives this row, so Expand all reaches it;
    /// a row shown on its own keeps a flag of its own.
    var isOpen: Bool? = nil
    var onToggle: (() -> Void)? = nil
    @StateObject private var expanded = BoolBox()
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openAppCategories) private var openAppCategories

    private var open: Bool { isOpen ?? expanded.value }

    private var pausedSeconds: TimeInterval { max(0, span.duration - seconds) }

    private func categorySummary(for apps: [AppRank]) -> String? {
        guard !apps.isEmpty else { return nil }
        let groups = AppPurposeGroups.groups(apps) { store.appPurpose($0) }
        return AppPurposeGroups.summary(groups) ?? "Uncategorised"
    }

    var body: some View {
        let insets = StoryStyle.entryInsets(for: density)
        let apps = store.appRanks(within: [span])
        let subtitleParts = [
            Tokens.timeRange(span.start, span.end),
            categorySummary(for: apps),
            pausedSeconds >= 60 ? "\(Tokens.duration(pausedSeconds)) paused" : nil
        ].compactMap { $0 }
        let subtitle = subtitleParts.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if let onToggle {
                    onToggle()
                } else {
                    withAnimation(Tokens.Motion.animation(
                        open ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                        reduceMotion: reduceMotion)) {
                        expanded.value.toggle()
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        Text("App use outside a session").font(Tokens.Typography.label)
                        Text(durations: subtitle)
                            .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                        // No session covers this block, so the Mac's power is
                        // the one fact the story can add to it.
                        if let power {
                            Label(power.headline, systemImage: power.symbolName)
                                .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                    Spacer(minLength: Tokens.Space.s)
                    Text(durations: Tokens.preciseDuration(seconds))
                        .font(Tokens.Typography.body.monospacedDigit())
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption).foregroundStyle(StoryStyle.supportingInk)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(insets)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: StoryStyle.entryRadius))
            .accessibilityLabel("App use outside a session, \(DurationText.spoken(in: subtitle)), \(Tokens.spent(seconds))"
                                + (power.map { ". Power, \($0.spokenSummary)" } ?? ""))
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityHint(open ? "Hide apps used in this stretch" : "Show apps used in this stretch")
            if open {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { _, app in
                        StoryLooseAppRow(store: store, app: app)
                            .hoverHighlight(cornerRadius: Tokens.Radius.mark)
                            .contextMenu {
                                if let openAppCategories {
                                    Button("Change Category in Settings…") {
                                        openAppCategories(app.appName)
                                    }
                                }
                            }
                            .accessibilityActions {
                                if let openAppCategories {
                                    Button("Change Category in Settings…") {
                                        openAppCategories(app.appName)
                                    }
                                }
                            }
                    }
                    if let detail = power?.detail {
                        Text(detail).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                    }
                    if !isHistory && store.canLogLooseAppUse(seconds: seconds) {
                        logAsSessionRow
                    }
                }
                .padding(.horizontal, insets.leading)
                .padding(.bottom, insets.bottom)
            }
        }
        .background(StoryStyle.well.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
    }

    @ViewBuilder private var logAsSessionRow: some View {
        let suggested = store.suggestedLogTarget(for: span)
        let choices = WorkType.startable.filter { !$0.isBreak }
        HStack(spacing: Tokens.Space.s) {
            Button {
                _ = store.logLooseAppUse(span: span, workType: suggested.workType, name: suggested.name)
            } label: {
                Label("Log as \(suggested.workType.displayName)", systemImage: "plus.circle")
                    .font(Tokens.Typography.control)
            }
            .buttonStyle(.bordered)
            .controlSize(Tokens.Zoom.controlSize(.small))
            .help("Record this \(Tokens.preciseDuration(seconds)) stretch as a \(suggested.workType.displayName) session (Undo available)")
            if choices.count > 1 {
                Menu {
                    ForEach(choices, id: \.self) { type in
                        Button {
                            _ = store.logLooseAppUse(span: span, workType: type)
                        } label: {
                            Label(type.displayName, systemImage: type.symbolName)
                        }
                    }
                } label: {
                    Text("Other category")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Log this stretch under another session category")
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Tokens.Space.xs)
    }
}

/// One app inside an expanded outside-session block, with an inline category
/// pill so misclassified or uncategorised apps can be fixed right from Story.
private struct StoryLooseAppRow: View {
    @ObservedObject var store: SessionStore
    let app: AppRank

    var body: some View {
        let purpose = store.appPurpose(app.bundleID)
        let source = store.appPurposeSource(app.bundleID)
        VStack(spacing: Tokens.Space.xs) {
            HStack(spacing: 6.zoomed) {
                AppIcon(bundleID: app.bundleID, size: 14.zoomed, appName: app.appName)
                Text(app.appName).lineLimit(1)
                AppPurposePill(bundleID: app.bundleID, appName: app.appName,
                               purpose: purpose, source: source) { choice in
                    store.setAppPurpose(choice, for: app.bundleID)
                }
                .fixedSize()
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.total))
                    .monospacedDigit().foregroundStyle(StoryStyle.supportingInk)
            }
            .font(Tokens.Typography.body)
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Tokens.Palette.purpose(purpose))
                            .frame(width: geometry.size.width * min(1, max(0, app.share)))
                    }
            }
            .frame(height: 3.zoomed)
        }
        .padding(.vertical, 3.zoomed)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .contentShape(Rectangle())
        .timingTip(app.appName, "\(purpose.displayName) · \(Tokens.preciseDuration(app.total))")
    }
}
