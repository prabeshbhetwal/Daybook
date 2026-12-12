import Foundation

/// Where an app's effective or suggested category came from, ordered from
/// highest to lowest authority:
/// `userOverride > confirmedCorrection > coUsagePattern > builtInDefault`.
enum AppCategorySignalSource: String, Codable, Equatable {
    case userOverride
    case confirmedCorrection
    case coUsagePattern
    case builtInDefault
}

/// A calm, reviewable suggestion for an app's category, surfaced in Settings.
/// Never silently overrides explicit user choices and never reads window titles,
/// document names, or URLs — derived purely from bundle IDs, declared app
/// categories, confirmed session filings, and co-occurring apps within sessions.
struct AppCategorySuggestion: Identifiable, Equatable {
    let bundleID: String
    let appName: String
    let currentPurpose: AppPurpose
    let suggestedPurpose: AppPurpose
    let source: AppCategorySignalSource
    /// Share of qualifying sessions or confirmations supporting `suggestedPurpose` (0...1).
    let confidence: Double
    /// Number of distinct sessions (or confirmations) supporting this suggestion.
    let sessionCount: Int
    /// Calm one-line explanation for Settings, e.g. "Used alongside Antigravity and Terminal in 5 sessions".
    let reason: String

    var id: String { bundleID.lowercased() }
}

/// Privacy-safe deterministic learner for per-app categories.
///
/// Uses only bundle identifiers, `PurposeMap` / `LSApplicationCategoryType`,
/// confirmed `CategoryCorrections` filings, and which apps co-occur inside
/// recorded sessions (zero window titles, zero text capture).
enum AppCategoryLearner {
    static let defaultLookbackDays = 30
    static let minimumSessions = 3
    static let minimumTotalSeconds: TimeInterval = 10 * 60
    static let minimumConfidence = 0.70
    static let minimumConfirmations = 2
    static let minimumAnchorSecondsPerSession: TimeInterval = 120
    static let minimumAnchorDominance = 0.60
    static let minimumCandidateSecondsPerSession: TimeInterval = 60
    static let minimumInterleavedVisits = 3
    static let flickerFloor: TimeInterval = 15

    /// Enforces strict category precedence:
    /// `User Settings Override > Confirmed Correction > Learned Suggestion > Built-in Default`.
    static func resolve(for bundleID: String?,
                        activity: InputActivity,
                        overrides: [String: String],
                        suggestions: [AppCategorySuggestion]) -> (purpose: AppPurpose, source: AppCategorySignalSource) {
        if let bundleID, let override = PurposeMap.override(for: bundleID, in: overrides) {
            return (override, .userOverride)
        }
        if let bundleID {
            let key = bundleID.lowercased()
            if let confirmed = suggestions.first(where: { $0.id == key && $0.source == .confirmedCorrection }) {
                return (confirmed.suggestedPurpose, .confirmedCorrection)
            }
            if let learned = suggestions.first(where: { $0.id == key && $0.source == .coUsagePattern }) {
                return (learned.suggestedPurpose, .coUsagePattern)
            }
        }
        return (PurposeMap.purpose(for: bundleID, activity: activity, overrides: overrides), .builtInDefault)
    }

    /// Produces calm per-app category suggestions from recent sessions, app use,
    /// and confirmed category corrections. Apps with an explicit Settings
    /// override are never suggested.
    static func suggestions(sessions: [SessionRecord],
                            usage: [AppUsageSession],
                            overrides: [String: String],
                            corrections: CategoryCorrections = CategoryCorrections(),
                            now: Date,
                            lookbackDays: Int = defaultLookbackDays,
                            minimumSessions: Int = minimumSessions,
                            minimumTotalSeconds: TimeInterval = minimumTotalSeconds,
                            minimumConfidence: Double = minimumConfidence) -> [AppCategorySuggestion] {
        let ownID = FocusConstants.bundleIdentifier.lowercased()
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, lookbackDays)) * 86_400)

        // Collect latest display names for every observed app (lowercased key).
        var namesByKey: [String: String] = [:]
        var canonicalIDByKey: [String: String] = [:]
        for seg in usage {
            let key = seg.bundleID.lowercased()
            guard !key.isEmpty, key != ownID else { continue }
            if !seg.appName.isEmpty { namesByKey[key] = seg.appName }
            canonicalIDByKey[key] = seg.bundleID
        }

        // Precedence 2: Confirmed user session filings from `corrections.json`.
        var confirmedByApp: [String: [AppPurpose: Int]] = [:]
        for entry in corrections.entries where entry.kind == CategoryCorrections.categoryKind {
            guard now.timeIntervalSince(entry.lastUsed).rounded(.down)
                    <= TimeInterval(ActivityConstants.correctionExpiryDays * 86_400),
                  !entry.vetoed.contains(entry.chosen),
                  entry.count >= minimumConfirmations,
                  let targetPurpose = AppPurpose.matching(workType: WorkType(rawValue: entry.chosen)),
                  targetPurpose != .utility,
                  let topApp = entry.fingerprint.topApps.first, !topApp.isEmpty else { continue }
            let key = topApp.lowercased()
            guard key != ownID, PurposeMap.override(for: key, in: overrides) == nil else { continue }
            confirmedByApp[key, default: [:]][targetPurpose, default: 0] += entry.count
            if canonicalIDByKey[key] == nil { canonicalIDByKey[key] = topApp }
        }

        var results: [AppCategorySuggestion] = []
        var emittedKeys: Set<String> = []

        for (key, tally) in confirmedByApp {
            let total = tally.values.reduce(0, +)
            guard total >= minimumConfirmations,
                  let best = rankedPurposes(tally).first else { continue }
            let bundleID = canonicalIDByKey[key] ?? key
            let current = PurposeMap.shownPurpose(for: bundleID, overrides: overrides)
            guard best.purpose != current else { continue }
            let confidence = Double(best.count) / Double(total)
            guard confidence >= minimumConfidence else { continue }
            let appName = namesByKey[key] ?? DailyGoalList.fallbackAppName(bundleID)
            let noun = best.count == 1 ? "session" : "sessions"
            results.append(AppCategorySuggestion(
                bundleID: bundleID,
                appName: appName,
                currentPurpose: current,
                suggestedPurpose: best.purpose,
                source: .confirmedCorrection,
                confidence: confidence,
                sessionCount: best.count,
                reason: "You filed \(best.count) \(noun) using \(appName) as \(best.purpose.displayName)"))
            emittedKeys.insert(key)
        }

        // Precedence 3: Privacy-safe co-usage pattern learning inside recent sessions.
        let recentSessions = sessions
            .filter { !$0.workType.isBreak && $0.end > $0.start && $0.end >= cutoff }
            .sorted { $0.start < $1.start }
        let recentUsage = usage
            .filter { $0.end > $0.start && $0.end >= cutoff && $0.bundleID.lowercased() != ownID }
            .sorted { $0.start < $1.start }

        guard !recentSessions.isEmpty, !recentUsage.isEmpty else {
            return sortSuggestions(results)
        }

        struct CandidateStats {
            var totalSeconds: TimeInterval = 0
            var totalSessions: Int = 0
            var sessionsByPurpose: [AppPurpose: Int] = [:]
            var anchorSecondsByPurpose: [AppPurpose: [String: TimeInterval]] = [:]
        }

        var statsByCandidate: [String: CandidateStats] = [:]
        var usageCursor = 0

        for session in recentSessions {
            while usageCursor < recentUsage.count && recentUsage[usageCursor].end <= session.start {
                usageCursor += 1
            }
            var clipped: [(key: String, bundleID: String, appName: String, seconds: TimeInterval)] = []
            var scan = usageCursor
            while scan < recentUsage.count && recentUsage[scan].start < session.end {
                let seg = recentUsage[scan]
                let start = max(seg.start, session.start)
                let end = min(seg.end, session.end)
                if end > start {
                    let key = seg.bundleID.lowercased()
                    clipped.append((key, seg.bundleID, seg.appName, end.timeIntervalSince(start)))
                }
                scan += 1
            }
            guard !clipped.isEmpty else { continue }

            var secondsByApp: [String: TimeInterval] = [:]
            var visitsByApp: [String: Int] = [:]
            var previousKey: String?
            for item in clipped {
                secondsByApp[item.key, default: 0] += item.seconds
                if item.key != previousKey {
                    visitsByApp[item.key, default: 0] += 1
                    previousKey = item.key
                }
            }

            // Anchor apps: apps with an explicit user override or a firm built-in
            // single-purpose rule (not multi-purpose AI tools, browsers, or unknown apps).
            var anchorByPurpose: [AppPurpose: TimeInterval] = [:]
            var anchorAppSeconds: [AppPurpose: [String: TimeInterval]] = [:]
            for (key, seconds) in secondsByApp where seconds >= flickerFloor {
                guard let anchorPurpose = firmAnchorPurpose(for: key, overrides: overrides),
                      anchorPurpose != .utility else { continue }
                anchorByPurpose[anchorPurpose, default: 0] += seconds
                let name = namesByKey[key] ?? DailyGoalList.fallbackAppName(canonicalIDByKey[key] ?? key)
                anchorAppSeconds[anchorPurpose, default: [:]][name, default: 0] += seconds
            }

            let totalAnchor = anchorByPurpose.values.reduce(0, +)
            guard totalAnchor >= minimumAnchorSecondsPerSession,
                  let dominantAnchor = topPurpose(anchorByPurpose),
                  dominantAnchor.seconds / totalAnchor >= minimumAnchorDominance else { continue }

            // Record co-occurrence for eligible candidate apps present in this session.
            for (key, seconds) in secondsByApp {
                guard !emittedKeys.contains(key),
                      isLearningCandidate(key, overrides: overrides),
                      seconds >= minimumCandidateSecondsPerSession
                        || (visitsByApp[key, default: 0] >= minimumInterleavedVisits && seconds >= flickerFloor)
                else { continue }

                var stats = statsByCandidate[key] ?? CandidateStats()
                stats.totalSeconds += seconds
                stats.totalSessions += 1
                stats.sessionsByPurpose[dominantAnchor.purpose, default: 0] += 1
                for (anchorName, anchorSec) in anchorAppSeconds[dominantAnchor.purpose] ?? [:] {
                    stats.anchorSecondsByPurpose[dominantAnchor.purpose, default: [:]][anchorName, default: 0] += anchorSec
                }
                statsByCandidate[key] = stats
            }
        }

        for (key, stats) in statsByCandidate {
            guard stats.totalSessions >= minimumSessions,
                  stats.totalSeconds >= minimumTotalSeconds,
                  let best = rankedPurposes(stats.sessionsByPurpose).first else { continue }
            let bundleID = canonicalIDByKey[key] ?? key
            let current = PurposeMap.shownPurpose(for: bundleID, overrides: overrides)
            guard best.purpose != current, best.purpose != .utility else { continue }
            let confidence = Double(best.count) / Double(stats.totalSessions)
            guard confidence >= minimumConfidence, best.count >= minimumSessions else { continue }

            let appName = namesByKey[key] ?? DailyGoalList.fallbackAppName(bundleID)
            let topAnchors = (stats.anchorSecondsByPurpose[best.purpose] ?? [:])
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(2)
                .map(\.key)
            let anchorText = topAnchors.isEmpty ? best.purpose.displayName : topAnchors.joined(separator: " and ")
            let noun = best.count == 1 ? "session" : "sessions"
            results.append(AppCategorySuggestion(
                bundleID: bundleID,
                appName: appName,
                currentPurpose: current,
                suggestedPurpose: best.purpose,
                source: .coUsagePattern,
                confidence: confidence,
                sessionCount: best.count,
                reason: "Used alongside \(anchorText) in \(best.count) \(noun)"))
        }

        return sortSuggestions(results)
    }

    // MARK: - Helpers

    /// Apps eligible for co-usage suggestions: never explicitly overridden,
    /// and either a multi-purpose AI assistant, an ambiguous browser, or an
    /// app with no built-in rule (unknown / app-declared fallback).
    private static func isLearningCandidate(_ lowercasedBundleID: String, overrides: [String: String]) -> Bool {
        guard PurposeMap.override(for: lowercasedBundleID, in: overrides) == nil else { return false }
        if PurposeMap.multiPurposeAIApps.contains(lowercasedBundleID) { return true }
        switch PurposeMap.source(for: lowercasedBundleID, overrides: overrides) {
        case .yours: return false
        case .builtIn: return false
        case .behaviour, .fromApp, .unknown: return true
        }
    }

    /// Anchor apps whose purpose is firm enough to teach co-occurring apps:
    /// specialist single-purpose apps or non-browser user overrides.
    /// Browsers, multi-purpose AI tools, and broad generalist categories
    /// (`.research`, `.utility`) sit open alongside every kind of work and
    /// must never anchor co-usage suggestions even when pinned by the user.
    private static func firmAnchorPurpose(for lowercasedBundleID: String, overrides: [String: String]) -> AppPurpose? {
        guard !PurposeMap.isAmbiguous(lowercasedBundleID),
              !PurposeMap.multiPurposeAIApps.contains(lowercasedBundleID) else { return nil }
        if let override = PurposeMap.override(for: lowercasedBundleID, in: overrides) {
            guard override != .research, override != .utility else { return nil }
            return override
        }
        if case .fixed(let purpose) = PurposeMap.rule(for: lowercasedBundleID) {
            guard purpose != .research, purpose != .utility else { return nil }
            return purpose
        }
        return nil
    }

    private static func topPurpose(_ totals: [AppPurpose: TimeInterval]) -> (purpose: AppPurpose, seconds: TimeInterval)? {
        var best: (purpose: AppPurpose, seconds: TimeInterval)?
        for purpose in AppPurpose.allCases {
            guard let seconds = totals[purpose], seconds > 0 else { continue }
            if best.map({ seconds > $0.seconds }) ?? true {
                best = (purpose, seconds)
            }
        }
        return best
    }

    private static func rankedPurposes(_ counts: [AppPurpose: Int]) -> [(purpose: AppPurpose, count: Int)] {
        AppPurpose.allCases.compactMap { purpose in
            counts[purpose].map { (purpose, $0) }
        }.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return AppPurpose.allCases.firstIndex(of: lhs.purpose)! < AppPurpose.allCases.firstIndex(of: rhs.purpose)!
        }
    }

    private static func sortSuggestions(_ items: [AppCategorySuggestion]) -> [AppCategorySuggestion] {
        items.sorted { lhs, rhs in
            if lhs.source != rhs.source { return lhs.source == .confirmedCorrection }
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            if lhs.sessionCount != rhs.sessionCount { return lhs.sessionCount > rhs.sessionCount }
            return lhs.id < rhs.id
        }
    }
}
