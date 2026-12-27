import SwiftUI

/// The app filter's choices, laid out as a grid rather than a menu's single
/// column: a native menu cannot have columns, and a long history holds
/// scores of apps. Presented by `FilterChip` in a popover; "All Apps" sits
/// above a grid that scrolls once it outgrows `maxGridHeight`.
///
/// Built from plain values so it never observes the store: the chip around it
/// is redrawn only when the list changes, not on each second the store
/// publishes.
struct HistoryAppPicker: View {
    struct Entry: Identifiable, Equatable {
        let id: String
        let name: String
    }

    let apps: [Entry]
    let picked: String?
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rendersStill) private var rendersStill
    @State private var filterText = ""
    @FocusState private var filterFocused: Bool

    private static let columnCount = 3
    private static var cellHeight: CGFloat { 36.zoomed }
    private static var maxGridHeight: CGFloat { 288.zoomed }
    private static var width: CGFloat { min(540.zoomed, 640) } // zoom: fixed, cap popover width at high zoom
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous) }

    private var showsFilter: Bool { apps.count > 9 }

    private var filteredApps: [Entry] {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Tokens.Space.xs), count: Self.columnCount)
    }

    /// Exact, so the popover is no taller than its rows until the cap.
    private var gridHeight: CGFloat {
        let count = filteredApps.count
        guard count > 0 else { return 0 }
        let rows = CGFloat((count + Self.columnCount - 1) / Self.columnCount)
        let spacing = Tokens.Space.xs
        return min(Self.maxGridHeight, rows * Self.cellHeight + max(0, rows - 1) * spacing)
    }

    var body: some View {
        let shown = filteredApps
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if showsFilter {
                filterField
            }
            cell(title: "All Apps", isSelected: picked == nil, help: "Show every app") {
                Image(systemName: "macwindow")
                    .frame(width: 20.zoomed, height: 20.zoomed)
                    .foregroundStyle(StoryStyle.supportingInk)
            } action: { choose(nil) }
            Divider()
            if apps.isEmpty {
                Text("No apps recorded yet.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.vertical, Tokens.Space.s)
            } else if shown.isEmpty {
                HStack(spacing: Tokens.Space.s) {
                    Text("No apps match “\(filterText)”.")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Spacer(minLength: Tokens.Space.xs)
                    Button("Clear filter") { filterText = "" }
                        .buttonStyle(StoryLinkStyle())
                }
                .padding(.vertical, Tokens.Space.xs)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: Tokens.Space.xs) {
                        ForEach(shown) { app in
                            cell(title: app.name, isSelected: picked == app.id, help: app.name) {
                                AppIcon(bundleID: app.id, size: 20.zoomed, appName: app.name)
                            } action: { choose(app.id) }
                        }
                    }
                }
                .frame(height: gridHeight)
            }
        }
        .padding(Tokens.Space.m)
        .frame(width: Self.width)
        .onAppear {
            if showsFilter, !rendersStill {
                DispatchQueue.main.async { filterFocused = true }
            }
        }
    }

    private var filterField: some View {
        HStack(spacing: Tokens.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(filterFocused ? AnyShapeStyle(StoryStyle.focus) : AnyShapeStyle(StoryStyle.supportingInk))
                .accessibilityHidden(true)
            TextField("Filter apps…", text: $filterText)
                .textFieldStyle(.plain)
                .font(Tokens.Typography.control)
                .focused($filterFocused)
                .onExitCommand {
                    if !filterText.isEmpty {
                        filterText = ""
                    } else {
                        dismiss()
                    }
                }
                .accessibilityLabel("Filter apps")
            if !filterText.isEmpty {
                Button { filterText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear app filter")
                .accessibilityLabel("Clear app filter")
            }
        }
        .padding(.horizontal, Tokens.Space.s)
        .frame(height: AccessibilityMetrics.minimumTargetSize + Tokens.Space.xs)
        .fieldFocusChrome(filterFocused, cornerRadius: Tokens.Radius.well)
        .contentShape(shape)
        .onTapGesture { filterFocused = true }
    }

    private func choose(_ bundleID: String?) {
        onPick(bundleID)
        dismiss()
    }

    private func cell<Icon: View>(title: String, isSelected: Bool, help: String,
                                  @ViewBuilder icon: () -> Icon,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s) {
                icon()
                Text(title)
                    .font(Tokens.Typography.control)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected ? AnyShapeStyle(StoryStyle.action) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.action)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Tokens.Space.s)
            .frame(maxWidth: .infinity, minHeight: Self.cellHeight, maxHeight: Self.cellHeight, alignment: .leading)
            .background(isSelected ? AnyShapeStyle(StoryStyle.action.opacity(0.12)) : AnyShapeStyle(.clear), in: shape)
            .overlay(shape.strokeBorder(isSelected ? StoryStyle.action.opacity(0.35) : .clear))
            .contentShape(shape)
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
