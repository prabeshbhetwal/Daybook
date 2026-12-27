import AppKit
import SwiftUI

/// The rules every page shares: one spelling for a time window and a date, one
/// step between a session and a quiet row, one empty mark, and a category's own
/// ink.
enum Pro147P1TodayChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("A window of whole hours has one spelling, on the reader's own clock", hourWindows),
        ("A date has no comma after its weekday where the day comes first", shortDays),
        ("Neighbours of one hue are told apart, and no two in a row are both pale", repeatedHues),
        ("Deep work's ink reads on its own chip and is not the focus blue", indigoInk),
        ("A quiet row stands one visible step from a session card in light and dark", quietRowStep),
        ("A place with nothing recorded is drawn strongly enough to see", emptyMarkShows),
    ]

    private static let australian = Locale(identifier: "en_AU")
    private static let nbsp = "\u{00A0}"

    private static func hourWindows() -> [String] {
        var problems: [String] = []
        let cases: [(Int, Int, String, String)] = [
            (9, 11, "en_AU", "9\(nbsp)am – 11\(nbsp)am"), (5, 12, "en_AU", "5\(nbsp)am – noon"),
            (12, 17, "en_US", "noon – 5\(nbsp)pm"), (21, 24, "en_AU", "9\(nbsp)pm – 12\(nbsp)am"),
            (9, 12, "en_GB", "09:00 – 12:00"),
        ]
        for (start, end, locale, expected) in cases {
            let text = DateFormats.wholeHourRange(start, end, locale: Locale(identifier: locale))
            expect(text == expected, "\(start) to \(end) in \(locale) should read “\(expected)”, got “\(text)”", &problems)
        }
        return problems
    }

    private static func shortDays() -> [String] {
        var problems: [String] = []
        // Midday on Monday 14 December 2026, read in UTC.
        let monday = Date(timeIntervalSince1970: 1_797_249_600)
        let day = DateFormats.shortDay(monday, locale: australian, in: .gmt)
        expect(day == "Mon 14 Dec", "an Australian day should read “Mon 14 Dec”, got “\(day)”", &problems)
        let american = DateFormats.shortDay(monday, locale: Locale(identifier: "en_US"), in: .gmt)
        expect(american == "Mon, Dec 14", "an American day keeps its comma, got “\(american)”", &problems)
        return problems
    }

    private static func repeatedHues() -> [String] {
        var problems: [String] = []
        let muted = HistorySplit.muted([.orange, .orange, .orange, .teal, .orange])
        expect(muted == [false, true, false, false, false], "paler neighbours were \(muted)", &problems)
        return problems
    }

    private static func indigoInk() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let ink = hex(StoryStyle.ink(.indigo), dark: dark)
            expect(ink != hex(StoryStyle.focus, dark: dark), "indigo is the focus blue, dark: \(dark)", &problems)
            let card = hex(StoryStyle.card, dark: dark)
            let chip = hex(Tokens.Palette.hue(.indigo).opacity(0.14), over: card, dark: dark)
            for (name, ground) in [("a card", card), ("its chip", chip), ("the canvas", hex(StoryStyle.canvas, dark: dark))] {
                let ratio = SelfTest.contrastRatio(ink, ground)
                expect(ratio >= 4.5, "indigo ink on \(name), dark: \(dark), is \(ratio):1", &problems)
            }
        }
        return problems
    }

    private static func quietRowStep() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let quiet = hex(StoryStyle.quietCard, over: hex(StoryStyle.canvas, dark: dark), dark: dark)
            let ratio = SelfTest.contrastRatio(quiet, hex(StoryStyle.card, dark: dark))
            expect(ratio >= 1.09, "a quiet row is \(ratio):1 from a card, dark: \(dark)", &problems)
        }
        return problems
    }

    private static func emptyMarkShows() -> [String] {
        var problems: [String] = []
        for dark in [false, true] {
            let card = hex(StoryStyle.card, dark: dark)
            let ratio = SelfTest.contrastRatio(hex(StoryStyle.emptyMark, over: card, dark: dark), card)
            expect(ratio >= 1.6, "the empty mark is \(ratio):1 on a card, dark: \(dark)", &problems)
        }
        return problems
    }

    /// A colour as drawn in one appearance, laid over an opaque ground.
    private static func hex(_ colour: Color, over ground: UInt32 = 0, dark: Bool) -> UInt32 {
        var result: UInt32 = 0
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let drawn = NSColor(colour).usingColorSpace(.sRGB) else { return }
            let parts = [(drawn.redComponent, 16), (drawn.greenComponent, 8), (drawn.blueComponent, 0)]
            for (part, shift) in parts {
                let under = CGFloat((ground >> UInt32(shift)) & 0xFF) / 255
                let mixed = part * drawn.alphaComponent + under * (1 - drawn.alphaComponent)
                result |= UInt32((min(1, max(0, mixed)) * 255).rounded()) << UInt32(shift)
            }
        }
        return result
    }
}
