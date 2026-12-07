import SwiftUI

/// Appearance, Story & History, and Haptics panels with Tessera segmented pickers.
extension SettingsGroups {
    var appearance: some View {
        interfacePanel
    }

    var storySection: some View {
        storyPanel
    }

    private var interfacePanel: some View {
        SurfacePanel(title: "Interface", layout: layout) {
            preferenceRow("Appearance") {
                Picker("Appearance", selection: $model.appearancePreference) {
                    Text("System").tag(AppearancePreference.system)
                    Text("Light").tag(AppearancePreference.light)
                    Text("Dark").tag(AppearancePreference.dark)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(Tokens.Zoom.controlSize(.regular))
                .frame(minWidth: 210.zoomed)
                .accessibilityLabel("Appearance")
            }
            rowDivider
            preferenceRow("Interface density") {
                Picker("Interface density", selection: $model.interfaceDensity) {
                    Text("Comfortable").tag(InterfaceDensity.comfortable)
                    Text("Compact").tag(InterfaceDensity.compact)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(Tokens.Zoom.controlSize(.regular))
                .frame(minWidth: 210.zoomed)
                .accessibilityLabel("Interface density")
            }
            rowDivider
            preferenceRow("Zoom") { ZoomControl(model: model) }
        }
    }

    private var storyPanel: some View {
        SurfacePanel(title: "Story", layout: layout) {
            toggleRow("Show Story timestamps", isOn: $model.showsTimelineLabels)
            rowDivider
            toggleRow("Expand entry details by default", isOn: $model.expandsEntryDetails)
            rowDivider
            preferenceRow("Fold quiet stretches after",
                          detail: "Gaps and loose app use fold into one line.") {
                RowMenu("Fold quiet stretches after", selection: $model.quietFold,
                        options: FocusConstants.quietFoldOptions) { $0 == 0 ? "Never" : "\($0) rows" }
            }
            rowDivider
            preferenceRow("Apps shown in a card") {
                RowMenu("Apps shown in a card", selection: $model.railAppCount,
                        options: FocusConstants.railAppOptions) { "\($0)" }
            }
            rowDivider
            preferenceRow("Recent app visits") {
                RowMenu("Recent app visits", selection: $model.menuSessionCount,
                        options: [3, 5, 7, 10]) { "\($0)" }
            }
        }
    }

    var hapticsPanel: some View {
        SurfacePanel(title: "Haptics", layout: layout) {
            toggleRow("Haptic feedback", detail: "Trackpad or MX Master 4.", isOn: $model.hapticsEnabled)
            rowDivider
            preferenceRow("Strength", detail: "Gentler or firmer pulses without changing your mouse app.") {
                Picker("Strength", selection: $model.hapticStrength) {
                    ForEach(HapticStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(Tokens.Zoom.controlSize(.regular))
                .frame(minWidth: 210.zoomed)
                .disabled(!model.hapticsEnabled)
                .accessibilityLabel("Strength")
            }
            rowDivider
            preferenceRow("Style", detail: "Pattern for break reminders and notices.") {
                Picker("Style", selection: $model.hapticStyle) {
                    ForEach(HapticStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(Tokens.Zoom.controlSize(.regular))
                .frame(minWidth: 240.zoomed)
                .disabled(!model.hapticsEnabled)
                .accessibilityLabel("Style")
            }
            rowDivider
            preferenceRow("Length", detail: "How long break and notice cues repeat.") {
                Picker("Length", selection: $model.hapticDuration) {
                    ForEach(HapticDuration.allCases, id: \.self) { length in
                        Text(length.title).tag(length)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(Tokens.Zoom.controlSize(.regular))
                .frame(minWidth: 210.zoomed)
                .disabled(!model.hapticsEnabled)
                .accessibilityLabel("Length")
            }
            rowDivider
            preferenceRow("Try haptic feedback", detail: hapticTryDetail) {
                Button("Try") {
                    Task { @MainActor in
                        hapticTryResult = await model.tryHaptics()
                        permissions.refresh()
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!model.hapticsEnabled)
            }
            if model.hapticsEnabled && (permissions.inputMonitoringNeedsAttention || hapticTryResult == .notPermitted) {
                rowDivider
                if permissions.showsInputMonitoringFixGuide || hapticTryResult == .notPermitted {
                    InputMonitoringFixBox(
                        onOpenSettings: { permissions.openSettings(for: .inputMonitoring) },
                        onTestMouse: {
                            Task { @MainActor in
                                hapticTryResult = await model.tryHaptics()
                                permissions.refresh()
                            }
                        })
                } else {
                    systemSettingsRow(
                        "MX Master 4 haptics need Input Monitoring permission in System Settings.",
                        button: "Allow Input Monitoring") {
                        permissions.request(.inputMonitoring)
                    }
                }
            }
        }
    }

    private var hapticTryDetail: String? {
        hapticTryResult?.tryMessage ?? permissions.mouseVerifyResult?.tryMessage
    }
}
