import SwiftUI

/// Top bar, floating sidebar container, rounded detail canvas, hero header,
/// and Tessera-style Restore Defaults footer for `SettingsView`.
extension SettingsView {
    static func sidebarToggleHelp(collapsed: Bool) -> String {
        collapsed ? "Expand Sidebar" : "Collapse Sidebar"
    }

    static func sidebarToggleAccessibilityLabel(collapsed: Bool) -> String {
        collapsed ? "Expand sidebar" : "Collapse sidebar"
    }

    func topChromeBar(hits: [SettingsSearchHit]) -> some View {
        ZStack {
            HStack(spacing: Tokens.Space.xs) {
                TrafficLightGap()
                Button {
                    let motion = sidebarCollapsed ? Tokens.Motion.swap : Tokens.Motion.dismiss
                    withAnimation(Tokens.Motion.animation(motion, reduceMotion: reduceMotion)) {
                        sidebarCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(Tokens.Typography.control)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: 28.zoomed, height: 24.zoomed)
                        .background(
                            RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                                .fill(StoryStyle.well.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                                .strokeBorder(Tokens.Colour.line, lineWidth: 1)
                        )
                        .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
                               minHeight: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
                .help(Self.sidebarToggleHelp(collapsed: sidebarCollapsed))
                .accessibilityLabel(Self.sidebarToggleAccessibilityLabel(collapsed: sidebarCollapsed))
                Spacer(minLength: 0)
            }

            searchPill(hits: hits)
                .frame(maxWidth: 320.zoomed)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 42.zoomed)
        .background(StoryStyle.canvas)
        .background(GeometryReader { TrafficLightCentre(height: $0.size.height) })
    }

    func searchPill(hits: [SettingsSearchHit]) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            TextField("Search Daybook", text: $navigation.settingsQuery)
                .textFieldStyle(.plain)
                .font(Tokens.Typography.control)
                .focused($searchFocused)
                .onSubmit {
                    guard !hits.isEmpty else { return }
                    let visibleCount = showAllSearchHits ? hits.count : min(hits.count, SettingsSearchResultsView.initialHitLimit)
                    let idx = min(selectedHitIndex, max(0, visibleCount - 1))
                    jump(to: hits[idx])
                }
                .onMoveCommand { direction in
                    let maxCount = showAllSearchHits ? hits.count : min(hits.count, SettingsSearchResultsView.initialHitLimit)
                    guard maxCount > 0 else { return }
                    if direction == .down {
                        selectedHitIndex = min(maxCount - 1, selectedHitIndex + 1)
                    } else if direction == .up {
                        selectedHitIndex = max(0, selectedHitIndex - 1)
                    } else {
                        return
                    }
                    let index = min(selectedHitIndex, maxCount - 1)
                    Announcement.post(SettingsSearchResultsView.spokenHighlight(hits[index],
                                                                                position: index + 1,
                                                                                count: maxCount))
                }
                .onExitCommand {
                    if !navigation.settingsQuery.isEmpty {
                        navigation.settingsQuery = ""
                    } else {
                        searchFocused = false
                    }
                }
            if navigation.settingsQuery.isEmpty {
                Text("⌘F")
                    .font(Tokens.Typography.micro)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.horizontal, 5.zoomed)
                    .padding(.vertical, 2.zoomed)
                    .background(StoryStyle.well,
                                in: RoundedRectangle(cornerRadius: 4.zoomed, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Button { navigation.settingsQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true,
                                             cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                .help("Clear Search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, Tokens.Space.s)
        .padding(.trailing, navigation.settingsQuery.isEmpty ? Tokens.Space.s : 0)
        .frame(height: 28.zoomed)
        .fieldFocusChrome(searchFocused, cornerRadius: Tokens.Radius.well, fill: StoryStyle.card)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search settings")
        .accessibilitySortPriority(2)
    }

    func floatingSidebar(pages: [SettingsPage], matchCounts: [SettingsPage: Int]) -> some View {
        let displayPages = pages.isEmpty ? SettingsPage.allCases : pages
        let shape = RoundedRectangle(cornerRadius: 12.zoomed, style: .continuous)
        return SettingsSidebarList(
            pages: displayPages,
            matchCounts: trimmedQuery.isEmpty ? [:] : matchCounts,
            appVersion: model.diagnostics.version,
            collapsed: sidebarCollapsed,
            selected: pageBinding(in: displayPages))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(StoryStyle.rail, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Tokens.Colour.line, lineWidth: 1))
    }

    @ViewBuilder func detailCanvas(page: SettingsPage, hits: [SettingsSearchHit]) -> some View {
        Group {
            if !trimmedQuery.isEmpty {
                if hits.isEmpty {
                    #if MAS_BUILD
                    let emptyHint = "Try a term such as dark mode, haptics, backup or pomodoro."
                    #else
                    let emptyHint = "Try a term such as dark mode, haptics, claude, backup or pomodoro."
                    #endif
                    VStack(spacing: Tokens.Space.m) {
                        EmptyState("No matching settings",
                                   detail: emptyHint,
                                   icon: "magnifyingglass")
                        Button("Clear Search") { navigation.settingsQuery = "" }
                            .buttonStyle(.zoomedBordered)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    scrollableContainer(id: "search:\(trimmedQuery)", tracksHighlight: false) {
                        SettingsSearchResultsView(
                            model: model,
                            sessionStore: navigation.store,
                            query: trimmedQuery,
                            hits: hits,
                            selectedHitIndex: selectedHitIndex,
                            showAllHits: $showAllSearchHits,
                            onJump: jump(to:),
                            onClear: { navigation.settingsQuery = "" })
                    }
                }
            } else {
                scrollableContainer(id: "page:\(page.rawValue)", tracksHighlight: true) {
                    pageContent(for: page)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tokens.Colour.surface,
                    in: RoundedRectangle(cornerRadius: 12.zoomed, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12.zoomed, style: .continuous)
                .strokeBorder(Tokens.Colour.line, lineWidth: 1)
        )
        .accessibilitySortPriority(1)
    }

    @ViewBuilder
    func scrollableContainer<Content: View>(
        id: String,
        tracksHighlight: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let body = content()
            .padding(Tokens.Space.xl)
            .frame(maxWidth: SettingsLayout.detailMeasure + Tokens.Space.xl * 2, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)

        if scrolls {
            ScrollViewReader { proxy in
                ScrollView {
                    body
                        .environment(\.scrollSettingsToID) { target in
                            DispatchQueue.main.async {
                                withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                                    proxy.scrollTo(target, anchor: .top)
                                }
                            }
                        }
                }
                .id(id)
                .onChange(of: navigation.settingsHighlightToken, initial: true) { _, token in
                    guard tracksHighlight,
                          let target = navigation.highlightedSettingsPanel else { return }
                    // Wait one run-loop turn so freshly mounted pages and
                    // auto-expanded disclosure panels lay out before scrolling.
                    // Unanimated so macOS SwiftUI never drops a scroll on a
                    // newly mounted ScrollView (matching HistoryTreeColumn).
                    DispatchQueue.main.async {
                        guard navigation.settingsHighlightToken == token,
                              navigation.highlightedSettingsPanel == target else { return }
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        } else {
            body.frame(maxHeight: .infinity, alignment: .top)
        }
    }

    func pageContent(for page: SettingsPage) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            HStack(alignment: .center, spacing: Tokens.Space.m) {
                SettingsPageIconTile(page: page, size: .hero, isActive: true)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(page.title)
                        .font(Tokens.Typography.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(page.subtitle)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: 0)
            }

            if OLEDAppearanceModel.shared.isOLED {
                Rectangle()
                    .fill(StoryStyle.line)
                    .frame(height: 1)
            } else {
                Divider()
            }

            ForEach(page.sections) { section in
                // Wrap in a VStack so ForEach's implicit `.id(section.id)` never
                // shadows a single-panel section's `SurfacePanel.id(title)` in
                // `ScrollViewReader` (e.g. Diagnostics, Hand off to agent).
                VStack(alignment: .leading, spacing: 0) {
                    SettingsGroups(model: model, section: section, sessionStore: navigation.store)
                }
            }

            if page.supportsRestoreDefaults {
                restoreDefaultsFooter(for: page)
            }
        }
    }

    func restoreDefaultsFooter(for page: SettingsPage) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button("Restore Defaults…") {
                confirmingRestore = true
            }
            .buttonStyle(.zoomedBordered)
            .accessibilityHint("Resets settings on \(page.title) back to Daybook's defaults")
        }
        .padding(.top, Tokens.Space.xs)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .confirmationDialog("Restore \(page.title) defaults?",
                            isPresented: $confirmingRestore,
                            titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) {
                model.restoreDefaults(for: page.sections)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(page.restoreDefaultsMessage)
        }
    }
}
