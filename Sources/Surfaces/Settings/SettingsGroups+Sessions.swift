import SwiftUI

/// Settings → Sessions: the goal and its rewards, how a session starts and
/// ends, and the sessions Daybook starts by itself. Categories sit between,
/// in their own file. Nothing here is about how Daybook looks or sounds
/// (General) or what it keeps (Privacy & Data).
extension SettingsGroups {
    var focus: some View {
        VStack(alignment: .leading, spacing: layout.panelSpacing) {
            goalPanel
            dailyGoalsPanel
            startingAndEndingPanel
        }
    }

    private var goalPanel: some View {
        SurfacePanel(title: "Goal", layout: layout) {
            preferenceRow("Daily goal", detail: "Counts focus only while you're at the Mac.") {
                RowMenu("Daily goal", selection: $model.dailyGoal,
                        options: FocusConstants.dailyGoalOptions) { Tokens.duration($0) }
            }
            rowDivider
            preferenceRow("Usual pace compares with") {
                RowMenu("Usual pace compares with", selection: $model.paceWindowDays,
                        options: FocusConstants.paceWindowOptions) { "last \($0) days" }
            }
            rowDivider
            preferenceRow("Streak counts a day after") {
                ThresholdControl(label: "Streak counts a day after", selection: $model.streakMinimum,
                                 options: FocusConstants.streakMinimumOptions)
            }
            rowDivider
            toggleRow("Celebrate milestones", detail: "Goal, streak and pace.", isOn: $model.rewardsEnabled)
        }
    }

    private var startingAndEndingPanel: some View {
        SurfacePanel(title: "Starting and ending", layout: layout) {
            preferenceRow("New sessions start as") {
                RowMenu("New sessions start as", selection: $model.defaultWorkType,
                        items: WorkType.startable.map { .option($0, $0.displayName, systemImage: $0.symbolName) })
            }
            rowDivider
            preferenceRow("Suggest activities from") {
                RowMenu("Suggest activities from", selection: $model.suggestionWindowDays,
                        options: FocusConstants.suggestionWindowOptions) { "last \($0) days" }
            }
            rowDivider
            preferenceRow("Keep sessions longer than", detail: "Shorter ones are never saved.") {
                RowMenu("Keep sessions longer than", selection: $model.minimumRecordedSession,
                        options: FocusConstants.minimumRecordedSessionOptions) { Tokens.preciseDuration($0) }
            }
            rowDivider
            preferenceRow("Offer to continue for", detail: "Counted from when a session ends.") {
                ThresholdControl(label: "Offer to continue for", selection: $model.continueWindow,
                                 options: FocusConstants.continueWindowOptions)
            }
        }
    }

    var automatic: some View {
        let rulesOn = model.activityRuleAutomationEnabled
        let guessingOn = rulesOn ? model.guessUnassignedApps : model.autoSessionsEnabled
        return VStack(alignment: .leading, spacing: layout.panelSpacing) {
            SurfacePanel(title: "Automatic sessions", layout: layout) {
                if rulesOn {
                    toggleRow("Guess sessions in apps without rules",
                              detail: guessingOn
                                ? "Rules take priority. Other focused apps can start sessions after the wait below. Apps in disabled rules stay excluded."
                                : "Rules only. An app’s category alone won’t start a session. Add it to a rule below or turn on guessing here.",
                              isOn: $model.guessUnassignedApps)
                } else {
                    toggleRow("Guess sessions from the app in front",
                              detail: guessingOn
                                ? "Work apps can start sessions. Your saved activity rules are off."
                                : "Manual sessions only. Start sessions yourself or turn on activity rules below.",
                              isOn: $model.autoSessionsEnabled)
                }
                rowDivider
                Group {
                    preferenceRow("Start automatic session after",
                                  detail: "Sustained focused use before a session starts, backdated to when you began.") {
                        ThresholdControl(label: "Start automatic session after",
                                         selection: $model.autoStartDwell,
                                         options: FocusConstants.autoStartDwellOptions)
                    }
                    .disabled(!guessingOn)
                }
                .help(guessingOn ? "" : "Turn on guessing above to change this.")
                rowDivider
                Group {
                    toggleRow("Count reading & AI tools with light typing",
                              detail: "Keeps Coding, Writing & AI and Design apps qualifying while reading or waiting on an AI, and avoids browser media vetoes unless video is playing.",
                              isOn: $model.autoSessionsIncludeQuietReading)
                        .disabled(!guessingOn)
                }
                .help(guessingOn ? "" : "Turn on guessing above to change this.")
                rowDivider
                preferenceRow("Stop a paused automatic session after") {
                    ThresholdControl(label: "Stop a paused automatic session after",
                                     selection: $model.autoSessionPauseLimit,
                                     options: FocusConstants.autoSessionPauseLimitOptions, allowsNever: true)
                }
            }
        }
    }

    /// Privacy & Data: whether app use is recorded at all. How much of it
    /// the Story shows is a display choice, in General.
    var tracking: some View {
        SurfacePanel(title: "App use", layout: layout) {
            toggleRow("Record app use",
                      detail: "Off, Story shows sessions only. Daily goals, break reminders and activity rules need recorded app use.",
                      isOn: $model.isTrackingEnabled)
        }
    }
}
