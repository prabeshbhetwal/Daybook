import Foundation

/// Opt-in per-adapter preferences for AI Agent Activity & Human Handoffs.
///
/// Every adapter defaults to OFF. Daybook never silently edits external agent
/// configurations and works identically when every adapter is off.
final class AgentActivityPreferences {
    static let enabledAdaptersKey = "fc.agentActivity.enabledAdapters"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var enabledAdapterIDs: Set<String> {
        get {
            let stored = defaults.stringArray(forKey: Self.enabledAdaptersKey) ?? []
            return Set(stored)
        }
        set {
            defaults.set(Array(newValue).sorted(), forKey: Self.enabledAdaptersKey)
        }
    }

    var anyAdapterEnabled: Bool { !enabledAdapterIDs.isEmpty }

    func isEnabled(_ adapterID: String) -> Bool {
        enabledAdapterIDs.contains(adapterID)
    }

    func setEnabled(_ enabled: Bool, for adapterID: String) {
        var current = enabledAdapterIDs
        if enabled {
            current.insert(adapterID)
        } else {
            current.remove(adapterID)
        }
        enabledAdapterIDs = current
    }

    func disableAll() {
        defaults.removeObject(forKey: Self.enabledAdaptersKey)
    }
}
