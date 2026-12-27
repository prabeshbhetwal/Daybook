import Foundation

/// Which duration a sentence gives to which name. Only a pair that touches is
/// read, "Thesis took 45m", "Editing's 30 minutes" or "45m on Thesis"; a
/// duration that could be another name's, or is a difference ("45m more"), is
/// paired with none, since a wrong pairing would refuse a true sentence.
enum NamedFigures {
    /// The text as its sentences and lines.
    static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"([.!?;])\s+"#, with: "$1\n", options: .regularExpression)
            .components(separatedBy: "\n")
    }

    /// Each lower-cased name with the seconds the sentence gives it.
    static func pairs(of names: [String], in sentence: String) -> [(name: String, seconds: Double)] {
        let text = sentence.lowercased()
        let named = places(of: names, in: text)
        guard !named.isEmpty else { return [] }
        let spans = named.map { $0.range }
        let times = durations(in: text).filter { time in
            !spans.contains { $0.overlaps(time.range) }
                && !matches(differenceAfter, String(text[time.range.upperBound...]))
                && !matches(boundBefore, String(text[..<time.range.lowerBound]))
        }
        func between(_ first: Range<String.Index>, _ second: Range<String.Index>) -> String {
            String(text[first.upperBound..<second.lowerBound])
        }
        // The name before each duration, and the name after it, that touch it.
        var lead: [Int: Int] = [:]
        var trail: [Int: Int] = [:]
        for (index, time) in times.enumerated() {
            if let before = spans.lastIndex(where: { $0.upperBound <= time.range.lowerBound }),
               matches(leadGap, between(spans[before], time.range)) { lead[index] = before }
            if let after = spans.firstIndex(where: { $0.lowerBound >= time.range.upperBound }),
               matches(trailGap, between(time.range, spans[after])) { trail[index] = after }
        }
        let led = Set(lead.values), trailed = Set(trail.values)
        var found: [(name: String, seconds: Double)] = []
        for (index, time) in times.enumerated() {
            // "Thesis and Email took 1h and 30m", "1h and 30m on Thesis and Email": the order says whose, so neither is read.
            let first = lead[index].flatMap { name -> Int? in
                if name > 0, !trailed.contains(name - 1), matches(listGap, between(spans[name - 1], spans[name])) { return nil }
                if index + 1 < times.count, trail[index + 1] == nil,
                   matches(listGap, between(time.range, times[index + 1].range)) { return nil }
                return name
            }
            let second = trail[index].flatMap { name -> Int? in
                if name + 1 < spans.count, !led.contains(name + 1),
                   matches(listGap, between(spans[name], spans[name + 1])) { return nil }
                if index > 0, lead[index - 1] == nil,
                   matches(listGap, between(times[index - 1].range, time.range)) { return nil }
                return name
            }
            if let first, let second, named[first].name != named[second].name { continue }
            if let owner = first ?? second { found.append((name: named[owner].name, seconds: time.value)) }
        }
        return found
    }

    /// Where each name stands as whole words in the lower-cased text, in
    /// order; a name inside a longer one ("Thesis" in "Thesis review") is not named.
    static func places(of names: [String], in text: String) -> [(name: String, range: Range<String.Index>)] {
        var found: [(name: String, range: Range<String.Index>)] = []
        for name in names.sorted(by: { ($0.count, $0) > ($1.count, $1) }) where !name.isEmpty && text.contains(name) {
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}])"#
            var from = text.startIndex
            while let hit = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex), !hit.isEmpty {
                if !found.contains(where: { $0.range.overlaps(hit) }) { found.append((name: name, range: hit)) }
                from = hit.upperBound
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    // MARK: - Patterns

    private static let durationPattern: String = {
        let ones = "one|two|three|four|five|six|seven|eight|nine"
        let teens = "ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen"
        let number = #"(?:\d+(?:\.\d+)?|(?:twenty|thirty|forty|fifty)(?:[- ](?:"# + ones + "))?|sixty|ninety|"
            + teens + "|" + ones + ")[ -]?"
        let hours = number + "(?:hours?|hrs?|h)(?![a-z])"
        let minutes = number + "(?:minutes?|mins?|m)(?![a-z])"
        return #"(?<![\w.])(?:"# + hours + "(?:(?:,| and)? ?" + minutes + ")?|" + minutes + ")"
    }()

    /// What may lie between a name and the duration that is its own.
    private static let leadGap = #"^["”’'*_)]*(?:['’]s)?["”*_)\s:(|–—-]*"#
        + #"(?:(?:was|were|is|took|takes?|had|has|got|gets|lasted|ran|for|in front|open|used|came to|totall?ed|reached"#
        + #"|only|about|just|nearly|around|you|focused|spent|worked|recorded|focus|time|total|sessions?|so far)[\s:]+)*["“*_]*$"#
    /// What may lie between a duration and the name it belongs to.
    private static let trailGap = #"^\s+(?:(?:of (?:focus|work|time)|focused|working|was|were|went|spent)\s+)*"#
        + #"(?:(?:in|on|for|to|of|during|using)\s+)?(?:the\s+)?["“‘'*_]*$"#
    private static let listGap = #"^(?:\s*,\s*|\s*,?\s+(?:and|&)\s+)$"#
    private static let differenceAfter = #"^\s+(?:of (?:focus|time)\s+)?(?:more|less|fewer|longer|shorter|extra|ahead|behind|under"#
        + #"|over|above|below|short|left|to go|before|after|later|earlier|each|a day|per|on average|limit|goal)\b"#
    private static let boundBefore = #"(?:than|over|under|least|most|average of|up to|first|last|another|extra|goal of|limit of|every)\s+$"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Each duration in the lower-cased text, in digits or in words, in order.
    private static func durations(in text: String) -> [(value: Double, range: Range<String.Index>)] {
        var found: [(value: Double, range: Range<String.Index>)] = []
        var from = text.startIndex
        while let hit = text.range(of: durationPattern, options: .regularExpression, range: from..<text.endIndex), !hit.isEmpty {
            if let value = NoteFigure.duration(String(text[hit])) { found.append((value: value, range: hit)) }
            from = hit.upperBound
        }
        return found
    }
}

extension NoteFigure {
    /// The seconds of the duration a text states, if it states one.
    static func duration(_ text: String) -> Double? {
        held(in: text).first { $0.kind == .duration }?.value
    }
}
