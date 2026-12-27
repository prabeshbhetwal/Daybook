import SwiftUI

extension SettingsGroups {
    var appCategoriesPanel: some View {
        SurfacePanel(title: "App categories", layout: layout) {
            AppCategoriesView(model: model)
        }
    }
}

/// Every app Daybook knows — installed, observed on this Mac, or previously
/// overridden — grouped by the kind of work it is. This is the single home
/// for assigning app categories; timeline rows and session reports link here
/// instead of scattering inline dropdowns across every row.
struct AppCategoriesView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case recentlyUsed
        case changedByYou
        case allApps

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recentlyUsed: return "Recently used"
            case .changedByYou: return "Changed by you"
            case .allApps: return "All apps"
            }
        }
    }

    @ObservedObject var model: SettingsModel
    @ObservedObject private var catalog = AppPurposeCatalog.shared
    @ObservedObject private var editor: AppCategoryEditorState
    @Environment(\.appCategorySearchRequest) private var searchRequest
    @Environment(\.syncAppCategorySearch) private var syncSearch
    @Environment(\.recentAppCategoryApps) private var recentApps
    @Environment(\.scrollSettingsToID) private var scrollSettingsToID
    @State private var query = ""
    @State private var filter: Filter = .recentlyUsed
    @State private var showsEverythingElse = false
    @State private var showsAllSuggestions = false
    @State private var consumedSearchID: UInt64 = 0
    @State private var initializedFilter = false

    private static let editorID = "app-category-editor"
    private static let initialSuggestionLimit = 3

    init(model: SettingsModel) {
        self.model = model
        _editor = ObservedObject(wrappedValue: SettingsDrafts.of(model).appCategory)
    }

    private var overrides: [String: String] { model.purposeOverrides }

    private var recentBundleIDs: Set<String> {
        Set(recentApps.map { Self.normalisedID($0.bundleID) })
    }

    private var mergedApps: [InstalledApplication] {
        Self.mergedApplications(catalog: model.installedAppCatalog.applications,
                                recent: recentApps,
                                overrides: overrides)
    }

    private var filteredApps: [InstalledApplication] {
        Self.filteredApplications(merged: mergedApps,
                                  recentApps: recentApps,
                                  overrides: overrides,
                                  filter: filter,
                                  query: query)
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shown = filteredApps
        let suggestions = isSearching
            ? []
            : Self.visibleSuggestions(model.appCategorySuggestions,
                                      overrides: overrides,
                                      dismissed: model.dismissedAppCategorySuggestions)
        let byPurpose = Dictionary(grouping: shown) {
            PurposeMap.shownPurpose(for: $0.bundleID, overrides: overrides)
        }
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                Text("Daybook sorts every Mac app by the kind of work it is. Create your own app categories or move any app here; sessions and past days follow.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.s)
                Button("New App Category") {
                    editor.beginNew()
                    editor.requestFocus()
                }
                .buttonStyle(.zoomedBordered)
            }

            categoryPaletteRow

            if editor.selectedID != nil {
                AppCategoryEditorForm(model: model,
                                      editor: editor,
                                      availableApps: mergedApps,
                                      onFinished: { editor.close() })
                    .padding(Tokens.Space.m)
                    .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
                    .id(Self.editorID)
            }

            if !suggestions.isEmpty {
                suggestionsBlock(suggestions)
            }
            HStack(spacing: Tokens.Space.s) {
                Picker("Filter apps", selection: Binding(
                    get: { filter },
                    set: { next in
                        filter = next
                        if !query.isEmpty { query = "" }
                    }
                )) {
                    ForEach(Filter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Filter apps")
                if isSearching {
                    Text("Searching all apps")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: 0)
            }
            searchField
            if shown.isEmpty {
                emptyState
            }
            ForEach(catalog.allDefinitions) { definition in
                let purpose = definition.appPurpose
                let apps = byPurpose[purpose] ?? []
                let showEmptyCustom = !shown.isEmpty && !purpose.isBuiltIn && !isSearching && filter != .changedByYou
                if !apps.isEmpty || showEmptyCustom {
                    section(purpose, apps)
                }
            }
        }
        .onChange(of: editor.focusRequest) {
            scrollSettingsToID?(Self.editorID)
        }
        .onAppear {
            model.installedAppCatalog.refresh()
            applyInitialState()
        }
        .onChange(of: searchRequest) { _, next in
            applySearchRequest(next)
        }
        .onChange(of: query) { _, next in
            syncSearch?(next)
        }
    }

    /// Clickable catalogue chips for every built-in and custom app category so
    /// any category can be renamed, re-coloured, or populated with apps in one click.
    private var categoryPaletteRow: some View {
        ChipFlow(spacing: Tokens.Space.xs) {
            ForEach(catalog.allDefinitions) { definition in
                let purpose = definition.appPurpose
                let isSelected = editor.selectedID == definition.id
                Button {
                    if isSelected {
                        editor.close()
                    } else {
                        editor.edit(definition, assigned: model.assignedBundleIDs(for: purpose))
                        editor.requestFocus()
                    }
                } label: {
                    HStack(spacing: 5.zoomed) {
                        Image(systemName: definition.symbolName)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.ink(definition.hue))
                            .accessibilityHidden(true)
                        Text(definition.name)
                            .font(Tokens.Typography.pill.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !purpose.isBuiltIn {
                            Text("Yours")
                                .font(Tokens.Typography.meta)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                    .padding(.horizontal, Tokens.Space.s)
                    .padding(.vertical, 5.zoomed)
                    .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                    .background(isSelected ? Tokens.Colour.focus.opacity(0.14) : Tokens.Colour.surface,
                                in: Capsule())
                    .overlay(Capsule()
                        .strokeBorder(isSelected ? Tokens.Colour.focus : Tokens.Colour.line, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(StoryPressStyle(hovers: true,
                                             cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                .help("Edit \(definition.name)")
                .accessibilityLabel("\(definition.name)\(purpose.isBuiltIn ? "" : ", your app category")")
                .accessibilityHint("Edit this app category")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: Tokens.Space.xs) {
            TextField("Search apps", text: $query)
                .textFieldStyle(.roundedBorder)
                .onExitCommand {
                    if !query.isEmpty { query = "" }
                }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true,
                                             cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                .help("Clear app search")
                .accessibilityLabel("Clear app search")
            }
        }
    }

    private func suggestionsBlock(_ suggestions: [AppCategorySuggestion]) -> some View {
        let displayed = showsAllSuggestions
            ? suggestions
            : Array(suggestions.prefix(Self.initialSuggestionLimit))
        let hiddenCount = max(0, suggestions.count - displayed.count)

        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text("Suggested from your usage")
                    .font(Tokens.Typography.groupLabel)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if suggestions.count > 1 {
                    Button("Dismiss All") {
                        model.dismissAppCategorySuggestions(suggestions.map(\.bundleID))
                    }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .accessibilityLabel("Dismiss all app category suggestions")
                }
            }
            ForEach(Array(displayed.enumerated()), id: \.element.id) { index, suggestion in
                if index > 0 { Divider().opacity(0.6) }
                suggestionRow(suggestion)
            }
            if hiddenCount > 0 {
                Button("Show \(hiddenCount) more") { showsAllSuggestions = true }
                    .buttonStyle(StoryLinkStyle())
            } else if showsAllSuggestions && suggestions.count > Self.initialSuggestionLimit {
                Button("Show fewer") { showsAllSuggestions = false }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
            }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
            .strokeBorder(Tokens.Colour.line, lineWidth: 1))
    }

    private func suggestionRow(_ suggestion: AppCategorySuggestion) -> some View {
        HStack(alignment: .center, spacing: Tokens.Space.s) {
            AppIcon(bundleID: suggestion.bundleID, size: 22.zoomed, appName: suggestion.appName)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                HStack(spacing: Tokens.Space.xs) {
                    Text(suggestion.appName)
                        .font(Tokens.Typography.settingsRow)
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(Tokens.Typography.micro)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    AppPurposeLabel(purpose: suggestion.suggestedPurpose)
                        .font(Tokens.Typography.pill)
                        .foregroundStyle(StoryStyle.ink(suggestion.suggestedPurpose.hue))
                }
                Text(suggestion.reason)
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Tokens.Space.s)
            HStack(spacing: Tokens.Space.m) {
                Button("Apply") {
                    model.purposeOverrides = PurposeMap.settingOverride(
                        suggestion.suggestedPurpose, for: suggestion.bundleID, in: overrides)
                }
                .buttonStyle(StoryLinkStyle())
                .accessibilityLabel("Set \(suggestion.appName) to \(suggestion.suggestedPurpose.displayName)")
                Button("Dismiss") {
                    model.dismissAppCategorySuggestion(bundleID: suggestion.bundleID)
                }
                .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                .accessibilityLabel("Dismiss suggestion for \(suggestion.appName)")
            }
        }
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
    }

    @ViewBuilder private var emptyState: some View {
        if isSearching {
            VStack(spacing: Tokens.Space.s) {
                EmptyState("No matching apps",
                           detail: "Try part of the app's name.",
                           icon: "magnifyingglass")
                Button("Clear Search") { query = "" }
                    .buttonStyle(.zoomedBordered)
            }
            .frame(maxWidth: .infinity)
        } else {
            switch filter {
            case .recentlyUsed:
                EmptyState("No recently used apps",
                           detail: "Apps you use in Daybook appear here. Switch to All apps to see every app on this Mac.",
                           icon: "clock")
            case .changedByYou:
                EmptyState("No app categories changed yet",
                           detail: "Change any app's category and it will appear here so you can review or reset your choices.",
                           icon: "slider.horizontal.3")
            case .allApps:
                EmptyState("Looking for apps",
                           detail: nil,
                           icon: "magnifyingglass")
            }
        }
    }

    private func section(_ purpose: AppPurpose, _ apps: [InstalledApplication]) -> some View {
        // In All apps with no search, fold the Everything else long tail behind a button.
        let folded = purpose == .utility && filter == .allApps && !isSearching && !showsEverythingElse
        return VStack(alignment: .leading, spacing: 2.zoomed) {
            HStack(spacing: Tokens.Space.s) {
                AppPurposeLabel(purpose: purpose).font(Tokens.Typography.settingsHeading)
                    .accessibilityAddTraits(.isHeader)
                Text("\(apps.count)").monospacedDigit()
                    .font(Tokens.Typography.body).foregroundStyle(StoryStyle.supportingInk)
                Spacer(minLength: 0)
                if purpose == .utility && filter == .allApps && !isSearching {
                    Button(showsEverythingElse ? "Hide" : "Show") { showsEverythingElse.toggle() }
                        .buttonStyle(StoryLinkStyle())
                        .accessibilityLabel(showsEverythingElse ? "Hide everything else" : "Show everything else")
                }
                Button("Edit") {
                    editor.edit(catalog.definition(for: purpose),
                                assigned: model.assignedBundleIDs(for: purpose))
                    editor.requestFocus()
                }
                .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                .accessibilityLabel("Edit \(purpose.displayName)")
            }
            .padding(.top, Tokens.Space.s)
            .accessibilityElement(children: .contain)
            if !folded {
                if apps.isEmpty {
                    Text("No apps assigned yet. Choose Edit to assign apps.")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .padding(.vertical, Tokens.Space.xs)
                } else {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { Divider().opacity(0.45) }
                        row(app, purpose)
                    }
                }
            }
        }
    }

    private func row(_ app: InstalledApplication, _ purpose: AppPurpose) -> some View {
        let source = PurposeMap.source(for: app.bundleID, overrides: overrides)
        return HStack(spacing: Tokens.Space.s) {
            AppIcon(bundleID: app.bundleID, size: 24.zoomed, appName: app.name)
            VStack(alignment: .leading, spacing: 2.zoomed) {
                Text(app.name).font(Tokens.Typography.settingsRow).lineLimit(1)
                Text(source.label).font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            Spacer(minLength: Tokens.Space.s)
            AppPurposePill(bundleID: app.bundleID, appName: app.name, purpose: purpose, source: source) { choice in
                model.purposeOverrides = PurposeMap.settingOverride(choice, for: app.bundleID, in: overrides)
            }
        }
        .padding(.vertical, 4.zoomed)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
    }

    // MARK: - Deep-link search & default filter

    private func applyInitialState() {
        if let request = searchRequest {
            if request.id != consumedSearchID {
                consumedSearchID = request.id
                query = request.query
                if !request.query.isEmpty {
                    filter = .allApps
                    initializedFilter = true
                    return
                }
            } else if !initializedFilter, !request.query.isEmpty {
                query = request.query
                filter = .allApps
                initializedFilter = true
                return
            }
        }
        guard !initializedFilter else { return }
        initializedFilter = true
        filter = recentBundleIDs.isEmpty ? .allApps : .recentlyUsed
    }

    private func applySearchRequest(_ request: AppCategorySearchRequest?) {
        guard let request, request.id != consumedSearchID else { return }
        consumedSearchID = request.id
        query = request.query
        if !request.query.isEmpty {
            filter = .allApps
        } else {
            filter = recentBundleIDs.isEmpty ? .allApps : .recentlyUsed
        }
        initializedFilter = true
    }

    // MARK: - Pure merge & filtering

    /// Combines installed apps, observed usage apps (including non-/Applications
    /// dev builds and helpers where `isInstalled == false`), recently used apps,
    /// and any bundle identifiers with active user overrides so no app seen on
    /// the timeline is ever unreachable in Settings.
    static func mergedApplications(catalog: [InstalledApplication],
                                   recent: [InstalledApplication],
                                   overrides: [String: String]) -> [InstalledApplication] {
        var combined = InstalledAppCatalog.deduplicated(catalog + recent)
        var seen = Set(combined.map { normalisedID($0.bundleID) })
        for (rawKey, rawValue) in overrides {
            guard AppPurpose(rawValue: rawValue) != nil else { continue }
            let key = normalisedID(rawKey)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            combined.append(InstalledApplication(bundleID: key,
                                                 name: fallbackAppName(for: key),
                                                 url: nil,
                                                 isInstalled: false))
        }
        return combined.sorted {
            let names = $0.name.localizedCaseInsensitiveCompare($1.name)
            return names == .orderedSame ? $0.bundleID < $1.bundleID : names == .orderedAscending
        }
    }

    /// Applies search (across all merged apps by name or bundle ID) or the
    /// active filter tab (`Recently used`, `Changed by you`, `All apps`).
    static func filteredApplications(merged: [InstalledApplication],
                                     recentApps: [InstalledApplication],
                                     overrides: [String: String],
                                     filter: Filter,
                                     query: String) -> [InstalledApplication] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            return merged.filter {
                $0.name.localizedCaseInsensitiveContains(needle)
                    || $0.bundleID.localizedCaseInsensitiveContains(needle)
            }
        }
        switch filter {
        case .recentlyUsed:
            var rankByID: [String: Int] = [:]
            for (index, app) in recentApps.enumerated() {
                let key = normalisedID(app.bundleID)
                if rankByID[key] == nil { rankByID[key] = index }
            }
            return merged
                .filter { rankByID[normalisedID($0.bundleID)] != nil }
                .sorted { lhs, rhs in
                    let leftRank = rankByID[normalisedID(lhs.bundleID)] ?? Int.max
                    let rightRank = rankByID[normalisedID(rhs.bundleID)] ?? Int.max
                    if leftRank != rightRank { return leftRank < rightRank }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
        case .changedByYou:
            return merged.filter { PurposeMap.override(for: $0.bundleID, in: overrides) != nil }
        case .allApps:
            return merged
        }
    }

    /// Filters learned suggestions to those neither dismissed in this session
    /// nor already overridden explicitly by the user.
    static func visibleSuggestions(_ suggestions: [AppCategorySuggestion],
                                   overrides: [String: String],
                                   dismissed: Set<String>) -> [AppCategorySuggestion] {
        suggestions.filter { suggestion in
            !dismissed.contains(suggestion.id)
                && PurposeMap.override(for: suggestion.bundleID, in: overrides) == nil
        }
    }

    private static func normalisedID(_ bundleID: String) -> String {
        ActivityRule.normalisedBundleID(bundleID) ?? bundleID.lowercased()
    }

    private static func fallbackAppName(for bundleID: String) -> String {
        let tail = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return tail.isEmpty ? bundleID : tail
    }
}
