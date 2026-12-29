import SwiftUI

extension ProjectHistoryView {
    func projectList(_ snapshot: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            if snapshot.projects.isEmpty {
                Text("A project keeps related focus sessions, finished work and notes together.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280.zoomed), spacing: Tokens.Space.m)],
                          alignment: .leading, spacing: Tokens.Space.m) {
                    ForEach(snapshot.projects) { project in
                        if let card = snapshot.cards[project.id] {
                            projectCard(project, card: card, projects: snapshot.projects)
                        }
                    }
                }
            }
            if !snapshot.offers.isEmpty { suggestedProjects(snapshot) }
        }
    }

    private func projectCard(_ project: ProjectHistoryProject, card: ProjectHistoryCard,
                             projects: [ProjectHistoryProject]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            Button { select(project.id, projects: projects) } label: {
                HStack(spacing: Tokens.Space.s) {
                    Image(systemName: "folder")
                        .foregroundStyle(StoryStyle.action)
                        .accessibilityHidden(true)
                    Text(project.name).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                }
                .font(Tokens.Typography.heading)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
            .accessibilityHint("Opens project history")
            if project.archived {
                Text("Archived")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ProjectHistoryPicture(card: card)
        }
        .railCard()
        .contentShape(Rectangle())
        .onTapGesture { select(project.id, projects: projects) }
    }

    private func suggestedProjects(_ snapshot: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Suggested projects")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            ForEach(snapshot.offers) { offer in
                HStack(spacing: Tokens.Space.m) {
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(offer.name).font(Tokens.Typography.rowTitle)
                        Text(offerDescription(offer))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    Spacer(minLength: 0)
                    Button("Add Project") { attempt(.suggestions, store.addSuggestedProject(offer)) }
                        .buttonStyle(StoryLinkStyle())
                        .disabled(snapshot.isReadOnly)
                        .accessibilityLabel("Add project \(offer.name)")
                }
                .railCard()
            }
            failure(at: .suggestions)
        }
    }

    private func offerDescription(_ offer: ProjectHistoryOffer) -> String {
        let count = offer.sessionCount
        if count == 0 { return "From a connected coding tool" }
        if count == 1 { return "From a connected coding tool · 1 matching session" }
        return offer.connectedTool ? "From a connected coding tool · \(count) matching sessions"
            : "\(count) sessions with this name"
    }
}

struct ProjectHistoryPicture: View {
    let card: ProjectHistoryCard

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(durations: AgentHistory.durationPhrase(card.weeks.last?.focus ?? 0))
                    .font(Tokens.Typography.figure)
                Text("focus this week")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .accessibilityElement(children: .combine)
            weeklyBars
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Weekly focus, last eight weeks")
            HStack(spacing: Tokens.Space.s) {
                Text("8 weeks")
                Spacer(minLength: 0)
                Text("This week")
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            Divider()
            HStack(spacing: Tokens.Space.s) {
                Text(card.lastWorked.map { "Last worked \(Tokens.dayLabel($0))" } ?? "No sessions yet")
                Spacer(minLength: 0)
                Text(durations: "\(AgentHistory.durationPhrase(card.agent)) agent time")
                    .help("Recorded agent time across the project's sessions")
            }
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
        }
    }

    private var weeklyBars: some View {
        let peak = card.weeks.map(\.focus).max() ?? 0
        let tallest = card.weeks.last { $0.focus == peak }?.id
        return HStack(alignment: .bottom, spacing: Tokens.Space.xs) {
            ForEach(card.weeks) { week in
                let value = AgentHistory.durationPhrase(week.focus)
                let detail = "Week of \(Tokens.dayLabel(week.start)), \(value) focus"
                VStack(spacing: Tokens.Space.xs) {
                    if week.id == tallest, peak > 0 {
                        Text(durations: value)
                            .font(Tokens.Typography.caption)
                            .fixedSize()
                    }
                    RoundedRectangle(cornerRadius: Tokens.Radius.bar)
                        .fill(week.focus > 0 ? StoryStyle.action : StoryStyle.line)
                        .frame(height: max(3.zoomed, 46.zoomed * week.focus / max(1, peak)))
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, minHeight: 64.zoomed, alignment: .bottom)
                .contentShape(Rectangle())
                .help(detail)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(DurationText.spoken(in: detail))
            }
        }
    }
}
