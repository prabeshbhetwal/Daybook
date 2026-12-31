import SwiftUI

/// History's rail while a search runs: about the matches, never about the
/// period the tree had open. A picked app gets its own tiles: how its time
/// splits around sessions, when in the day it falls, what ran beside it and
/// which categories it shows up in.
struct HistorySearchRail: View {
    @ObservedObject var store: SessionStore
    let navigation: MainWindowModel
    let entries: [JournalEntry]
    let lens: HistoryAppLens?

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("searchRail.body", store: store)
        #endif
        if let lens, let bundleID = store.historyFilter.appBundleID {
            let name = store.historyAppName(for: bundleID)
            splitTile(lens, name: name)
            rhythmTile(lens, name: name)
            if !lens.alongside.isEmpty {
                StoryTile(title: "Alongside it", trailing: "same sessions") {
                    ForEach(Array(lens.alongside.prefix(4).enumerated()), id: \.element.id) { _, app in
                        StoryAppRow(app: app, onOpen: {
                            store.setHistoryApp(app.bundleID)
                        })
                    }
                }
            }
            categoryTile(lens)
        } else {
            let apps = store.historySearchApps()
            if !apps.isEmpty {
                StoryTile(title: "Apps in these sessions", trailing: apps.count == 1 ? "1 app" : "\(apps.count) apps") {
                    ForEach(Array(apps.prefix(4).enumerated()), id: \.element.id) { _, app in
                        StoryAppRow(app: app, onOpen: {
                            store.setHistoryApp(app.bundleID)
                        })
                    }
                }
            }
            bestDayTile
        }
    }

    /// The app's whole record in two parts that add up to the figure.
    private func splitTile(_ lens: HistoryAppLens, name: String) -> some View {
        let inside = StoryRailFigures.minutes(lens.inSession)
        let outside = StoryRailFigures.minutes(lens.outsideTotal)
        let parts = HistorySearchText.lensParts(lens)
        let colour = Tokens.Palette.appUse
        return StoryTile(title: name, trailing: "All time") {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(durations: parts.total)
                    .font(Tokens.Typography.heading.monospacedDigit())
                Text("recorded app use")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if inside + outside > 0 {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        Rectangle().fill(colour)
                            .frame(width: geometry.size.width * Double(inside) / Double(inside + outside))
                            .help("In a session · \(parts.inside)")
                        Rectangle().fill(colour.opacity(0.42))
                            .help("Outside sessions · \(parts.outside)")
                    }
                }
                .frame(height: 7.zoomed)
                .clipShape(Capsule())
                .accessibilityHidden(true)
            }
            legendRow(colour, "In a session", parts.inside)
            legendRow(colour.opacity(0.42), "Outside sessions", parts.outside)
            note(HistoryAppLensText.recent(lens, today: store.now()))
            if let legacy = HistoryAppLensText.legacyNote(lens) { note(legacy) }
        }
    }

    /// When in the day the app was in front, summed over the whole record.
    private func rhythmTile(_ lens: HistoryAppLens, name: String) -> some View {
        let calendar = Calendar.current
        let hours = Rhythm.clockHours(app: (lens.bundleID, name), calendar: calendar) {
            lens.hoursInSession[$0] + lens.hoursOutside[$0]
        }
        let peak = Rhythm.peakLabel(hours) { HistoryHours.label(calendar.component(.hour, from: $0)) }
        return StoryTile(title: "Rhythm", trailing: "by hour") {
            RhythmChart(hours: hours, height: 54.zoomed, compactLabels: true)
            if let peak {
                Text("Most use: \(peak).")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The app's time in sessions of each category, adding up to its time in
    /// sessions, and how many listed sessions each holds.
    @ViewBuilder private func categoryTile(_ lens: HistoryAppLens) -> some View {
        let rows = Self.categoryTimes(lens)
        if !rows.isEmpty, lens.inSession > 0 {
            let counts = Dictionary(uniqueKeysWithValues: Self.categoryCounts(lens).map { ($0.key, $0.value) })
            StoryTile(title: "Time in sessions by category", trailing: nil) {
                // Read here, not in the reader's closure, so a zoom change draws the bar again.
                let gap = 2.zoomed
                GeometryReader { geometry in
                    let usable = max(0, geometry.size.width - gap * CGFloat(max(0, rows.count - 1)))
                    HStack(spacing: gap) {
                        ForEach(Array(rows.enumerated()), id: \.element.key) { index, entry in
                            let share = entry.value / lens.inSession
                            Rectangle().fill(Tokens.Palette.workType(entry.key))
                                .partPattern(index)
                                .clipped()
                                .frame(width: max(gap, usable * share))
                                .help("\(entry.key.displayName) · \(HistorySearchText.lensFigure(entry.value, in: lens)) (\(DurationText.percent(share)))")
                        }
                    }
                }
                .frame(height: 7.zoomed)
                .clipShape(Capsule())
                .accessibilityHidden(true)
                ForEach(Array(rows.enumerated()), id: \.element.key) { index, entry in
                    let count = counts[entry.key] ?? 0
                    legendRow(Tokens.Palette.workType(entry.key), entry.key.displayName,
                              HistorySearchText.lensFigure(entry.value, in: lens) + " · "
                                + (count == 0 ? "in passing" : count == 1 ? "1 session" : "\(count) sessions"),
                              pattern: index)
                }
            }
        }
    }

    /// The app's time in sessions per category, most first.
    static func categoryTimes(_ lens: HistoryAppLens) -> [(key: WorkType, value: TimeInterval)] {
        lens.inSessionByType.filter { $0.value > 0 }.sorted { left, right in
            left.value == right.value ? left.key.displayName < right.key.displayName : left.value > right.value
        }
    }

    /// Sessions per category, most first.
    static func categoryCounts(_ lens: HistoryAppLens) -> [(key: WorkType, value: Int)] {
        var counts: [WorkType: Int] = [:]
        for use in lens.sessions { counts[use.workType, default: 0] += 1 }
        return counts.sorted { left, right in
            left.value == right.value ? left.key.displayName < right.key.displayName : left.value > right.value
        }
    }

    /// The day the matches held the most focus, when there is more than one.
    @ViewBuilder private var bestDayTile: some View {
        let days = entries.compactMap { entry -> JournalDay? in
            if case .day(let day) = entry, day.focused > 0 { return day } else { return nil }
        }
        if days.count > 1, let best = days.max(by: { $0.focused < $1.focused }) {
            let dateTitle = DateFormats.longDate(best.date, in: store.periodCalendar.timeZone)
            StoryTile(title: "Best day", trailing: nil) {
                Button {
                    navigation.revealHistory(target: JournalEntry.dayID(best.date), focus: nil)
                } label: {
                    HStack(alignment: .center, spacing: Tokens.Space.s) {
                        VStack(alignment: .leading, spacing: 2.zoomed) {
                            Text(dateTitle)
                                .font(Tokens.Typography.heading)
                            Text(durations: "\(Tokens.duration(best.focused)) focused")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                        Spacer(minLength: Tokens.Space.xs)
                        Image(systemName: "chevron.right")
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: AccessibilityMetrics.minimumTargetSize, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                .help("Jump to \(dateTitle) in results")
                .accessibilityHint("Scrolls to this day in the search results")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(durations: text)
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func legendRow(_ colour: Color, _ label: String, _ value: String, pattern: Int = 0) -> some View {
        HStack(spacing: Tokens.Space.s) {
            RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous).fill(colour)
                .partPattern(pattern)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous))
                .frame(width: 10.zoomed, height: 10.zoomed)
            Text(label).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
            Spacer(minLength: Tokens.Space.xs)
            Text(durations: value)
                .font(Tokens.Typography.label.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(in: "\(label), \(value)"))
    }
}
