import SwiftUI

/// Appearance, Story & History, and Haptics panels.
extension SettingsGroups {
    var appearance: some View {
        interfacePanel
    }

    var storySection: some View {
        storyPanel
    }

    private var interfacePanel: some View {
        SurfacePanel(title: "Interface", layout: layout) {
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text("Appearance")
                        .font(Tokens.Typography.settingsRow)
                    Text("Follow your Mac automatically, or keep Daybook in Light or Dark mode.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Tokens.Space.m) {
                    AppearanceThemeCard(
                        title: "System",
                        mode: .system,
                        isSelected: model.appearancePreference == .system
                    ) { model.appearancePreference = .system }

                    AppearanceThemeCard(
                        title: "Light",
                        mode: .light,
                        isSelected: model.appearancePreference == .light
                    ) { model.appearancePreference = .light }

                    AppearanceThemeCard(
                        title: "Dark",
                        mode: .dark,
                        isSelected: model.appearancePreference == .dark
                    ) { model.appearancePreference = .dark }
                }
            }

            rowDivider

            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text("Interface density")
                        .font(Tokens.Typography.settingsRow)
                    Text("Choose how tightly rows and cards sit across Story, History and Settings.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Tokens.Space.m) {
                    InterfaceDensityCard(
                        title: "Comfortable",
                        detail: "More breathing room",
                        compact: false,
                        isSelected: model.interfaceDensity == .comfortable
                    ) { model.interfaceDensity = .comfortable }

                    InterfaceDensityCard(
                        title: "Compact",
                        detail: "Fits more on screen",
                        compact: true,
                        isSelected: model.interfaceDensity == .compact
                    ) { model.interfaceDensity = .compact }
                }
            }

            rowDivider

            let resetGlyphs = model.appShortcut(for: .actualSize)?.glyphs
            preferenceRow("Zoom",
                          detail: resetGlyphs.map { "Scale text and controls from 80% to 160%, or press \($0) for 100%." }
                              ?? "Scale text and controls from 80% to 160%.") {
                ZoomControl(model: model)
            }

            rowDivider

            AppearanceLivePreview(density: model.interfaceDensity)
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
                .fixedSize()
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
                .fixedSize()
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
                .fixedSize()
                .disabled(!model.hapticsEnabled)
                .accessibilityLabel("Length")
            }
            rowDivider
            preferenceRow("Try haptic feedback", detail: hapticTryDetail) {
                Group {
                    Button(isTryingHaptics ? "Testing…" : "Try") {
                        guard !isTryingHaptics else { return }
                        isTryingHaptics = true
                        Task { @MainActor in
                            hapticTryResult = await model.tryHaptics()
                            permissions.refresh()
                            isTryingHaptics = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.hapticsEnabled || isTryingHaptics)
                }
                .help(model.hapticsEnabled ? "Plays a sample haptic pulse now." : "Turn on Haptic feedback above first.")
            }
            if model.hapticsEnabled && (permissions.inputMonitoringNeedsAttention || hapticTryResult == .notPermitted) {
                rowDivider
                if permissions.showsInputMonitoringFixGuide || hapticTryResult == .notPermitted {
                    InputMonitoringFixBox(
                        onOpenSettings: { permissions.openSettings(for: .inputMonitoring) },
                        onTestMouse: {
                            guard !isTryingHaptics else { return }
                            isTryingHaptics = true
                            Task { @MainActor in
                                hapticTryResult = await model.tryHaptics()
                                permissions.refresh()
                                isTryingHaptics = false
                            }
                        },
                        isTesting: isTryingHaptics)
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

// MARK: - Appearance Visual Controls

/// Tactile macOS System Settings-style mini Daybook thumbnail card for System, Light or Dark theme.
private struct AppearanceThemeCard: View {
    let title: String
    let mode: AppearancePreference
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Tokens.Space.s) {
                thumbnail
                    .frame(height: 82.zoomed)
                    .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                            .strokeBorder(isSelected ? Tokens.Colour.focus : Tokens.Colour.line,
                                          lineWidth: isSelected ? 2.zoomed : 1)
                    )
                    .shadow(color: Color.black.opacity(isSelected ? 0.14 : 0.06),
                            radius: isSelected ? 4.zoomed : 2.zoomed, y: 1)

                HStack(spacing: Tokens.Space.xs) {
                    Text(title)
                        .font(Tokens.Typography.control.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(StoryStyle.supportingInk))
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
        .accessibilityLabel("\(title) appearance")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var thumbnail: some View {
        switch mode {
        case .light:
            miniWindow(dark: false)
        case .dark:
            miniWindow(dark: true)
        case .system:
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    miniWindow(dark: true)
                    miniWindow(dark: false)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: geo.size.width / 2)
                                Spacer(minLength: 0)
                            }
                        )
                    Rectangle()
                        .fill(Tokens.Colour.line)
                        .frame(width: 1)
                        .offset(x: geo.size.width / 2) // zoom: fixed
                }
            }
        }
    }

    private func miniWindow(dark: Bool) -> some View {
        let canvas = Color(nsColor: NSColor(hex: dark ? 0x1D1D1F : 0xFBFAF8))
        let rail = Color(nsColor: NSColor(hex: dark ? 0x252528 : 0xF2F0EC))
        let card = Color(nsColor: NSColor(hex: dark ? 0x2F2F33 : 0xFFFFFF))
        let line = Color(nsColor: NSColor(hex: dark ? 0xFFFFFF : 0x000000, alpha: dark ? 0.10 : 0.08))
        let barStrong = Color(nsColor: NSColor(hex: dark ? 0xE5E5EA : 0x2C2C2E, alpha: dark ? 0.72 : 0.65))
        let barSoft = Color(nsColor: NSColor(hex: dark ? 0x98989D : 0x8E8E93, alpha: 0.42))
        let accent = Color(nsColor: NSColor(hex: dark ? 0x75B5FF : 0x0068D1))

        return VStack(spacing: 0) {
            // Mini titlebar with traffic lights
            HStack(spacing: 3.zoomed) {
                Circle().fill(Color(nsColor: NSColor(hex: 0xFF5F57))).frame(width: 5.zoomed, height: 5.zoomed)
                Circle().fill(Color(nsColor: NSColor(hex: 0xFEBC2E))).frame(width: 5.zoomed, height: 5.zoomed)
                Circle().fill(Color(nsColor: NSColor(hex: 0x28C840))).frame(width: 5.zoomed, height: 5.zoomed)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7.zoomed)
            .padding(.top, 6.zoomed)
            .padding(.bottom, 5.zoomed)

            HStack(spacing: 5.zoomed) {
                // Mini sidebar rail
                VStack(alignment: .leading, spacing: 4.zoomed) {
                    RoundedRectangle(cornerRadius: 2.zoomed)
                        .fill(accent.opacity(0.28))
                        .frame(height: 6.zoomed)
                    RoundedRectangle(cornerRadius: 2.zoomed)
                        .fill(barSoft)
                        .frame(height: 5.zoomed)
                    RoundedRectangle(cornerRadius: 2.zoomed)
                        .fill(barSoft)
                        .frame(height: 5.zoomed)
                    Spacer(minLength: 0)
                }
                .padding(5.zoomed)
                .frame(width: 34.zoomed)
                .background(rail, in: RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous))

                // Mini Story cards
                VStack(alignment: .leading, spacing: 5.zoomed) {
                    VStack(alignment: .leading, spacing: 4.zoomed) {
                        HStack(spacing: 4.zoomed) {
                            Circle().fill(accent).frame(width: 6.zoomed, height: 6.zoomed)
                            RoundedRectangle(cornerRadius: 2.zoomed)
                                .fill(barStrong)
                                .frame(width: 44.zoomed, height: 5.zoomed)
                            Spacer(minLength: 0)
                        }
                        RoundedRectangle(cornerRadius: 2.zoomed)
                            .fill(barSoft)
                            .frame(height: 4.zoomed)
                    }
                    .padding(6.zoomed)
                    .background(card, in: RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous)
                        .strokeBorder(line, lineWidth: 1))

                    HStack(spacing: 4.zoomed) {
                        RoundedRectangle(cornerRadius: 2.zoomed)
                            .fill(barSoft)
                            .frame(height: 4.zoomed)
                        RoundedRectangle(cornerRadius: 2.zoomed)
                            .fill(accent.opacity(0.65))
                            .frame(width: 24.zoomed, height: 4.zoomed)
                    }
                    .padding(.horizontal, 6.zoomed)
                    .padding(.vertical, 5.zoomed)
                    .background(card, in: RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous)
                        .strokeBorder(line, lineWidth: 1))

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 6.zoomed)
            .padding(.bottom, 6.zoomed)
        }
        .background(canvas)
        .accessibilityHidden(true)
    }
}

/// Visual option card for Comfortable vs Compact interface density.
private struct InterfaceDensityCard: View {
    let title: String
    let detail: String
    let compact: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.m) {
                densityGlyph
                    .frame(width: 34.zoomed, height: 28.zoomed)
                    .padding(4.zoomed)
                    .background(Tokens.Colour.surface,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                        .strokeBorder(Tokens.Colour.line, lineWidth: 1))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(title)
                        .font(Tokens.Typography.settingsRow)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Tokens.Typography.control)
                        .foregroundStyle(Tokens.Colour.focus)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Tokens.Space.m)
            .padding(.vertical, Tokens.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Tokens.Colour.focus.opacity(0.10) : Tokens.Colour.surface.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                    .strokeBorder(isSelected ? Tokens.Colour.focus : Tokens.Colour.line,
                                  lineWidth: isSelected ? 1.5.zoomed : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var densityGlyph: some View {
        VStack(alignment: .leading, spacing: compact ? 3.zoomed : 6.zoomed) {
            ForEach(0..<(compact ? 3 : 2), id: \.self) { index in
                HStack(spacing: 3.zoomed) {
                    Circle()
                        .fill(index == 0 ? Tokens.Colour.focus : StoryStyle.supportingInk.opacity(0.55))
                        .frame(width: 4.zoomed, height: 4.zoomed)
                    RoundedRectangle(cornerRadius: 2.zoomed)
                        .fill(StoryStyle.supportingInk.opacity(index == 0 ? 0.65 : 0.35))
                        .frame(height: 3.zoomed)
                }
            }
        }
    }
}

/// Live mini Story card inside Settings › Appearance so theme, density and zoom
/// changes immediately show how Daybook feels.
private struct AppearanceLivePreview: View {
    let density: InterfaceDensity

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("Preview")
                .font(Tokens.Typography.groupLabel)
                .foregroundStyle(StoryStyle.supportingInk)

            HStack(spacing: Tokens.Space.m) {
                Image(systemName: "laptopcomputer")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.onFocus)
                    .frame(width: 26.zoomed, height: 26.zoomed)
                    .background(Tokens.Colour.focus,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: density == .compact ? 1 : 3.zoomed) {
                    Text("Deep work")
                        .font(Tokens.Typography.settingsRow)
                    Text("9:15 am – 10:39 am · Antigravity, Terminal")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s)
                Text("1h 24m")
                    .font(Tokens.Typography.settingsRow.monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(StoryStyle.entryInsets(for: density))
            .background(StoryStyle.card,
                        in: RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: StoryStyle.entryRadius, style: .continuous)
                    .strokeBorder(Tokens.Colour.line, lineWidth: 1)
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview of a Daybook session row in the selected appearance, density and zoom")
    }
}
