import Foundation

/// SettingsModel boundary for creating, editing, resetting and deleting
/// app categories (`AppPurposeDefinition`) and assigning apps to them.
extension SettingsModel {
    /// Stored customisations (edited built-ins + user-created app categories).
    var appPurposeDefinitions: [AppPurposeDefinition] {
        get { store.appPurposeDefinitions }
        set {
            write { store.appPurposeDefinitions = newValue }
            NotificationCenter.default.post(name: SessionStore.appPurposesDidChange, object: self)
        }
    }

    /// Lowercased bundle identifiers whose learned category suggestions were dismissed.
    var dismissedAppCategorySuggestions: Set<String> {
        get { store.dismissedAppCategorySuggestions }
        set { write { store.dismissedAppCategorySuggestions = newValue } }
    }

    func dismissAppCategorySuggestion(bundleID: String) {
        let key = ActivityRule.normalisedBundleID(bundleID) ?? bundleID.lowercased()
        guard !key.isEmpty else { return }
        var dismissed = store.dismissedAppCategorySuggestions
        guard dismissed.insert(key).inserted else { return }
        write { store.dismissedAppCategorySuggestions = dismissed }
    }

    func dismissAppCategorySuggestions(_ bundleIDs: [String]) {
        var dismissed = store.dismissedAppCategorySuggestions
        var changed = false
        for id in bundleIDs {
            let key = ActivityRule.normalisedBundleID(id) ?? id.lowercased()
            if !key.isEmpty, dismissed.insert(key).inserted { changed = true }
        }
        guard changed else { return }
        write { store.dismissedAppCategorySuggestions = dismissed }
    }

    /// Lowercased bundle identifiers explicitly assigned to `purpose`.
    func assignedBundleIDs(for purpose: AppPurpose) -> Set<String> {
        var result = Set<String>()
        for (rawKey, rawValue) in store.purposeOverrides where rawValue == purpose.rawValue {
            let key = ActivityRule.normalisedBundleID(rawKey) ?? rawKey.lowercased()
            if !key.isEmpty { result.insert(key) }
        }
        return result
    }

    /// Saves a new or edited app category, updates app assignments when
    /// supplied, and reconciles any daily goal/limit targeting this category
    /// if its focus role changed.
    func saveAppPurpose(_ definition: AppPurposeDefinition,
                        assignedBundleIDs: Set<String>? = nil) {
        let moment = currentDate()
        write {
            var definitions = store.appPurposeDefinitions
            if let index = definitions.firstIndex(where: { $0.id == definition.id }) {
                definitions[index] = definition
            } else {
                definitions.append(definition)
            }
            store.appPurposeDefinitions = definitions

            if let assignedBundleIDs {
                let wanted = Set(assignedBundleIDs.map {
                    ActivityRule.normalisedBundleID($0) ?? $0.lowercased()
                }.filter { !$0.isEmpty })
                var overrides = store.purposeOverrides
                let previouslyAssigned = Set(overrides.compactMap { key, value -> String? in
                    guard value == definition.id else { return nil }
                    return ActivityRule.normalisedBundleID(key) ?? key.lowercased()
                })
                for removed in previouslyAssigned.subtracting(wanted) {
                    overrides = PurposeMap.settingOverride(nil, for: removed, in: overrides)
                }
                for added in wanted {
                    overrides = PurposeMap.settingOverride(definition.appPurpose, for: added, in: overrides)
                }
                store.savePurposeOverrides(overrides, at: moment)
            }

            // Keep daily goals consistent if a custom category switches between
            // focused (target goal) and non-focused (time limit).
            let goals = store.dailyGoalItems
            let adjusted = goals.filter { item in
                guard case .activity(let raw) = item.target, raw == definition.id else { return true }
                return (item.kind == .target) == definition.isFocused
            }
            if adjusted != goals {
                store.dailyGoalItems = adjusted
            }
        }
        NotificationCenter.default.post(name: SessionStore.appPurposesDidChange, object: self)
    }

    /// Restores an edited built-in app category to its shipped name, icon and colour.
    func resetAppPurpose(id: String) {
        guard AppPurposeCatalog.builtInDefinition(for: id) != nil else { return }
        appPurposeDefinitions = appPurposeDefinitions.filter { $0.id != id }
    }

    /// Deletes a user-created app category, returning any apps filed under it
    /// to Daybook's default choice and removing any daily goal/limit on it.
    func deleteAppPurpose(id: String) {
        guard AppPurposeCatalog.builtInDefinition(for: id) == nil else { return }
        let moment = currentDate()
        write {
            var overrides = store.purposeOverrides
            let assigned = overrides.compactMap { key, value -> String? in
                value == id ? key : nil
            }
            for bundleID in assigned {
                overrides = PurposeMap.settingOverride(nil, for: bundleID, in: overrides)
            }
            if !assigned.isEmpty {
                store.savePurposeOverrides(overrides, at: moment)
            }

            let remainingGoals = store.dailyGoalItems.filter { item in
                if case .activity(let raw) = item.target, raw == id { return false }
                return true
            }
            if remainingGoals != store.dailyGoalItems {
                store.dailyGoalItems = remainingGoals
            }

            store.appPurposeDefinitions = store.appPurposeDefinitions.filter { $0.id != id }
        }
        NotificationCenter.default.post(name: SessionStore.appPurposesDidChange, object: self)
    }
}
