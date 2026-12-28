import Foundation

/// How recorded 30-second beats classified ambiguous browsers (such as Dia or
/// Safari) on a day, keyed by lowercased bundle id and `AppPurpose.rawValue`.
/// Lets activity limits (like Entertainment) read actual active vs passive
/// browser time from beats instead of leaving active hours as "unread browser
/// time", while keeping any unmeasured outside-beat browser time honestly unread.
struct BrowserBeatClassification: Equatable {
    /// Lowercased ambiguous browser bundle id → `AppPurpose.rawValue` → seconds.
    var byAppAndPurpose: [String: [String: TimeInterval]] = [:]
    /// Each stretch an app held the screen on, watched or listened to with nobody at the keyboard, in time order.
    var watched: [WatchedStretch] = []

    static let empty = BrowserBeatClassification()

    var isEmpty: Bool { byAppAndPurpose.isEmpty }

    /// Classifies slices of ambiguous (non-overridden) browsers from `beats`
    /// using the same engaged, held-display, watch-grace and site-kind rules as
    /// `ActivityCredit`. Fixed-purpose and user-overridden apps are ignored
    /// because `purposeUse` already counts their full-day totals.
    static func from(beats: [Beat], overrides: [String: String]) -> BrowserBeatClassification {
        let ordered = ActivityCredit.ordered(beats)
        guard let firstStart = ordered.first.map(ActivityCredit.opening),
              let lastEnd = ordered.map(\.end).max(), lastEnd > firstStart else { return .empty }
        let placed = ActivityCredit.pieces(of: ordered)
        guard !placed.isEmpty else { return .empty }
        let signals = SignalKind.carried(by: ordered)
        let fullSpan = [DateInterval(start: firstStart, end: lastEnd)]
        let engagedIntervals = placed.filter(\.engaged).map(\.interval)
        let held = ActivityCredit.heldRuns(beats: ordered, counted: fullSpan, engaged: engagedIntervals,
                                           firstStart: firstStart, overrides: overrides, signals: signals)
        let heldSpans = held.map(\.interval)

        var byApp: [String: [String: TimeInterval]] = [:]
        var quietSince = firstStart
        var engagedApps: Set<String> = []

        func credit(_ app: String, _ purpose: AppPurpose, _ seconds: TimeInterval) {
            guard seconds > 0 else { return }
            byApp[app.lowercased(), default: [:]][purpose.rawValue, default: 0] += seconds
        }

        func activePurpose(_ piece: ActivityCredit.Piece) -> AppPurpose {
            let site = signals.contains(.siteKind) ? piece.site : nil
            return site?.rule.purpose(.active)
                ?? PurposeMap.purpose(for: piece.app, activity: .active, overrides: overrides)
        }

        func passivePurpose(_ piece: ActivityCredit.Piece) -> AppPurpose {
            let site = signals.contains(.siteKind) ? piece.site : nil
            return site?.rule.purpose(.passive)
                ?? PurposeMap.purpose(for: piece.app, activity: .passive, overrides: overrides)
        }

        var watched: [WatchedStretch] = []
        for piece in placed {
            if !piece.engaged {
                for bit in ActivityCredit.cut(piece.interval, by: heldSpans) {
                    guard let index = bit.by else { continue }
                    let holder = held[index].holder
                    if let last = watched.last, last.app == holder, bit.part.start.timeIntervalSince(last.interval.end) < 1 {
                        watched[watched.count - 1].interval = DateInterval(start: last.interval.start,
                                                                           end: max(last.interval.end, bit.part.end))
                    } else {
                        watched.append(WatchedStretch(app: holder, interval: bit.part))
                    }
                    // Below, a browser is read only while in front and in a session. One that plays outside
                    // a session, or behind another app, was watched all the same.
                    if piece.presence == .paused || holder.lowercased() != piece.app.lowercased(),
                       ActivityCredit.isAmbiguous(holder, overrides) {
                        credit(holder, held[index].purpose, bit.part.duration)
                    }
                }
            }
            let ambiguous = ActivityCredit.isAmbiguous(piece.app, overrides)
            if ambiguous && piece.presence != .paused {
                if piece.engaged {
                    credit(piece.app, activePurpose(piece), piece.interval.duration)
                } else {
                    let site = signals.contains(.siteKind) ? piece.site : nil
                    for bit in ActivityCredit.cut(piece.interval, by: heldSpans) {
                        if let index = bit.by {
                            credit(piece.app, held[index].purpose, bit.part.duration)
                        } else if piece.presence == .watchPause {
                            credit(piece.app, passivePurpose(piece), bit.part.duration)
                        } else if let site, !site.rule.isAmbiguous {
                            credit(piece.app, site.rule.purpose(.passive), bit.part.duration)
                        } else if bit.part.start.timeIntervalSince(quietSince) >= ActivityConstants.watchGrace {
                            credit(piece.app, passivePurpose(piece), bit.part.duration)
                        } else if engagedApps.contains(piece.app) {
                            credit(piece.app, activePurpose(piece), bit.part.duration)
                        }
                    }
                }
            }
            if piece.engaged {
                quietSince = piece.interval.end
                engagedApps.insert(piece.app)
            }
        }
        return BrowserBeatClassification(byAppAndPurpose: byApp, watched: watched)
    }
}

/// A stretch an app held the screen on while nobody touched the Mac: a film, a call, a talk.
struct WatchedStretch: Equatable {
    let app: String
    var interval: DateInterval
}

/// Limits on an activity: the purpose Daybook reads from the apps in front
/// (communication, research, media, utility). Focused purposes are aimed at,
/// not kept within, so they cannot be limited. A limit counts the same
/// whole-day app totals an app limit does, each app filed under its purpose,
/// so the card and the day's record always agree.
extension DailyGoalList {
    /// How an app is matched against a limit: macOS reads bundle identifiers without regard to case, and a
    /// limit keeps its app in lowercase while recorded use keeps the app's own spelling.
    static func appKey(_ bundleID: String) -> String { ActivityRule.normalisedBundleID(bundleID) ?? bundleID }

    /// `apps`' totals by `appKey`.
    static func useByApp(_ apps: [(bundleID: String, total: TimeInterval)]) -> [String: TimeInterval] {
        apps.reduce(into: [:]) { $0[appKey($1.bundleID), default: 0] += $1.total }
    }

    /// `apps` with the part of `watched` inside `day` that no recorded app use covers, under the app that was
    /// watched. Recorded use stops at the last input, so a film nobody touched is hardly in it; a limit is
    /// about time spent, and counts it. A moment already recorded for any app is never counted again.
    static func adding(watched: [WatchedStretch], to apps: [(bundleID: String, total: TimeInterval)],
                       recorded: [DateInterval], in day: DateInterval) -> [(bundleID: String, total: TimeInterval)] {
        let cover = recorded.sorted { $0.start < $1.start }
        let extra = watched.compactMap { stretch -> (bundleID: String, total: TimeInterval)? in
            guard let inside = stretch.interval.intersection(with: day) else { return nil }
            let seconds = ActivityCredit.cut(inside, by: cover)
                .filter { $0.by == nil }.reduce(TimeInterval(0)) { $0 + $1.part.duration }
            return seconds > 0 ? (stretch.app, seconds) : nil
        }
        return apps + extra
    }

    /// The purpose an activity limit stands for; nil for a focused purpose or
    /// a label this version cannot read.
    static func limitedPurpose(_ raw: String) -> AppPurpose? {
        AppPurpose(rawValue: raw).flatMap { $0.isFocused ? nil : $0 }
    }

    /// The purposes an activity limit can be on, in the catalogue's order.
    static var limitablePurposes: [AppPurpose] {
        AppPurpose.allCases.filter { !$0.isFocused }
    }

    /// Each purpose's share of the day, by raw value. Fixed and user-overridden
    /// apps count their whole-day totals; ambiguous browsers contribute the
    /// seconds beats classified for them (clamped to their recorded day total),
    /// leaving only unmeasured browser time unread.
    static func purposeUse(apps: [(bundleID: String, total: TimeInterval)],
                           overrides: [String: String],
                           browserBeats: BrowserBeatClassification = .empty) -> [String: TimeInterval] {
        var use: [String: TimeInterval] = [:]
        var ambiguousTotals: [String: TimeInterval] = [:]
        for app in apps {
            if ActivityCredit.isAmbiguous(app.bundleID, overrides) {
                ambiguousTotals[app.bundleID.lowercased(), default: 0] += app.total
            } else {
                let purpose = PurposeMap.purpose(for: app.bundleID, activity: .active, overrides: overrides)
                use[purpose.rawValue, default: 0] += app.total
            }
        }
        guard !browserBeats.isEmpty else { return use }
        for (bundleKey, total) in ambiguousTotals where total > 0 {
            guard let classified = browserBeats.byAppAndPurpose[bundleKey] else { continue }
            let sum = classified.values.reduce(0, +)
            guard sum > 0 else { continue }
            let scale = sum > total ? total / sum : 1
            for (purposeRaw, seconds) in classified where seconds > 0 {
                use[purposeRaw, default: 0] += seconds * scale
            }
        }
        return use
    }

    /// The day's time in apps whose purpose depends on how they were used (a
    /// browser with no purpose set) that beats did not classify: it could have
    /// been any activity.
    static func unreadUse(apps: [(bundleID: String, total: TimeInterval)],
                          overrides: [String: String],
                          browserBeats: BrowserBeatClassification = .empty) -> TimeInterval {
        var ambiguousTotals: [String: TimeInterval] = [:]
        for app in apps where ActivityCredit.isAmbiguous(app.bundleID, overrides) {
            ambiguousTotals[app.bundleID.lowercased(), default: 0] += app.total
        }
        return ambiguousTotals.reduce(0) { sum, entry in
            let classified = browserBeats.byAppAndPurpose[entry.key]?.values.reduce(0, +) ?? 0
            return sum + max(0, entry.value - classified)
        }
    }

    /// The activity limits that count today, by id, in the person's order.
    static func activityLimits(_ items: [DailyGoalItem]) -> [(id: UUID, purpose: AppPurpose, limit: TimeInterval)] {
        active(items).compactMap { item in
            guard case .activity(let raw) = item.target, item.kind == .limit,
                  let purpose = limitedPurpose(raw) else { return nil }
            return (item.id, purpose, item.seconds)
        }
    }

    /// Where each activity limit stands on a day of `apps`, judged by the same
    /// rule that closes the day, so the card never says kept while the record
    /// will say unjudged (browser time with no purpose that could break it).
    static func activityLimitStatus(_ items: [DailyGoalItem], apps: [(bundleID: String, total: TimeInterval)],
                                    overrides: [String: String],
                                    browserBeats: BrowserBeatClassification = .empty)
        -> [(id: UUID, purpose: AppPurpose, limit: TimeInterval, used: TimeInterval, unjudged: Bool)] {
        let limits = activityLimits(items)
        guard !limits.isEmpty else { return [] }
        let results = GoalDayResults.judge(items.filter { item in limits.contains { $0.id == item.id } },
                                           credit: [:], appUse: [:],
                                           purposeUse: purposeUse(apps: apps, overrides: overrides, browserBeats: browserBeats),
                                           unreadUse: unreadUse(apps: apps, overrides: overrides, browserBeats: browserBeats))
        return limits.map { limit in
            let result = results.first { $0.goalID == limit.id }
            return (limit.id, limit.purpose, limit.limit, result?.counted ?? 0, result?.unjudged == true)
        }
    }
}
