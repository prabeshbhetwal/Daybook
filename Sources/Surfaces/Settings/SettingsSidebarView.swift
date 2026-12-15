import AppKit
import SwiftUI

/// Borderless monochrome S06 (*Precision Line*) Settings icon shared between
/// the floating sidebar, hero page headers, and smart search results. Adapts
/// cleanly across Light, Dark, and pitch-black OLED appearances.
struct SettingsPageIconTile: View {
    enum Size {
        case mini
        case sidebar
        case result
        case hero

        var dimension: CGFloat {
            switch self {
            case .mini: return 18.zoomed
            case .sidebar: return 22.zoomed
            case .result: return 24.zoomed
            case .hero: return 32.zoomed
            }
        }

        /// Optical glyph box inside the bounding slot (preserves clean margins
        /// while giving borderless linework generous legibility at 18–32pt).
        var glyphDimension: CGFloat {
            switch self {
            case .mini: return 16.zoomed
            case .sidebar: return 19.zoomed
            case .result: return 20.zoomed
            case .hero: return 28.zoomed
            }
        }
    }

    let page: SettingsPage
    var size: Size = .sidebar
    var isActive: Bool = false

    var body: some View {
        SettingsPageVectorGlyph(page: page, dimension: size.glyphDimension, isActive: isActive)
            .frame(width: size.dimension, height: size.dimension)
            .accessibilityHidden(true)
    }
}

/// Tessera-inspired floating grouped sidebar with category headings, optional
/// subcategories, monochrome S06 icons, search match pills, and pinned Daybook footer.
struct SettingsSidebarList: View {
    let pages: [SettingsPage]
    let matchCounts: [SettingsPage: Int]
    let appVersion: String
    @Binding var selected: SettingsPage
    @FocusState private var focused: SettingsPage?

    init(pages: [SettingsPage],
         matchCounts: [SettingsPage: Int] = [:],
         appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
         selected: Binding<SettingsPage>) {
        self.pages = pages
        self.matchCounts = matchCounts
        self.appVersion = appVersion
        self._selected = selected
    }

    private struct SidebarBucket: Identifiable {
        let group: SettingsSidebarGroup
        let subgroups: [SettingsSidebarSubgroup]
        var id: String { group.id }
    }

    private var visibleGroups: [SidebarBucket] {
        let allowed = Set(pages)
        return SettingsSidebarGroup.allCases.compactMap { group in
            let subs: [SettingsSidebarSubgroup] = group.subgroups.compactMap { sub in
                let matched = sub.pages.filter(allowed.contains)
                return matched.isEmpty ? nil : SettingsSidebarSubgroup(id: sub.id, title: sub.title, pages: matched)
            }
            return subs.isEmpty ? nil : SidebarBucket(group: group, subgroups: subs)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: Tokens.Space.m) {
                        ForEach(Array(visibleGroups.enumerated()), id: \.element.id) { index, bucket in
                            if index > 0 {
                                sidebarDivider
                            }
                            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                                Text(bucket.group.title)
                                    .font(Tokens.Typography.groupLabel)
                                    .textCase(.uppercase)
                                    .tracking(0.5)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .padding(.horizontal, Tokens.Space.s)
                                    .accessibilityAddTraits(.isHeader)

                                ForEach(Array(bucket.subgroups.enumerated()), id: \.element.id) { subIndex, sub in
                                    VStack(alignment: .leading, spacing: 2.zoomed) {
                                        if let subtitle = sub.title {
                                            Text(subtitle)
                                                .font(Tokens.Typography.meta)
                                                .foregroundStyle(subcategoryInk)
                                                .padding(.horizontal, Tokens.Space.s)
                                                .padding(.top, subIndex == 0 ? 2.zoomed : Tokens.Space.s)
                                                .accessibilityAddTraits(.isHeader)
                                        }
                                        ForEach(sub.pages) { page in
                                            row(for: page)
                                                .id(page)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Tokens.Space.s)
                    .padding(.vertical, Tokens.Space.m)
                }
                .onAppear { proxy.scrollTo(selected) }
                .onChange(of: selected) { _, next in
                    proxy.scrollTo(next)
                }
            }
            sidebarDivider
            sidebarFooter
        }
        .onMoveCommand { direction in
            let delta: Int
            switch direction {
            case .up: delta = -1
            case .down: delta = 1
            default: return
            }
            let visiblePages = visibleGroups.flatMap { $0.subgroups.flatMap(\.pages) }
            guard let next = (focused ?? selected).neighbour(in: visiblePages, by: delta) else { return }
            selected = next
            focused = next
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }

    private func row(for page: SettingsPage) -> some View {
        let isSelected = selected == page
        let count = matchCounts[page] ?? 0
        return Button { selected = page } label: {
            HStack(spacing: Tokens.Space.s) {
                SettingsPageIconTile(page: page, size: .sidebar, isActive: isSelected)
                Text(page.title)
                    .font(Tokens.Typography.control.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                if count > 0 {
                    Text("\(count)")
                        .font(Tokens.Typography.microFigure)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .padding(.horizontal, 6.zoomed)
                        .padding(.vertical, 2.zoomed)
                        .background(StoryStyle.well, in: Capsule())
                }
            }
            .padding(.horizontal, Tokens.Space.s)
            .frame(maxWidth: .infinity, minHeight: 30.zoomed, alignment: .leading)
            .background(isSelected ? selectedRowFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                        .strokeBorder(selectedRowBorder, lineWidth: 1)
                }
            }
            .keyboardFocusRing(focused == page, cornerRadius: Tokens.Radius.well)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .focusEffectDisabled()
        .focused($focused, equals: page)
        .accessibilityLabel(count > 0 ? "\(page.title), \(count) matches" : page.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var sidebarDivider: some View {
        if OLEDAppearanceModel.shared.isOLED {
            Rectangle()
                .fill(StoryStyle.line)
                .frame(height: 1)
                .padding(.horizontal, Tokens.Space.s)
        } else {
            Divider()
                .overlay(Tokens.Colour.line)
                .padding(.horizontal, Tokens.Space.s)
        }
    }

    private var subcategoryInk: Color {
        OLEDAppearanceModel.shared.isOLED
            ? Color.white.opacity(0.46)
            : StoryStyle.supportingInk
    }

    private var selectedRowFill: Color {
        OLEDAppearanceModel.shared.isOLED
            ? Color.white.opacity(0.095)
            : Color(light: NSColor(hex: 0x1D1D1F, alpha: 0.085),
                    dark: NSColor(hex: 0xFFFFFF, alpha: 0.115))
    }

    private var selectedRowBorder: Color {
        OLEDAppearanceModel.shared.isOLED
            ? Color.white.opacity(0.11)
            : Color(light: NSColor(hex: 0x1D1D1F, alpha: 0.15),
                    dark: NSColor(hex: 0xFFFFFF, alpha: 0.18))
    }

    private var sidebarFooter: some View {
        HStack(spacing: Tokens.Space.s) {
            DaybookAppIconView(dimension: 24.zoomed, cornerRadius: 6.zoomed)
            VStack(alignment: .leading, spacing: 0) {
                Text("Daybook")
                    .font(Tokens.Typography.settingsRow)
                if !appVersion.isEmpty {
                    Text(appVersion)
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Tokens.Space.m)
        .padding(.vertical, Tokens.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(appVersion.isEmpty ? "Daybook" : "Daybook version \(appVersion)")
    }
}
