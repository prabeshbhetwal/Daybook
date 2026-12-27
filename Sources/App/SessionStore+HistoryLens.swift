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

/// The apps in front during a search's matches, with each day's own use kept
/// so that only the days new app use reached are read again.
struct HistorySearchAppsCache {
    typealias DayUse = [[String: (name: String, total: TimeInterval, longest: TimeInterval)]]
    let key: SearchJournalKey
    let indexBuild: Int
    let mark: HistorySearchUsageMark
    let days: [Date: DayUse]
    let apps: [AppRank]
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
        guard let span = engine.runningSpan, engine.activeWorkType.countsAsFocus else { return nil }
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
        var held: HistorySearchAppsCache?
        if let cached = historySearchAppsCache, cached.indexBuild == indexBuild,
           cached.key.withoutAppUse == key.withoutAppUse { held = cached }
        var days: [Date: HistorySearchAppsCache.DayUse] = [:]
        var totals: [String: (name: String, total: TimeInterval, longest: TimeInterval)] = [:]
        // Newest day first, each day's sessions together.
        var rest = matches.map(\.entry)[...]
        while let newest = rest.first {
            let entries = rest.prefix { $0.day == newest.day }
            rest = rest.dropFirst(entries.count)
            let dayUse: HistorySearchAppsCache.DayUse
            if let held, let kept = held.days[newest.day], !usage.hasChanged(since: held.mark, for: newest.bounds) {
                dayUse = kept
            } else {
                historySearchDayUseCount &+= 1
                dayUse = appUse(in: entries, from: &usage)
            }
            days[newest.day] = dayUse
            for use in dayUse {
                for (bundleID, app) in use {
                    let sum = totals[bundleID]
                    totals[bundleID] = (app.name, (sum?.total ?? 0) + app.total, max(sum?.longest ?? 0, app.longest))
                }
            }
        }
        let overall = totals.values.reduce(0) { $0 + $1.total }
        var ranks: [AppRank] = []
        for (bundleID, entry) in totals {
            ranks.append(AppRank(bundleID: bundleID, appName: entry.name, total: entry.total,
                                 share: overall > 0 ? entry.total / overall : 0, longest: entry.longest))
        }
        ranks.sort { $0.total == $1.total ? $0.bundleID < $1.bundleID : $0.total > $1.total }
        historySearchAppsCache = HistorySearchAppsCache(key: key, indexBuild: indexBuild, mark: mark,
                                                        days: days, apps: ranks)
        return ranks
    }

    /// The apps in front during one day's matched focus, each second once, as
    /// the app's own story counts it. Sessions that ran apart are added up from
    /// what the search already holds; ones that overlap are read together.
    private func appUse(in entries: ArraySlice<HistorySearchEntry>, from usage: inout HistorySearchUsage)
        -> HistorySearchAppsCache.DayUse {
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
