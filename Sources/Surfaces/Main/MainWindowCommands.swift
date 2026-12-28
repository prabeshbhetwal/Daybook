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
            Button("Today") { route(to: .today) }
            .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showStory))
            Button("History") { route(to: .review) }
                .optionalKeyboardShortcut(shortcuts.swiftUIShortcut(for: .showHistory))
            Button("Projects") {
                navigation.showHistory(.projects)
                revealMainWindow()
            }
            Button("Agent History") {
                navigation.showHistory(.agents)
                revealMainWindow()
            }
            Button("Find in History") {
                if navigation.performFindCommand(settingsWindowIsKey: SettingsWindow.isKeyWindow()) {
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
            ForEach(StorySheetKind.readingPanels) { destination in
                Button(destination.title) {
                    navigation.openSheet(destination)
                    revealMainWindow()
                }
            }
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

    private func revealMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}
