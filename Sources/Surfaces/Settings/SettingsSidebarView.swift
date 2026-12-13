import AppKit
import SwiftUI

/// Colour-coded rounded-square macOS Settings icon tile shared between the
/// floating sidebar, hero page headers, and smart search results.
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

        var cornerRadius: CGFloat {
            switch self {
            case .mini: return 5.zoomed
            case .sidebar: return 6.zoomed
            case .result: return 6.zoomed
            case .hero: return 8.zoomed
            }
        }

        var font: Font {
            self == .hero ? Tokens.Typography.heading : Tokens.Typography.micro
        }
    }

    let page: SettingsPage
    var size: Size = .sidebar

    var body: some View {
        Image(systemName: page.symbol)
            .font(size.font)
            .foregroundStyle(page.glyphColour)
            .frame(width: size.dimension, height: size.dimension)
            .background(Tokens.Palette.hue(page.hue),
                        in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Tessera-inspired floating grouped sidebar with muted category headings,
/// vivid icon tiles, optional search match pills, and pinned Daybook version footer.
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

    private var visibleGroups: [(group: SettingsSidebarGroup, pages: [SettingsPage])] {
        let allowed = Set(pages)
        return SettingsSidebarGroup.allCases.compactMap { group in
            let list = group.pages.filter(allowed.contains)
            return list.isEmpty ? nil : (group, list)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: Tokens.Space.m) {
                        ForEach(visibleGroups, id: \.group.id) { bucket in
                            VStack(alignment: .leading, spacing: 2.zoomed) {
                                Text(bucket.group.title)
                                    .font(Tokens.Typography.groupLabel)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .padding(.horizontal, Tokens.Space.s)
                                    .padding(.bottom, 2.zoomed)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(bucket.pages) { page in
                                    row(for: page)
                                        .id(page)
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
            Divider()
                .padding(.horizontal, Tokens.Space.s)
            sidebarFooter
        }
        .onMoveCommand { direction in
            let delta: Int
            switch direction {
            case .up: delta = -1
            case .down: delta = 1
            default: return
            }
            let visiblePages = visibleGroups.flatMap(\.pages)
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
                SettingsPageIconTile(page: page, size: .sidebar)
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
            .background(isSelected ? Tokens.Colour.focus.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                        .strokeBorder(Tokens.Colour.focus.opacity(0.35), lineWidth: 1)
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

    private var sidebarFooter: some View {
        HStack(spacing: Tokens.Space.s) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 24.zoomed, height: 24.zoomed)
                .clipShape(RoundedRectangle(cornerRadius: 6.zoomed, style: .continuous))
                .accessibilityHidden(true)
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
