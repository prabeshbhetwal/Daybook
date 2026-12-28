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

/// A read-only app drill-in for the day its source tile shows.
struct StoryAppDetail: View {
    @ObservedObject var store: SessionStore
    let bundleID: String
    /// History's open day; nil is the dashboard's.
    var day: Date?
    let onDismiss: () -> Void
    @State private var showAll = false
    @Environment(\.openAppCategories) private var openAppCategories

    var body: some View {
        let date = day ?? store.selectedDay
        let reading = store.storyAppDay(for: bundleID, on: date)
        let appName = reading?.visits.first?.appName ?? bundleID
        let purpose = store.appPurpose(bundleID)
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.s) {
                AppIcon(bundleID: bundleID, size: 28.zoomed, appName: appName)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                        Text(appName)
                            .lineLimit(1)
                            .help(appName)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        if let reading, !reading.visits.isEmpty {
                            Text(durations: Tokens.preciseDuration(reading.total))
                                .monospacedDigit()
                                .fixedSize()
                                .accessibilityLabel("Total recorded use, \(Tokens.spent(reading.total))")
                        }
                    }
                    .font(Tokens.Typography.heading)
                    Text("\(Tokens.longDate(date)) · \(purpose.displayName)")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                CloseButton(label: "Close app detail", help: "Close App Detail", action: onDismiss)
            }
            if let reading, !reading.visits.isEmpty {
                dayStrip(reading)
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                    figure("\(reading.visits.count)", label: "Visits", spoken: "\(reading.visits.count)")
                    if let longest = reading.longestVisit, let share = reading.shareInFocus {
                        figure(Tokens.preciseDuration(longest), label: "Longest visit", spoken: Tokens.spent(longest))
                        figure(DurationText.percent(share), label: "Share in focus",
                               spoken: DurationText.percent(share, spoken: true),
                               help: "Share of this app’s recorded use during focus, excluding known pauses.")
                    }
                }
                Divider()
                Button(showAll ? "Hide Visits" : "Show All Visits") { showAll.toggle() }
                    .buttonStyle(StoryLinkStyle())
                    .accessibilityValue(showAll ? "Expanded" : "Collapsed")
                if showAll { visitList(reading.visits) }
            } else {
                Text("No app use was recorded on this day.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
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
        .padding(Tokens.Space.l)
        .frame(width: 380.zoomed)
        .background(StoryStyle.card)
        .onExitCommand(perform: onDismiss)
    }

    private func dayStrip(_ reading: StoryAppDay) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            lane("App visits") { width in
                ForEach(reading.visits) { visit in
                    Mark(interval: DateInterval(start: visit.start, end: visit.end), reading: reading,
                         title: "Recorded visit", ink: Tokens.Palette.appUse, width: width)
                }
            }
            lane("Focus sessions") { width in
                ForEach(reading.focus, id: \.self) { interval in
                    Mark(interval: interval, reading: reading, title: "During focus",
                         ink: StoryStyle.supportingInk, width: width, outlined: true)
                }
            }
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ForEach(reading.ticks, id: \.self) { date in
                        let label = hourLabel(date, in: reading)
                        if date == reading.strip.start {
                            Text(label).fixedSize()
                        } else if date == reading.strip.end {
                            Text(label).fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            Text(label).fixedSize()
                                .position(x: proxy.size.width * reading.fraction(at: date), y: proxy.size.height / 2)
                        }
                    }
                }
            }
            .frame(height: 14.zoomed)
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App visits and focus sessions, \(Tokens.timeRange(reading.strip.start, reading.strip.end))")
    }

    private func hourLabel(_ date: Date, in reading: StoryAppDay) -> String {
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: date)
        let clock = minute == 0 ? DateFormats.hourLabel(date) : DateFormats.clockTime(date)
        let zone = calendar.timeZone
        let repeats = reading.ticks.contains {
            $0 != date && calendar.isDate($0, inSameDayAs: date)
                && calendar.component(.hour, from: $0) == calendar.component(.hour, from: date)
                && calendar.component(.minute, from: $0) == minute
                && zone.secondsFromGMT(for: $0) != zone.secondsFromGMT(for: date)
        }
        return repeats ? clock + (zone.abbreviation(for: date).map { " " + $0 } ?? "") : clock
    }

    private func lane<Marks: View>(_ label: String, @ViewBuilder marks: @escaping (CGFloat) -> Marks) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(label)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                        .fill(StoryStyle.well)
                        .accessibilityHidden(true)
                    marks(proxy.size.width)
                }
            }
            .frame(height: 13.zoomed)
        }
    }

    private struct Mark: View {
        let interval: DateInterval
        let reading: StoryAppDay
        let title: String
        let ink: Color
        let width: CGFloat
        var outlined = false

        var body: some View {
            let start = width * reading.fraction(at: interval.start)
            let end = width * reading.fraction(at: interval.end)
            let shape = RoundedRectangle(cornerRadius: Tokens.Radius.bar)
            let range = timeRange
            return Group {
                if outlined {
                    shape.fill(ink.opacity(0.12))
                        .overlay(shape.strokeBorder(ink, lineWidth: 1))
                } else {
                    shape.fill(ink)
                }
            }
            .frame(width: max(1, end - start))
            .contentShape(Rectangle())
            .offset(x: min(start, max(0, width - 1)))
            .help("\(title) · \(range)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(range)")
        }

        private var timeRange: String {
            if reading.bounds.duration == 24 * 3_600 {
                return Tokens.timeRange(interval.start, interval.end)
            }
            let zone = TimeZone.current
            func label(_ date: Date) -> String {
                DateFormats.clockTime(date) + (zone.abbreviation(for: date).map { " " + $0 } ?? "")
            }
            return "\(label(interval.start)) – \(label(interval.end))"
        }
    }

    private func figure(_ value: String, label: String, spoken: String, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(durations: value)
                .font(Tokens.Typography.heading.monospacedDigit())
            Text(label)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help ?? "\(label) · \(value)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spoken)
    }

    private func visitList(_ visits: [AppUsageSession]) -> some View {
        ScrollView {
            LazyVStack(spacing: Tokens.Space.s) {
                ForEach(visits) { visit in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Tokens.timeRange(visit.start, visit.end))
                        Spacer(minLength: Tokens.Space.s)
                        Text(durations: Tokens.preciseDuration(visit.seconds)).monospacedDigit()
                    }
                    .font(Tokens.Typography.body)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(height: min(260.zoomed, CGFloat(min(visits.count, store.menuSessionCount)) * 23.zoomed))
        .accessibilityLabel("Recorded visits, newest first")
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
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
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
                    StoryRowDuration(text: Tokens.preciseDuration(seconds), isOpen: open)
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
        .background(StoryStyle.quietCard,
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
