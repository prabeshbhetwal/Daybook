import Foundation

/// SettingsModel boundary for customising Daybook's in-app keyboard shortcuts.
/// Kept in its own extension so SettingsModel.swift stays focused and clean.
extension SettingsModel {
    var appShortcutOverrides: [String: AppShortcutBinding] {
        store.appShortcutOverrides
    }

    func appShortcut(for action: AppShortcutAction) -> AppShortcut? {
        switch store.appShortcutOverrides[action.rawValue] {
        case .custom(let custom): return custom
        case .disabled: return nil
        case nil: return action.defaultShortcut
        }
    }

    func isAppShortcutCustomized(_ action: AppShortcutAction) -> Bool {
        store.appShortcutOverrides[action.rawValue] != nil
    }

    var hasCustomAppShortcuts: Bool {
        !store.appShortcutOverrides.isEmpty
    }

    func resolvedAppShortcuts() -> [AppShortcutAction: AppShortcut?] {
        var resolved: [AppShortcutAction: AppShortcut?] = [:]
        for action in AppShortcutAction.allCases {
            resolved[action] = appShortcut(for: action)
        }
        return resolved
    }

    /// Assigns `shortcut` to `action`, or clears it when `shortcut == nil`.
    /// Returns a plain refusal reason when the chord cannot be assigned, or nil
    /// once stored.
    @discardableResult
    func setAppShortcut(_ shortcut: AppShortcut?, for action: AppShortcutAction) -> String? {
        if let shortcut {
            if let problem = AppShortcut.refusal(for: shortcut, action: action,
                                                 current: resolvedAppShortcuts()) {
                return problem
            }
            var next = store.appShortcutOverrides
            if shortcut == action.defaultShortcut {
                next.removeValue(forKey: action.rawValue)
            } else {
                next[action.rawValue] = .custom(shortcut)
            }
            write { store.appShortcutOverrides = next }
            return nil
        } else {
            var next = store.appShortcutOverrides
            next[action.rawValue] = .disabled
            write { store.appShortcutOverrides = next }
            return nil
        }
    }

    func resetAppShortcut(for action: AppShortcutAction) {
        var next = store.appShortcutOverrides
        guard next.removeValue(forKey: action.rawValue) != nil else { return }
        write { store.appShortcutOverrides = next }
    }

    func resetAllAppShortcuts() {
        guard !store.appShortcutOverrides.isEmpty else { return }
        write { store.appShortcutOverrides = [:] }
    }
}
