import SwiftUI

/// Per-session UI state for the Hybrid nested timeline tree. Stored in an
/// `ObservableObject` box (no `@State` in `Today/`) so toggling a filter pill
/// or expanding a branch redraws only this session's row.
final class SessionTreeState: ObservableObject {
    @Published var filter: SessionChronologyTree.Filter = .all
    @Published var expandedBlockIDs: Set<String> = []
    @Published var expandedHopBlockIDs: Set<String> = []
    private var seeded = false

    func seedIfNeeded(tree: SessionChronologyTree) {
        guard !seeded else { return }
        seeded = true
        // Open the first category block automatically so Level-3 timed apps
        // are visible right away without making long sessions tall.
        if let firstBlock = tree.nodes.compactMap({ node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }).first {
            expandedBlockIDs.insert(firstBlock.id)
        }
    }

    func toggleBlock(_ id: String) {
        if !expandedBlockIDs.remove(id).isNil { return }
        expandedBlockIDs.insert(id)
    }

    func toggleHops(_ id: String) {
        if !expandedHopBlockIDs.remove(id).isNil { return }
        expandedHopBlockIDs.insert(id)
    }

    func selectFilter(_ next: SessionChronologyTree.Filter) {
        filter = (filter == next) ? .all : next
    }
}

private extension Optional {
    var isNil: Bool { self == nil }
}

/// Compact Hybrid category summary inside the open session card: proportion bar,
/// clickable filter pills (with totals), and inline Undo notice for app category
/// overrides made inside the nested tree.
struct SessionHybridSummaryBar: View {
    let tree: SessionChronologyTree
    let totalDuration: TimeInterval
    let store: SessionStore
    @ObservedObject var state: SessionTreeState
    @ObservedObject var changes: PurposeChangeBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if tree.categories.count > 1 {
                proportionBar
            }
            if let change = changes.last,
               PurposeMap.override(for: change.bundleID, in: store.purposeOverrides) == change.now {
                PurposeChangeNotice(change: change) {
                    store.setAppPurpose(change.previous, for: change.bundleID)
                    changes.last = nil
                }
            }
            ChipFlow(spacing: Tokens.Space.xs) {
                filterPill(filter: .all, label: "All blocks",
                           seconds: totalDuration, dot: nil)
                ForEach(tree.categories) { cat in
                    filterPill(filter: .purpose(cat.purpose),
                               label: cat.purpose.displayName,
                               seconds: cat.seconds,
                               dot: Tokens.Palette.purpose(cat.purpose))
                }
                if tree.breakCount > 0 {
                    filterPill(filter: .breaks,
                               label: tree.breakCount == 1 ? "Break" : "Breaks",
                               seconds: tree.breakSeconds,
                               dot: Tokens.Palette.workType(.breakTime))
                }
            }
        }
    }

    private var proportionBar: some View {
        let total = max(1, tree.totalActiveSeconds)
        return GeometryReader { geometry in
            let gaps = 2.zoomed * CGFloat(max(0, tree.categories.count - 1))
            HStack(spacing: 2.zoomed) {
                ForEach(tree.categories) { cat in
                    Rectangle()
                        .fill(Tokens.Palette.purpose(cat.purpose))
                        .frame(width: max(2.zoomed, (geometry.size.width - gaps) * cat.seconds / total))
                }
            }
        }
        .frame(height: 7.zoomed)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tree.categories.map { "\($0.purpose.displayName) \(Tokens.spent($0.seconds))" }
            .joined(separator: ", "))
    }

    private func filterPill(filter: SessionChronologyTree.Filter,
                            label: String,
                            seconds: TimeInterval,
                            dot: Color?) -> some View {
        let active = state.filter == filter
        return Button {
            withAnimation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion)) {
                if filter == .all { state.filter = .all } else { state.selectFilter(filter) }
            }
        } label: {
            HStack(spacing: 5.zoomed) {
                if let dot {
                    Circle()
                        .fill(active ? Color.white : dot)
                        .frame(width: 6.zoomed, height: 6.zoomed)
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(active ? Tokens.Typography.label : Tokens.Typography.caption)
                Text(durations: Tokens.preciseDuration(seconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .opacity(active ? 0.9 : 0.8)
            }
            .padding(.horizontal, Tokens.Space.s)
            .padding(.vertical, 4.zoomed)
            .background(active ? AnyShapeStyle(StoryStyle.action) : AnyShapeStyle(Tokens.Colour.elevated),
                        in: Capsule())
            .foregroundStyle(active ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary))
            .overlay(Capsule().strokeBorder(active ? Color.clear : Tokens.Colour.line, lineWidth: 1))
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Capsule())
        }
        .buttonStyle(StoryPressStyle())
        .accessibilityLabel("\(label), \(Tokens.spent(seconds))")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Claude-sidebar-style collapsible nested tree rendered directly on the Today
/// timeline spine beneath an open session card.
struct SessionSpineTreeView: View {
    let tree: SessionChronologyTree
    let store: SessionStore
    let timeColumn: CGFloat
    let railColumn: CGFloat
    let showsTimes: Bool
    /// Whether the main outer spine continues past this session into later rows.
    let continuesOuterSpine: Bool
    @ObservedObject var state: SessionTreeState
    @ObservedObject var changes: PurposeChangeBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var branchColumn: CGFloat { 22.zoomed }
    private var subBranchColumn: CGFloat { 18.zoomed }

    var body: some View {
        let nodes = tree.filteredNodes(by: state.filter)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                let isLastBranch = index == nodes.count - 1
                branchRow(node, isLastBranch: isLastBranch)
            }
        }
        .padding(.bottom, nodes.isEmpty ? 0 : Tokens.Space.m)
        .onAppear { state.seedIfNeeded(tree: tree) }
    }

    private func branchRow(_ node: SessionChronologyTree.Node, isLastBranch: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if showsTimes {
                Text(Tokens.timeOfDayOnly(node.start))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(width: timeColumn, height: 32.zoomed, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            // Outer day spine continues behind nested branches when more day rows follow.
            ZStack {
                if continuesOuterSpine {
                    Rectangle()
                        .fill(Tokens.Colour.line)
                        .frame(width: 2.zoomed)
                }
            }
            .frame(width: railColumn)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)

            // Nested tree trunk + curved elbow into this Level-2 node.
            TreeBranchConnector(isLast: isLastBranch, elbowY: 16.zoomed, stroke: Tokens.Colour.line)
                .frame(width: branchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                switch node {
                case .block(let block):
                    blockCard(block)
                    if state.expandedBlockIDs.contains(block.id) {
                        expandedApps(for: block)
                    }
                case .breakNode(let brk):
                    StoryBreakRow(store: store, rest: brk.rest, receipt: brk.receipt)
                        .equatable()
                        .padding(.vertical, 3.zoomed)
                case .gap(let start, let end):
                    gapRow(start: start, end: end)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func blockCard(_ block: SessionChronologyTree.CategoryBlock) -> some View {
        let isOpen = state.expandedBlockIDs.contains(block.id)
        let hopsOpen = state.expandedHopBlockIDs.contains(block.id)
        let tint = Tokens.Palette.purpose(block.purpose)
        return HStack(spacing: Tokens.Space.xs) {
            Button {
                withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                    state.toggleBlock(block.id)
                }
            } label: {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12.zoomed)
                        .accessibilityHidden(true)
                    Image(systemName: block.purpose.symbolName)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(.white)
                        .frame(width: 18.zoomed, height: 18.zoomed)
                        .background(tint, in: RoundedRectangle(cornerRadius: 4.zoomed))
                        .accessibilityHidden(true)
                    Text(block.purpose.displayName)
                        .font(Tokens.Typography.label)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Tokens.timeRange(block.start, block.end))
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                    Spacer(minLength: Tokens.Space.xs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle())
            .accessibilityLabel("\(block.purpose.displayName), \(Tokens.timeRange(block.start, block.end)), \(Tokens.spent(block.activeSeconds))")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")

            if block.hasQuickHops {
                Button {
                    withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                        if !isOpen { state.expandedBlockIDs.insert(block.id) }
                        state.toggleHops(block.id)
                    }
                } label: {
                    Text(hopsOpen ? "Hide hops"
                         : "+\(block.quickHops.count) hop\(block.quickHops.count == 1 ? "" : "s")")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(hopsOpen ? AnyShapeStyle(StoryStyle.action) : AnyShapeStyle(StoryStyle.supportingInk))
                        .padding(.horizontal, 6.zoomed)
                        .padding(.vertical, 2.zoomed)
                        .background(Tokens.Colour.elevated, in: Capsule())
                }
                .buttonStyle(StoryPressStyle())
                .help("Brief switches under 4 minutes folded into this block")
            }

            Text(durations: Tokens.preciseDuration(block.activeSeconds))
                .font(Tokens.Typography.caption.monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 10.zoomed)
        .padding(.vertical, 6.zoomed)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: 9.zoomed, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9.zoomed, style: .continuous)
            .strokeBorder(Tokens.Colour.line, lineWidth: 1))
        .padding(.vertical, 3.zoomed)
    }

    private func expandedApps(for block: SessionChronologyTree.CategoryBlock) -> some View {
        let hopsOpen = state.expandedHopBlockIDs.contains(block.id)
        let hopItems = hopsOpen ? block.quickHops : []
        let totalRows = block.apps.count + hopItems.count

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(block.apps.enumerated()), id: \.element.id) { idx, app in
                let isLastSub = (idx == totalRows - 1)
                appRow(app: app, isLast: isLastSub)
            }
            ForEach(Array(hopItems.enumerated()), id: \.element.id) { idx, hop in
                let isLastSub = (block.apps.count + idx == totalRows - 1)
                hopRow(hop: hop, isLast: isLastSub)
            }
        }
        .padding(.leading, 8.zoomed)
        .padding(.bottom, 4.zoomed)
    }

    private func appRow(app: SessionChronologyTree.AppSummary, isLast: Bool) -> some View {
        HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.8))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                AppIcon(bundleID: app.bundleID, size: 15.zoomed, appName: app.appName)
                Text(app.appName)
                    .font(Tokens.Typography.label)
                    .lineLimit(1)
                Text(Self.formatWindows(app.windows))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.seconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                purposePill(bundleID: app.bundleID, appName: app.appName)
            }
            .padding(.vertical, 3.zoomed)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func hopRow(hop: SessionChronologyTree.AppVisit, isLast: Bool) -> some View {
        HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.6))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                AppIcon(bundleID: hop.bundleID, size: 14.zoomed, appName: hop.appName)
                    .opacity(0.8)
                Text(hop.appName)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Text(Tokens.timeRange(hop.start, hop.end))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(hop.duration))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                purposePill(bundleID: hop.bundleID, appName: hop.appName)
            }
            .padding(.vertical, 2.zoomed)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func gapRow(start: Date, end: Date) -> some View {
        let length = max(0, end.timeIntervalSince(start))
        return HStack(spacing: Tokens.Space.xs) {
            Image(systemName: "pause.circle")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            Text("Not recorded")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
            Text(Tokens.timeRange(start, end))
                .font(Tokens.Typography.caption.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
            Spacer(minLength: Tokens.Space.xs)
            Text(durations: Tokens.preciseDuration(length))
                .font(Tokens.Typography.caption.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .padding(.horizontal, 10.zoomed)
        .padding(.vertical, 5.zoomed)
        .background(Tokens.Colour.elevated.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: 8.zoomed, style: .continuous))
        .padding(.vertical, 2.zoomed)
    }

    private func purposePill(bundleID: String, appName: String) -> some View {
        AppPurposePill(bundleID: bundleID, appName: appName,
                       purpose: store.appPurpose(bundleID),
                       source: store.appPurposeSource(bundleID), compact: true) { choice in
            let previous = store.setAppPurpose(choice, for: bundleID)
            changes.last = .init(bundleID: bundleID, appName: appName, previous: previous,
                                 now: choice, shown: store.appPurpose(bundleID))
        }
    }

    /// Formats up to 2 clock windows inline (`12:46 pm – 1:11 pm · 1:26 pm – 1:48 pm`),
    /// summarizing any additional visits compactly (`· +N more`).
    static func formatWindows(_ windows: [DateInterval]) -> String {
        guard !windows.isEmpty else { return "" }
        let shown = windows.prefix(2).map { Tokens.timeRange($0.start, $0.end) }
        let extra = windows.count - shown.count
        return extra > 0 ? shown.joined(separator: " · ") + " · +\(extra) more"
                         : shown.joined(separator: " · ")
    }
}

/// Draws a clean curved Claude-sidebar tree connector (`├─` or `└─`) along a
/// branch row's left edge.
private struct TreeBranchConnector: View {
    let isLast: Bool
    let elbowY: CGFloat
    let stroke: Color

    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width * 0.35
            let radius = min(7.zoomed, geo.size.width - x - 2)
            let y = min(elbowY, max(radius, geo.size.height * 0.5))
            Path { path in
                // Vertical trunk
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: isLast ? max(0, y - radius) : geo.size.height))
                // Curved elbow branching right into the card
                path.move(to: CGPoint(x: x, y: max(0, y - radius)))
                path.addQuadCurve(to: CGPoint(x: x + radius, y: y),
                                  control: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: geo.size.width - 2, y: y))
            }
            .stroke(stroke, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)) // zoom: fixed
        }
    }
}

/// Per-session spine container holding local tree expansion/filter state so
/// clicking a filter pill or expanding a branch redraws only this session.
struct SessionSpineContainer<CardRow: View>: View {
    let tree: SessionChronologyTree?
    let store: SessionStore
    let timeColumn: CGFloat
    let railColumn: CGFloat
    let showsTimes: Bool
    let isLastDayRow: Bool
    @StateObject private var treeState = SessionTreeState()
    @StateObject private var purposeChanges = PurposeChangeBox()
    let cardRow: (SessionTreeState, PurposeChangeBox, Bool) -> CardRow

    var body: some View {
        let hasTreeBranches = tree.map { !$0.isEmpty } ?? false
        VStack(alignment: .leading, spacing: 0) {
            cardRow(treeState, purposeChanges, hasTreeBranches)
            if let tree, hasTreeBranches {
                SessionSpineTreeView(tree: tree, store: store,
                                     timeColumn: timeColumn, railColumn: railColumn,
                                     showsTimes: showsTimes,
                                     continuesOuterSpine: !isLastDayRow,
                                     state: treeState, changes: purposeChanges)
            }
        }
    }
}
