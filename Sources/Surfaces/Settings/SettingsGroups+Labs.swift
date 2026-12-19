import SwiftUI

/// Optional agent hand-off control, folded quietly inside AI & Agents.
/// Off until the person turns it on.
extension SettingsGroups {
    var labs: some View {
        HandOffDisclosurePanel(groups: self, model: model)
    }

    static let handOffDetail = "Adds Hand Off beside Step Away. Your session keeps running "
        + "as your agent's time, even when its work happens in the cloud, and your own time stops."

    static func handOffEnds(limit: TimeInterval) -> String {
        let start = "Touching the keyboard or mouse brings you back. "
        if FocusConstants.isNever(limit) { return start + "With no unattended limit set, it runs until you return." }
        return start + "It ends on its own after \(Tokens.duration(limit)), your unattended agent limit above."
    }

    static let handOffLockDetail = "A declared cloud hand-off can keep running while the screen is locked, "
        + "up to your unattended agent limit. Sleep still ends it. Locked time is never counted as yours, "
        + "and Daybook does not collect app use or read the screen while locked. Needs a finite unattended limit."
}

private struct HandOffDisclosurePanel: View {
    let groups: SettingsGroups
    @ObservedObject var model: SettingsModel
    @Environment(\.highlightedSettingsPanel) private var highlightedPanel
    @State private var isExpanded: Bool

    init(groups: SettingsGroups, model: SettingsModel) {
        self.groups = groups
        self.model = model
        self._isExpanded = State(initialValue: model.offersHandOff)
    }

    var body: some View {
        SurfacePanel(title: "Hand off to agent", layout: groups.layout) {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: groups.layout.sectionSpacing) {
                    groups.toggleRow("Hand off to agent", detail: SettingsGroups.handOffDetail,
                                     isOn: $model.offersHandOff)
                    if model.offersHandOff {
                        groups.rowDivider
                        groups.toggleRow("Keep hand-off through a screen lock",
                                         detail: SettingsGroups.handOffLockDetail,
                                         isOn: $model.handOffSurvivesScreenLock)
                            .disabled(FocusConstants.isNever(model.agentUnattendedLimit))
                            .help(FocusConstants.isNever(model.agentUnattendedLimit)
                                  ? "Set a finite unattended agent limit above to keep a hand-off through a screen lock."
                                  : "")
                    }
                    groups.rowDivider
                    groups.explanation(SettingsGroups.handOffEnds(limit: model.agentUnattendedLimit))
                }
                .padding(.top, Tokens.Space.s)
            } label: {
                HStack(spacing: Tokens.Space.s) {
                    Text("Cloud and background agents")
                        .font(Tokens.Typography.settingsRow)
                    Spacer(minLength: Tokens.Space.s)
                    Text(model.offersHandOff ? "On" : "Off")
                        .font(Tokens.Typography.pill)
                        .foregroundStyle(model.offersHandOff ? StoryStyle.focus : StoryStyle.supportingInk)
                }
            }
        }
        .onChange(of: highlightedPanel, initial: true) { _, panel in
            if panel == "Hand off to agent" { isExpanded = true }
        }
    }
}
