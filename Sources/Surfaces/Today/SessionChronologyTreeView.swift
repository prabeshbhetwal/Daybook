import SwiftUI

/// Per-session UI state for the Hybrid nested timeline tree. Stored in an
/// `ObservableObject` box (no `@State` in `Today/`) so toggling a chapter
/// or branch redraws only this session's row.
final class SessionTreeState: ObservableObject {
    @Published var filter: SessionChronologyTree.Filter = .all
    @Published var expandedChapterIDs: Set<String> = []
    @Published var expandedBlockIDs: Set<String> = []
    @Published var expandedSwitchBlockIDs: Set<String> = []
    private var seeded = false
    private var previousChoices: [String: String]?

    /// Only a changed assignment should open a branch. Elapsed time, a new
    /// visit or an edit to another app must preserve the reader's choices.
    func reconcile(_ tree: SessionChronologyTree, choices: [String: String]) {
        defer { previousChoices = choices }
        guard let previousChoices, previousChoices != choices else { return }
        let moved = Set(previousChoices.keys).union(choices.keys).filter {
            (previousChoices[$0] ?? "") != (choices[$0] ?? "")
        }
        let blocks = tree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        let ids = Set(blocks.map(\.id))
        expandedBlockIDs.formIntersection(ids)
        expandedSwitchBlockIDs.formIntersection(ids)
        expandedChapterIDs.formIntersection(tree.chapters.map(\.id))
        if case .purpose(let purpose) = filter, !tree.categories.contains(where: { $0.purpose == purpose }) {
            filter = .all
        }
        for block in blocks {
            let inGlances = block.briefSwitchApps.contains { moved.contains($0.bundleID.lowercased()) }
            guard inGlances || block.apps.contains(where: { moved.contains($0.bundleID.lowercased()) }) else { continue }
            if case .purpose = filter { filter = .all }
            expandedBlockIDs.insert(block.id)
            if inGlances { expandedSwitchBlockIDs.insert(block.id) }
            if let chapter = tree.chapters.first(where: { $0.nodes.contains { $0.id == block.id } }) {
                expandedChapterIDs.insert(chapter.id)
            }
        }
    }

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
        // Flat session: when a stretch has interleaved peer categories (up to 4),
        // expand all peer branches so the nested tree reads cleanly right away;
        // otherwise open the first substantial category block.
        let blocks = tree.nodes.compactMap { node -> SessionChronologyTree.CategoryBlock? in
            if case .block(let block) = node { return block }
            return nil
        }
        let majorBlocks = blocks.filter { !$0.isBriefCheck }
        if majorBlocks.contains(where: \.isPeerBlock), majorBlocks.count <= 4 {
            for block in majorBlocks { expandedBlockIDs.insert(block.id) }
            return
        }
        if let firstBlock = majorBlocks.first ?? blocks.first {
            expandedBlockIDs.insert(firstBlock.id)
        }
    }

    func seedChaptersIfNeeded(tree: SessionChronologyTree, isHistory: Bool) {
        guard tree.usesChapters, !isHistory, expandedChapterIDs.isEmpty,
              let latest = tree.chapters.last else { return }
        expandedChapterIDs.insert(latest.id)
    }

    func toggleChapter(_ id: String) {
        if !expandedChapterIDs.remove(id).isNil { return }
        expandedChapterIDs.insert(id)
    }

    func toggleBlock(_ id: String) {
        if !expandedBlockIDs.remove(id).isNil { return }
        expandedBlockIDs.insert(id)
    }

    func toggleBriefSwitches(_ id: String) {
        if !expandedSwitchBlockIDs.remove(id).isNil { return }
        expandedSwitchBlockIDs.insert(id)
    }

    func selectFilter(_ next: SessionChronologyTree.Filter) {
        filter = (filter == next) ? .all : next
    }
}

private extension Optional {
    var isNil: Bool { self == nil }
}

/// Calm, button-free category proportion bar shown inside an open session card
/// directly above its nested timeline tree when multiple categories appear.
struct SessionProportionBar: View {
    let tree: SessionChronologyTree

    var body: some View {
        TimingBar(segments: tree.categories.map { .init(purpose: $0.purpose, seconds: $0.seconds) },
                  height: 6.zoomed)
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
    var sessionSpan: DateInterval? = nil
    var onManageAppCategory: ((String) -> Void)? = nil
    @ObservedObject var state: SessionTreeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var branchColumn: CGFloat { 16.zoomed }
    private var subBranchColumn: CGFloat { 14.zoomed }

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
        .onChange(of: store.purposeOverrides, initial: true) { _, choices in
            state.reconcile(tree, choices: choices)
        }
        .onChange(of: tree.usesChapters) { _, usesChapters in
            if usesChapters { state.seedChaptersIfNeeded(tree: tree, isHistory: isHistory) }
        }
    }

    /// Aligns one top-level tree row under the parent session card. In History,
    /// when no outer day spine continues below this session, drop the empty
    /// left clock/rail columns so deeply nested History days keep generous width.
    private func spineFrame<Content: View>(isLastBranch: Bool, @ViewBuilder content: () -> Content) -> some View {
        let compactHistoryGutter = isHistory && !continuesOuterSpine
        return HStack(alignment: .top, spacing: 0) {
            if !compactHistoryGutter {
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
            } else {
                Color.clear
                    .frame(width: 4.zoomed, height: 1) // zoom: fixed
                    .accessibilityHidden(true)
            }

            TreeBranchConnector(isLast: isLastBranch, elbowY: 15.zoomed,
                                stroke: Tokens.Colour.line.opacity(0.6))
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
            withAnimation(Tokens.Motion.animation(isOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                                  reduceMotion: reduceMotion)) {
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
        .timingTip(chapter.title, "\(Self.formatSpan(chapter.start, chapter.end)) · \(chapter.summary)")
        .accessibilityLabel("\(chapter.title), \(Self.formatSpan(chapter.start, chapter.end)), \(chapter.summary), \(Tokens.spent(chapter.activeSeconds))")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(isOpen ? "Collapse chapter" : "Expand chapter")

        if isOpen {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(chapter.nodes.enumerated()), id: \.element.id) { idx, node in
                    let isLast = idx == chapter.nodes.count - 1
                    HStack(alignment: .top, spacing: 0) {
                        TreeBranchConnector(isLast: isLast, elbowY: 15.zoomed,
                                            stroke: Tokens.Colour.line.opacity(0.5))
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
            .padding(.bottom, Tokens.Space.xs)
            .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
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
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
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
        let tint = Tokens.Palette.purpose(block.purpose)
        let leadApps = block.leadAppSummary
        let spanLabel = Self.formatSpan(block.start, block.end)
        let showsSpan = shouldShowSpan(for: block, spanLabel: spanLabel)
        return Button {
            withAnimation(Tokens.Motion.animation(isOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                                  reduceMotion: reduceMotion)) {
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
                    .foregroundStyle(Tokens.Colour.onFocus)
                    .frame(width: 16.zoomed, height: 16.zoomed)
                    .background(tint, in: RoundedRectangle(cornerRadius: 4.zoomed))
                    .accessibilityHidden(true)
                Text(block.purpose.displayName)
                    .font(Tokens.Typography.label)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !isOpen, !leadApps.isEmpty {
                    Text("·")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                    Text(leadApps)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if showsSpan {
                    Text(spanLabel)
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(block.activeSeconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 6.zoomed)
            .padding(.vertical, 5.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
        .timingTip(block.purpose.displayName, [spanLabel, Self.formatBriefSwitchPreview(block.apps)]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityLabel("\(block.purpose.displayName), \(leadApps.isEmpty ? "" : "\(leadApps), ")\(spanLabel), \(Tokens.spent(block.activeSeconds))")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(isOpen ? "Hide apps in this block" : "Show apps in this block")
    }

    /// Suppresses redundant clock spans on interleaved peer blocks or single-block
    /// stretches that already match the session card's own time header, while
    /// keeping spans on sequential multi-phase and chaptered timelines.
    private func shouldShowSpan(for block: SessionChronologyTree.CategoryBlock, spanLabel: String) -> Bool {
        if block.isPeerBlock { return false }
        if tree.nonGapNodeCount <= 1, let sessionSpan,
           spanLabel == Self.formatSpan(sessionSpan.start, sessionSpan.end) {
            return false
        }
        return true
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
            withAnimation(Tokens.Motion.animation(isOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                                  reduceMotion: reduceMotion)) {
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
                Text(detailText)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                Text(Self.formatSpan(block.start, block.end))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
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
        .timingTip(detailText, Self.formatSpan(block.start, block.end))
        .accessibilityLabel("\(detailText), \(Self.formatSpan(block.start, block.end)), \(Tokens.spent(block.activeSeconds))")
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(isOpen ? "Hide apps in this brief check" : "Show apps in this brief check")
    }

    private func expandedApps(for block: SessionChronologyTree.CategoryBlock) -> some View {
        let hasBriefSwitches = !block.briefSwitchApps.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(block.apps.enumerated()), id: \.element.id) { idx, app in
                let isLastSub = !hasBriefSwitches && (idx == block.apps.count - 1)
                appRow(app: app, isLast: isLastSub)
            }
            if hasBriefSwitches {
                briefSwitchesBranch(for: block)
            }
        }
        .padding(.bottom, 4.zoomed)
    }

    private func appRow(app: SessionChronologyTree.AppSummary, isLast: Bool) -> some View {
        let timing = Self.formatAppHover(app)
        return HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.5))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                AppIcon(bundleID: app.bundleID, size: 15.zoomed, appName: app.appName)
                Text(app.appName)
                    .font(Tokens.Typography.label)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.seconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(.horizontal, 4.zoomed)
            .padding(.vertical, 3.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: Tokens.Radius.nested)
            .timingTip(app.appName, timing.isEmpty ? Tokens.preciseDuration(app.seconds) : timing)
            .contextMenu { appContextMenu(for: app.appName) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(timing.isEmpty
                ? "\(app.appName), \(Tokens.spent(app.seconds))"
                : "\(app.appName), \(Tokens.spent(app.seconds)), \(timing)")
            .accessibilityActions {
                if let onManageAppCategory {
                    Button("Change Category in Settings…") { onManageAppCategory(app.appName) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Quiet grouped disclosure for genuinely trivial quick glances (< 1m total
    /// and <= 2 visits) into apps from other categories.
    private func briefSwitchesBranch(for block: SessionChronologyTree.CategoryBlock) -> some View {
        let isOpen = state.expandedSwitchBlockIDs.contains(block.id)
        let allApps = block.briefSwitchApps
        let count = allApps.count
        let headerTitle = count == 1 ? "Quick glance" : "Quick glances · \(count) apps"
        let preview = Self.formatBriefSwitchPreview(allApps)
        let split = Self.partitionBriefSwitches(allApps)

        return HStack(alignment: .top, spacing: 0) {
            TreeBranchConnector(isLast: true, elbowY: 14.zoomed, stroke: Tokens.Colour.line.opacity(0.45))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(Tokens.Motion.animation(isOpen ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                                                          reduceMotion: reduceMotion)) {
                        state.toggleBriefSwitches(block.id)
                    }
                } label: {
                    HStack(spacing: Tokens.Space.xs) {
                        Image(systemName: "chevron.right")
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 10.zoomed)
                            .accessibilityHidden(true)
                        Text(headerTitle)
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                        if !isOpen, !preview.isEmpty {
                            Text("— \(preview)")
                                .font(Tokens.Typography.caption)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: Tokens.Space.xs)
                        Text(durations: Tokens.preciseDuration(block.briefSwitchSeconds))
                            .font(Tokens.Typography.caption.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    .padding(.horizontal, 4.zoomed)
                    .padding(.vertical, 3.zoomed)
                    .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
                .timingTip(headerTitle, preview.isEmpty ? Tokens.preciseDuration(block.briefSwitchSeconds) : preview)
                .accessibilityLabel("\(headerTitle), \(Tokens.spent(block.briefSwitchSeconds)), \(preview)")
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint(isOpen ? "Hide quick glances" : "Show quick glances")

                if isOpen {
                    let hasGlanceSummary = !split.foldedGlances.isEmpty
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(split.primary.enumerated()), id: \.element.id) { idx, app in
                            let isLastRow = !hasGlanceSummary && (idx == split.primary.count - 1)
                            briefSwitchAppRow(app: app, isLast: isLastRow)
                        }
                        if hasGlanceSummary {
                            glancesSummaryRow(split.foldedGlances)
                        }
                    }
                    .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func briefSwitchAppRow(app: SessionChronologyTree.AppSummary, isLast: Bool) -> some View {
        let timing = Self.formatBriefSwitchTiming(app)
        return HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: isLast, elbowY: 13.zoomed, stroke: Tokens.Colour.line.opacity(0.4))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                AppIcon(bundleID: app.bundleID, size: 14.zoomed, appName: app.appName)
                    .opacity(0.85)
                Text(app.appName)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.seconds))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(.horizontal, 4.zoomed)
            .padding(.vertical, 2.zoomed)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
            .hoverHighlight(cornerRadius: Tokens.Radius.nested)
            .timingTip(app.appName, timing.isEmpty ? Tokens.preciseDuration(app.seconds) : timing)
            .contextMenu { appContextMenu(for: app.appName) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(timing.isEmpty
                ? "\(app.appName), \(Tokens.spent(app.seconds))"
                : "\(app.appName), \(Tokens.spent(app.seconds)), \(timing)")
            .accessibilityActions {
                if let onManageAppCategory {
                    Button("Change Category in Settings…") { onManageAppCategory(app.appName) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func appContextMenu(for appName: String) -> some View {
        if let onManageAppCategory {
            Button("Change Category in Settings…") {
                onManageAppCategory(appName)
            }
        }
    }

    private func glancesSummaryRow(_ glances: [SessionChronologyTree.AppSummary]) -> some View {
        let total = glances.reduce(0) { $0 + $1.seconds }
        let names = glances.map { "\($0.appName) \(Tokens.preciseDuration($0.seconds))" }.joined(separator: ", ")
        return HStack(alignment: .center, spacing: 0) {
            TreeBranchConnector(isLast: true, elbowY: 12.zoomed, stroke: Tokens.Colour.line.opacity(0.35))
                .frame(width: subBranchColumn)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                Text("\(glances.count) glances under 30s: \(names)")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(total))
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .padding(.trailing, 6.zoomed)
            .padding(.vertical, 2.zoomed)
            .timingTip("\(glances.count) glances under 30s", names)
            .accessibilityElement(children: .combine)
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
        .timingTip("\(Tokens.preciseDuration(length)) not recorded", Self.formatSpan(start, end))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Tokens.spent(length)) not recorded, \(Self.formatSpan(start, end))")
    }

    // MARK: - Human-Readable Time & Switch Formatting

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

    /// Hover tooltip timing for an app row: switch count (when > 1) plus bridged windows.
    static func formatAppHover(_ app: SessionChronologyTree.AppSummary, locale: Locale = .current) -> String {
        formatBriefSwitchTiming(app, locale: locale)
    }

    /// App timings for the category hover and collapsed `Quick glances` row, e.g.
    /// `Finder 6s, RestInPID 13s`.
    static func formatBriefSwitchPreview(_ apps: [SessionChronologyTree.AppSummary]) -> String {
        guard !apps.isEmpty else { return "" }
        let shown = apps.prefix(3).map { "\($0.appName) \(Tokens.preciseDuration($0.seconds))" }
        let extra = apps.count - shown.count
        return extra > 0 ? shown.joined(separator: ", ") + " +\(extra) more"
                         : shown.joined(separator: ", ")
    }

    /// Timing label for an app visited inside a block: shows switch count when
    /// visited more than once, e.g. `7 switches · 12:58 am – 1:34 am`.
    static func formatBriefSwitchTiming(_ app: SessionChronologyTree.AppSummary,
                                        locale: Locale = .current) -> String {
        let span = formatWindows(app.windows, locale: locale)
        guard app.visitCount > 1 else { return span }
        return span.isEmpty ? "\(app.visitCount) switches" : "\(app.visitCount) switches · \(span)"
    }

    /// Keeps up to 5 grouped glance apps directly visible; when more than 5
    /// other apps were touched, folds trailing `< 30s` glances into one quiet row.
    static func partitionBriefSwitches(_ apps: [SessionChronologyTree.AppSummary])
        -> (primary: [SessionChronologyTree.AppSummary], foldedGlances: [SessionChronologyTree.AppSummary]) {
        guard apps.count > 5 else { return (apps, []) }
        let substantial = apps.filter { $0.seconds >= 30 }
        let glances = apps.filter { $0.seconds < 30 }
        guard glances.count >= 2, !substantial.isEmpty else { return (apps, []) }
        return (substantial, glances)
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
            let radius = min(6.zoomed, geo.size.width - x - 2.zoomed)
            let y = min(elbowY, max(radius, geo.size.height * 0.5))
            Path { path in
                // Vertical trunk
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: isLast ? max(0, y - radius) : geo.size.height))
                // Curved elbow branching right into the row
                path.move(to: CGPoint(x: x, y: max(0, y - radius)))
                path.addQuadCurve(to: CGPoint(x: x + radius, y: y),
                                  control: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: geo.size.width - 2.zoomed, y: y))
            }
            .stroke(stroke, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)) // zoom: fixed
        }
    }
}

/// Per-session spine container holding local tree expansion state so
/// toggling a chapter or branch redraws only this session.
struct SessionSpineContainer<CardRow: View>: View {
    let tree: SessionChronologyTree?
    let store: SessionStore
    let timeColumn: CGFloat
    let railColumn: CGFloat
    let showsTimes: Bool
    let isHistory: Bool
    let isLastDayRow: Bool
    var sessionSpan: DateInterval? = nil
    var onManageAppCategory: ((String) -> Void)? = nil
    @StateObject private var treeState = SessionTreeState()
    let cardRow: (SessionTreeState, Bool) -> CardRow

    var body: some View {
        let hasTreeBranches = tree.map { !$0.isEmpty } ?? false
        VStack(alignment: .leading, spacing: 0) {
            cardRow(treeState, hasTreeBranches)
            if let tree, hasTreeBranches {
                SessionSpineTreeView(tree: tree, store: store,
                                     timeColumn: timeColumn, railColumn: railColumn,
                                     showsTimes: showsTimes, isHistory: isHistory,
                                     continuesOuterSpine: !isLastDayRow,
                                     sessionSpan: sessionSpan,
                                     onManageAppCategory: onManageAppCategory,
                                     state: treeState)
            }
        }
    }
}
