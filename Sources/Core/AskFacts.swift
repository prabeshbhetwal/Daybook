import Foundation

/// The text every lookup hands the model. Fixed wording, so the model quotes
/// facts rather than composing them, and capped, so a long history cannot
/// crowd out the question in the model's small context window. Every figure
/// a question may want is worked out here or in the store, never by the
/// model: averages, the longest session, the difference between two periods.
/// Past periods are spoken of in the past tense, so the model copies "was".
enum AskFacts {
    static let maximumBytes = 1_024

    /// Said last by an answer that came from a search, while a session runs
    /// in the range: a search reads saved sessions, and the running one is
    /// saved only when it ends.
    static let runningNote = " A session running now is not counted until it ends."

    /// Text over the cap is cut at the last line break or `; ` that leaves it
    /// within the cap with the ellipsis, or mid-text when there is none. The
    /// `tail` is kept whole after it, and the cap includes it.
    static func capped(_ text: String, keeping tail: String = "") -> String {
        let limit = maximumBytes - tail.utf8.count
        guard text.utf8.count > limit else { return text + tail }
        let ellipsis = "…"
        var kept = ""
        var bytes = 0
        for character in text {
            let size = character.utf8.count
            if bytes + size > limit - ellipsis.utf8.count { break }
            kept.append(character)
            bytes += size
        }
        // A separator that begins right where the kept text ends already
        // marks a boundary; only otherwise fall back to the last one inside.
        let rest = text.dropFirst(kept.count)
        if !(rest.hasPrefix("\n") || rest.hasPrefix("; ")) {
            let cuts = ["\n", "; "].compactMap { kept.range(of: $0, options: .backwards)?.lowerBound }
            if let cut = cuts.max() { kept = String(kept[..<cut]) }
        }
        return kept + ellipsis + tail
    }

    static func focusTotals(_ range: AskRange, words: String?, _ totals: AskTotals,
                            sessionRunning: Bool = false) -> String {
        // A long breakdown gives up its oldest entries before anything else is cut.
        // Only a search leaves the running session out; the plain total counts it.
        let tail = words != nil && sessionRunning ? runningNote : ""
        var shown = totals.parts?.items.count ?? 0
        var text = totalsText(range, words: words, totals, parts: shown)
        while shown > 0, text.utf8.count + tail.utf8.count > maximumBytes {
            shown -= 1
            text = totalsText(range, words: words, totals, parts: shown)
        }
        return capped(text, keeping: tail)
    }

    /// The totals as one text, with the latest `shown` entries of the breakdown.
    private static func totalsText(_ range: AskRange, words: String?, _ totals: AskTotals, parts shown: Int) -> String {
        let app = totals.app.map { " \($0.name) itself was in front for \(DurationText.compact($0.total)) \(range.inPhrase)." }
        // What the words found beyond the sessions: the app's hours, a note's line.
        let found = (totals.appHours.map { " Most in front \($0)." } ?? "")
            + (totals.noteLine.map { " A matching note: “\($0)”." } ?? "")
        let phrase = placed(range, totals.dates)
        guard totals.sessions > 0 else {
            let pomoNote = words == nil
                ? (totals.pomodoro?.askSummarySentence.map { " Pomodoro: \($0)." } ?? "")
                : ""
            let none = totals.project.map { "No focus in the sessions assigned to the project “\($0)” \(phrase)." }
                ?? words.map { "No sessions match “\($0)” \(phrase)." } ?? "No focus recorded \(phrase)."
            return none + pomoNote + besideProject(totals, words) + (app ?? "") + found
        }
        let lead = subject(words, project: totals.project).map { "\($0) \(phrase)" } ?? sentenceStart(phrase)
        let verb = words == nil ? "focused over" : "over"
        var text = "\(lead): \(DurationText.compact(totals.focused)) \(verb) \(count(totals.sessions, "session"))"
            + " on \(count(totals.focusedDays, "day"))"
        if !range.isOneDay, totals.focusedDays > 1 {
            text += ", an average of \(DurationText.compact(totals.focused / Double(totals.focusedDays)))"
                + " on each day with focus"
        }
        for best in totals.best {
            text += "; the most focused \(best.unit) \(best.isCurrent ? "so far is" : "was") \(best.label), "
                + "with \(DurationText.compact(best.focused))"
        }
        if let first = totals.firstStart { text += "; the first session began at \(first)" }
        if let longest = totals.longest, totals.namesLongest {
            text += "; the longest finished session was \(longest.name) on \(longest.day), "
                + DurationText.compact(longest.worked)
        }
        text += "." + besideProject(totals, words)
        if !totals.top.isEmpty {
            text += " Most time went to: " + totals.top.prefix(5)
                .map { "\($0.name.prefix(60)): \(DurationText.compact($0.seconds))" }.joined(separator: "; ")
                + (totals.top.count > 5 ? "; and \(count(totals.top.count - 5, "other"))" : "") + "."
        }
        text += (app ?? "") + found
        if !totals.workTypes.isEmpty {
            text += " By category: " + totals.workTypes.map { "\($0.name) \(DurationText.compact($0.seconds))" }
                .joined(separator: ", ") + "."
        }
        if let streak = totals.streak {
            text += " The current streak is \(count(streak.days, "day")), since \(streak.since)."
        }
        if let parts = totals.parts, shown > 0 {
            let items = parts.items.suffix(shown).map { "\($0.label) \(DurationText.compact($0.focused))" }
            let some = shown < parts.items.count ? ", the latest \(shown) of \(parts.items.count)" : ""
            text += " By \(parts.name)\(some): \(items.joined(separator: ", "))."
        }
        if let pomoLine = totals.pomodoro?.askSummarySentence {
            text += " Pomodoro: \(pomoLine)."
        }
        return text
    }

    /// What a search counted: nil when it is all focus.
    private static func subject(_ words: String?, project: String?) -> String? {
        project.map { "Sessions assigned to the project “\($0)”" } ?? words.map { "Sessions matching “\($0)”" }
    }

    /// The sessions a project's name finds that are not assigned to it, said apart from its own.
    private static func besideProject(_ totals: AskTotals, _ words: String?) -> String {
        guard totals.project != nil, let words, let beside = totals.besideProject, beside.sessions > 0 else { return "" }
        return " Not assigned to it but matching “\(words)”: \(DurationText.compact(beside.focused)) over "
            + "\(count(beside.sessions, "session"))."
    }

    /// Two ranges' focus and the difference between them, worked out from
    /// the minutes shown, so the figures given add up as the reader checks them.
    /// `app` is the app the words name, with its own time in each period, which
    /// comes first: it is not the time of the sessions it was used in. `pace`
    /// sets the period still going against the same stretch of the earlier one.
    static func comparison(_ first: AskSide, _ second: AskSide, words: String?, project: String? = nil,
                           app: (name: String, first: TimeInterval, second: TimeInterval)? = nil,
                           pace: AskPace? = nil, sessionRunning: Bool = false) -> String {
        let sessions = difference(subject(words, project: project) ?? "Focus", first, second)
        let level = pace.map(paceText) ?? ""
        let tail = words != nil && sessionRunning ? runningNote : ""
        guard let app else { return capped(sessions + level, keeping: tail) }
        var one = first, two = second
        one.focused = app.first
        two.focused = app.second
        return capped(difference("\(app.name) in front", one, two) + level + " " + sessions, keeping: tail)
    }

    /// ` Up to the same point last week (Wed 8 Nov, 9:13am): 1h, so this week so far has 30m more.`
    private static func paceText(_ pace: AskPace) -> String {
        let now = shownMinutes(pace.current), then = shownMinutes(pace.earlier)
        let verdict = now == then ? "the same as \(pace.currentTitle) so far"
            : "so \(pace.currentTitle) so far has \(DurationText.compact(abs(now - then))) \(now > then ? "more" : "less")"
        return " Up to the same point \(pace.earlierPhrase) (\(pace.moment)): \(DurationText.compact(then)), \(verdict)."
    }

    private static func difference(_ subject: String, _ first: AskSide, _ second: AskSide) -> String {
        // The verdict names the dates too: told only "this month has less than last month", the
        // model said September had less than October when it was the other way round.
        func named(_ side: AskSide) -> String {
            side.range.title + (side.isCurrent ? " so far" : "") + (side.dates.map { " (\($0))" } ?? "")
        }
        func phrase(_ side: AskSide) -> String {
            side.range.inPhrase + (side.isCurrent ? " so far" : "") + (side.dates.map { " (\($0))" } ?? "")
        }
        let a = shownMinutes(first.focused), b = shownMinutes(second.focused)
        var text = "\(subject) \(phrase(first)): \(DurationText.compact(a)); "
            + "\(phrase(second)): \(DurationText.compact(b)). "
        if a == b {
            text += "\(sentenceStart(named(first))) and \(named(second)) are level."
        } else {
            text += "\(sentenceStart(named(first))) has \(DurationText.compact(abs(a - b))) "
                + "\(a > b ? "more" : "less") than \(named(second))."
        }
        return text
    }

    static func bestHours(_ range: AskRange, span: String,
                          window: (startHour: Int, seconds: TimeInterval)?, strongest: String?,
                          locale: Locale = Locale(identifier: "en_AU")) -> String {
        // The model reads every clock in one style, whatever the region.
        guard let window else {
            return capped("Not enough focus \(range.inPhrase) to tell; it needs at least 30m.")
        }
        var text = "\(span): most focus \(windowLabel(window.startHour, locale: locale)) (\(DurationText.compact(window.seconds)))"
        if let strongest { text += "; strongest \(strongest)" }
        return capped(text + ".")
    }

    /// `matched` is how many sessions matched, when `lines` holds only the
    /// newest of them. Empty words list every session in the range. Only whole
    /// lines are listed, and the text says how many of the sessions they are.
    static func sessions(_ range: AskRange, words: String, lines: [AskSessionLine],
                         matched: Int? = nil, sessionRunning: Bool = false, lead: String = "",
                         project: String? = nil) -> String {
        let total = max(matched ?? 0, lines.count)
        guard !lines.isEmpty else {
            let none = words.isEmpty ? "No sessions recorded" : noMatch(words, project: project)
            return capped("\(none) \(range.inPhrase).", keeping: sessionTail(0, 0, sessionRunning))
        }
        let shown = fittedSessions(range, words: words, lines: lines, total: total, sessionRunning: sessionRunning,
                                   lead: lead)
        return capped(lead + shown.joined(separator: "\n"), keeping: sessionTail(shown.count, total, sessionRunning))
    }

    /// How many of the lines `sessions` lists, given the same.
    static func sessionsShown(_ range: AskRange, words: String, lines: [AskSessionLine], matched: Int,
                              sessionRunning: Bool, lead: String = "") -> Int {
        fittedSessions(range, words: words, lines: lines, total: max(matched, lines.count),
                       sessionRunning: sessionRunning, lead: lead).count
    }

    private static func sessionTail(_ shown: Int, _ total: Int, _ sessionRunning: Bool) -> String {
        (shown < total ? " Newest \(shown) of \(total)." : "") + (sessionRunning ? runningNote : "")
    }

    /// The newest lines the cap holds, whole. A day asked about whole gives up
    /// its notes and then its end times before it gives up a session, so a
    /// busy day keeps its morning.
    private static func fittedSessions(_ range: AskRange, words: String, lines: [AskSessionLine], total: Int,
                                       sessionRunning: Bool, lead: String) -> [String] {
        func fits(_ texts: [String]) -> Bool {
            texts.reduce(lead.utf8.count) { $0 + $1.utf8.count + 1 } - 1
                + sessionTail(texts.count, total, sessionRunning).utf8.count <= maximumBytes
        }
        var texts = lines.map { sessionLine($0, note: 80) }
        if range.isOneDay, words.isEmpty {
            if !fits(texts) { texts = lines.map { sessionLine($0, note: 30) } }
            if !fits(texts) { texts = lines.map { sessionLine($0, note: 0) } }
            if !fits(texts) {
                texts = lines.map { "\($0.name.prefix(40)) \u{00B7} from \($0.time) (worked \(DurationText.compact($0.worked)))" }
            }
        }
        while texts.count > 1, !fits(texts) { texts.removeLast() }
        return texts
    }

    /// Explicit clock range + "(worked …)" keeps the 3B model from reading
    /// a duration like `4h 25m` as an end time like `4:25pm`.
    private static func sessionLine(_ line: AskSessionLine, note length: Int) -> String {
        let span: String
        if !line.time.isEmpty, !line.endTime.isEmpty {
            span = "from \(line.time) to \(line.endTime) (worked \(DurationText.compact(line.worked)))"
        } else if !line.time.isEmpty {
            span = "from \(line.time) (worked \(DurationText.compact(line.worked)))"
        } else {
            span = "worked \(DurationText.compact(line.worked))"
        }
        var text = "\(line.day) · \(line.name) · \(span)"
        if length > 0, let note = line.note, !note.isEmpty { text += " · note: \(note.prefix(length))" }
        return text
    }

    static func appTime(_ range: AskRange,
                        app: (query: String, name: String?, total: TimeInterval, sessions: Int)?,
                        top: [(name: String, total: TimeInterval)], sessionRunning: Bool = false,
                        hours: [TimeInterval]? = nil,
                        visits: [(range: String, duration: TimeInterval)] = [],
                        duringFocus: TimeInterval? = nil,
                        outsideSessions: TimeInterval? = nil,
                        includesLive: Bool = false, isKnown: Bool = true) -> String {
        let phrase = hours.flatMap(hoursPhrase)
        if let app {
            guard let name = app.name else {
                let none = "No app called “\(app.query)” was used \(range.inPhrase)."
                guard !isKnown else { return capped(none) }
                // Not "you did not use it": the name may be one Daybook does not know the app by.
                return capped(none + " Daybook has never recorded an app by that name, so it may know it by another."
                              + (top.isEmpty ? "" : " " + mostUsed(range, top)))
            }
            var parts: [String] = []
            let liveNote = includesLive ? " (live frontmost active time; pauses after 3m idle)" : ""
            parts.append("\(name) \(range.inPhrase): \(DurationText.compact(app.total)) in front\(liveNote)")
            if let focus = duringFocus, let outside = outsideSessions, focus > 0 || outside > 0 {
                if focus > 0 && outside > 0 {
                    parts.append("\(DurationText.compact(focus)) during focus, \(DurationText.compact(outside)) outside sessions")
                } else if focus > 0 {
                    parts.append("all during focus")
                } else {
                    parts.append("all outside focus sessions")
                }
            }
            parts.append("used in \(count(app.sessions, "session"))")
            if !visits.isEmpty {
                let listed = visits.prefix(4).map { "\($0.range) (\(DurationText.compact($0.duration)))" }
                    .joined(separator: ", ")
                parts.append("visits: \(listed)")
            }
            if let phrase { parts.append("most in front \(phrase)") }
            return capped(parts.joined(separator: "; ") + ".")
        }
        guard !top.isEmpty else { return capped("No app use recorded \(range.inPhrase).") }
        return capped(mostUsed(range, top) + (phrase.map { " Busiest hours: \($0)." } ?? ""))
    }

    private static func mostUsed(_ range: AskRange, _ top: [(name: String, total: TimeInterval)]) -> String {
        let apps = top.prefix(5).map { "\($0.name) \(DurationText.compact($0.total))" }
        return "Most-used apps \(range.inPhrase): \(apps.joined(separator: ", "))."
    }

    /// The up to three clock hours with the most time, each at least a
    /// minute, most first and the earlier hour on a tie; nil with none. Each
    /// hour is a span with its duration, so a clock time never stands bare
    /// beside one. `hours` has an entry for each hour of the day, from 0.
    static func hoursPhrase(_ hours: [TimeInterval]) -> String? {
        let top = hours.enumerated().filter { $0.element >= 60 }
            .sorted { $0.element == $1.element ? $0.offset < $1.offset : $0.element > $1.element }
            .prefix(3)
        // Any ordinary day carries the hour; the label reads only its clock hour.
        let day = Date(timeIntervalSinceReferenceDate: 43_200)
        func label(_ hour: Int) -> String {
            // Not 12am, which the model read as the next morning (as `askTime` says).
            if hour % 24 == 0 { return midnight }
            // The model reads every clock in one style, whatever the region.
            return DateFormats.hourLabel(Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: day) ?? day,
                                         locale: Locale(identifier: "en_AU"))
        }
        let spans = top.map { "from \(label($0.offset)) to \(label($0.offset + 1)) (\(DurationText.compact($0.element)))" }
        switch spans.count {
        case 0: return nil
        case 1: return spans[0]
        case 2: return "\(spans[0]), then \(spans[1])"
        default: return "\(spans[0]), then \(spans[1]) and \(spans[2])"
        }
    }

    /// A search that found nothing in its range, then the whole record's
    /// matches, cut as one list so "Newest 10 of N." and the running-session
    /// note are kept whole and said once.
    static func sessionsElsewhere(_ range: AskRange, words: String, lines: [AskSessionLine],
                                  matched: Int? = nil, sessionRunning: Bool = false, project: String? = nil) -> String {
        sessions(.allTime, words: words, lines: lines, matched: matched, sessionRunning: sessionRunning,
                 lead: elsewhereLead(range, words: words, project: project))
    }

    static func elsewhereLead(_ range: AskRange, words: String, project: String? = nil) -> String {
        "\(noMatch(words, project: project)) \(range.inPhrase). In all your history:\n"
    }

    /// What a list says when the words, or the project they name, have no session.
    static func noMatch(_ words: String, project: String?) -> String {
        project.map { "No sessions assigned to the project “\($0)”" } ?? "No sessions match “\(words)”"
    }

    /// How a sentence places a range, with the dates a relative one covers:
    /// `last month (September 2026)`. Asked about September and August, the
    /// model compared this month with last month and called them September
    /// and August (probe, 2026-10-10); named, the months show the mix-up.
    static func placed(_ range: AskRange, _ dates: String?) -> String {
        range.inPhrase + (dates.map { " (\($0))" } ?? "")
    }

    /// What a lookup says of a period it cannot look up: a date the calendar
    /// lacks, such as 31 February, or words it cannot read as a period.
    static func noSuchPeriod(_ raw: String) -> String {
        AskRange.isWrittenAsDate(raw) ? "There is no such date as “\(raw)”."
            : "Daybook could not read “\(raw)” as a period. Name one such as today, last tuesday, this week, "
                + "last month, september or all time."
    }

    /// What a lookup says once an answer has made all the lookups it may.
    static let lookupLimitReached = "Lookup limit reached for this question. Answer from what the earlier lookups returned."

    /// What the gate says when a model names a lookup there is none of.
    static func unknownLookup(_ name: String) -> String { "No lookup called “\(name)”." }

    /// What a lookup says about a period that starts after today.
    static func stillToCome(_ range: AskRange) -> String { "\(sentenceStart(range.title)) is still to come." }

    static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }

    private static func sentenceStart(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// Seconds cut to the whole minutes `DurationText.compact` shows.
    static func shownMinutes(_ seconds: TimeInterval) -> TimeInterval {
        TimeInterval((DurationText.wholeSeconds(seconds) ?? 0) / 60 * 60)
    }

    /// The two-hour window as the clock writes it: `9 am – 11 am`, or
    /// `09:00 – 11:00` on a 24-hour clock.
    private static func windowLabel(_ startHour: Int, locale: Locale) -> String {
        "\(DateFormats.wholeHour(startHour, locale: locale)) – \(DateFormats.wholeHour(startHour + 2, locale: locale))"
    }
}
