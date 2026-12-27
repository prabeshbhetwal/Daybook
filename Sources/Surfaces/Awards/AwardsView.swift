import SwiftUI

/// One award: a badge, what it is, and the evidence that earned it. The method
/// sits behind a disclosure, so the card reads in a glance and still answers a
/// reader who wants to know exactly what was measured.
struct AwardCard: View {
    let award: Award
    @StateObject private var expanded = BoolBox()

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.m) {
                badge
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(award.title)
                        .font(Tokens.Typography.rowTitle)
                        .foregroundStyle(award.isEarned ? AnyShapeStyle(.primary)
                                                        : AnyShapeStyle(StoryStyle.supportingInk))
                    // In words as well as in the badge's fill, which is the
                    // only difference someone who cannot tell the colours
                    // apart would otherwise have.
                    Text(award.isEarned ? "Earned" : "Not yet")
                        .font(award.isEarned ? Tokens.Typography.label : Tokens.Typography.body)
                        .foregroundStyle(award.isEarned ? AnyShapeStyle(StoryStyle.successInk)
                                                        : AnyShapeStyle(StoryStyle.supportingInk))
                        // The card's own label already says it.
                        .accessibilityHidden(true)
                    Text(award.detail)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            // Cards in a row share its height, and their disclosures its foot.
            .frame(maxHeight: .infinity, alignment: .top)
            StoryDisclosure(title: "How this is measured",
                            isExpanded: Binding(get: { expanded.value }, set: { expanded.value = $0 }),
                            isQuiet: true) {
                Text(award.method)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
            .strokeBorder(Tokens.Colour.line))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(award.title), "
                            + (award.isEarned ? "earned" : "not earned yet")
                            + ", \(award.detail)")
    }

    /// Earned badges fill with the focus colour and an on-focus glyph, a pairing
    /// that holds its contrast in both appearances; an unearned one stays a quiet
    /// well, so the difference is visible without reading a word. The old
    /// per-award palette colours put white at 2.0 to 2.8:1, and red read as an
    /// alarm on a reward.
    @ViewBuilder private var badge: some View {
        ZStack {
            Circle()
                .fill(award.isEarned ? AnyShapeStyle(Tokens.Colour.focus)
                                     : AnyShapeStyle(Tokens.Colour.elevated))
            Image(systemName: award.isEarned ? award.symbolName : "circle.dotted")
                .font(Tokens.Typography.heading)
                .foregroundStyle(award.isEarned ? AnyShapeStyle(Tokens.Colour.onFocus)
                                                : AnyShapeStyle(StoryStyle.supportingInk))
        }
        .frame(width: 44.zoomed, height: 44.zoomed)
        .accessibilityHidden(true)
    }
}

/// Awards and the streak, in one quiet canvas. Nothing here interrupts a
/// session: it is somewhere the user comes and finds, and every figure is a
/// fact the local record already holds.
struct AwardsView: View {
    @ObservedObject var store: SessionStore
    /// `ImageRenderer` gives a `ScrollView` no intrinsic content.
    var scrolls = true
    private enum Filter: String, CaseIterable {
        case all = "All", earned = "Earned", available = "Available"
        func includes(_ award: Award) -> Bool {
            self == .all || award.isEarned == (self == .earned)
        }
    }
    @State private var selection = Filter.all

    var body: some View {
        Group {
            if scrolls {
                ScrollView { content }
            } else {
                content.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Tokens.Colour.ground)
        .onAppear { store.ensureHistoryIndexUpToDate() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            header
            AwardHistoryStrip(credit: store.awardFacts.goalCreditByDay, today: store.now())
            Picker("Show awards", selection: $selection) {
                ForEach(Filter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .accessibilityLabel("Show awards")
            let visible = store.awards.filter(selection.includes)
            if visible.isEmpty {
                Text(selection == .earned ? "Your first award will appear here." : "You’ve earned all available awards.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230.zoomed),
                                            spacing: Tokens.Space.l, alignment: .top)],
                          alignment: .leading, spacing: Tokens.Space.l) {
                    ForEach(visible) { award in
                        AwardCard(award: award)
                    }
                }
            }
            streakPanel
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The sheet's own title bar already says Awards; a second, larger
    /// "Awards" under it was the same word twice.
    private var header: some View {
        let earned = store.awards.filter(\.isEarned).count
        let total = store.awards.count
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Text("Awards never interrupt a session.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            Spacer(minLength: Tokens.Space.s)
            if total > 0 {
                Text("\(earned) of \(total) earned")
                    .font(Tokens.Typography.label.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
    }

    private var streakPanel: some View {
        let days = store.streakDays()
        return VStack(alignment: .leading, spacing: Tokens.Space.m) {
            SectionHeader(title: "Streak",
                          trailing: store.streakBest > 0
                              ? "best \(store.streakBest) \(store.streakBest == 1 ? "day" : "days")" : nil)
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                Text("\(store.streak)")
                    .font(Tokens.Typography.figure)
                Text("\(store.streak == 1 ? "day" : "days") with at least "
                     + "\(Tokens.preciseDuration(store.engine.store.streakMinimum)) of focus")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(spacing: Tokens.Space.xs) {
                    ForEach(Array(days.enumerated()), id: \.offset) { index, entry in
                        let isToday = index == days.count - 1
                        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous)
                        shape
                            .fill(entry.met ? Tokens.Colour.focus : StoryStyle.emptyMark)
                            .overlay(
                                shape.strokeBorder(
                                    isToday ? (entry.met ? Color.primary : Tokens.Colour.focus) : Tokens.Colour.line,
                                    lineWidth: isToday ? 1.5.zoomed : 1
                                )
                            )
                            .frame(height: 8.zoomed)
                            .padding(.vertical, Tokens.Space.xs)
                            .contentShape(Rectangle())
                            .help("\(Tokens.dayLabel(entry.day)) · "
                                  + (entry.met ? "Reached streak minimum" : "Under streak minimum"))
                    }
                }
                if let first = days.first, days.count > 1 {
                    HStack {
                        Text(DateFormats.dayMonth(first.day))
                        Spacer(minLength: Tokens.Space.s)
                        Text("Today")
                    }
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                }
                // The count the bars show by colour alone.
                Text("\(days.filter(\.met).count) of the last \(days.count) days")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(streakSummary(days))
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
            .strokeBorder(Tokens.Colour.line))
    }

    private func streakSummary(_ days: [(day: Date, met: Bool)]) -> String {
        let met = days.filter(\.met).count
        return "Last \(days.count) days, \(met) reached the streak minimum"
    }
}
