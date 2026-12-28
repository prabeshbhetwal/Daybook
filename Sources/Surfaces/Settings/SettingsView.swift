import SwiftUI

private struct ScrollSettingsToIDKey: EnvironmentKey {
    static let defaultValue: ((AnyHashable) -> Void)? = nil
}

private struct OpenSettingsSectionKey: EnvironmentKey {
    static let defaultValue: ((SettingsSection) -> Void)? = nil
}

extension EnvironmentValues {
    /// Scrolls the enclosing Settings detail `ScrollView` to a child anchor ID.
    var scrollSettingsToID: ((AnyHashable) -> Void)? {
        get { self[ScrollSettingsToIDKey.self] }
        set { self[ScrollSettingsToIDKey.self] = newValue }
    }

    /// Jumps from a cross-page notice directly to another Settings section.
    var openSettingsSection: ((SettingsSection) -> Void)? {
        get { self[OpenSettingsSectionKey.self] }
        set { self[OpenSettingsSectionKey.self] = newValue }
    }
}

/// Bounded dimensions for the Tessera-style Settings window.
enum SettingsLayout {
    static var sheetWidth: CGFloat { 1_020.zoomed }
    static var sidebarWidth: CGFloat { 212.zoomed }
    /// Centre the 22pt icon on the same axis in both sidebar widths.
    static var sidebarRailWidth: CGFloat { 54.zoomed }
    static var detailMeasure: CGFloat { 720.zoomed }
    static var sheetHeight: CGFloat { 720.zoomed }
    static var sheetMaximumHeight: CGFloat { 740.zoomed }
    static var minimumWindowHeight: CGFloat { 460.zoomed }
    static var minimumWindowWidth: CGFloat { 720.zoomed }
    static var maximumWindowWidth: CGFloat {
        sidebarWidth + detailMeasure + Tokens.Space.xl * 3
    }
    static var windowMargin: CGFloat { 40.zoomed }

    static func sheetSize(for kind: StorySheetKind, within window: CGSize?) -> CGSize {
        if StorySheetKind.readingPanels.contains(kind) || kind == .awards {
            let wanted = CGSize(width: 880.zoomed, height: 650.zoomed)
            guard let window else { return wanted }
            return CGSize(width: max(0, min(wanted.width, window.width - windowMargin)),
                          height: max(0, min(wanted.height, window.height - windowMargin)))
        }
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

/// Tessera-inspired Settings canvas: unified top bar with sidebar toggle and
/// centered `Search Daybook  ⌘F`, floating grouped sidebar with app version
/// footer, rounded elevated detail card with hero page header, and Hybrid Smart Search.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var navigation: MainWindowModel
    var scrolls: Bool
    @FocusState var searchFocused: Bool
    @StateObject var openHelp = TipCenter()
    @State var sidebarCollapsed: Bool
    @State var selectedHitIndex = 0
    @State var showAllSearchHits = false
    @State var confirmingRestore = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    init(model: SettingsModel,
         navigation: MainWindowModel,
         scrolls: Bool = true,
         sidebarCollapsed: Bool = false) {
        self.model = model
        self.navigation = navigation
        self.scrolls = scrolls
        _sidebarCollapsed = State(initialValue: sidebarCollapsed)
    }

    var trimmedQuery: String {
        navigation.settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let hits = trimmedQuery.isEmpty ? [] : SettingsSearchEngine.search(trimmedQuery)
        let matchCounts = SettingsSearchEngine.matchCounts(for: hits)
        let pages = trimmedQuery.isEmpty ? SettingsPage.allCases : SettingsSearchEngine.matchingPages(trimmedQuery)
        let activePage = visiblePage(in: pages) ?? SettingsPage(section: navigation.settingsSection)

        VStack(spacing: 0) {
            topChromeBar(hits: hits)
                .fixedSize(horizontal: false, vertical: true)
            if OLEDAppearanceModel.shared.isOLED {
                Rectangle()
                    .fill(StoryStyle.line)
                    .frame(height: 1)
            } else {
                Divider()
            }
            HStack(spacing: Tokens.Space.m) {
                floatingSidebar(pages: pages, matchCounts: matchCounts)
                    .frame(width: sidebarCollapsed ? SettingsLayout.sidebarRailWidth : SettingsLayout.sidebarWidth)
                detailCanvas(page: activePage, hits: hits)
            }
            .padding(Tokens.Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // Sit inside the hidden titlebar band so traffic lights, sidebar toggle
        // and centred search share one unified top bar (matching MainWindowView).
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StoryStyle.canvas)
        .background {
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .labelsHidden()
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onChange(of: navigation.settingsQuery) { _, _ in
            selectedHitIndex = 0
            showAllSearchHits = false
        }
        .announcesChanges(to: trimmedQuery.isEmpty ? nil : SettingsSearchResultsView.spokenCount(hits.count))
        .onChange(of: navigation.settingsSearchFocusRequest) { _, _ in
            searchFocused = true
        }
        .task(id: navigation.settingsHighlightToken) {
            guard navigation.highlightedSettingsPanel != nil else { return }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                navigation.clearHighlightedSettingsPanel()
            }
        }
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
        .environment(\.highlightedSettingsPanel, navigation.highlightedSettingsPanel)
        .environment(\.openSettingsSection) { section in
            navigation.openSettings(section: section)
        }
    }

    func jump(to hit: SettingsSearchHit) {
        navigation.jumpToSettingsPanel(section: hit.entry.section, panelTitle: hit.entry.panelTitle)
    }

    func visiblePage(in pages: [SettingsPage]) -> SettingsPage? {
        guard !pages.isEmpty else { return nil }
        let selected = SettingsPage(section: navigation.settingsSection)
        return pages.contains(selected) ? selected : pages[0]
    }

    func pageBinding(in pages: [SettingsPage]) -> Binding<SettingsPage> {
        Binding(
            get: { visiblePage(in: pages) ?? SettingsPage(section: navigation.settingsSection) },
            set: { page in
                navigation.clearHighlightedSettingsPanel()
                if !navigation.settingsQuery.isEmpty {
                    navigation.settingsQuery = ""
                }
                navigation.settingsSection = page.sections[0]
            })
    }
}
