import SwiftUI

/// Yesterday in Today's briefing: its figures, a recap folded beneath them and
/// a cross that closes the notice for that date. The factual recap is shown on
/// every Mac, including when on-device AI is off or unavailable. Optional
/// on-device prose is added only while the writer is usable.
///
/// The rail works out `place` and `figures` when it offers the notice, since
/// both read projections, and holds them. `onDone` is the rail's to answer:
/// it records the dismissal and stops offering the notice, so a notice that is
/// closed stays closed when the rail is rebuilt.
struct YesterdayNotice: View {
    let writer: NoteWriter?
    let place: HistoryPlace
    /// "1h 30m focus · 1 session", then the goal on a line of its own.
    let figures: String
    let onViewYesterday: (() -> Void)?
    let onDone: () -> Void
    /// Read when the rail builds the notice; see `PeriodNote.usable`.
    private let usable: Bool
    /// Read when the rail builds the notice; see `PeriodNote.evidence`.
    private let evidence: SessionStore.YesterdayNoteEvidence
    let recap: DayRecap?
    /// Facts built with the recap, so automatic prose does not project the
    /// day or the 14-day baseline again.
    let facts: NoteFacts?
    /// Every goal met or kept: said once, in words and a mark.
    let perfectDay: Bool
    init(writer: NoteWriter?, place: HistoryPlace, figures: String, recap: DayRecap?, facts: NoteFacts? = nil,
         perfectDay: Bool = false, evidence: SessionStore.YesterdayNoteEvidence, usable: Bool,
         onViewYesterday: (() -> Void)? = nil, onDone: @escaping () -> Void) {
        self.writer = writer
        self.place = place
        self.figures = figures
        self.recap = recap
        self.facts = facts
        self.perfectDay = perfectDay
        self.evidence = evidence
        self.usable = usable
        self.onViewYesterday = onViewYesterday
        self.onDone = onDone
    }

    @State private var showsRecap = false

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Text("Yesterday")
                    .font(Tokens.Typography.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton(systemImage: "xmark", help: "Dismiss yesterday's recap", action: onDone)
                    .heldInTitleLine()
            }
            Text(durations: figures)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            if perfectDay {
                Label("Perfect day: every goal met", systemImage: "checkmark.seal.fill")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.successInk)
            }
            if recap != nil || facts != nil {
                // Folded: sessions, apps and a written note together outgrew
                // the day's own cards.
                StoryDisclosure(title: "Recap", isExpanded: $showsRecap) {
                    VStack(alignment: .leading, spacing: Tokens.Space.s) {
                        if let recap { DayRecapView(recap: recap) }
                        if usable, let writer, facts != nil {
                            PeriodNote(writer: writer, place: place, evidence: evidence, facts: facts,
                                       trigger: .automatic)
                        }
                    }
                }
            }
            if let onViewYesterday {
                Button("View Yesterday", action: onViewYesterday)
                    .buttonStyle(StoryLinkStyle())
                    .help("Open yesterday in History")
                    .accessibilityHint("Opens yesterday in History")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
