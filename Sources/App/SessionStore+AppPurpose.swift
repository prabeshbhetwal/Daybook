import Foundation

/// Tracks the last observed taxonomy stamp (`purposeOverrides`, `activityRules`,
/// `dailyGoalItems`) per `SessionStore` instance without adding stored state to
/// `SessionStore.swift`. Uses native Swift weak references so test stores
/// deallocate immediately at scope exit.
private final class TaxonomyStampTracker {
    private struct Entry {
        weak var store: SessionStore?
        var stamp: String
    }

    private static let lock = NSLock()
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func update(_ store: SessionStore, to stamp: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        pruneDead()
        let key = ObjectIdentifier(store)
        let previous = entries[key]?.store === store ? entries[key]?.stamp : nil
        entries[key] = Entry(store: store, stamp: stamp)
        guard let previous else { return false }
        return previous != stamp
    }

    static func record(_ store: SessionStore, stamp: String) {
        lock.lock()
        defer { lock.unlock() }
        pruneDead()
        entries[ObjectIdentifier(store)] = Entry(store: store, stamp: stamp)
    }

    private static func pruneDead() {
        if entries.count > 16 {
            entries = entries.filter { $0.value.store != nil }
        }
    }
}

/// Weak-key cache for `SessionStore.appCategorySuggestions(lookbackDays:)` so
/// SwiftUI redraws (such as typing in Settings › App categories) never rescan
/// the full usage archive while keeping `SessionStore` immediately deallocatable.
private final class AppCategorySuggestionsCache {
    struct Key: Equatable {
        let revision: SessionStore.EvidenceRevision
        let taxonomyStamp: String
        let corrections: CategoryCorrections
        let day: Date
        let lookbackDays: Int
    }

    private struct Entry {
        weak var store: SessionStore?
        var key: Key
        var value: [AppCategorySuggestion]
    }

    private static let lock = NSLock()
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func value(for store: SessionStore, key: Key) -> [AppCategorySuggestion]? {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(store)
        guard let entry = entries[id], entry.store === store, entry.key == key else { return nil }
        return entry.value
    }

    static func store(_ value: [AppCategorySuggestion], for store: SessionStore, key: Key) {
        lock.lock()
        defer { lock.unlock() }
        if entries.count > 16 {
            entries = entries.filter { $0.value.store != nil }
        }
        entries[ObjectIdentifier(store)] = Entry(store: store, key: key, value: value)
    }

    static func invalidate(_ store: SessionStore) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: ObjectIdentifier(store))
    }
}

/// App categories as the story shows and corrects them. A correction is a
/// `purposeOverrides` entry: it changes the app everywhere, past days
/// included, because every shape and total is derived from it.
extension SessionStore {
    /// Posted after a card or Settings changes an app's category, so open surfaces follow.
    static let appPurposesDidChange = Notification.Name("DaybookAppPurposesDidChange")

    var purposeOverrides: [String: String] { engine.store.purposeOverrides }

    func appPurpose(_ bundleID: String) -> AppPurpose {
        PurposeMap.shownPurpose(for: bundleID, overrides: engine.store.purposeOverrides)
    }

    func appPurposeSource(_ bundleID: String) -> PurposeSource {
        PurposeMap.source(for: bundleID, overrides: engine.store.purposeOverrides)
    }

    /// Sets an app's category, or clears the person's choice with nil.
    /// Returns the override that was there, for Undo.
    @discardableResult
    func setAppPurpose(_ purpose: AppPurpose?, for bundleID: String) -> AppPurpose? {
        let overrides = engine.store.purposeOverrides
        let previous = PurposeMap.override(for: bundleID, in: overrides)
        guard previous != purpose else { return previous }
        objectWillChange.send()
        engine.store.savePurposeOverrides(PurposeMap.settingOverride(purpose, for: bundleID, in: overrides), at: now())
        invalidateTaxonomyCaches()
        TaxonomyStampTracker.record(self, stamp: taxonomyChangeStamp)
        refresh()
        NotificationCenter.default.post(name: Self.appPurposesDidChange, object: self)
        return previous
    }

    /// Calm, privacy-safe per-app category suggestions learned from confirmed
    /// session filings and repeated co-usage alongside anchor apps. Never
    /// overwrites explicit Settings overrides and never reads window titles.
    /// Cached per evidence revision, taxonomy stamp, corrections state, day,
    /// and lookback window so Settings redraws stay O(1).
    func appCategorySuggestions(lookbackDays: Int = AppCategoryLearner.defaultLookbackDays) -> [AppCategorySuggestion] {
        let moment = now()
        let day = Calendar.current.startOfDay(for: moment)
        let corrections = categoryCorrections.corrections
        let key = AppCategorySuggestionsCache.Key(
            revision: evidenceRevision,
            taxonomyStamp: taxonomyChangeStamp,
            corrections: corrections,
            day: day,
            lookbackDays: lookbackDays)
        if let cached = AppCategorySuggestionsCache.value(for: self, key: key) {
            return cached
        }
        let segments = effectiveUsageSnapshot?.sessions ?? usage?.sessions ?? []
        let computed = AppCategoryLearner.suggestions(
            sessions: engine.archive.records,
            usage: segments,
            overrides: engine.store.purposeOverrides,
            corrections: corrections,
            now: moment,
            lookbackDays: lookbackDays)
        AppCategorySuggestionsCache.store(computed, for: self, key: key)
        return computed
    }

    /// Invalidates goal/rail/insight/activity caches and notifies SwiftUI observers
    /// whenever app categories, activity rules, or daily goals changed via Settings
    /// (`SettingsModel` writes through `PersistenceStore` + `store.refresh()`).
    func notifyIfTaxonomyChanged() {
        guard TaxonomyStampTracker.update(self, to: taxonomyChangeStamp) else { return }
        invalidateTaxonomyCaches()
        objectWillChange.send()
    }

    private func invalidateTaxonomyCaches() {
        storyRailDayCache = nil
        focusByPurposeCache = nil
        insightReadingCache.removeAll()
        insightReadingCacheOrder.removeAll()
        insightFactsCache.removeAll()
        insightFactsCacheOrder.removeAll()
        storyProjectionCache.removeAll()
        storyProjectionCacheOrder.removeAll()
        yesterdayPerfectCache = nil
        awardsCache = nil
        activityEvidence.stamped.removeAll()
        activityEvidence.memo.removeAll()
        activityEvidence.settled.removeAll()
        activityEvidence.browserBeatCache.removeAll()
        activityEvidence.browserBeatCacheOrder.removeAll()
        AppCategorySuggestionsCache.invalidate(self)
    }

    var taxonomyChangeStamp: String {
        let overrides = SessionActivityShape.digest(engine.store.purposeOverrides)
        let purposes = AppPurposeCatalog.shared.generation
        let rules = engine.store.activityRuleVersion
        let goals = engine.store.dailyGoalItems.map { item in
            "\(item.id.uuidString):\(item.seconds):\(item.isPaused ? 1 : 0)"
        }.joined(separator: ",")
        return "\(overrides)|\(purposes)|\(rules)|\(goals)"
    }
}
