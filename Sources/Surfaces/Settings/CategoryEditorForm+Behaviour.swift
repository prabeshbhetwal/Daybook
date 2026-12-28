import SwiftUI

/// The category editor's behaviour rows, apart from `CategoriesView.swift`: the daily goal, break reminders and
/// whether the category counts toward focus goals (ruling C20), which Break is never offered.
extension CategoryEditorForm {
    static func offersFocusSetting(for id: String?) -> Bool { id != WorkType.breakTime.rawValue }

    /// What the category means for the day: its own goal, and whether break
    /// reminders run during it.
    var behaviourRows: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if Self.offersFocusSetting(for: editor.selectedID) {
                PreferenceRow(title: "Counts towards focus goals",
                              detail: "When off, its sessions are still recorded but add nothing to focus time or goals. A change applies to sessions begun from today; earlier ones stay as they were.") {
                    Toggle("Counts towards focus goals", isOn: $editor.countsTowardFocus)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(Tokens.Zoom.controlSize(.mini))
                }
            }
            HStack(spacing: Tokens.Space.s) {
                Text("Daily goal")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                Group {
                    Picker("Daily goal", selection: $editor.dailyGoal) {
                        Text("None").tag(0.0)
                        ForEach(WorkTypeDefinition.goalOptions, id: \.self) { seconds in
                            Text(Tokens.duration(seconds)).tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    // A category that adds nothing to focus has no goal (`WorkType.dailyGoal`); the value is kept for later.
                    .disabled(!editor.countsTowardFocus)
                    .accessibilityLabel("Daily goal for this category")
                }
                .help(editor.countsTowardFocus
                      ? "Set a daily focus goal for this category"
                      : "Turn on Counts towards focus goals above to set a goal for this category.")
                Text(editor.countsTowardFocus
                     ? "Its own line under Focus time, beside the day's goal."
                     : "Turn on Counts towards focus goals above to set a goal.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PreferenceRow(title: "Remind me to take breaks during this category",
                          detail: "When off, break reminders wait while a session of this category runs. "
                              + "Meetings starts off: nobody wants to be told to stand up mid-call.") {
                Toggle("Remind me to take breaks during this category", isOn: $editor.remindsBreaks)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(Tokens.Zoom.controlSize(.mini))
            }
        }
    }
}
