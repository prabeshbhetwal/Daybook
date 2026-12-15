import SwiftUI

/// Labs: features still being tried out, folded quietly inside AI & Agents.
/// Each is off until the person turns it on, and says plainly that it may change or go.
extension SettingsGroups {
    var labs: some View {
        LabsDisclosurePanel(groups: self, model: model)
    }

    static let handOffDetail = "Adds Hand Off beside Step Away. Your session keeps running "
        + "as your agent's time, even when its work happens in the cloud, and your own time stops."

    static func handOffEnds(limit: TimeInterval) -> String {
        let start = "Touching the keyboard or mouse brings you back. "
        if FocusConstants.isNever(limit) { return start + "With no unattended limit set, it runs until you return." }
        return start + "It ends on its own after \(Tokens.duration(limit)), your unattended agent limit above."
    }
}

private struct LabsDisclosurePanel: View {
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
                    LabsNotice()
                    groups.toggleRow("Hand off to agent", detail: SettingsGroups.handOffDetail,
                                     isOn: $model.offersHandOff)
                    groups.rowDivider
                    groups.explanation(SettingsGroups.handOffEnds(limit: model.agentUnattendedLimit))
                }
                .padding(.top, Tokens.Space.s)
            } label: {
                HStack(spacing: Tokens.Space.s) {
                    Text("Experimental (Labs)")
                        .font(Tokens.Typography.settingsRow)
                    Spacer(minLength: Tokens.Space.s)
                    Text(model.offersHandOff ? "On" : "Off")
                        .font(Tokens.Typography.pill)
                        .foregroundStyle(model.offersHandOff ? StoryStyle.focus : StoryStyle.supportingInk)
                }
            }
        }
        .onAppear {
            if highlightedPanel == "Hand off to agent" { isExpanded = true }
        }
        .onChange(of: highlightedPanel) { _, panel in
            if panel == "Hand off to agent" { isExpanded = true }
        }
    }
}

/// The page's opening card: what Labs is, said once, above the features.
private struct LabsNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.m) {
            Image(systemName: "flask")
                .font(Tokens.Typography.heading)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("Still being tried out")
                    .font(Tokens.Typography.settingsRow)
                Text("Features here are early. They may change, or leave Daybook, as we learn how they hold up. "
                     + "Each one is off until you turn it on.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Tokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)) // ink: quiet, a fill behind text, not text
        .accessibilityElement(children: .combine)
    }
}
