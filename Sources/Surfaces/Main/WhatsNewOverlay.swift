import SwiftUI

/// What changed in the version now running, in the middle of the window over
/// the blurred app, with the versions before it underneath.
struct WhatsNewOverlay: View {
    let whatsNew: WhatsNew
    let windowSize: CGSize
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .transition(.opacity)
                .accessibilityHidden(true)
            WhatsNewCard(whatsNew: whatsNew, onClose: onClose)
                .frame(width: max(0, min(560.zoomed, windowSize.width - 64.zoomed)),
                       height: max(0, min(640.zoomed, windowSize.height - 64.zoomed)))
                .transition(Tokens.Motion.transition(
                    .opacity.combined(with: .scale(scale: 0.96, anchor: .center)),
                    reduceMotion: reduceMotion))
        }
        .onAppear { Announcement.post("What's New in Daybook \(whatsNew.current.version)") }
    }
}

private struct WhatsNewCard: View {
    let whatsNew: WhatsNew
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                    ReleaseNoteSections(note: whatsNew.current)
                    if !whatsNew.earlier.isEmpty { history }
                }
                .padding(Tokens.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer(minLength: 0)
                Button("Continue", action: onClose)
                    .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.m)
        }
        .background(Tokens.Colour.ground)
        .clipShape(shape)
        .overlay { shape.strokeBorder(StoryStyle.line) }
        .shadow(color: .black.opacity(0.25), radius: 24.zoomed, y: 8.zoomed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What's New in Daybook")
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.m) {
            DaybookAppIconView(dimension: 44.zoomed, cornerRadius: 10.zoomed)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text("What's New in Daybook")
                    .font(Tokens.Typography.title)
                    .accessibilityAddTraits(.isHeader)
                Text(whatsNew.current.dated)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            Spacer(minLength: Tokens.Space.s)
            CloseButton(label: "Close What's New", action: onClose)
        }
        .padding(.horizontal, Tokens.Space.xl)
        .padding(.vertical, Tokens.Space.l)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Divider()
                .padding(.bottom, Tokens.Space.m)
            Text("Version History")
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, Tokens.Space.xs)
            ForEach(whatsNew.earlier) { EarlierVersionRow(note: $0) }
        }
    }
}

private struct EarlierVersionRow: View {
    let note: ReleaseNote
    @StateObject private var open = BoolBox()

    var body: some View {
        StoryDisclosure(title: note.dated, isExpanded: $open.value) {
            ReleaseNoteSections(note: note)
                .padding(.leading, Tokens.Space.l)
                .padding(.bottom, Tokens.Space.m)
        }
    }
}

/// A version's notes: a picture and a heading for each area, then what changed.
private struct ReleaseNoteSections: View {
    let note: ReleaseNote

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            ForEach(Array(note.sections.enumerated()), id: \.offset) { _, section in
                HStack(alignment: .top, spacing: Tokens.Space.m) {
                    Image(systemName: ReleaseNoteSymbol.name(for: section.title))
                        .font(Tokens.Typography.headline)
                        .foregroundStyle(StoryStyle.action)
                        .frame(width: 28.zoomed)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        if !section.title.isEmpty {
                            Text(section.title)
                                .font(Tokens.Typography.label)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                            Text(Self.styled(item))
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The notes' **bold** and `code`, and nothing else of Markdown.
    private static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

enum ReleaseNoteSymbol {
    /// The first of these that starts a word in a heading picks its picture.
    private static let symbols: [(word: String, symbol: String)] = [
        ("what's new", "sparkles"), ("calendar", "calendar"), ("meeting", "calendar"), ("pomodoro", "timer"),
        ("agent", "cpu"), ("menu bar", "menubar.rectangle"), ("break", "cup.and.saucer"), ("away", "moon.zzz"),
        ("history", "clock.arrow.circlepath"), ("award", "rosette"), ("goal", "target"), ("review", "checklist"),
        ("ask", "text.bubble"), ("park", "bookmark"), ("finish", "flag.checkered"), ("setting", "gearshape"),
        ("today", "book.pages"), ("session", "play.circle"), ("categor", "tag"), ("sync", "arrow.triangle.2.circlepath"),
        ("privacy", "hand.raised"), ("update", "arrow.down.circle"),
    ]

    static func name(for title: String) -> String {
        symbols.first {
            title.range(of: "\\b" + NSRegularExpression.escapedPattern(for: $0.word),
                        options: [.regularExpression, .caseInsensitive]) != nil
        }?.symbol ?? "sparkles"
    }
}

private extension ReleaseNote {
    /// "Version 1.21.0 · 2 January 2027"
    var dated: String {
        guard let date else { return "Version \(version)" }
        return "Version \(version) · \(date.formatted(date: .long, time: .omitted))"
    }
}
