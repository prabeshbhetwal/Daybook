import Foundation

/// A pure, chronological 3-level breakdown of a session for the Hybrid nested
/// timeline tree:
/// - Level 1: the session itself (with `categories` totals for clickable filter pills)
/// - Level 2: chronological category blocks, mid-session breaks, and long gaps
/// - Level 3: per-app timed windows inside each block, plus coalesced quick hops
///
/// Built solely from `RecordedActivity` + any contained breaks + the user's
/// `AppPurpose` mapping, without altering `ActivityConstants` or `Beat` files.
struct SessionChronologyTree: Equatable {
    enum Filter: Hashable, Equatable {
        case all
        case purpose(AppPurpose)
        case breaks
    }

    struct AppVisit: Identifiable, Equatable {
        let start: Date
        let end: Date
        let bundleID: String
        let appName: String
        let purpose: AppPurpose

        var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
        var id: String {
            "\(bundleID)-\(Int(start.timeIntervalSinceReferenceDate))-\(Int(end.timeIntervalSinceReferenceDate))"
        }
    }

    struct AppSummary: Identifiable, Equatable {
        let bundleID: String
        let appName: String
        let purpose: AppPurpose
        let seconds: TimeInterval
        /// Chronological, non-overlapping windows for this app inside its parent
        /// block (consecutive visits separated by <= `windowBridge` are merged).
        let windows: [DateInterval]
        /// Raw foreground visits recorded for this app inside its parent block.
        let visitCount: Int
        let firstStart: Date

        var id: String { bundleID }
    }

    struct CategoryBlock: Identifiable, Equatable {
        let id: String
        let purpose: AppPurpose
        let start: Date
        let end: Date
        /// Active foreground seconds across primary apps and any absorbed quick hops.
        let activeSeconds: TimeInterval
        let apps: [AppSummary]
        /// Raw `< hopThreshold` detours into other categories absorbed into this block.
        let quickHops: [AppVisit]
        /// Per-app grouped summary of `quickHops` (1 row per app, bridged spans,
        /// switch counts) so the UI never dumps raw switch-by-switch telemetry.
        let briefSwitchApps: [AppSummary]
        /// True for isolated brief check-ins (`< microBlipThreshold`) inside a
        /// session that also contains substantial work blocks.
        let isBriefCheck: Bool

        var hasQuickHops: Bool { !briefSwitchApps.isEmpty }
        var briefSwitchSeconds: TimeInterval { briefSwitchApps.reduce(0) { $0 + $1.seconds } }

        /// Concise inline preview of the primary app(s) on a collapsed block line,
        /// e.g. `"Dia"`, `"Dia, Claude"`, or `"Dia, Claude +2"`.
        var leadAppSummary: String {
            switch apps.count {
            case 0: return ""
            case 1: return apps[0].appName
            case 2: return "\(apps[0].appName), \(apps[1].appName)"
            default: return "\(apps[0].appName), \(apps[1].appName) +\(apps.count - 2)"
            }
        }
    }

    struct BreakNode: Identifiable, Equatable {
        let rest: RestEntry
        let receipt: AwayDecisionReceipt?

        var id: String { "break-\(rest.id.uuidString)" }
    }

    enum Node: Identifiable, Equatable {
        case block(CategoryBlock)
        case breakNode(BreakNode)
        case gap(start: Date, end: Date)

        var start: Date {
            switch self {
            case .block(let block): return block.start
            case .breakNode(let brk): return brk.rest.start
            case .gap(let start, _): return start
            }
        }

        var end: Date {
            switch self {
            case .block(let block): return block.end
            case .breakNode(let brk): return brk.rest.end
            case .gap(_, let end): return end
            }
        }

        var id: String {
            switch self {
            case .block(let block): return block.id
            case .breakNode(let brk): return brk.id
            case .gap(let start, let end):
                return "gap-\(Int(start.timeIntervalSinceReferenceDate))-\(Int(end.timeIntervalSinceReferenceDate))"
            }
        }
    }

    /// A natural stretch of a long session (split at major away gaps or
    /// time-of-day boundaries) so multi-hour days collapse into 3–4 readable chapters.
    struct Chapter: Identifiable, Equatable {
        let id: String
        let title: String
        let summary: String
        let start: Date
        let end: Date
        let activeSeconds: TimeInterval
        let blockCount: Int
        let breakCount: Int
        let dominantPurpose: AppPurpose?
        let nodes: [Node]
    }

    /// Top-level items when a long session renders in chapter mode: collapsible
    /// chapters separated by any major inter-chapter unrecorded gaps.
    enum ChapterEntry: Identifiable, Equatable {
        case chapter(Chapter)
        case gap(start: Date, end: Date)

        var id: String {
            switch self {
            case .chapter(let chapter): return chapter.id
            case .gap(let start, let end):
                return "chapter-gap-\(Int(start.timeIntervalSinceReferenceDate))-\(Int(end.timeIntervalSinceReferenceDate))"
            }
        }
    }

    struct CategoryTotal: Identifiable, Equatable {
        let purpose: AppPurpose
        let seconds: TimeInterval

        var id: String { purpose.rawValue }
    }

    /// Default hop-coalescing ceiling (4 minutes): brief switches under this
    /// duration are folded into surrounding blocks as expandable quick hops.
    static let defaultHopThreshold: TimeInterval = 240
    /// Gaps shorter than 15 minutes stay silent so brief pauses do not shatter
    /// continuous work into dozens of fragments (gaps are never counted as active time).
    static let defaultMinGapSeconds: TimeInterval = 900
    /// Consecutive visits to the same app inside one block separated by <= 5 minutes
    /// merge into a single readable time window.
    static let defaultWindowBridgeSeconds: TimeInterval = 300
    /// Isolated blocks shorter than 2 minutes inside a larger session render as
    /// quiet brief check-ins rather than full category rows.
    static let defaultMicroBlipThreshold: TimeInterval = 120
    /// Interior gaps >= 30 minutes split a long session into natural chapters.
    static let defaultChapterGapSeconds: TimeInterval = 1_800
    /// Sessions with more than this many non-gap rows (and > 1 chapter) group
    /// into collapsible chapters instead of dumping every block at once.
    static let defaultChapterRowThreshold = 6

    let categories: [CategoryTotal]
    let breakSeconds: TimeInterval
    let breakCount: Int
    let nodes: [Node]
    let chapterEntries: [ChapterEntry]
    let rawBlockCount: Int

    var isEmpty: Bool { nodes.isEmpty }
    var totalActiveSeconds: TimeInterval { categories.reduce(0) { $0 + $1.seconds } }
    var chapters: [Chapter] {
        chapterEntries.compactMap { entry in
            if case .chapter(let chapter) = entry { return chapter }
            return nil
        }
    }
    var nonGapNodeCount: Int {
        nodes.reduce(0) { count, node in
            if case .gap = node { return count }
            return count + 1
        }
    }
    /// True when the session is dense enough to benefit from collapsible chapters.
    var usesChapters: Bool {
        chapters.count > 1 && nonGapNodeCount > Self.defaultChapterRowThreshold
    }

    func filteredNodes(by filter: Filter) -> [Node] {
        switch filter {
        case .all:
            return nodes
        case .purpose(let wanted):
            return nodes.filter { node in
                if case .block(let block) = node { return block.purpose == wanted }
                return false
            }
        case .breaks:
            return nodes.filter { node in
                if case .breakNode = node { return true }
                return false
            }
        }
    }

    /// Builds the chronological nested tree from a session's `RecordedActivity`
    /// and any contained mid-session breaks.
    static func build(activity: RecordedActivity?,
                      nestedBreaks: [BreakNode] = [],
                      purpose: (String) -> AppPurpose,
                      hopThreshold: TimeInterval = defaultHopThreshold,
                      minGapSeconds: TimeInterval = defaultMinGapSeconds,
                      windowBridgeSeconds: TimeInterval = defaultWindowBridgeSeconds,
                      microBlipThreshold: TimeInterval = defaultMicroBlipThreshold,
                      chapterGapSeconds: TimeInterval = defaultChapterGapSeconds,
                      calendar: Calendar = .current) -> SessionChronologyTree {
        let sortedBreaks = nestedBreaks.sorted {
            $0.rest.start == $1.rest.start ? $0.rest.id.uuidString < $1.rest.id.uuidString : $0.rest.start < $1.rest.start
        }
        let breakSpans = sortedBreaks.map { DateInterval(start: $0.rest.start, end: $0.rest.end) }

        enum Piece {
            case visit(AppVisit)
            case gap(start: Date, end: Date)
            case breakNode(BreakNode)

            var start: Date {
                switch self {
                case .visit(let visit): return visit.start
                case .gap(let start, _): return start
                case .breakNode(let brk): return brk.rest.start
                }
            }
        }

        var pieces: [Piece] = []
        var totalsByPurpose: [AppPurpose: TimeInterval] = [:]

        for interval in activity?.intervals ?? [] where interval.duration > 0 {
            let slices = subtract(breakSpans, from: DateInterval(start: interval.start, end: interval.end))
            for slice in slices {
                if let bundleID = interval.bundleID, let appName = interval.appName {
                    let resolved = purpose(bundleID)
                    let visit = AppVisit(start: slice.start, end: slice.end,
                                         bundleID: bundleID, appName: appName, purpose: resolved)
                    totalsByPurpose[resolved, default: 0] += visit.duration
                    pieces.append(.visit(visit))
                } else {
                    pieces.append(.gap(start: slice.start, end: slice.end))
                }
            }
        }
        for brk in sortedBreaks {
            pieces.append(.breakNode(brk))
        }
        pieces.sort { $0.start < $1.start }

        // Merge consecutive gaps before splitting into barrier-free work segments.
        var mergedPieces: [Piece] = []
        for piece in pieces {
            if case .gap(let start, let end) = piece,
               case .gap(let prevStart, let prevEnd) = mergedPieces.last,
               start <= prevEnd + 1 {
                mergedPieces[mergedPieces.count - 1] = .gap(start: prevStart, end: max(prevEnd, end))
            } else {
                mergedPieces.append(piece)
            }
        }

        var nodes: [Node] = []
        var currentVisits: [AppVisit] = []
        var rawBlockCount = 0

        func flushVisits() {
            guard !currentVisits.isEmpty else { return }
            let (blocks, rawCount) = buildSegmentBlocks(from: currentVisits,
                                                        hopThreshold: hopThreshold,
                                                        windowBridge: windowBridgeSeconds)
            rawBlockCount += rawCount
            nodes.append(contentsOf: blocks.map { .block($0) })
            currentVisits.removeAll(keepingCapacity: true)
        }

        for piece in mergedPieces {
            switch piece {
            case .visit(let visit):
                currentVisits.append(visit)
            case .breakNode(let brk):
                flushVisits()
                nodes.append(.breakNode(brk))
            case .gap(let start, let end):
                guard end.timeIntervalSince(start) >= minGapSeconds else { continue }
                flushVisits()
                nodes.append(.gap(start: start, end: end))
            }
        }
        flushVisits()

        // Drop leading/trailing gaps so only interior unrecorded stretches show as nodes.
        while case .gap = nodes.first { nodes.removeFirst() }
        while case .gap = nodes.last { nodes.removeLast() }

        // Demote isolated micro-blips (< microBlipThreshold) only when the session
        // also contains substantial work blocks; tiny live sessions stay normal.
        let hasSubstantialBlock = nodes.contains { node in
            if case .block(let block) = node { return block.activeSeconds >= microBlipThreshold }
            return false
        }
        if hasSubstantialBlock, microBlipThreshold > 0 {
            nodes = nodes.map { node in
                guard case .block(let block) = node, block.activeSeconds < microBlipThreshold else {
                    return node
                }
                return .block(CategoryBlock(id: block.id, purpose: block.purpose,
                                            start: block.start, end: block.end,
                                            activeSeconds: block.activeSeconds,
                                            apps: block.apps, quickHops: block.quickHops,
                                            briefSwitchApps: block.briefSwitchApps,
                                            isBriefCheck: true))
            }
        }

        let chapterEntries = buildChapterEntries(from: nodes,
                                                 chapterGapSeconds: chapterGapSeconds,
                                                 calendar: calendar)

        var categories: [CategoryTotal] = []
        for (itemPurpose, seconds) in totalsByPurpose where seconds > 0 {
            categories.append(CategoryTotal(purpose: itemPurpose, seconds: seconds))
        }
        categories.sort { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            return lhs.purpose.rawValue < rhs.purpose.rawValue
        }
        let breakSeconds = sortedBreaks.reduce(0) { $0 + $1.rest.length }

        return SessionChronologyTree(categories: categories,
                                     breakSeconds: breakSeconds,
                                     breakCount: sortedBreaks.count,
                                     nodes: nodes,
                                     chapterEntries: chapterEntries,
                                     rawBlockCount: rawBlockCount)
    }

    // MARK: - Coalescing Helpers

    private struct MutableRun {
        var purpose: AppPurpose
        var start: Date
        var end: Date
        var primaryVisits: [AppVisit]
        var quickHops: [AppVisit]

        var primarySeconds: TimeInterval { primaryVisits.reduce(0) { $0 + $1.duration } }
        var totalActiveSeconds: TimeInterval {
            primarySeconds + quickHops.reduce(0) { $0 + $1.duration }
        }
    }

    private static func buildSegmentBlocks(from visits: [AppVisit],
                                           hopThreshold: TimeInterval,
                                           windowBridge: TimeInterval) -> ([CategoryBlock], Int) {
        // Pass 1: group consecutive visits with the same AppPurpose.
        var runs: [MutableRun] = []
        for visit in visits {
            if let last = runs.indices.last, runs[last].purpose == visit.purpose {
                runs[last].end = max(runs[last].end, visit.end)
                runs[last].primaryVisits.append(visit)
            } else {
                runs.append(MutableRun(purpose: visit.purpose, start: visit.start, end: visit.end,
                                       primaryVisits: [visit], quickHops: []))
            }
        }
        let rawCount = runs.count

        // Pass 2: absorb rapid < hopThreshold detours into surrounding blocks.
        if hopThreshold > 0, runs.count > 1 {
            var changed = true
            while changed, runs.count > 1 {
                changed = false
                // First prefer sandwich merges (A -> short B -> A) so returning
                // to the same work category stays one continuous block.
                if let idx = runs.indices.first(where: { i in
                    i > 0 && i + 1 < runs.count
                        && runs[i].primarySeconds < hopThreshold
                        && runs[i - 1].purpose == runs[i + 1].purpose
                }) {
                    var merged = runs[idx - 1]
                    let middle = runs[idx]
                    let after = runs[idx + 1]
                    merged.end = max(merged.end, max(middle.end, after.end))
                    merged.primaryVisits.append(contentsOf: after.primaryVisits)
                    merged.quickHops.append(contentsOf: middle.primaryVisits)
                    merged.quickHops.append(contentsOf: middle.quickHops)
                    merged.quickHops.append(contentsOf: after.quickHops)
                    runs.replaceSubrange((idx - 1)...(idx + 1), with: [merged])
                    changed = true
                    continue
                }

                // Otherwise absorb any short detour into an adjacent major block
                // (>= hopThreshold), preferring the longer qualifying neighbour.
                if let idx = runs.indices.first(where: { i in
                    guard runs[i].primarySeconds < hopThreshold else { return false }
                    let leftQualifies = i > 0 && runs[i - 1].totalActiveSeconds >= hopThreshold
                    let rightQualifies = i + 1 < runs.count && runs[i + 1].totalActiveSeconds >= hopThreshold
                    return leftQualifies || rightQualifies
                }) {
                    let left = idx > 0 && runs[idx - 1].totalActiveSeconds >= hopThreshold ? idx - 1 : nil
                    let right = idx + 1 < runs.count && runs[idx + 1].totalActiveSeconds >= hopThreshold ? idx + 1 : nil
                    let target: Int
                    switch (left, right) {
                    case let (l?, r?):
                        target = runs[r].totalActiveSeconds > runs[l].totalActiveSeconds ? r : l
                    case let (l?, nil):
                        target = l
                    case let (nil, r?):
                        target = r
                    case (nil, nil):
                        continue
                    }
                    let short = runs[idx]
                    runs[target].start = min(runs[target].start, short.start)
                    runs[target].end = max(runs[target].end, short.end)
                    runs[target].quickHops.append(contentsOf: short.primaryVisits)
                    runs[target].quickHops.append(contentsOf: short.quickHops)
                    runs.remove(at: idx)
                    // After removing a boundary short hop, merge adjacent same-purpose blocks if they now touch.
                    if idx > 0 && idx < runs.count && runs[idx - 1].purpose == runs[idx].purpose {
                        var joined = runs[idx - 1]
                        let next = runs[idx]
                        joined.end = max(joined.end, next.end)
                        joined.primaryVisits.append(contentsOf: next.primaryVisits)
                        joined.quickHops.append(contentsOf: next.quickHops)
                        runs.replaceSubrange((idx - 1)...idx, with: [joined])
                    }
                    changed = true
                }
            }
        }

        let blocks = runs.map { run -> CategoryBlock in
            let apps = summarizeApps(from: run.primaryVisits, bridge: windowBridge)
            let hops = run.quickHops.sorted { $0.start < $1.start }
            let briefSwitchApps = summarizeApps(from: hops, bridge: windowBridge)
            let id = "\(run.purpose.rawValue)-\(Int(run.start.timeIntervalSinceReferenceDate))-\(Int(run.end.timeIntervalSinceReferenceDate))"
            return CategoryBlock(id: id, purpose: run.purpose, start: run.start, end: run.end,
                                 activeSeconds: run.totalActiveSeconds, apps: apps, quickHops: hops,
                                 briefSwitchApps: briefSwitchApps, isBriefCheck: false)
        }
        return (blocks, rawCount)
    }

    private static func summarizeApps(from visits: [AppVisit], bridge: TimeInterval) -> [AppSummary] {
        var grouped: [String: (name: String, purpose: AppPurpose, seconds: TimeInterval,
                               windows: [DateInterval], visitCount: Int, firstStart: Date)] = [:]
        for visit in visits.sorted(by: { $0.start < $1.start }) {
            var entry = grouped[visit.bundleID] ?? (visit.appName, visit.purpose, 0, [], 0, visit.start)
            entry.seconds += visit.duration
            entry.visitCount += 1
            entry.firstStart = min(entry.firstStart, visit.start)
            if let last = entry.windows.indices.last,
               visit.start.timeIntervalSince(entry.windows[last].end) <= bridge {
                let end = max(entry.windows[last].end, visit.end)
                entry.windows[last] = DateInterval(start: entry.windows[last].start, end: end)
            } else {
                entry.windows.append(DateInterval(start: visit.start, end: visit.end))
            }
            grouped[visit.bundleID] = entry
        }
        var result: [AppSummary] = []
        result.reserveCapacity(grouped.count)
        for (id, item) in grouped {
            result.append(AppSummary(bundleID: id, appName: item.name, purpose: item.purpose,
                                     seconds: item.seconds, windows: item.windows,
                                     visitCount: item.visitCount, firstStart: item.firstStart))
        }
        result.sort {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            return $0.firstStart < $1.firstStart
        }
        return result
    }

    // MARK: - Chapters

    private static func buildChapterEntries(from nodes: [Node],
                                            chapterGapSeconds: TimeInterval,
                                            calendar: Calendar) -> [ChapterEntry] {
        guard !nodes.isEmpty else { return [] }

        // Step 1: split on major interior unrecorded gaps (>= chapterGapSeconds).
        enum RawChunk {
            case work([Node])
            case gap(start: Date, end: Date)
        }
        var chunks: [RawChunk] = []
        var buffer: [Node] = []
        for node in nodes {
            if case .gap(let start, let end) = node,
               end.timeIntervalSince(start) >= chapterGapSeconds {
                if !buffer.isEmpty {
                    chunks.append(.work(buffer))
                    buffer.removeAll(keepingCapacity: true)
                }
                chunks.append(.gap(start: start, end: end))
            } else {
                buffer.append(node)
            }
        }
        if !buffer.isEmpty { chunks.append(.work(buffer)) }

        // Step 2: if any single stretch is still long (> defaultChapterRowThreshold)
        // and spans multiple parts of day, split cleanly at the part-of-day boundary.
        var entries: [ChapterEntry] = []
        for chunk in chunks {
            switch chunk {
            case .gap(let start, let end):
                entries.append(.gap(start: start, end: end))
            case .work(let stretch):
                let nonGapCount = stretch.reduce(0) { count, node in
                    if case .gap = node { return count }
                    return count + 1
                }
                if nonGapCount > defaultChapterRowThreshold {
                    entries.append(contentsOf: splitByPartOfDay(stretch, calendar: calendar))
                } else if let chapter = makeChapter(from: stretch, calendar: calendar) {
                    entries.append(.chapter(chapter))
                }
            }
        }
        return entries
    }

    private static func splitByPartOfDay(_ nodes: [Node], calendar: Calendar) -> [ChapterEntry] {
        var entries: [ChapterEntry] = []
        var current: [Node] = []
        var currentBucket: Int?

        func flushCurrent() {
            var trailingGaps: [(Date, Date)] = []
            while case .gap(let s, let e) = current.last {
                trailingGaps.append((s, e))
                current.removeLast()
            }
            while case .gap(let s, let e) = current.first {
                entries.append(.gap(start: s, end: e))
                current.removeFirst()
            }
            if let chapter = makeChapter(from: current, calendar: calendar) {
                entries.append(.chapter(chapter))
            }
            for (s, e) in trailingGaps.reversed() {
                entries.append(.gap(start: s, end: e))
            }
            current.removeAll(keepingCapacity: true)
        }

        for node in nodes {
            if case .gap = node {
                current.append(node)
                continue
            }
            let bucket = dayPartBucket(for: node.start, calendar: calendar)
            if let prev = currentBucket, prev != bucket {
                flushCurrent()
            }
            currentBucket = bucket
            current.append(node)
        }
        flushCurrent()
        return entries
    }

    private static func dayPartBucket(for date: Date, calendar: Calendar) -> Int {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 0..<5: return 0
        case 5..<12: return 1
        case 12..<17: return 2
        default: return 3
        }
    }

    private static func chapterTitle(for start: Date, calendar: Calendar) -> String {
        let hour = calendar.component(.hour, from: start)
        switch hour {
        case 0..<5: return "Late night"
        case 5..<12: return "Morning"
        case 12..<17: return "Afternoon"
        case 17..<21: return "Evening"
        default: return "Night"
        }
    }

    private static func makeChapter(from rawNodes: [Node], calendar: Calendar) -> Chapter? {
        var trimmed = rawNodes
        while case .gap = trimmed.first { trimmed.removeFirst() }
        while case .gap = trimmed.last { trimmed.removeLast() }
        guard let first = trimmed.first, let last = trimmed.last else { return nil }

        var byPurpose: [AppPurpose: TimeInterval] = [:]
        var activeSeconds: TimeInterval = 0
        var blockCount = 0
        var breakCount = 0
        for node in trimmed {
            switch node {
            case .block(let block):
                blockCount += 1
                activeSeconds += block.activeSeconds
                for app in block.apps {
                    byPurpose[app.purpose, default: 0] += app.seconds
                }
                for hop in block.quickHops {
                    byPurpose[hop.purpose, default: 0] += hop.duration
                }
            case .breakNode:
                breakCount += 1
            case .gap:
                break
            }
        }
        var ranked: [(purpose: AppPurpose, seconds: TimeInterval)] = []
        for (itemPurpose, seconds) in byPurpose where seconds > 0 {
            ranked.append((itemPurpose, seconds))
        }
        ranked.sort { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            return lhs.purpose.rawValue < rhs.purpose.rawValue
        }

        let summary: String
        if ranked.isEmpty {
            summary = breakCount == 1 ? "Break" : "\(breakCount) breaks"
        } else {
            let base: String
            if ranked.count == 1 {
                base = ranked[0].purpose.displayName
            } else if activeSeconds > 0, ranked[0].seconds / activeSeconds >= 0.75 {
                base = "Mostly \(ranked[0].purpose.displayName)"
            } else {
                base = "\(ranked[0].purpose.displayName), \(ranked[1].purpose.displayName)"
            }
            if breakCount > 0 {
                summary = "\(base) · \(breakCount) break\(breakCount == 1 ? "" : "s")"
            } else {
                summary = base
            }
        }

        let title = chapterTitle(for: first.start, calendar: calendar)
        let id = "chapter-\(Int(first.start.timeIntervalSinceReferenceDate))-\(Int(last.end.timeIntervalSinceReferenceDate))"
        return Chapter(id: id, title: title, summary: summary,
                       start: first.start, end: last.end,
                       activeSeconds: activeSeconds,
                       blockCount: blockCount, breakCount: breakCount,
                       dominantPurpose: ranked.first?.purpose,
                       nodes: trimmed)
    }

    private static func subtract(_ cutouts: [DateInterval], from span: DateInterval) -> [DateInterval] {
        guard !cutouts.isEmpty else { return [span] }
        var remaining = [span]
        for cutout in cutouts {
            var next: [DateInterval] = []
            for piece in remaining {
                if cutout.end <= piece.start || cutout.start >= piece.end {
                    next.append(piece)
                } else {
                    if cutout.start > piece.start {
                        next.append(DateInterval(start: piece.start, end: cutout.start))
                    }
                    if cutout.end < piece.end {
                        next.append(DateInterval(start: cutout.end, end: piece.end))
                    }
                }
            }
            remaining = next
            if remaining.isEmpty { break }
        }
        return remaining
    }
}
