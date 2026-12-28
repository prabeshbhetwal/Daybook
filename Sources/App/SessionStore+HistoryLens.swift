import Foundation

/// The running session as the app's story last saw it, to the minute.
struct HistoryLensRunning: Equatable {
    let thread: UUID
    let start: Date
    let minute: Int
    let workType: WorkType
}

/// An app's story holds while the app, the evidence, the running session and
/// the minute open app use has reached stay the same.
struct HistoryLensKey: Equatable {
    let bundleID: String
    let revision: SessionStore.EvidenceRevision
    let running: HistoryLensRunning?
    /// App use grows with the clock while one app stays in front, and no
    /// revision moves when it does.
    let usageMinute: Int?
    /// Days are midnights in the zone the lens was built in; a lens from
    /// another zone files its sessions under days the page no longer draws.
    let timeZone: TimeZone
}

/// The apps in front during a search's matches, added up by day, then by
/// month, so new app use replaces its own days' part of the totals and leaves
/// the other months' as they are.
struct HistorySearchAppsCache {
    typealias Totals = [String: (name: String, total: TimeInterval, longest: TimeInterval)]
    struct Day {
        let bounds: (start: Date, end: Date)
        let use: Totals
    }
    /// A calendar month's matched days, newest first.
    struct Month {
        let start: Date
        let days: [Day]
        let use: Totals
    }
    let key: SearchJournalKey
    let indexBuild: Int
    let mark: HistorySearchUsageMark
    /// Newest first.
    let months: [Month]
    let apps: [AppRank]

    static func added(_ parts: [Totals]) -> Totals {
        var totals: Totals = [:]
        for part in parts {
            for (bundleID, app) in part {
                let sum = totals[bundleID]
                totals[bundleID] = (app.name, (sum?.total ?? 0) + app.total, max(sum?.longest ?? 0, app.longest))
            }
        }
        return totals
    }
}

extension SessionStore {
    /// The minute the tracker's newest open or pending stretch reaches, nil
    /// with none. An app that stays in front grows its stretch with the
    /// clock and moves no revision, so what is built from app use carries
    /// this beside the revision. Minutes, as every figure here is shown. A
    /// stretch the tracker has closed or trimmed for idleness has a fixed
    /// end, so it holds its minute.
    var usageLiveMinute: Int? {
        tracker?.usageOverlaySessions().map(\.end).max().map { Int($0.timeIntervalSinceReferenceDate / 60) }
    }

    /// App use sorted by start, built once per evidence revision and, while
    /// an app is in front, once a minute.
    func historySortedUsage() -> SortedUsage {
        let revision = evidenceRevision
        let live = usageLiveMinute
        if let cached = historySortedUsageCache, cached.revision == revision, cached.liveMinute == live {
            return cached.usage
        }
        let usage = SortedUsage(effectiveUsageSnapshot?.sessions ?? [])
        historySortedUsageCache = (revision, live, usage)
        historySortedUsageComputeCount &+= 1
        return usage
    }

    /// The app picked in History's app menu, when it is the only thing
    /// narrowing the page: words or a category describe sessions, and the
    /// app's use outside every session would not answer them.
    func historyAppLens() -> HistoryAppLens? {
        let filter = historyFilter
        guard let bundleID = filter.appBundleID, filter.workType == nil, !filter.hasPhrases,
              filter.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let running = historyLensRunning()
        let calendar = Calendar.current
        let key = HistoryLensKey(bundleID: bundleID, revision: evidenceRevision, running: running,
                                 usageMinute: usageLiveMinute, timeZone: calendar.timeZone)
        if let cached = historyAppLensCache, cached.key == key { return cached.lens }
        let lens = appLens(bundleID: bundleID, usage: historySortedUsage())
        historyAppLensCache = (key, lens)
        return lens
    }

    /// The running session as the app's story sees it, nil with none that
    /// counts as focus.
    private func historyLensRunning() -> HistoryLensRunning? {
        guard let span = engine.runningSpan, engine.activeCountsAsFocus else { return nil }
        return HistoryLensRunning(thread: engine.activeThreadID, start: span.start,
                                  minute: Int(span.end.timeIntervalSinceReferenceDate / 60),
                                  workType: engine.activeWorkType)
    }

    /// One app's story over the given app use, whatever History's filter
    /// holds. Ask reads it for a period by passing the use clipped to it.
    func appLens(bundleID: String, usage: SortedUsage) -> HistoryAppLens {
        // The running stretch is not in the archive yet; without it, the app's
        // use in the session you are in read as use outside every session.
        var records = engine.archive.records
        if let span = engine.runningSpan, historyLensRunning() != nil {
            records.append(SessionRecord(name: "", workType: engine.activeWorkType, start: span.start,
                                         end: span.end, workSeconds: span.end.timeIntervalSince(span.start),
                                         threadID: engine.activeThreadID))
        }
        return HistoryAppLens.build(bundleID: bundleID, records: records, usage: usage,
                                    calendar: Calendar.current, accurateFrom: effectiveUsageSnapshot?.accurateFrom)
    }

    /// Every app in front during the sessions a search matched, busiest
    /// first; shares are of all app use in them.
    func historySearchApps() -> [AppRank] {
        let key = searchJournalKey
        if let cached = historySearchAppsCache, cached.key == key { return cached.apps }
        // The matches first: finding them may gather the sessions again.
        let matches = historySearchMatches()
        let indexBuild = historySearchIndexBuildCount
        var usage = historySearchUsage()
        let mark = usage.mark
        // Days are newest first, and only the newest can have changed: those
        // are read again, and what is left of their month added up with them.
        var heldMark: HistorySearchUsageMark?
        var standing: ArraySlice<HistorySearchAppsCache.Month> = []
        var kept: [HistorySearchAppsCache.Day] = []
        if let cached = historySearchAppsCache, cached.indexBuild == indexBuild,
           cached.key.withoutAppUse == key.withoutAppUse {
            heldMark = cached.mark
            standing = cached.months[...]
            while kept.isEmpty, let month = standing.first, let newest = month.days.first,
                  usage.hasChanged(since: cached.mark, for: newest.bounds) {
                standing = standing.dropFirst()
                kept = month.days.filter { !usage.hasChanged(since: cached.mark, for: $0.bounds) }
            }
        }
        var read: [HistorySearchAppsCache.Day] = []
        var rest = matches[...]
        while let newest = rest.first?.entry {
            if let heldMark, !usage.hasChanged(since: heldMark, for: newest.bounds) { break }
            let entries = rest.prefix(while: { $0.entry.day == newest.day }).map { $0.entry }
            rest = rest.dropFirst(entries.count)
            historySearchDayUseCount &+= 1
            let use = HistorySearchAppsCache.added(appUse(in: entries, from: &usage))
            read.append(HistorySearchAppsCache.Day(bounds: newest.bounds, use: use))
        }
        let calendar = periodCalendar
        func monthStart(_ day: HistorySearchAppsCache.Day) -> Date {
            calendar.dateInterval(of: .month, for: day.bounds.start)?.start ?? day.bounds.start
        }
        // A day found for the first time can join a month whose other days stand.
        if let oldest = read.last, let month = standing.first, month.start == monthStart(oldest) {
            standing = standing.dropFirst()
            kept = month.days
        }
        var months: [HistorySearchAppsCache.Month] = []
        var unfiled = (read + kept)[...]
        while let newest = unfiled.first {
            let start = monthStart(newest)
            let days = Array(unfiled.prefix(while: { monthStart($0) == start }))
            unfiled = unfiled.dropFirst(days.count)
            historySearchTotalsAddCount &+= days.count
            months.append(HistorySearchAppsCache.Month(start: start, days: days,
                                                       use: HistorySearchAppsCache.added(days.map { $0.use })))
        }
        months += standing
        historySearchTotalsAddCount &+= months.count
        let totals = HistorySearchAppsCache.added(months.map { $0.use })
        let overall = totals.values.reduce(0) { $0 + $1.total }
        var ranks: [AppRank] = []
        for (bundleID, entry) in totals {
            ranks.append(AppRank(bundleID: bundleID, appName: entry.name, total: entry.total,
                                 share: overall > 0 ? entry.total / overall : 0, longest: entry.longest))
        }
        ranks.sort { $0.total == $1.total ? $0.bundleID < $1.bundleID : $0.total > $1.total }
        historySearchAppsCache = HistorySearchAppsCache(key: key, indexBuild: indexBuild, mark: mark,
                                                        months: months, apps: ranks)
        return ranks
    }

    /// The apps in front during one day's matched focus, each second once, as
    /// the app's own story counts it. Sessions that ran apart are added up from
    /// what the search already holds; ones that overlap are read together.
    private func appUse(in entries: [HistorySearchEntry], from usage: inout HistorySearchUsage)
        -> [HistorySearchAppsCache.Totals] {
        guard let bounds = entries.first?.bounds else { return [] }
        let spans: [[DateInterval]] = entries.map { entry in
            zip(entry.records, entry.spans).filter { $0.0.countsAsFocus && $0.1.duration > 0 }.map { $0.1 }
        }
        let together = HistoryAppLens.merged(spans.flatMap { $0 })
        if zip(entries, spans).allSatisfy({ $0.0.spans.count == $0.1.count }),
           together.count == spans.reduce(0, { $0 + HistoryAppLens.merged($1).count }) {
            return entries.map { searchApps(of: $0, from: &usage).byApp }
        }
        return together.isEmpty ? [] : [usage.day(bounds).uniqueUse(within: together)]
    }
}
