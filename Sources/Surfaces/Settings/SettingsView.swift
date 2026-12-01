import SwiftUI

/// Dimensions include StorySheet's title band. Every category and search result
/// shares this bounded frame; only genuinely overflowing page content scrolls.
/// Sized like a settings window rather than a dialog: wide enough for a
/// sidebar beside a reading measure, and as tall as the smallest window
/// allows with a margin around it.
enum SettingsLayout {
    static var sheetWidth: CGFloat { 1_000.zoomed }
    static var sidebarWidth: CGFloat { 196.zoomed }
    static var detailMeasure: CGFloat { 720.zoomed }
    static var sheetHeight: CGFloat { 720.zoomed }
    static var sheetMaximumHeight: CGFloat { 740.zoomed }
    /// The Settings window can shrink to this; its page scrolls below it.
    static var minimumWindowHeight: CGFloat { 420.zoomed }
    /// The sidebar beside a page that still reads, so the window fits a
    /// laptop screen at the largest zoom.
    static var minimumWindowWidth: CGFloat { 680.zoomed }
    /// The sidebar, its divider and the page's reading measure with its
    /// padding. Wider, a zoomed window only added empty bands either side of
    /// the page; like System Settings, zoom now adds height, not width.
    static var maximumWindowWidth: CGFloat {
        sidebarWidth + 1 + detailMeasure + Tokens.Space.xl * 2 // zoom: fixed (divider hairline)
    }
    /// Room kept to the window's edge when the window is smaller than the
    /// sheet would like to be.
    static var windowMargin: CGFloat { 40.zoomed }

    /// The sheet wants its full size; a smaller window gets a sheet that
    /// fits it, never one that runs off the edge.
    static func sheetSize(for kind: StorySheetKind, within window: CGSize?) -> CGSize {
        // Ask is a small panel: it shrinks with the window and has no floor,
        // since its content scrolls. Taller than a form: the transcript
        // needs the room.
        if kind == .ask {
            let wanted = CGSize(width: 640.zoomed, height: 600.zoomed)
            guard let window else { return wanted }
            return CGSize(width: max(0, min(wanted.width, window.width - windowMargin * 2)),
                          height: max(0, min(wanted.height, window.height - windowMargin * 2)))
        }
        let wanted = kind == .settings ? CGSize(width: sheetWidth, height: sheetHeight)
                                       : CGSize(width: 880.zoomed, height: 570.zoomed)
        guard let window else { return wanted }
        return CGSize(width: min(wanted.width, max(600.zoomed, window.width - windowMargin * 2)),
                      height: min(wanted.height, max(420.zoomed, window.height - windowMargin * 2)))
    }

    static func sheetHeight(section: SettingsSection, query: String) -> CGFloat {
        sheetHeight
    }

}

/// First-class preferences canvas. Logical settings sections remain precise,
/// while the presentation has five compact pages that all fit the native sheet.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var navigation: MainWindowModel
    var scrolls: Bool
    @FocusState private var searchFocused: Bool
    /// Which panel's explanation is open: one at a time, and none when the
    /// window opens again.
    @StateObject private var openHelp = TipCenter()

    init(model: SettingsModel, navigation: MainWindowModel, scrolls: Bool = true) {
        self.model = model
        self.navigation = navigation
        self.scrolls = scrolls
    }

    var body: some View {
        let pages = SettingsPage.matching(navigation.settingsQuery)
        HStack(spacing: 0) {
            sidebar(pages: pages)
                .frame(width: SettingsLayout.sidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(StoryStyle.rail)
            Divider()
            Group {
                if let page = visiblePage(in: pages) {
                    content(for: page)
                } else {
                    EmptyState("No matching settings",
                               detail: "Try a control such as goal, visits, timestamps or privacy.",
                               icon: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.canvas)
        .environment(\.categoryEditorRequest, navigation.categoryEditorRequest)
        .environment(\.appCategorySearchRequest,
                     AppCategorySearchRequest(id: navigation.appCategorySearchRequest,
                                              query: navigation.appCategorySearch))
        .environment(\.syncAppCategorySearch) { query in
            if navigation.appCategorySearch != query { navigation.appCategorySearch = query }
        }
        .environment(\.recentAppCategoryApps, navigation.recentObservedApps)
        .environment(\.panelHelp, SettingsHelpText.groups)
        .environment(\.tipCenter, openHelp)
    }

    private func sidebar(pages: [SettingsPage]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            search
            if !pages.isEmpty {
                SettingsSidebarList(pages: pages, selected: pageBinding(in: pages))
            }
        }
        .padding(Tokens.Space.m)
    }

    private var search: some View {
        HStack(spacing: Tokens.Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            TextField("Search", text: $navigation.settingsQuery)
                .textFieldStyle(.plain)
                .font(Tokens.Typography.control)
                .focused($searchFocused)
            if !navigation.settingsQuery.isEmpty {
                Button { navigation.settingsQuery = "" } label: {
                    // The glyph is about 14pt; the frame lifts the target to the
                    // minimum. The field is taller than that, so it does not grow.
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, Tokens.Space.s)
        .padding(.trailing, navigation.settingsQuery.isEmpty ? Tokens.Space.s : 0)
        .frame(height: 30.zoomed)
        .fieldFocusChrome(searchFocused, cornerRadius: Tokens.Radius.well, fill: StoryStyle.card)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search settings")
        .accessibilitySortPriority(2)
    }

    @ViewBuilder private func content(for page: SettingsPage) -> some View {
        let query = navigation.settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let sections = page.sections(matching: navigation.settingsQuery)
        let detail = VStack(alignment: .leading, spacing: Tokens.Space.l) {
            Text(query.isEmpty ? page.title : "\(page.title) · matching “\(query)”")
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            ForEach(sections) { section in
                SettingsGroups(model: model, section: section)
            }
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: SettingsLayout.detailMeasure + Tokens.Space.xl * 2, alignment: .topLeading)
        // A wide window centres the reading measure rather than leaving
        // every spare point on the right.
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilitySortPriority(1)

        if scrolls {
            ScrollView { detail }
                // A new page or search result starts at its first control.
                // The search field lives outside this identity, retaining focus.
                .id("\(page.rawValue):\(navigation.settingsQuery)")
        } else {
            detail.frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func visiblePage(in pages: [SettingsPage]) -> SettingsPage? {
        guard !pages.isEmpty else { return nil }
        let selected = SettingsPage(section: navigation.settingsSection)
        return pages.contains(selected) ? selected : pages[0]
    }

    private func pageBinding(in pages: [SettingsPage]) -> Binding<SettingsPage> {
        Binding(
            get: { visiblePage(in: pages) ?? SettingsPage(section: navigation.settingsSection) },
            // Panes swap at once, as in System Settings: a sidebar is
            // clicked too often for a crossfade to be anything but a wait.
            set: { page in navigation.settingsSection = page.sections[0] })
    }
}
