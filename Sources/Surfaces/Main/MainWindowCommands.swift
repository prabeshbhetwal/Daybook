import SwiftUI
import AppKit

/// Application commands route through the same model as the tab rail and deep
/// links, then reveal the single persistent main window.
struct MainWindowCommands: Commands {
    /// Observed so Previous Day and Next Day enable and disable as the day
    /// being read changes.
    @ObservedObject var navigation: MainWindowModel
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Navigate") {
            // The day's story and History are the two places to read.
            Button("Story") {
                navigation.returnToStory()
                revealMainWindow()
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showStory))
            Button("History") { route(to: .review) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showHistory))
            Button("Find in History") {
                if isSettingsWindowKey {
                    navigation.focusSettingsSearch()
                } else {
                    navigation.findInHistory()
                    revealMainWindow()
                }
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .findInHistory))
            Button("Go to Date…") {
                navigation.goToDate()
                revealMainWindow()
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .goToDate))
            if AskModel.isOffered {
                Button(navigation.isAskVisible ? "Close Ask Daybook" : "Ask Daybook…") {
                    navigation.openAsk()
                    if navigation.isAskVisible { revealMainWindow() }
                }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .askDaybook))
            }
            Divider()
            // Option-Command-arrows: ⌘[ and ⌘] are the tour card's Back and
            // Next, and ⌥⌘N, P, A, B and S belong to the Session menu.
            Button("Previous Day") { stepDay(by: -1) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .previousDay))
                .disabled(navigation.historyDayTarget(by: -1) == nil)
            Button("Next Day") { stepDay(by: 1) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .nextDay))
                .disabled(navigation.historyDayTarget(by: 1) == nil)
            Divider()
            Button("Awards") { route(to: .awards) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showAwards))
            Divider()
            Button("Session Controls") { route(to: .focus) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showSessionControls))
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                navigation.openSettings()
                SettingsWindow.open(openWindow)
            }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .openSettings))
        }
    }

    private func route(to tab: AppTab) {
        navigation.open(tab: tab)
        revealMainWindow()
    }

    private func stepDay(by delta: Int) {
        navigation.stepHistoryDay(by: delta)
        revealMainWindow()
    }

    private var isSettingsWindowKey: Bool {
        guard let key = NSApp.keyWindow else { return false }
        if let raw = key.identifier?.rawValue,
           raw == SettingsWindow.id || raw.hasPrefix(SettingsWindow.id + "-") {
            return true
        }
        return key.title == "Settings"
    }

    private func revealMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}
