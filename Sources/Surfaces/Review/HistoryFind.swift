import SwiftUI

/// The search that reaches the whole archive: a field whose words can be
/// anything a session or break is known by (see `historySearchHits`), the
/// two filters that narrow it, and a way to clear them. It heads History, so
/// it is always there to type into.
struct HistoryFindBar: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    /// Bumped by ⌘F; each bump puts the cursor in the field.
    let focusRequest: Int
    /// True when `focusRequest` arrived before this bar mounted (e.g. ⌘F from
    /// Story), so it claims focus once without stealing focus on later visits.
    var hasPendingFocus: Bool = false
    var onConsumeFocusRequest: (() -> Void)? = nil
    /// "12 sessions", shown in the field while a search runs.
    var matchCount: String?
    /// Reads the unread words on Return; nil where there is no store to read.
    var rescue: SearchRescue?
    @FocusState private var fieldFocused: Bool
    @State private var handledFocusRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    @Environment(\.rendersStill) private var rendersStill

    static var searchableHint: String {
        searchableHint(for: AppShortcutCatalog.shared.shortcut(for: .findInHistory))
    }

    static func searchableHint(for shortcut: AppShortcut?) -> String {
        let base = "Searches session names, old names, notes, named breaks, apps, "
            + "categories, dates and times of day."
        guard let spoken = shortcut?.spoken, !spoken.isEmpty else { return base }
        return "\(base) \(spoken) puts the cursor here."
    }
    private static let generalPrompt = "Search names, notes, apps, dates"
    static let exampleSeconds: TimeInterval = 3.5
    /// When the field first waited; the examples run once from here.
    @State private var promptStart = Date()

    /// Which prompt to show: the general one, each example once, then the
    /// general one for good. The hundredth keeps a step's own time in its step.
    static func promptIndex(after elapsed: TimeInterval, of count: Int) -> Int {
        let index = Int((max(0, elapsed) + 0.01) / exampleSeconds)
        return index < count ? index : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            controls
            HistorySearchChipRow(store: store, rescue: rescue)
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Tokens.Space.s) {
                field
                appFilter
                workTypeFilter
                clearButton
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                field
                HStack(spacing: Tokens.Space.s) {
                    appFilter
                    workTypeFilter
                    clearButton
                }
            }
        }
        .onChange(of: focusRequest, initial: true) { oldValue, newValue in
            let isInitial = oldValue == newValue
            let shouldFocus = isInitial
                ? (hasPendingFocus || (onConsumeFocusRequest == nil && newValue > handledFocusRequest))
                : (newValue != handledFocusRequest)
            guard shouldFocus else { return }
            handledFocusRequest = newValue
            onConsumeFocusRequest?()
            // Wait one run-loop turn when History mounts after a workspace swap
            // so the text field exists in the window before claiming focus.
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    // MARK: Field

    private var query: String { store.historySearchText }

    private var field: some View {
        HStack(spacing: Tokens.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(fieldFocused ? AnyShapeStyle(StoryStyle.focus) : AnyShapeStyle(StoryStyle.supportingInk))
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if query.isEmpty { placeholder.accessibilityHidden(true) }
                TextField("", text: queryBinding)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onExitCommand {
                        if !query.isEmpty {
                            store.setHistoryQuery("")
                        } else if store.historyFilter.isActive {
                            store.clearHistoryFilters()
                        } else {
                            fieldFocused = false
                        }
                    }
                    .onSubmit { rescue?.rescue(undoManager: undoManager) }
                    .accessibilityLabel("Find a session")
                    .accessibilityHint(Self.searchableHint(for: shortcuts.shortcut(for: .findInHistory)))
            }
            if let rescue { HistoryRescueSpinner(rescue: rescue) }
            if let matchCount {
                Text(matchCount)
                    .font(Tokens.Typography.body.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.opacity)
            }
            if !query.isEmpty {
                Button { store.setHistoryQuery("") } label: {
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
                .transition(.opacity)
            } else if !fieldFocused, matchCount == nil, !store.historyFilter.isActive,
                      let glyphs = shortcuts.glyphs(for: .findInHistory) {
                keycap(glyphs).transition(.opacity)
            }
        }
        .padding(.horizontal, Tokens.Space.m)
        .frame(height: FilterChip<EmptyView, EmptyView>.height)
        .fieldFocusChrome(fieldFocused)
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .onTapGesture { fieldFocused = true }
        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                   value: query.isEmpty)
        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                   value: matchCount == nil)
    }

    /// While the field waits, it offers things worth typing, taken from the
    /// reader's own record, each once. Typing, it says the general rule; with Reduce
    /// Motion, or in a still image, it says only that.
    @ViewBuilder private var placeholder: some View {
        let lines = [Self.generalPrompt] + examples.map { "Try “\($0)”" }
        if fieldFocused || reduceMotion || rendersStill || lines.count == 1 {
            promptText(Self.generalPrompt)
        } else {
            let steps = (0...lines.count).map { promptStart.addingTimeInterval(Double($0) * Self.exampleSeconds) }
            TimelineView(.explicit(steps)) { context in
                let index = Self.promptIndex(after: context.date.timeIntervalSince(promptStart), of: lines.count)
                promptText(lines[index])
                    .id(index)
                    .transition(.opacity)
                    .animation(Tokens.Motion.swap, value: index)
            }
        }
    }

    private func promptText(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
    }

    /// Two recent names, two apps, a day and a time of day: one of each kind
    /// the search understands, and none that cannot match. "Yesterday" is
    /// offered only when yesterday holds a session: offered unconditionally,
    /// it sent the reader to an empty result after a day off.
    private var examples: [String] {
        var seen = Set<String>()
        let names = store.quickStarts.prefix(2).map(\.name)
        let apps = store.historyAppBundleIDs.prefix(2).map(store.historyAppName(for:))
        let calendar = SessionStore.historyCalendar
        let workedYesterday = store.historyDays.contains {
            $0.sessions > 0 && calendar.isDateInYesterday($0.date)
        }
        return (names + apps + (workedYesterday ? ["yesterday"] : []) + ["afternoon"])
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private func keycap(_ glyphs: String) -> some View {
        Text(glyphs)
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .padding(.horizontal, 6.zoomed)
            .padding(.vertical, 2.zoomed)
            .overlay(RoundedRectangle(cornerRadius: 5.zoomed, style: .continuous).strokeBorder(Tokens.Colour.line))
            .accessibilityHidden(true)
    }

    // MARK: Filters

    /// Shown while an app/category filter or multiple search criteria are active:
    /// a single typed phrase clears with the field's own × button.
    @ViewBuilder private var clearButton: some View {
        let filter = store.historyFilter
        let parsed = store.historyParsedSearch
        let multipleCriteria = parsed.phrases.count > 1
            || (!parsed.phrases.isEmpty && !parsed.leftover.isEmpty)
        if filter.appBundleID != nil || filter.workType != nil || multipleCriteria {
            Button("Clear") {
                store.clearHistoryFilters()
                fieldFocused = false
            }
            .buttonStyle(StoryLinkStyle())
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .help("Clear search and all filters")
            .accessibilityLabel("Clear search and filters")
        }
    }

    private var appFilter: some View {
        let picked = store.historyFilter.appBundleID
        return FilterChip(title: picked.map(store.historyAppName(for:)) ?? "All Apps",
                          isActive: picked != nil,
                          filterName: "App filter",
                          clearLabel: "Show all apps",
                          onClear: { store.setHistoryApp(nil) },
                          inPopover: true) {
            if let picked {
                AppIcon(bundleID: picked, size: 16.zoomed, appName: store.historyAppName(for: picked))
            } else {
                Image(systemName: "macwindow")
            }
        } items: {
            HistoryAppPicker(apps: store.historyAppBundleIDs.map {
                                 .init(id: $0, name: store.historyAppName(for: $0))
                             },
                             picked: picked,
                             onPick: store.setHistoryApp)
        }
        .redrawn(on: [picked ?? ""] + store.historyAppBundleIDs)
    }

    private var workTypeFilter: some View {
        let picked = store.historyFilter.workType
        return FilterChip(title: picked?.displayName ?? "All Categories",
                          isActive: picked != nil,
                          tint: picked.map(Tokens.Palette.workType) ?? StoryStyle.action,
                          ink: picked.map(StoryStyle.workTypeInk) ?? StoryStyle.action,
                          filterName: "Category filter",
                          clearLabel: "Show all categories",
                          onClear: { store.setHistoryWorkType(nil) }) {
            Image(systemName: picked?.symbolName ?? "square.grid.2x2")
                .symbolRenderingMode(.hierarchical)
        } items: {
            Picker("Category", selection: Binding(get: { store.historyFilter.workType },
                                                  set: store.setHistoryWorkType)) {
                Label("All Categories", systemImage: "square.grid.2x2").tag(WorkType?.none)
                Divider()
                ForEach(WorkType.allCases) { type in
                    Label(type.displayName, systemImage: type.symbolName).tag(WorkType?.some(type))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .redrawn(on: [picked?.rawValue ?? ""]
                    + WorkType.allCases.map { "\($0.rawValue)|\($0.displayName)|\($0.symbolName)" })
    }

    private var queryBinding: Binding<String> {
        Binding(get: { store.historySearchText }, set: store.setHistoryQuery)
    }
}
