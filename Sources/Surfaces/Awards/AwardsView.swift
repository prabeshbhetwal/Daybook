import SwiftUI

struct AwardsView: View {
    @ObservedObject var store: SessionStore
    /// Still renders supply their own viewport.
    var scrolls = true

    private enum Filter: String, CaseIterable {
        case all = "All", earned = "Earned", available = "In Progress"

        func includes(_ award: Award) -> Bool {
            self == .all || award.isEarned == (self == .earned)
        }
    }

    @State private var selection = Filter.all
    @State private var opened: Award?

    var body: some View {
        Group {
            if scrolls {
                ScrollView { content }
            } else {
                content.frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Tokens.Colour.ground)
        .onAppear { store.observeEarnedAwards(force: true) }
        .sheet(item: $opened) { award in OpenedAward(store: store, award: award) }
    }

    private var content: some View {
        let awards = store.awards
        let facts = store.awardFacts
        let medals = awards.filter { $0.id != "longest-stretch" }
        let nearest = Awards.nearest(in: medals)
        let available = Awards.collectionOrder(medals.filter { award in
            selection.includes(award) && (selection != .all || award.id != nearest?.id)
        })
        return VStack(alignment: .leading, spacing: Tokens.Space.l) {
            if let nearest {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Tokens.Space.m) {
                        featured(nearest).frame(minWidth: 270.zoomed)
                        FocusTierPath(facts: facts).frame(minWidth: 350.zoomed)
                    }
                    VStack(spacing: Tokens.Space.m) {
                        featured(nearest)
                        FocusTierPath(facts: facts)
                    }
                }
            } else {
                FocusTierPath(facts: facts)
            }
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                Text("Medals")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Tokens.Space.s)
                Picker("Show medals", selection: $selection) {
                    ForEach(Filter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Show medals")
            }
            if available.isEmpty {
                Text(selection == .earned ? "Your first medal will appear here." : "Every available medal is earned.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 182.zoomed), spacing: Tokens.Space.m, alignment: .top)],
                          alignment: .leading, spacing: Tokens.Space.m) {
                    ForEach(available) { award in
                        AwardCard(award: award) { opened = award }
                    }
                }
            }
            if let record = awards.first(where: { $0.id == "longest-stretch" && $0.isEarned }) {
                Text("Personal record")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                AwardCard(award: record) { opened = record }
                    .frame(maxWidth: 380.zoomed, alignment: .leading)
            }
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func featured(_ award: Award) -> some View {
        AwardCard(award: award, featured: true) { opened = award }
    }
}

private struct OpenedAward: View {
    @ObservedObject var store: SessionStore
    let award: Award

    var body: some View { AwardDetailView(award: store.resolveAwardStory(award), now: store.now()) }
}

private struct AwardCard: View {
    let award: Award
    var featured = false
    let open: () -> Void

    private var label: String {
        if award.id == "longest-stretch" { return award.detail }
        if award.isEarned, award.earning != nil { return "Earned \(award.earnedDayLabel)" }
        return award.detail
    }

    var body: some View {
        Button(action: open) {
            if featured {
                HStack(spacing: Tokens.Space.l) {
                    medal(size: 82.zoomed)
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text("Closest to earning")
                            .font(Tokens.Typography.label)
                            .foregroundStyle(StoryStyle.supportingInk)
                        titleAndProgress
                    }
                    Spacer(minLength: 0)
                    chevron
                }
                .frame(minHeight: 104.zoomed)
                .railCard()
            } else {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    HStack {
                        medal(size: 62.zoomed)
                        Spacer(minLength: Tokens.Space.s)
                        chevron
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) { titleAndProgress }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 108.zoomed, alignment: .topLeading)
                .railCard()
            }
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.panel))
        .help(DurationText.spoken(in: [award.title, label, award.target].filter { !$0.isEmpty }.joined(separator: ". ")))
        .accessibilityLabel(DurationText.spoken(in: "\(award.title). \(label)."))
        .accessibilityHint(DurationText.spoken(in: award.target.isEmpty ? "Opens the record." : "Target: \(award.target). Opens details."))
    }

    private func medal(size: CGFloat) -> some View {
        AwardMedal(design: MedalDesign(award: award), earned: award.isEarned, size: size,
                   progress: award.isEarned ? nil : award.progress)
    }

    private var titleAndProgress: some View {
        Group {
            Text(award.title)
                .font(featured ? Tokens.Typography.headline : Tokens.Typography.rowTitle)
                .fixedSize(horizontal: false, vertical: true)
            Text(durations: label)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(Tokens.Typography.micro)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
    }
}

private struct FocusTierPath: View {
    let facts: AwardFacts

    private var current: String { DurationText.compact(facts.totalFocused) }
    private var next: String {
        let tier = Awards.tierHours.first { Double($0) * 3_600 > facts.totalFocused }
        return tier.map { "Next tier at \(Awards.hoursLabel($0))h." } ?? "All focus tiers reached."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(durations: current)
                    .font(Tokens.Typography.figure.monospacedDigit())
                Text("of logged focus")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            HStack(spacing: Tokens.Space.xs) {
                ForEach(Array(Awards.tierHours.enumerated()), id: \.element) { index, hours in
                    step(hours: hours, previous: index == 0 ? 0 : Awards.tierHours[index - 1])
                }
            }
            if let added = facts.weekContributionLabel {
                Label { Text(durations: added) } icon: {
                    Circle().fill(StoryStyle.action).frame(width: 6.zoomed, height: 6.zoomed)
                        .accessibilityHidden(true)
                }
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 104.zoomed, alignment: .leading)
        .railCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DurationText.spoken(in: "Focus tier path. \(next)"))
    }

    private func step(hours: Int, previous: Int) -> some View {
        let progress = Awards.tierProgress(total: facts.totalFocused, tier: hours, previous: previous)
        let earlier = Awards.earlierTierProgress(facts: facts, tier: hours, previous: previous)
        let label = "\(Awards.hoursLabel(hours))h"
        let weekShare = progress > earlier ? " This week added \(Int(((progress - earlier) * 100).rounded()))% of this step." : ""
        let state = progress >= 1 ? "Reached." : "\(Int(progress * 100))% of this step."
        let spoken = DurationText.spoken(in: "\(label) tier. \(state)\(weekShare)")
        return VStack(alignment: .trailing, spacing: Tokens.Space.xs) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(StoryStyle.emptyMark)
                    if progress > 0 {
                        HStack(spacing: 0) {
                            Rectangle().fill(StoryStyle.action.opacity(0.55))
                                .frame(width: geometry.size.width * earlier)
                            Rectangle().fill(StoryStyle.action)
                                .frame(width: geometry.size.width * (progress - earlier))
                        }
                        .clipShape(Capsule())
                    }
                }
            }
            .frame(height: 5.zoomed)
            HStack(spacing: 2.zoomed) {
                if progress >= 1 {
                    Image(systemName: "checkmark").font(Tokens.Typography.micro)
                }
                Text(label).font(Tokens.Typography.caption.monospacedDigit())
            }
            .foregroundStyle(StoryStyle.supportingInk)
        }
        .help(spoken)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}
