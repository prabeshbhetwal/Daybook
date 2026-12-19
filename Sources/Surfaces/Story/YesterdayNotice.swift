import SwiftUI

/// Yesterday on Today's rail: its figures, a glanceable recap of the day and a
/// Done that closes the notice for that date. The factual recap is shown on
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
    /// "1h 30m focus · goal missed · 1 session".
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Yesterday")
                .font(Tokens.Typography.rowTitle)
                .accessibilityAddTraits(.isHeader)
            Text(durations: figures)
                .font(Tokens.Typography.body.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Tokens.Space.xs)
            if perfectDay {
                Label("Perfect day: every goal met", systemImage: "checkmark.seal.fill")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.successInk)
                    .padding(.top, Tokens.Space.xs)
            }
            if let recap {
                DayRecapView(recap: recap).padding(.top, Tokens.Space.s)
            }
            if usable, let writer, facts != nil {
                PeriodNote(writer: writer, place: place, evidence: evidence, facts: facts, trigger: .automatic)
                    .padding(.top, Tokens.Space.s)
            }
            HStack(spacing: Tokens.Space.m) {
                if let onViewYesterday {
                    Button("View Yesterday", action: onViewYesterday)
                        .buttonStyle(StoryLinkStyle())
                        .help("Open yesterday's story")
                        .accessibilityHint("Opens yesterday's story")
                }
                Spacer(minLength: 0)
                Button("Done", action: onDone)
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .help("Dismiss yesterday's recap")
                    .accessibilityHint("Dismisses yesterday's recap until tomorrow")
            }
            .padding(.top, Tokens.Space.s)
        }
        .noteCard()
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// The look of a notice on the rail: a row like the tiles below it, set
    /// off by the same hairline rather than a card of its own. The rail is one
    /// inspector column, and a grey card at its top read as a second surface.
    func noteCard() -> some View {
        modifier(RailNoticeRow())
    }
}

private struct RailNoticeRow: ViewModifier {
    @Environment(\.focusInterfaceDensity) private var density

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: StoryStyle.railSpacing(for: density)) {
            content
                .padding(.vertical, Tokens.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
    }
}
