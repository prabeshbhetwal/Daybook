import SwiftUI

extension SettingsGroups {
    /// Ask Daybook in General: whether it can run on this Mac, the bar's
    /// button, and a way in for someone who has not met ⌘K. On a Mac that can
    /// never run it, the status says why and the controls rest.
    var askPanel: some View {
        let askGlyphs = model.appShortcut(for: .askDaybook)?.glyphs
        let toolbarDetail = askGlyphs.map { "\($0) opens Ask either way." }
            ?? "You can assign a shortcut for Ask in Keyboard settings."
        return SurfacePanel(title: "Ask Daybook", layout: layout) {
            explanation(AskModel.status)
            rowDivider
            toggleRow("Show Ask in the toolbar", detail: toolbarDetail, isOn: $model.showsAskButton)
                .disabled(!AskModel.isOffered)
            rowDivider
            preferenceRow("Open Ask in", detail: "Small screens always use a sheet.") {
                Picker("Open Ask in", selection: $model.askPlacement) {
                    Text("Sheet").tag(AskPlacement.sheet)
                    Text("Side panel").tag(AskPlacement.panel)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(!AskModel.isOffered)
                .accessibilityLabel("Open Ask in")
            }
            if model.canOpenAsk {
                rowDivider
                Button("Open Ask") { model.openAsk() }
                    .buttonStyle(.zoomedBordered)
                    .disabled(!AskModel.isOffered)
                    .accessibilityHint("Brings the main window forward and opens Ask Daybook")
            }
        }
    }
}
