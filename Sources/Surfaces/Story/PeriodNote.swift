import AppKit
import SwiftUI

/// A review note for one place: the model's story and pattern, and a caption
/// saying where it was written. It draws
/// nothing while the model is unusable, whatever is still in memory, so
/// switching on-device AI off hides every note at once.
///
/// A note is shown whenever the writer holds one for the place, however the
/// view came to be: an on-request note that was written, or one that failed
/// when asked for, is shown again when its view is rebuilt, unless its facts
/// have changed since (`NoteWriter.forgetIfStale`), when its link returns. The
/// link shows only while there is nothing to show. A note already on screen
/// checks its facts again when `evidence` changes, so a rename or correction
/// reaches it while the view stays.
struct PeriodNote: View {
    enum Trigger {
        /// Written when the note appears.
        case automatic
        /// Written when the person presses the link.
        case onRequest(label: String)
    }

    @ObservedObject var writer: NoteWriter
    let place: HistoryPlace
    let trigger: Trigger
    /// Room around the note, kept only while there is something to draw, so a
    /// note that shows nothing leaves no gap.
    let insets: EdgeInsets
    /// Whether the note stands on a card. Its link does not: an empty card
    /// round a link read as a summary that had failed to load.
    let onCard: Bool
    /// Whether the model was usable when the parent built this view. The
    /// writer does not publish when the switch changes, so a view that read
    /// it in its own body could be skipped as unchanged; read here, in the
    /// parent's redraw (which a change in Settings causes), it is an input
    /// that differs.
    private let usable: Bool
    /// The store's `noteEvidence` when the parent built this view, so the
    /// store's changes (a rename, a correction, a session stopping) reach a
    /// note that stays on screen. Passed in for the reason `usable` is: the
    /// writer does not publish them.
    private let evidence: AnyHashable
    /// Facts already built for this place, so Yesterday's prose does not
    /// project the day again. Nil asks the store, as History does.
    private let facts: NoteFacts?
    /// Whether the person pressed the link in this view, so only a note they
    /// asked for in front of them is announced to VoiceOver.
    @State private var asked = false
    @State private var copied = false
    @State private var copiedTask: Task<Void, Never>?

    init(writer: NoteWriter, place: HistoryPlace, evidence: some Hashable, facts: NoteFacts? = nil,
         trigger: Trigger, insets: EdgeInsets = EdgeInsets(), onCard: Bool = false) {
        self.writer = writer
        self.place = place
        self.evidence = AnyHashable(evidence)
        self.facts = facts
        self.trigger = trigger
        self.insets = insets
        self.onCard = onCard
        usable = writer.isUsable
    }

    static let failure = "Couldn't write a note for this period."
    private static let caption = "On-device AI · nothing leaves this Mac"

    private enum Shown {
        case link(String), writing, written(WrittenNote), failure
    }

    /// Nothing is shown for an automatic note with no state or an automatic
    /// failure; an on-request note shows its link then.
    private var shown: Shown? {
        guard usable else { return nil }
        switch (writer.state(for: place), trigger) {
        case (.writing?, _): return .writing
        case (.written(let note)?, _): return .written(note)
        case (.failed(requested: true)?, _): return .failure
        case (_, .onRequest(let label)): return .link(label)
        case (_, .automatic): return nil
        }
    }

    var body: some View {
        let shown = self.shown
        let card = onCard && Self.holdsNote(shown)
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            switch shown {
            case .link(let label)?:
                Button(label) {
                    asked = true
                    writer.request(place, requested: true)
                }
                .buttonStyle(StoryLinkStyle())
                .help("Writes a short note with on-device AI.")
                .accessibilityHint("Writes a short note with on-device AI.")
            case .writing?:
                HStack(spacing: Tokens.Space.s) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    Text("Writing…")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Spacer(minLength: Tokens.Space.s)
                    Button("Cancel") { writer.cancel(place) }
                        .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                        .help("Cancel writing this note")
                }
            case .written(let note)?:
                written(note)
            case .failure?:
                Text(Self.failure).font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                Button("Try Again") {
                    asked = true
                    writer.retry(place)
                }
                .buttonStyle(StoryLinkStyle())
                .help("Writes a short note with on-device AI.")
                .accessibilityHint("Writes a short note with on-device AI.")
            case nil:
                EmptyView()
            }
        }
        .padding(shown == nil || (onCard && !card) ? EdgeInsets() : insets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if card {
                let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                shape.fill(StoryStyle.card)
                    .overlay(shape.strokeBorder(StoryStyle.line, lineWidth: 1))
            }
        }
        .onAppear(perform: write)
        .onChange(of: usable) { _, usable in if usable { write() } else { writer.cancelAll() } }
        .onChange(of: evidence) { write() }
        .onChange(of: facts) { write() }
        .onDisappear {
            copiedTask?.cancel()
            writer.cancel(place)
        }
        .announcesChanges(to: asked ? announcement : nil)
    }

    private static func holdsNote(_ shown: Shown?) -> Bool {
        switch shown {
        case .writing?, .written?, .failure?: return true
        case .link?, nil: return false
        }
    }

    private func written(_ note: WrittenNote) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(durations: note.paragraph)
                .font(Tokens.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: Tokens.Space.s) {
                Label(Self.caption, systemImage: "sparkles")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                Spacer(minLength: Tokens.Space.s)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.paragraph, forType: .string)
                    Announcement.post("Copied")
                    copied = true
                    copiedTask?.cancel()
                    copiedTask = Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard !Task.isCancelled else { return }
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .symbolSwap()
                }
                .buttonStyle(StoryLinkStyle(tint: copied ? StoryStyle.successInk : StoryStyle.supportingInk))
                .help(copied ? "Copied to clipboard" : "Copy this note")
                .accessibilityLabel(copied ? "Copied note" : "Copy note")
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// An automatic note is written as it appears, and again when `evidence`
    /// changes. `request` is cheap to call again: an unchanged note comes back
    /// from memory, a renamed session's is written afresh. An on-request note
    /// is not written, but one written for figures that have since moved is
    /// forgotten, so its link is back.
    private func write() {
        switch trigger {
        case .automatic: writer.request(place, requested: false, facts: facts)
        case .onRequest: writer.forgetIfStale(place)
        }
    }

    /// What VoiceOver is told when a note the person asked for arrives.
    private var announcement: String? {
        switch writer.state(for: place) {
        case .written(let note)?: return note.paragraph
        case .failed(requested: true)?: return Self.failure
        default: return nil
        }
    }
}

private extension WrittenNote {
    /// Story and pattern read as one paragraph.
    var paragraph: String { story + " " + pattern }
}
