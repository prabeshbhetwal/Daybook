import SwiftUI

/// Per-session UI state for the Hybrid nested timeline tree. Stored in an
/// `ObservableObject` box (no `@State` in `Today/`) so toggling a filter pill,
/// chapter, or branch redraws only this session's row.
final class SessionTreeState: ObservableObject {
    @Published var filter: SessionChronologyTree.Filter = .all
    @Published var expandedChapterIDs: Set<String> = []
    @Published var expandedBlockIDs: Set<String> = []
    @Published var expandedHopBlockIDs: Set<String> = []
    @Published var showsStrips = false
    private var seeded = false

    func seedIfNeeded(tree: SessionChronologyTree, isHistory: Bool) {
        guard !seeded else { return }
        seeded = true
        if tree.usesChapters {
            // In History, start chapters collapsed so a long day opens as 3–4
            // crisp lines without burying neighboring dates. On Today, open the
            // latest chapter so recent work is immediately visible.
            if !isHistory, let latest = tree.chapters.last {
                expandedChapterIDs.insert(latest.id)
            }
            return
        }
        // Flat short session: open the first substantial category block so
        // Level-3 timed apps are visible right away.
        let blocks = tree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        if let firstBlock = blocks.first(where: { !$0.isBriefCheck }) ?? blocks.first {
            expandedBlockIDs.insert(firstBlock.id)
        }
    }

    func toggleChapter(_ id: String) {
        if !expandedChapterIDs.remove(id).isNil { return }
        expandedChapterIDs.insert(id)
    }

    func toggleBlock(_ id: String) {
        if !expandedBlockIDs.remove(id).isNil { return }
        expandedBlockIDs.insert(id)
    }

    func toggleHops(_ id: String) {
        if !expandedHopBlockIDs.remove(id).isNil { return }
        expandedHopBlockIDs.insert(id)
    }

    func toggleStrips() {
        showsStrips.toggle()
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
        .frame(height: 6.zoomed)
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

/// Compact toggle inside an open session card that keeps the Phases and
/// Apps-used timeline strips tucked away while the Hybrid tree is visible,
/// so the nested tree starts immediately below the filter pills.
struct SessionTreeFooterLinks<Strips: View, ReportLink: View>: View {
    let caption: String?
    let showsStripToggle: Bool
    @ObservedObject var state: SessionTreeState
    let strips: () -> Strips
    let reportLink: () -> ReportLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if let caption, !caption.isEmpty, !state.showsStrips {
                Text(caption)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.m) {
                if showsStripToggle {
                    Button {
                        withAnimation(Tokens.Motion.animation(
                            state.showsStrips ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                            reduceMotion: reduceMotion)) {
                            state.toggleStrips()
                        }
                    } label: {
                        HStack(spacing: 4.zoomed) {
                            Image(systemName: "chevron.right")
                                .font(Tokens.Typography.caption)
                                .rotationEffect(.degrees(state.showsStrips ? 90 : 0))
                                .accessibilityHidden(true)
                            Text(state.showsStrips ? "Hide timeline strips" : "Timeline strips")
                        }
                    }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                    .accessibilityValue(state.showsStrips ? "Expanded" : "Collapsed")
                }
                reportLink()
            }
            if showsStripToggle, state.showsStrips {
                strips()
                    .padding(.top, Tokens.Space.xs)
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
    }
}

/// Calm, borderless Claude-sidebar-style collapsible nested tree rendered
/// directly on the Today/History timeline spine beneath an open session card.
struct SessionSpineTreeView: View {
    let tree: SessionChronologyTree
    let store: SessionStore
    let timeColumn: CGFloat
    let railColumn: CGFloat
    let showsTimes: Bool
    let isHistory: Bool
    /// Whether the main outer spine continues past this session into later rows.
    let continuesOuterSpine: Bool
    @ObservedObject var state: SessionTreeState
    @ObservedObject var changes: PurposeChangeBox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var branchColumn: CGFloat { 18.zoomed }
    private var subBranchColumn: CGFloat { 16.zoomed }

    var body: some View {
        let showChapters = state.filter == .all && tree.usesChapters
        VStack(alignment: .leading, spacing: 0) {
            if showChapters {
                let entries = tree.chapterEntries
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    let isLastEntry = index == entries.count - 1
                    spineFrame(isLastBranch: isLastEntry) {
                        switch entry {
                        case .chapter(let chapter):
                            chapterSection(chapter)
                        case .gap(let start, let end):
                            gapDivider(start: start, end: end)
                        }
                    }
                }
            } else {
                let nodes = tree.filteredNodes(by: state.filter)
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    let isLastBranch = index == nodes.count - 1
                    spineFrame(isLastBranch: isLastBranch) {
                        nodeContent(node)
                    }
                }
            }
        }
        .padding(.top, 2.zoomed)
        .padding(.bottom, Tokens.Space.m)
        .onAppear { state.seedIfNeeded(tree: tree, isHistory: isHistory) }
    }

    /// Aligns one top-level tree row cleanly under the parent session card:
    /// leaves the left clock gutter quiet (no duplicate sub-timestamps), keeps
    /// the outer day rail only when later day rows follow, and draws one soft
    /// curved elbow into the row content.
    private func spineFrame<Content: View>(isLastBranch: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if showsTimes {
                Color.clear
                    .frame(width: timeColumn, height: 1) // zoom: fixed
                    .accessibilityHidden(true)
            }
            ZStack {
                if continuesOuterSpine {
                    Rectangle()
                        .fill(Tokens.Colour.line.opacity(0.75))
                        .frame(width: 2.zoomed)
                }
            }
            .frame(width: railColumn)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)

            TreeBranchConnector(isLast: isLastBranch, elbowY: 15.zoomed,
                                stroke: Tokens.Colour.line.opacity(0.65))
                .frame(width: branchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Chapter Rows (Long Sessions)

    @ViewBuilder private func chapterSection(_ chapter: SessionChronologyTree.Chapter) -> some View {
        let isOpen = state.expandedChapterIDs.contains(chapter.id)
        let dotTint = chapter.dominantPurpose.map { Tokens.Palette.purpose($0) }
            ?? Tokens.Palette.workType(.breakTime)

        Button {
            withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                state.toggleChapter(chapter.id)
            }
        } label: {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: "chevron.right")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12.zoomed)
                    .accessibilityHidden(true)
                Circle()
                    .fill(dotTint)
                    .frame(width: 7.zoomed, height: 7.zoomed)
                    .accessibilityHidden(true)
                Text(chapter.title)
                    .font(Tokens.Typography.label)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.formatSpan(chapter.start, chapter.end))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Text("·")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                Text(chapter.summary)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.xs)
                if chapter.activeSeconds > 0 {
                    Text(durations: Tokens.preciseDuration(chapter.activeSeconds))
                        .font(Tokens.Typography.label.monospacedDigit())
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 6.zoomed)
            .padding(.vertical, 5.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
        .accessibilityLabel("\(chapter.title), \(Self.formatSpan(chapter.start, chapter.end)), \(chapter.summary), \(Tokens.spent(chapter.activeSeconds))")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")

        if isOpen {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(chapter.nodes.enumerated()), id: \.element.id) { idx, node in
                    let isLast = idx == chapter.nodes.count - 1
                    HStack(alignment: .top, spacing: 0) {
                        TreeBranchConnector(isLast: isLast, elbowY: 15.zoomed,
                                            stroke: Tokens.Colour.line.opacity(0.55))
                            .frame(width: subBranchColumn)
                            .frame(maxHeight: .infinity)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            nodeContent(node)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 6.zoomed)
            .padding(.bottom, Tokens.Space.xs)
        }
    }

    // MARK: - Block, Break, and Gap Rows

    @ViewBuilder private func nodeContent(_ node: SessionChronologyTree.Node) -> some View {
        switch node {
        case .block(let block):
            if block.isBriefCheck {
                briefCheckRow(block)
            } else {
                blockRow(block)
            }
            if state.expandedBlockIDs.contains(block.id) {
                expandedApps(for: block)
            }
        case .breakNode(let brk):
            StoryBreakRow(store: store, rest: brk.rest, receipt: brk.receipt)
                .equatable()
                .padding(.vertical, 2.zoomed)
        case .gap(let start, let end):
            gapDivider(start: start, end: end)
        }
    }

    private func blockRow(_ block: SessionChronologyTree.CategoryBlock) -> some View {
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
                        .frame(width: 16.zoomed, height: 16.zoomed)
                        .background(tint, in: RoundedRectangle(cornerRadius: 4.zoomed))
                        .accessibilityHidden(true)
                    Text(block.purpose.displayName)
                        .font(Tokens.Typography.label)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Self.formatSpan(block.start, block.end))
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                    Spacer(minLength: Tokens.Space.xs)
                }
                .padding(.horizontal, 6.zoomed)
                .padding(.vertical, 5.zoomed)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
            .accessibilityLabel("\(block.purpose.displayName), \(Self.formatSpan(block.start, block.end)), \(Tokens.spent(block.activeSeconds))")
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
                        .foregroundStyle(hopsOpen ? AnyShapeStyle(StoryStyle.action)
                                                  : AnyShapeStyle(StoryStyle.supportingInk))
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
                .padding(.trailing, 6.zoomed)
        }
    }

    private func briefCheckRow(_ block: SessionChronologyTree.CategoryBlock) -> some View {
        let isOpen = state.expandedBlockIDs.contains(block.id)
        let leadApp = block.apps.first?.appName
        let detailText: String = {
            if let leadApp, block.apps.count > 1 {
                return "Brief check · \(leadApp) +\(block.apps.count - 1)"
            }
            if let leadApp { return "Brief check · \(leadApp)" }
            return "Brief check · \(block.purpose.displayName)"
        }()
        return Button {
            withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) {
                state.toggleBlock(block.id)
            }
        } label: {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: "chevron.right")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk.opacity(0.75))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12.zoomed)
                    .accessibilityHidden(true)
                Text(detailText)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Text(Self.formatSpan(block.start, block.end))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(block.activeSeconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(.horizontal, 6.zoomed)
            .padding(.vertical, 3.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
        .accessibilityLabel("\(detailText), \(Self.formatSpan(block.start, block.end)), \(Tokens.spent(block.activeSeconds))")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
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
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.55))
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
            .padding(.trailing, 6.zoomed)
            .padding(.vertical, 3.zoomed)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func hopRow(hop: SessionChronologyTree.AppVisit, isLast: Bool) -> some View {
        HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.45))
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
                Text(Self.formatSpan(hop.start, hop.end))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(hop.duration))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                purposePill(bundleID: hop.bundleID, appName: hop.appName)
            }
            .padding(.trailing, 6.zoomed)
            .padding(.vertical, 2.zoomed)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func gapDivider(start: Date, end: Date) -> some View {
        let length = max(0, end.timeIntervalSince(start))
        return HStack(spacing: Tokens.Space.s) {
            Rectangle()
                .fill(Tokens.Colour.line.opacity(0.5))
                .frame(width: 14.zoomed, height: 1) // zoom: fixed
                .accessibilityHidden(true)
            Text(durations: "\(Tokens.preciseDuration(length)) not recorded · \(Self.formatSpan(start, end))")
                .font(Tokens.Typography.caption.monospacedDigit())
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
            Rectangle()
                .fill(Tokens.Colour.line.opacity(0.5))
                .frame(height: 1) // zoom: fixed
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6.zoomed)
        .padding(.vertical, 6.zoomed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Tokens.spent(length)) not recorded, \(Self.formatSpan(start, end))")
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

    // MARK: - Human-Readable Time Formatting

    /// Formats a time span cleanly: collapses same-minute endpoints (`3:21 pm`)
    /// so brief touches never print redundant `3:21 pm – 3:21 pm`.
    static func formatSpan(_ start: Date, _ end: Date, locale: Locale = .current) -> String {
        let startLabel = Tokens.timeOfDayOnly(start, locale: locale)
        let endLabel = Tokens.timeOfDayOnly(end, locale: locale)
        if startLabel == endLabel { return startLabel }
        return Tokens.timeRange(start, end, locale: locale)
    }

    /// Formats bridged app windows into readable prose:
    /// - 1 window: `8:42 pm – 9:12 pm` (or `9:13 pm` for a single-minute touch)
    /// - 2 windows: `12:57 pm – 1:25 pm, 2:05 pm – 2:12 pm`
    /// - 3+ windows: `12:57 pm – 4:47 pm · 4 stretches`
    static func formatWindows(_ windows: [DateInterval], locale: Locale = .current) -> String {
        switch windows.count {
        case 0:
            return ""
        case 1:
            return formatSpan(windows[0].start, windows[0].end, locale: locale)
        case 2:
            return "\(formatSpan(windows[0].start, windows[0].end, locale: locale)), "
                + "\(formatSpan(windows[1].start, windows[1].end, locale: locale))"
        default:
            let first = windows[0].start
            let last = windows[windows.count - 1].end
            return "\(formatSpan(first, last, locale: locale)) · \(windows.count) stretches"
        }
    }
}

/// Draws a soft curved Claude-sidebar tree connector (`├─` or `└─`) along a
/// branch row's left edge.
private struct TreeBranchConnector: View {
    let isLast: Bool
    let elbowY: CGFloat
    let stroke: Color

    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width * 0.35
            let radius = min(6.zoomed, geo.size.width - x - 2)
            let y = min(elbowY, max(radius, geo.size.height * 0.5))
            Path { path in
                // Vertical trunk
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: isLast ? max(0, y - radius) : geo.size.height))
                // Curved elbow branching right into the row
                path.move(to: CGPoint(x: x, y: max(0, y - radius)))
                path.addQuadCurve(to: CGPoint(x: x + radius, y: y),
                                  control: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: geo.size.width - 2, y: y))
            }
            .stroke(stroke, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)) // zoom: fixed
        }
    }
}

/// Per-session spine container holding local tree expansion/filter state so
/// clicking a filter pill, chapter, or branch redraws only this session.
struct SessionSpineContainer<CardRow: View>: View {
    let tree: SessionChronologyTree?
    let store: SessionStore
    let timeColumn: CGFloat
    let railColumn: CGFloat
    let showsTimes: Bool
    let isHistory: Bool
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
                                     showsTimes: showsTimes, isHistory: isHistory,
                                     continuesOuterSpine: !isLastDayRow,
                                     state: treeState, changes: purposeChanges)
            }
        }
    }
}
