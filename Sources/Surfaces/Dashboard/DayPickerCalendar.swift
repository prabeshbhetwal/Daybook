import SwiftUI
import AppKit

/// What a day amounted to, for the calendar to show under its number — the way
/// a flight calendar shows a fare under each date.
struct DayFacts: Equatable {
    var tracked: TimeInterval = 0
    var focused: TimeInterval = 0
    var sessions: Int = 0
    /// Nil lets gallery fixtures retain their declared focused tint; live store
    /// facts provide the stricter focused-active goal credit explicitly.
    var goalAchieved: TimeInterval? = nil

    /// Anything at all on record. A session logged with app recording off,
    /// or added by hand, has focus and no tracked time.
    var isActive: Bool { tracked > 0 || focused > 0 || sessions > 0 }

    /// What the day holds, in the order it is read. `length` words a duration
    /// for the eye or for the ear.
    func recorded(_ length: (TimeInterval) -> String) -> [String] {
        guard isActive else { return ["nothing recorded"] }
        var parts: [String] = []
        if focused > 0 { parts.append("\(length(focused)) focused") }
        parts.append(tracked > 0 ? "\(length(tracked)) at the Mac" : "app use not recorded")
        if sessions > 0 { parts.append(sessions == 1 ? "1 session" : "\(sessions) sessions") }
        return parts
    }
}

/// The month that is showing, its keyboard-focused day, and its facts.
private final class MonthBox: ObservableObject {
    @Published var month: Date
    @Published var focusedDay: Date
    @Published var facts: [Date: DayFacts] = [:]
    init(month: Date, focusedDay: Date) {
        self.month = month
        self.focusedDay = focusedDay
    }
}

/// A month grid for picking a day, readable at a glance: under each date sits
/// that day's focused time, a tick marks a met goal, and the header sums the
/// month. Hover a day for the rest. Days in the future, or before anything was
/// recorded, cannot be picked.
struct DayPickerCalendar: View {
    let selected: Date
    let earliest: Date?
    let goal: TimeInterval
    /// Facts per day for the month containing the date, keyed by start of
    /// day. Called when the shown month changes, never per cell.
    let facts: (Date) -> [Date: DayFacts]
    let onPick: (Date) -> Void

    @StateObject private var shown: MonthBox
    @StateObject private var hover = HoverBox()
    @FocusState private var gridFocused: Bool
    @Environment(\.rendersStill) private var rendersStill
    /// The store's `periodCalendar`, so the months it pages through are the
    /// ones History and Review name.
    private let calendar: Calendar

    init(selected: Date, earliest: Date?, goal: TimeInterval,
         calendar: Calendar,
         facts: @escaping (Date) -> [Date: DayFacts],
         onPick: @escaping (Date) -> Void) {
        self.selected = selected
        self.earliest = earliest
        self.goal = goal
        self.calendar = calendar
        self.facts = facts
        self.onPick = onPick
        let start = calendar.startOfDay(for: selected)
        _shown = StateObject(wrappedValue: MonthBox(month: start, focusedDay: start))
    }

    private func pick(_ day: Date) { onPick(day) }

    private var cellWidth: CGFloat { 44.zoomed }
    private var cellHeight: CGFloat { 46.zoomed }
    private var gap: CGFloat { Tokens.Space.xs }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            header
            weekdays
            grid
            legend
        }
        .padding(Tokens.Space.l)
        .frame(width: cellWidth * 7 + gap * 6 + Tokens.Space.l * 2)
        .overlay(alignment: .topLeading) {
            // A zero-size target can leave keyboard focus on another control.
            Color.clear
                .frame(width: 1, height: 1)
                .focusable()
                .focusEffectDisabled()
                .allowsHitTesting(false)
                .focused($gridFocused)
                .accessibilityHidden(true)
        }
        .onMoveCommand { direction in
            switch direction {
            case .left: moveFocus(by: -1)
            case .right: moveFocus(by: 1)
            case .up: moveFocus(by: -7)
            case .down: moveFocus(by: 7)
            @unknown default: break
            }
        }
        .onCommand(#selector(NSStandardKeyBindingResponding.insertNewline(_:))) {
            let key = calendar.startOfDay(for: shown.focusedDay)
            if isPickable(key) { pick(key) }
        }
        .onAppear {
            load()
            if !rendersStill {
                DispatchQueue.main.async { gridFocused = true }
            }
        }
        .onChange(of: shown.month) { load() }
    }

    // MARK: - Header: the month, summed

    private var header: some View {
        let today = calendar.startOfDay(for: Date())
        let isCurrentMonth = calendar.isDate(shown.month, equalTo: today, toGranularity: .month)
        let canPrev = canStep(-1)
        let canNext = canStep(1)
        let prevHelp = canPrev ? "Previous Month" : "No earlier recorded months"
        let nextHelp = canNext ? "Next Month" : "Already on this month"
        return HStack(alignment: .top, spacing: Tokens.Space.s) {
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text(monthTitle)
                    .font(Tokens.Typography.heading)
                    .contentTransition(.numericText())
                Text(durations: monthSummary)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    // Three facts in a narrow popover: one line cut the goal
                    // count, which is the one worth reading.
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Tokens.Space.s)
            if !calendar.isDate(selected, inSameDayAs: today) || !isCurrentMonth {
                Button("Today") {
                    shown.month = today
                    shown.focusedDay = today
                    pick(today)
                }
                    .buttonStyle(StoryLinkStyle())
                    .help("Jump to today")
                    .accessibilityLabel("Jump to today")
            }
            Group {
                IconButton(systemImage: "chevron.left", help: prevHelp, label: "Previous Month") { step(-1) }
                    .disabled(!canPrev)
            }
            .help(prevHelp)
            Group {
                IconButton(systemImage: "chevron.right", help: nextHelp, label: "Next Month") { step(1) }
                    .disabled(!canNext)
            }
            .help(nextHelp)
        }
    }

    private var monthTitle: String {
        HistoryMonthHeader.title(shown.month, in: calendar.timeZone)
    }

    /// `11 active days · 38h 56m focused · goal met 4×`, or a plain empty line.
    private var monthSummary: String {
        let days = shown.facts.values
        let active = days.filter(\.isActive).count
        guard active > 0 else { return "Nothing recorded this month" }
        let focused = days.reduce(0) { $0 + $1.focused }
        let met = days.filter(metGoal).count
        var parts = [active == 1 ? "1 active day" : "\(active) active days",
                     "\(Tokens.duration(focused)) focused"]
        // Kept on one line when the summary wraps: "goal" alone reads as a fact.
        if met > 0 { parts.append("goal\u{00A0}met\u{00A0}\(met)×") }
        return parts.joined(separator: " · ")
    }

    /// Goal credit when the day has it, otherwise focused time, against the
    /// daily goal. The same test the tick and the month's count use.
    private func metGoal(_ facts: DayFacts) -> Bool {
        goal > 0 && (facts.goalAchieved ?? facts.focused) >= goal
    }

    private func step(_ months: Int) {
        guard canStep(months),
              let next = calendar.date(byAdding: .month, value: months, to: shown.month) else { return }
        shown.month = next
        if let monthInterval = calendar.dateInterval(of: .month, for: next) {
            let candidate = clampedPickable(calendar.startOfDay(for: monthInterval.start))
            shown.focusedDay = candidate
        }
    }

    private func isPickable(_ day: Date) -> Bool {
        let key = calendar.startOfDay(for: day)
        let today = calendar.startOfDay(for: Date())
        if key > today { return false }
        if let earliest, key < calendar.startOfDay(for: earliest) { return false }
        return true
    }

    private func clampedPickable(_ day: Date) -> Date {
        let key = calendar.startOfDay(for: day)
        let today = calendar.startOfDay(for: Date())
        let lower = earliest.map { calendar.startOfDay(for: $0) }
        if key > today { return today }
        if let lower, key < lower { return lower }
        return key
    }

    private func moveFocus(by days: Int) {
        guard let candidate = calendar.date(byAdding: .day, value: days, to: shown.focusedDay) else { return }
        let target = clampedPickable(candidate)
        shown.focusedDay = target
        if !calendar.isDate(target, equalTo: shown.month, toGranularity: .month) {
            shown.month = target
            load()
        }
        let dayFacts = shown.facts[target] ?? DayFacts()
        Announcement.post(dateAccessibilityLabel(target, dayFacts, pickable: true,
                                                 isToday: calendar.isDateInToday(target)))
    }

    /// Back only as far as the first recorded month; forward only to this one.
    private func canStep(_ months: Int) -> Bool {
        guard let next = calendar.date(byAdding: .month, value: months, to: shown.month) else { return false }
        if months > 0 {
            return calendar.compare(next, to: Date(), toGranularity: .month) != .orderedDescending
        }
        guard let earliest else { return true }
        return calendar.compare(next, to: earliest, toGranularity: .month) != .orderedAscending
    }

    // MARK: - Grid

    /// Two letters each — "Mo Tu We" — so the columns read evenly.
    private var weekdaySymbols: [String] {
        let symbols = calendar.shortStandaloneWeekdaySymbols.map { String($0.prefix(2)) }
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private var weekdays: some View {
        HStack(spacing: gap) {
            ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(width: cellWidth)
            }
        }
        .accessibilityHidden(true)
    }

    /// The month's days laid into six weeks, nil for blanks, so the popover
    /// keeps one height from month to month.
    private var weeks: [[Date?]] {
        guard let interval = calendar.dateInterval(of: .month, for: shown.month),
              let dayCount = calendar.range(of: .day, in: .month, for: shown.month)?.count
        else { return [] }
        let firstWeekday = calendar.component(.weekday, from: interval.start)
        let lead = (firstWeekday - calendar.firstWeekday + 7) % 7
        var days: [Date?] = Array(repeating: nil, count: lead)
        for offset in 0..<dayCount {
            days.append(calendar.date(byAdding: .day, value: offset, to: interval.start))
        }
        while days.count < 42 { days.append(nil) }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<$0 + 7]) }
    }

    private var grid: some View {
        VStack(spacing: gap) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: gap) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        if let day {
                            dayCell(day)
                        } else {
                            Color.clear.frame(width: cellWidth, height: cellHeight)
                        }
                    }
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let key = calendar.startOfDay(for: day)
        let facts = shown.facts[key] ?? DayFacts()
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let isFocused = gridFocused && calendar.isDate(day, inSameDayAs: shown.focusedDay)
        let isToday = calendar.isDateInToday(day)
        let tooLate = key > calendar.startOfDay(for: Date())
        let tooEarly = earliest.map { key < calendar.startOfDay(for: $0) } ?? false
        let pickable = !tooLate && !tooEarly
        let hovered = hover.id == key.description
        let met = pickable && metGoal(facts)
        let help = helpText(day, facts, tooLate: tooLate, tooEarly: tooEarly)

        return Group {
            Button { if pickable { pick(day) } } label: {
                VStack(spacing: 2.zoomed) {
                    Text("\(calendar.component(.day, from: day))")
                        .font(Tokens.Typography.control
                            .weight(isToday || isSelected ? .semibold : .regular)
                            .monospacedDigit())
                        .foregroundStyle(isSelected ? AnyShapeStyle(Tokens.Colour.onFocus)
                                         : !pickable ? AnyShapeStyle(.quaternary) // ink: quiet, a day that cannot be picked
                                         : isToday ? AnyShapeStyle(Tokens.Colour.focus)
                                         : AnyShapeStyle(.primary))
                    // The day at a glance: its focused time, or a quiet dot for a
                    // day at the Mac with no session, or nothing at all.
                    Text(!pickable ? " "
                         : facts.focused > 0 ? Tokens.duration(facts.focused)
                         : facts.tracked > 0 ? "·" : " ")
                        .font(Tokens.Typography.microFigure)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Tokens.Colour.onFocus)
                                         : AnyShapeStyle(StoryStyle.supportingInk))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityHidden(true)
                }
                .frame(width: cellWidth, height: cellHeight)
                .background(isSelected ? AnyShapeStyle(Tokens.Colour.focus) : AnyShapeStyle(Color.clear),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                        .fill(hovered && pickable && !isSelected ? Tokens.Colour.hover : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                        .strokeBorder(Tokens.Colour.focus.opacity(isToday && !isSelected ? 0.7 : 0),
                                      lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    if met {
                        Image(systemName: "checkmark")
                            .font(Tokens.Typography.micro)
                            .foregroundStyle(isSelected ? AnyShapeStyle(Tokens.Colour.onFocus)
                                                        : AnyShapeStyle(StoryStyle.focus))
                            .padding(Tokens.Space.xs)
                            .accessibilityHidden(true)
                    }
                }
                .keyboardFocusRing(isFocused, cornerRadius: Tokens.Radius.nested)
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested))
            }
            .buttonStyle(StoryPressStyle())
            .disabled(!pickable)
            .onHover { inside in
                if inside {
                    hover.id = key.description
                } else if hover.id == key.description {
                    hover.id = nil
                }
            }
            .accessibilityLabel(dateAccessibilityLabel(day, facts, pickable: pickable,
                                                       isToday: isToday))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .help(help)
    }

    /// `Tue 19 Aug · 3h 20m focused · 5h 10m at the Mac · 2 sessions`.
    private func helpText(_ day: Date, _ facts: DayFacts, tooLate: Bool, tooEarly: Bool) -> String {
        if tooLate { return "\(Tokens.dayLabel(day)) · future date" }
        if tooEarly {
            if let earliest {
                return "\(Tokens.dayLabel(day)) · before your first recorded day (\(Tokens.dayLabel(earliest)))"
            }
            return "\(Tokens.dayLabel(day)) · unavailable"
        }
        var parts = [Tokens.dayLabel(day)] + facts.recorded { Tokens.duration($0) }
        guard facts.isActive else { return parts.joined(separator: " · ") }
        if let credit = goalCredit(facts) {
            parts.append("\(Tokens.duration(credit)) towards the goal")
        }
        if metGoal(facts) { parts.append("goal met") }
        return parts.joined(separator: " · ")
    }

    /// Goal credit, but only when it differs from focused time: goal credit
    /// counts only focus with hands-on app use, so the two can disagree.
    private func goalCredit(_ facts: DayFacts) -> TimeInterval? {
        guard goal > 0, let credit = facts.goalAchieved,
              abs(credit - facts.focused) >= 60 else { return nil }
        return credit
    }

    private func dateAccessibilityLabel(_ day: Date, _ facts: DayFacts,
                                        pickable: Bool, isToday: Bool) -> String {
        guard pickable else { return "\(Tokens.longDate(day)), unavailable" }
        // The selected trait says "selected"; saying it twice was noise.
        var parts = [Tokens.longDate(day)]
        if isToday { parts.append("today") }
        parts += facts.recorded { Tokens.spent($0) }
        if facts.isActive {
            if let credit = goalCredit(facts) {
                parts.append("\(Tokens.spent(credit)) counted towards the goal")
            }
            if metGoal(facts) { parts.append("goal met") }
        }
        return parts.joined(separator: ", ")
    }

    private var legend: some View {
        Text("Number: focused time. Dot: at the Mac, no session. Tick: goal met.")
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func load() {
        shown.facts = facts(shown.month)
    }
}
