import SwiftUI

/// One session a search found, as a card on the spine: what, which category,
/// how long and when. Under a picked app it shows where that app was in
/// front and its share of the session; under a search, the session's apps
/// as one bar and the note line that matched.
struct HistorySessionRow: View {
    let session: DaySession
    /// The day this card lists the session under.
    let day: Date
    /// The session's apps, busiest first.
    let apps: [AppRank]
    let note: String?
    /// The picked app's use in this session, when an app is the filter.
    var use: HistoryAppLens.SessionUse?
    var appName: String?
    var bundleID: String?
    let isSelected: Bool
    var isKeyboardFocused: Bool = false
    let onSelect: () -> Void
    var onOpenDay: (() -> Void)? = nil
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.openSessionReport) private var openSessionReport

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("sessionRow.body")
        #endif
        HistorySpineItem(time: Tokens.timeOfDayOnly(session.start),
                         dot: .filled(Tokens.Palette.workType(session.workType))) {
            Button(action: onSelect) { card }
                .buttonStyle(StoryPressStyle(hovers: false, cornerRadius: StoryStyle.entryRadius))
                .padding(.bottom, Tokens.Space.s)
                // The label replaces what the button shows; ignoring its
                // children as well took the button's press with them.
                .accessibilityLabel(Self.spokenLabel(session))
                .accessibilityValue(DurationText.spoken(in: spokenDetail))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .contextMenu {
                    Button(isSelected ? "Hide Session Details" : "Inspect Session") { onSelect() }
                    if let onOpenDay {
                        Button("Open Day in History") { onOpenDay() }
                    }
                    if let openSessionReport {
                        Button("See Full Report") { openSessionReport(session) }
                    }
                }
        }
        .id(HistorySessionPick(thread: session.threadID, day: day).scrollID)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(session.workType.sessionTitle(named: session.name))
                    .font(Tokens.Typography.rowTitle)
                    .lineLimit(1)
                    .help(session.workType.sessionTitle(named: session.name))
                // An unnamed session's title is its category already.
                if !session.name.isEmpty { WorkTypeChip(workType: session.workType) }
                Spacer(minLength: Tokens.Space.s)
                Text(durations: session.isRunning ? "in progress" : Tokens.duration(session.worked))
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                Image(systemName: "chevron.right")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            Text(subline)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(2)
                .help(subline)
            if let lanes = Tokens.laneSplit(worked: session.worked, agent: session.agent, together: session.together) {
                Text(durations: lanes)
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if let note, !note.isEmpty {
                Text("“\(note)”")
                    .font(Tokens.Typography.body)
                    .lineLimit(2)
                    .help(note)
            }
            if let use {
                lensDetail(use)
            } else if !apps.isEmpty {
                appMix
            }
        }
        .padding(StoryStyle.entryInsets(for: density))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoverHighlight(cornerRadius: StoryStyle.entryRadius)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous)
            .strokeBorder(isSelected ? Tokens.Colour.focus.opacity(0.55) : Tokens.Colour.line,
                          lineWidth: isSelected ? 1.5.zoomed : 1))
        .keyboardFocusRing(isKeyboardFocused, cornerRadius: StoryStyle.entryRadius)
        .contentShape(Rectangle())
    }

    /// `1:54 am – 3:13 am · mostly Dia, with Gemini and ChatGPT`. Under a
    /// picked app the list leaves that app out: the card says it below.
    private var subline: String {
        let range = Tokens.timeRange(session.start, session.end)
        guard use != nil else { return range }
        let others = apps.filter { $0.bundleID != bundleID && $0.total >= 60 }
        guard let first = others.first else { return range }
        let rest = others.dropFirst().prefix(2).map(\.appName)
        if first.share > 0.5 {
            return range + " · mostly \(first.appName)" + (rest.isEmpty ? "" : ", with \(Self.list(rest))")
        }
        return range + " · with \(Self.list(others.prefix(3).map(\.appName)))"
    }

    /// Where the app was in front along the session, and its share of it.
    private func lensDetail(_ use: HistoryAppLens.SessionUse) -> some View {
        let share = DurationText.percent(use.share)
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HistoryAppMomentsBar(use: use)
                .padding(.top, Tokens.Space.s)
            HStack(spacing: Tokens.Space.s) {
                Text(Tokens.timeOfDayOnly(use.span.start))
                    .fixedSize()
                Spacer(minLength: Tokens.Space.xs)
                if let first = use.moments.first, let last = use.moments.last {
                    let frontLine = (appName.map { "\($0) in front " } ?? "In front ")
                        + Tokens.timeRange(first.start, last.end)
                    Text(frontLine)
                        .lineLimit(1)
                        .help(frontLine)
                }
                Spacer(minLength: Tokens.Space.xs)
                Text(Tokens.timeOfDayOnly(use.span.end))
                    .fixedSize()
            }
            .font(Tokens.Typography.caption.monospacedDigit())
            .foregroundStyle(StoryStyle.supportingInk)
            HStack(spacing: Tokens.Space.s) {
                if let bundleID { AppIcon(bundleID: bundleID, size: 16.zoomed, appName: appName ?? "") }
                Text(durations: Self.figure(use.seconds))
                    .font(Tokens.Typography.label)
                Text("of this session · \(share)")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(.top, Tokens.Space.xs)
        }
    }

    /// The session's apps as one bar: the three busiest, then the rest.
    private var appMix: some View {
        let top = Array(apps.prefix(3))
        let restShare = max(0, 1 - top.reduce(0) { $0 + $1.share })
        let hasRest = restShare > 0.005
        let segmentCount = top.count + (hasRest ? 1 : 0)
        // Read here, not in the reader's closure, so a zoom change draws the bar again.
        let gap = 2.zoomed
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            GeometryReader { geometry in
                let usable = max(0, geometry.size.width - gap * CGFloat(max(0, segmentCount - 1)))
                HStack(spacing: gap) {
                    ForEach(top) { app in
                        Rectangle().fill(Tokens.Palette.appUse)
                            .frame(width: max(gap, usable * app.share))
                            .help("\(app.appName) · \(Self.percent(app.share))")
                    }
                    if hasRest {
                        Rectangle().fill(Tokens.Palette.untracked.opacity(0.5))
                            .frame(maxWidth: .infinity)
                            .help("Others · \(Self.percent(restShare))")
                    }
                }
            }
            .frame(height: 7.zoomed)
            .clipShape(Capsule())
            .padding(.top, Tokens.Space.s)
            .accessibilityHidden(true)
            // Wraps rather than truncates when the names run past the card.
            ChipFlow(spacing: Tokens.Space.m) {
                ForEach(top) { app in
                    legend("\(app.appName) \(Self.percent(app.share))") {
                        AppIcon(bundleID: app.bundleID, size: 12.zoomed, appName: app.appName)
                    }
                }
                if hasRest {
                    legend("Others \(Self.percent(restShare))") {
                        RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                            .fill(Tokens.Palette.untracked.opacity(0.5))
                            .frame(width: 9.zoomed, height: 9.zoomed)
                    }
                }
            }
        }
    }

    /// Every app is one blue in the bar, so its key carries its own icon.
    private func legend<Mark: View>(_ label: String, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            mark()
            Text(label)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
                .help(label)
        }
    }

    private var spokenDetail: String {
        if let use, let appName {
            return "\(appName) \(Self.figure(use.seconds)) of this session"
        }
        return Self.detail(apps: apps.map(\.appName), note: note) ?? ""
    }

    /// Whole minutes, or seconds under one: a 45-second visit is not `0m`.
    static func figure(_ seconds: TimeInterval) -> String {
        seconds >= 60 ? Tokens.duration(seconds) : Tokens.preciseDuration(seconds)
    }

    static func percent(_ share: Double) -> String { DurationText.percent(share) }

    /// `Dia`, `Dia and Gemini`, `Dia, Gemini and ChatGPT`.
    static func list(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// `8:30 am – 11:35 am, Refactor, Deep work, 2 hours 5 minutes`.
    static func spokenLabel(_ session: DaySession) -> String {
        var parts = [Tokens.timeRange(session.start, session.end)]
        if !session.name.isEmpty { parts.append(session.name) }
        parts.append(session.workType.displayName)
        parts.append(session.isRunning ? "in progress" : Tokens.spent(session.worked))
        if let lanes = Tokens.laneSplit(worked: session.worked, agent: session.agent, together: session.together) {
            parts.append(DurationText.spoken(in: lanes.replacingOccurrences(of: "<", with: "less than ")))
        }
        return parts.joined(separator: ", ")
    }

    /// `Xcode, Terminal, Safari · “fixed the parser”`.
    static func detail(apps: [String], note: String?) -> String? {
        var parts: [String] = []
        if !apps.isEmpty { parts.append(apps.prefix(3).joined(separator: ", ")) }
        if let note, !note.isEmpty { parts.append("“\(note)”") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
