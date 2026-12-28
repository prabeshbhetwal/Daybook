import SwiftUI

extension ProjectHistoryView {
    func suggestions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Suggestions")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            ForEach(ProjectHistorySuggestionGroup.grouped(model.suggestions)) { group in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    if group.suggestions.count == 1, let suggestion = group.suggestions.first {
                        Text("\(suggestion.sessionName) matches \(suggestion.projectName)")
                            .font(Tokens.Typography.rowTitle)
                        Text("\(Tokens.dayLabel(suggestion.sessionStart)) · \(Tokens.timeOfDayOnly(suggestion.sessionStart))")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        HStack(spacing: Tokens.Space.s) {
                            Button("Accept") { attempt(.suggestions, store.acceptProjectSuggestion(suggestion)) }
                                .disabled(model.isReadOnly || model.selectedProjectArchived)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Accept"))
                            Button("Dismiss") { attempt(.suggestions, store.dismissProjectSuggestion(suggestion)) }
                                .disabled(model.isReadOnly)
                                .accessibilityLabel(suggestionSpoken(suggestion, action: "Dismiss"))
                        }
                    } else {
                        Text("\(group.suggestions.count) sessions are named “\(group.sessionName)”")
                            .font(Tokens.Typography.rowTitle)
                        Text(suggestionDays(group))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        HStack(spacing: Tokens.Space.s) {
                            Button("Add All") {
                                attempt(.suggestions, store.acceptProjectSuggestions(group.suggestions))
                            }
                            .disabled(model.isReadOnly || model.selectedProjectArchived)
                            .accessibilityLabel("Add all \(group.suggestions.count) sessions named \(group.sessionName)")
                            Button("Dismiss All") {
                                attempt(.suggestions, store.dismissProjectSuggestions(group.suggestions))
                            }
                            .disabled(model.isReadOnly)
                            .accessibilityLabel("Dismiss all \(group.suggestions.count) suggestions named \(group.sessionName)")
                        }
                    }
                }
                .padding(Tokens.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colour.surface,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                .accessibilityElement(children: .contain)
            }
            failure(at: .suggestions)
        }
    }

    /// The first and last day the grouped sessions were recorded.
    private func suggestionDays(_ group: ProjectHistorySuggestionGroup) -> String {
        let starts = group.suggestions.map(\.sessionStart)
        let first = Tokens.dayLabel(starts.min() ?? .distantPast)
        let last = Tokens.dayLabel(starts.max() ?? .distantPast)
        return first == last ? first : "\(first) to \(last)"
    }

    func assignedSessions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack {
                Text("Sessions")
                    .font(Tokens.Typography.heading)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(addingSessions ? "Done" : "Add Sessions") { addingSessions.toggle() }
                    .buttonStyle(StoryLinkStyle())
            }
            if model.assigned.isEmpty {
                Text("No sessions assigned yet.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                ForEach(model.assigned.prefix(assignedSessionLimit)) { fact in
                    sessionRow(fact, assigned: true, model: model)
                }
                if model.assigned.count > assignedSessionLimit {
                    let more = min(ProjectHistorySessionList.pageSize, model.assigned.count - assignedSessionLimit)
                    Button("Show \(more) More Sessions") { assignedSessionLimit += more }
                        .buttonStyle(StoryLinkStyle())
                }
            }
        }
    }

    func unassignedSessions(_ model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Add sessions")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            if model.selectedProjectArchived {
                Text("Unarchive this project to assign sessions.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.unassigned.isEmpty {
                Text("Every recorded session is already on a project, or none have been recorded.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let list = ProjectHistorySessionList(model.unassigned, matching: sessionQuery, limit: sessionLimit)
                TextField("Search by session or category", text: $sessionQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(Tokens.Typography.control)
                    .accessibilityLabel("Search sessions to add")
                if list.shown.isEmpty {
                    Text("No session matches “\(sessionQuery)”.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(list.shown) { fact in
                    sessionRow(fact, assigned: false, model: model)
                }
                if list.hidden > 0 {
                    Button("Show \(min(list.hidden, ProjectHistorySessionList.pageSize)) More of \(list.hidden)") {
                        sessionLimit += ProjectHistorySessionList.pageSize
                    }
                    .buttonStyle(StoryLinkStyle())
                }
            }
        }
    }

    private func sessionRow(_ fact: ProjectHistorySessionFact, assigned: Bool, model: ProjectHistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    sessionHeading(fact, assigned: assigned)
                    if fact.missing {
                        Text("This session is no longer in history.")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    } else {
                        sessionDetails(fact)
                    }
                }
                Spacer(minLength: 0)
                if assigned {
                    Button("Unassign") {
                        attempt(.session(fact.threadID),
                                store.unassignSession(threadID: fact.threadID, in: model.selectedProjectID,
                                                      expecting: fact.recordIDs))
                    }
                    .buttonStyle(StoryLinkStyle())
                    .disabled(model.isReadOnly)
                    .accessibilityLabel("Unassign \(sessionSpoken(fact, assigned: true))")
                } else if let projectID = selectedProjectID {
                    Button("Assign") {
                        attempt(.session(fact.threadID), store.assignSession(threadID: fact.threadID, to: projectID))
                    }
                    .buttonStyle(StoryLinkStyle())
                    .disabled(model.isReadOnly || model.selectedProjectArchived)
                    .accessibilityLabel("Assign \(sessionSpoken(fact, assigned: false)) to this project")
                }
            }
            failure(at: .session(fact.threadID))
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func sessionHeading(_ fact: ProjectHistorySessionFact, assigned: Bool) -> some View {
        if assigned && !fact.missing {
            Button { openSession(fact) } label: {
                HStack(spacing: Tokens.Space.s) {
                    Text(fact.name).font(Tokens.Typography.rowTitle)
                    Image(systemName: "chevron.right").font(Tokens.Typography.caption)
                }
            }
            .buttonStyle(StoryLinkStyle())
            .accessibilityLabel(sessionSpoken(fact, assigned: true))
            .accessibilityHint("Opens this session in Timeline")
        } else {
            Text(fact.name)
                .font(Tokens.Typography.rowTitle)
                .accessibilityLabel(sessionSpoken(fact, assigned: assigned))
        }
    }

    @ViewBuilder private func sessionDetails(_ fact: ProjectHistorySessionFact) -> some View {
        Text(durations: "\(Tokens.dayLabel(fact.start)) · \(Tokens.timeOfDayOnly(fact.start)) · \(DurationText.compact(fact.worked))")
            .font(Tokens.Typography.body)
            .foregroundStyle(StoryStyle.supportingInk)
        if fact.splitsWorkedTime {
            Text(durations: laneLine(fact))
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        ForEach(fact.recordIDs, id: \.self) { id in
            if let step = store.sessionMetadata(for: id)?.nextStep, !step.dismissed {
                Label(step.text, systemImage: "arrow.turn.down.right")
                    .privacySensitive()
                    .font(Tokens.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Next step, \(step.text)")
            }
        }
        if let note = store.projectHistorySessionNote(for: fact) {
            Text(note).privacySensitive()
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func laneLine(_ fact: ProjectHistorySessionFact) -> String {
        var parts = ["Personal focus \(DurationText.compact(fact.personalFocus))"]
        let human = max(0, fact.worked - fact.agent + fact.together)
        if abs(human - fact.personalFocus) >= 1 {
            parts.append("Human activity \(DurationText.compact(human))")
        }
        if fact.agent > 0 {
            parts.append("Agent \(DurationText.compact(fact.agent))")
        }
        if fact.together > 0 {
            parts.append("Shared \(DurationText.compact(fact.together))")
        }
        return parts.joined(separator: " · ")
    }

    private func sessionSpoken(_ fact: ProjectHistorySessionFact, assigned: Bool) -> String {
        if fact.missing {
            return "\(fact.name), no longer in history, \(assigned ? "assigned" : "unassigned")"
        }
        var line = "\(fact.name), \(Tokens.dayLabel(fact.start)), \(Tokens.timeOfDayOnly(fact.start)), \(DurationText.compact(fact.worked))"
        if fact.splitsWorkedTime { line += ", \(laneLine(fact))" }
        return DurationText.spoken(in: line)
    }

    private func suggestionSpoken(_ suggestion: ProjectHistorySuggestion, action: String) -> String {
        "\(action) suggestion to assign \(suggestion.sessionName), \(Tokens.dayLabel(suggestion.sessionStart)), \(Tokens.timeOfDayOnly(suggestion.sessionStart)) to \(suggestion.projectName)"
    }
}
