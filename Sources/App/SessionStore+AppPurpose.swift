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
        storyRailDayCache = nil
        focusByPurposeCache = nil
        TaxonomyStampTracker.record(self, stamp: taxonomyChangeStamp)
        refresh()
        NotificationCenter.default.post(name: Self.appPurposesDidChange, object: self)
        return previous
    }

    /// Calm, privacy-safe per-app category suggestions learned from confirmed
    /// session filings and repeated co-usage alongside anchor apps. Never
    /// overwrites explicit Settings overrides and never reads window titles.
    func appCategorySuggestions(lookbackDays: Int = AppCategoryLearner.defaultLookbackDays) -> [AppCategorySuggestion] {
        let segments = effectiveUsageSnapshot?.sessions ?? usage?.sessions ?? []
        return AppCategoryLearner.suggestions(
            sessions: engine.archive.records,
            usage: segments,
            overrides: engine.store.purposeOverrides,
            corrections: categoryCorrections.corrections,
            now: now(),
            lookbackDays: lookbackDays)
    }

    /// Invalidates goal/rail caches and notifies SwiftUI observers whenever
    /// app categories, activity rules, or daily goals changed via Settings
    /// (`SettingsModel` writes through `PersistenceStore` + `store.refresh()`).
    func notifyIfTaxonomyChanged() {
        guard TaxonomyStampTracker.update(self, to: taxonomyChangeStamp) else { return }
        storyRailDayCache = nil
        focusByPurposeCache = nil
        objectWillChange.send()
    }

    var taxonomyChangeStamp: String {
        let overrides = SessionActivityShape.digest(engine.store.purposeOverrides)
        let rules = engine.store.activityRuleVersion
        let goals = engine.store.dailyGoalItems.map { item in
            "\(item.id.uuidString):\(item.seconds):\(item.isPaused ? 1 : 0)"
        }.joined(separator: ",")
        return "\(overrides)|\(rules)|\(goals)"
    }
}
