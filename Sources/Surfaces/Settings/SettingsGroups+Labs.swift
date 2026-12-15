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
