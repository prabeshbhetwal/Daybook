import AppKit
import SwiftUI

/// One question and what became of it: the question as a quiet pill, then the
/// lookup being made, the answer as prose with the places it names as links
/// and the sources it rests on, or the notice for an answer that failed.
/// VoiceOver reads a turn as one: what was asked and what Ask answered, with
/// the controls (sources, Open Settings) still reachable inside it.
struct AskTurnView: View {
    let turn: AskTurn
    let onFollow: (AskLink) -> Void
    let openSettings: () -> Void
    /// Asks this turn's question again, in a new turn. Offered only on the last
    /// turn, and only when it failed or stopped (`offersTryAgain`, which the
    /// model decides), and off (`canTryAgain`) while another answer is in
    /// progress or Ask cannot answer, as Send is.
    let onTryAgain: () -> Void
    let offersTryAgain: Bool
    let canTryAgain: Bool
    var onApplyOffer: ((UUID) -> Void)? = nil
    var onUndoOffer: ((UUID) -> Void)? = nil
    var onDismissOffer: ((UUID) -> Void)? = nil

    /// The scheme of a link inside an answer. The system never opens one:
    /// `OpenURLAction` below takes every click.
    nonisolated static let scheme = "daybook-ask"

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            question
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard let link = Self.link(for: url, in: turn.sources) else { return .discarded }
            onFollow(link)
            return .handled
        })
        .storyRenderEvidence(.askTranscript)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.spokenLabel(for: turn))
    }

    private var question: some View {
        Text(turn.question)
            .font(Tokens.Typography.body)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Tokens.Space.m)
            .padding(.vertical, Tokens.Space.s)
            .background(Tokens.Colour.elevated,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            .padding(.leading, Tokens.Space.xxl)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch turn.state {
        case let .lookingUp(line):
            HStack(spacing: Tokens.Space.s) {
                ProgressView().controlSize(Tokens.Zoom.controlSize(.small))
                if let line {
                    Text(line)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityHidden(true)
        case .answering:
            prose
        case .answered:
            prose
            if !turn.answer.isEmpty {
                AskCopyAnswerButton(answer: turn.answer)
            }
            let visibleOffers = turn.offers.filter { $0.status != .dismissed }
            if !visibleOffers.isEmpty {
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    ForEach(visibleOffers) { offer in
                        AskSettingOfferCard(
                            offer: offer,
                            onApply: { onApplyOffer?(offer.id) },
                            onUndo: { onUndoOffer?(offer.id) },
                            onDismiss: { onDismissOffer?(offer.id) },
                            onOpenSettings: {
                                onFollow(AskLink(target: .settings(offer.section),
                                                 label: "Settings · \(offer.sectionTitle)",
                                                 role: .settings))
                            })
                    }
                }
            }
            if !turn.sources.isEmpty { AskSourcesView(sources: turn.sources, onFollow: onFollow) }
        case .stopped:
            // What had streamed is dimmed, so a cut-off answer does not read as a finished one.
            if !turn.answer.isEmpty { prose(dimmed: true) }
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                Text("Stopped.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                if !turn.answer.isEmpty { AskCopyAnswerButton(answer: turn.answer) }
                if offersTryAgain { tryAgain }
            }
        case let .failed(notice):
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                AskNoticeLine(notice: notice, tint: Tokens.Colour.danger, readsAloud: false, openSettings: openSettings)
                if offersTryAgain { tryAgain }
            }
        }
    }

    private var tryAgain: some View {
        Button("Try Again", action: onTryAgain)
            .buttonStyle(StoryLinkStyle())
            .disabled(!canTryAgain)
            .help(canTryAgain ? "Ask this question again" : "Wait for the current answer or enable on-device AI")
            .accessibilityLabel(Self.tryAgainLabel(for: turn))
    }

    /// The longest an answer's lines run: about 75 characters at 13 points. The
    /// sheet is wider than that; the side panel is narrower, so it is unchanged.
    private static var proseMeasure: CGFloat { 480.zoomed }

    private var prose: some View { prose(dimmed: false) }

    private func prose(dimmed: Bool) -> some View {
        Text(Self.attributed(answer: turn.answer, sources: turn.sources))
            .font(Tokens.Typography.control)
            .foregroundStyle(dimmed ? AnyShapeStyle(StoryStyle.supportingInk) : AnyShapeStyle(.primary))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Self.proseMeasure, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
    }
}

extension AskTurnView {
    /// The answer with each place it names a link to that place's row. Mentions
    /// become `.link` runs to `daybook-ask://source/<index>`, the index being the
    /// source's place in the list. Sources are taken in list order, and one whose
    /// words overlap a link already placed gets none: a week named by its two
    /// ends and a day inside it, or a day written without a year that names
    /// several. Mentions are Character offsets into `answer`, not UTF-16.
    /// The spaces inside a link are non-breaking, one Character each as before,
    /// so a date such as "Tue 15 Sep" is not split across two lines at a large zoom.
    nonisolated static func attributed(answer: String, sources: [AskSource]) -> AttributedString {
        var characters = Array(answer)
        var placed: [(url: URL, mention: Range<Int>)] = []
        for (index, source) in sources.enumerated() {
            guard let mention = source.mention, mention.lowerBound >= 0, mention.upperBound <= characters.count,
                  !mention.isEmpty, !placed.contains(where: { $0.mention.overlaps(mention) }),
                  let url = URL(string: "\(scheme)://source/\(index)") else { continue }
            placed.append((url, mention))
        }
        for link in placed {
            for position in link.mention where characters[position] == " " { characters[position] = "\u{00A0}" }
        }
        let spaced = String(characters)
        var text = AttributedString(spaced)
        for link in placed {
            let start = spaced.index(spaced.startIndex, offsetBy: link.mention.lowerBound)
            let end = spaced.index(start, offsetBy: link.mention.count)
            guard let range = Range(start..<end, in: text) else { continue }
            text[range].link = link.url
            text[range].foregroundColor = StoryStyle.action
            text[range].underlineStyle = .single
        }
        return text
    }

    /// The source a link in the text opens; nil for any other URL or an index the list lacks.
    nonisolated static func link(for url: URL, in sources: [AskSource]) -> AskLink? {
        guard url.scheme == scheme, url.host == "source", let index = Int(url.lastPathComponent),
              sources.indices.contains(index) else { return nil }
        return sources[index].link
    }

    /// "You asked … Ask answered …", with durations in words.
    nonisolated static func spokenLabel(for turn: AskTurn) -> String {
        let asked = "You asked \(sentence(turn.question))"
        let answer = DurationText.spoken(in: turn.answer)
        switch turn.state {
        case let .lookingUp(line): return "\(asked) \(line ?? "Ask is working on it.")"
        case .answering: return "\(asked) Ask is answering."
        case .answered: return "\(asked) Ask answered \(answer)"
        case .stopped: return answer.isEmpty ? "\(asked) Stopped." : "\(asked) Ask answered \(sentence(answer)) Stopped."
        case let .failed(notice): return "\(asked) \(notice.text)"
        }
    }

    /// "Try again: <question>", so the button says which question it asks.
    nonisolated static func tryAgainLabel(for turn: AskTurn) -> String {
        "Try Again: \(turn.question)"
    }

    private nonisolated static func sentence(_ text: String) -> String {
        guard let last = text.last, !".?!…".contains(last) else { return text }
        return text + "."
    }
}

/// Why Ask has no answer: one line, with the button that opens the pane that
/// fixes it when it has one. `tint` is the danger token for an answer that
/// failed, and the secondary colour for a Mac that cannot answer at all.
struct AskNoticeLine: View {
    let notice: AskNotice
    var tint: Color?
    /// False where the line's text is already part of what VoiceOver reads for the turn.
    var readsAloud = true
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(notice.text)
                .font(Tokens.Typography.body)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(StoryStyle.supportingInk))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(!readsAloud)
            if notice.opensSettings {
                Button("Open Settings", action: openSettings)
                    .buttonStyle(StoryLinkStyle())
            }
        }
    }
}

/// One-click copy for an Ask answer: writes plain `turn.answer` (without the
/// display non-breaking spaces used for linked dates) and confirms briefly.
private struct AskCopyAnswerButton: View {
    let answer: String
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copy) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(Tokens.Typography.caption)
                    .symbolSwap()
                Text(copied ? "Copied" : "Copy")
                    .font(Tokens.Typography.body)
            }
            .foregroundStyle(copied ? StoryStyle.successInk : StoryStyle.supportingInk)
            .padding(.horizontal, Tokens.Space.s)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .padding(.horizontal, -Tokens.Space.s)
        .help(copied ? "Copied to Clipboard" : "Copy Answer")
        .accessibilityLabel(copied ? "Copied answer" : "Copy answer")
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
        copied = true
        Announcement.post("Copied")
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled { copied = false }
        }
    }
}

/// Interactive confirmation card for a setting-change or Open-Settings proposal
/// surfaced by Ask Daybook. Never mutates anything until the user clicks Apply,
/// and offers one-click Undo immediately after applying.
struct AskSettingOfferCard: View {
    let offer: AskSettingOffer
    let onApply: () -> Void
    let onUndo: () -> Void
    let onDismiss: () -> Void
    let onOpenSettings: () -> Void

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
    }

    private var showsAppliedWash: Bool {
        offer.status == .applied && offer.error == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            switch offer.status {
            case .pending:
                pendingBody
            case .applied:
                HStack(spacing: Tokens.Space.s) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.successInk)
                        .accessibilityHidden(true)
                    Text("Updated \(offer.title) to \(offer.proposedLabel).")
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Tokens.Space.xs)
                    Button("Undo", action: onUndo)
                        .buttonStyle(StoryLinkStyle())
                        .help("Restore \(offer.title) to \(offer.currentLabel)")
                        .accessibilityLabel("Undo \(offer.title)")
                }
            case .undone:
                Text("Restored \(offer.title) to \(offer.currentLabel).")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            case .dismissed:
                EmptyView()
            }
            if let error = offer.error {
                Text(error)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(showsAppliedWash ? StoryStyle.successWash : Tokens.Colour.surface, in: shape)
        .overlay(shape.strokeBorder(showsAppliedWash ? StoryStyle.successInk.opacity(0.25) : Tokens.Colour.line, lineWidth: 1))
    }

    @ViewBuilder private var pendingBody: some View {
        switch offer.kind {
        case .change:
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Image(systemName: "slider.horizontal.3")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    Text(offer.title)
                        .font(Tokens.Typography.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(offer.currentLabel) → \(offer.proposedLabel)")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Tokens.Space.m) {
                    Button("Apply", action: onApply)
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Change \(offer.title) from \(offer.currentLabel) to \(offer.proposedLabel)")
                        .accessibilityLabel("Apply \(offer.title): \(offer.proposedLabel)")
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(StoryLinkStyle())
                        .help("Dismiss without changing \(offer.title)")
                        .accessibilityLabel("Dismiss \(offer.title) suggestion")
                    Spacer(minLength: 0)
                }
                .padding(.top, Tokens.Space.xs)
            }
        case .openSettings:
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
                    Image(systemName: "gearshape")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    Text(offer.title)
                        .font(Tokens.Typography.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Settings › \(offer.sectionTitle)")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Tokens.Space.m) {
                    Button("Open Settings", action: onOpenSettings)
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Open Settings › \(offer.sectionTitle)")
                        .accessibilityLabel("Open \(offer.sectionTitle) in Settings")
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(StoryLinkStyle())
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss \(offer.title) suggestion")
                    Spacer(minLength: 0)
                }
                .padding(.top, Tokens.Space.xs)
            }
        }
    }
}
