import Combine
import SwiftUI

/// History's first view: a block of day cells per month, each shaded by the
/// focus it held, then a legend and a one-line readout of the day pointed at.
/// Pointing at a month, or at a row of the tree, lowers the days outside it.
struct HistoryDayGridView: View {
    let grid: HistoryDayGrid
    let link: HistoryGridLink
    let navigation: MainWindowModel
    let rootLevel: HistoryLevel
    /// Names days in the zone the grid was built in.
    let calendar: Calendar

    static let mostPerRow = 6

    @Environment(\.self) private var environment

    private var cellSize: CGFloat { 12.zoomed }
    private var gap: CGFloat { 3.zoomed }
    private var blockGap: CGFloat { 14.zoomed }

    /// Whole blocks per row, oldest first: a row takes blocks while they fit
    /// `width` and number under `mostPerRow`, and always at least one, so a
    /// block never shrinks.
    static func rows(blockWidths: [CGFloat], fitting width: CGFloat, gap: CGFloat, mostPerRow: Int) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0
        var used: CGFloat = 0
        for (index, blockWidth) in blockWidths.enumerated() {
            // Measure the same edge as placement. At fractional zoom the
            // fitted width can also round down by one representable value.
            let edge = index == start ? blockWidth : used + gap + blockWidth
            if index > start, index - start >= mostPerRow || edge > width.nextUp {
                rows.append(start..<index)
                start = index
                used = blockWidth
            } else {
                used = edge
            }
        }
        if start < blockWidths.count { rows.append(start..<blockWidths.count) }
        return rows
    }

    /// Whether a drawn day is lowered: only when `span` holds at least one
    /// drawn day of the grid and this day is outside it.
    static func isDimmed(_ day: Date, by span: DateInterval?, in grid: HistoryDayGrid) -> Bool {
        guard let span, !span.holds(day) else { return false }
        return grid.containsDay(in: span)
    }

    /// The days a block offers as buttons: every recorded day, none to come.
    static func recordedCells(_ block: HistoryGridBlock) -> [HistoryGridCell] {
        block.cells.filter { $0.kind != .toCome }
    }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.body")
        let _ = HistoryPerformance.capture(link, navigation: navigation)
        #endif
        let palette = HistoryGridPalette(environment: environment)
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .top, spacing: gap) {
                weekdayLetters
                GridFlow(spacing: blockGap, mostPerRow: Self.mostPerRow) {
                    ForEach(grid.blocks) { block in
                        HistoryGridMonth(block: block, grid: grid, link: link, calendar: calendar,
                                         palette: palette, navigation: navigation, rootLevel: rootLevel,
                                         zoomPercent: ZoomModel.shared.percent)
                            .equatable()
                            .id(block.cells.first?.day)
                    }
                }
            }
            legend
            HistoryGridReadout(grid: grid, link: link, calendar: calendar)
        }
        .storyRenderEvidence(.historyGrid)
    }

    /// Beside the first row of blocks only: later rows sit under the first.
    private var weekdayLetters: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(" ").font(Tokens.Typography.caption)   // the month label's line
            VStack(spacing: gap) {
                ForEach(Array(HistoryDayGridBuilder.weekdayLetters.enumerated()), id: \.offset) { _, letter in
                    Text(letter)
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(height: cellSize)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var legend: some View {
        GridFlow(spacing: Tokens.Space.s, mostPerRow: .max) {
            Text("Focus in a day")
            ForEach(Array(HistoryGridWords.legend.enumerated()), id: \.offset) { _, item in
                HStack(spacing: Tokens.Space.xs) {
                    swatch(item.0)
                    Text(item.1)
                }
            }
        }
        .font(Tokens.Typography.caption)
        .foregroundStyle(StoryStyle.supportingInk)
    }

    @ViewBuilder private func swatch(_ step: HistoryFocusStep?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3.zoomed, style: .continuous)
        Group {
            if let step {
                shape.fill(FocusRamp.fill(step))
            } else {
                shape.strokeBorder(FocusRamp.toCome, lineWidth: 1) // zoom: fixed, a hairline
            }
        }
        .frame(width: cellSize, height: cellSize)
    }
}

/// Spotlight and outlines composite the month's retained day artwork.
private struct HistoryGridMonth: View, Equatable {
    let block: HistoryGridBlock
    let grid: HistoryDayGrid
    let link: HistoryGridLink
    let calendar: Calendar
    let palette: HistoryGridPalette
    let navigation: MainWindowModel
    let rootLevel: HistoryLevel
    let zoomPercent: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        // The grid is contiguous. Other months affect dimming only if its date range changed.
        lhs.block == rhs.block && lhs.link === rhs.link && lhs.navigation === rhs.navigation
            && lhs.calendar == rhs.calendar && lhs.palette == rhs.palette
            && lhs.rootLevel == rhs.rootLevel && lhs.zoomPercent == rhs.zoomPercent
            && lhs.grid.blocks.first?.cells.first?.day == rhs.grid.blocks.first?.cells.first?.day
            && lhs.grid.blocks.last?.cells.last?.day == rhs.grid.blocks.last?.cells.last?.day
    }

    @State private var spotlight: HistoryGridDimming?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cellSize: CGFloat { 12.zoomed }
    private var gap: CGFloat { 3.zoomed }
    /// A day answers over half the gap on each side too.
    private var hitSize: CGFloat { cellSize + gap }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.month.body")
        #endif
        let month = link.month(block.id, in: grid)
        let lowering = spotlight ?? dimming(pointer: link.span, focus: link.focusedSpan)
        let days = HistoryGridDays(leadingBlanks: block.leadingBlanks, hitSize: hitSize)
        let size = days.size(count: block.cells.count)
        let artwork = HistoryGridMonthInk.Artwork(kinds: block.cells.map(\.kind), days: days, cellSize: cellSize,
                                                  cornerRadius: 3.zoomed, palette: palette)
        return VStack(alignment: .leading, spacing: Tokens.Space.xs - gap / 2) {
            monthName(block)
                .padding(.horizontal, gap / 2)
            HistoryGridMonthInk(artwork: artwork, rasterMemo: month.ink)
                .frame(width: size.width, height: size.height)
                .modifier(HistoryGridSpotlight(lowering: lowering, days: days, reduceMotion: reduceMotion))
                .overlay(alignment: .topLeading) {
                    HistoryGridOutlines(block: block, link: link, days: days, cellSize: cellSize, lowering: lowering)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            HistoryGridMonthInput(block: block, days: days, cellSize: cellSize, calendar: calendar,
                                  link: link, onPickDay: { navigation.openHistory(day: $0) }, month: month)
        }
        // The input overlay covers the label and full day hit regions. The
        // outside half gaps still take up no space in the surrounding layout.
        .padding(.horizontal, -gap / 2)
        .padding(.bottom, -gap / 2)
        // The native buttons and bitmap both place weeks from the left.
        .environment(\.layoutDirection, .leftToRight)
        .onReceive(link.$span.combineLatest(link.$focusedSpan)
            .map { dimming(pointer: $0.0, focus: $0.1) }.removeDuplicates()) { next in
                updateSpotlight(next, drawn: lowering)
            }
        .onChange(of: grid) { updateSpotlight(dimming(pointer: link.span, focus: link.focusedSpan), drawn: lowering) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(HistoryGridWords.blockLabel(block, calendar: calendar))
        .accessibilityValue(HistoryGridWords.blockValue(block))
    }

    private func updateSpotlight(_ next: HistoryGridDimming, drawn: HistoryGridDimming) {
        guard next != (spotlight ?? drawn) else { return }
        #if DAYBOOK_VERIFICATION
        HistoryPerformance.count("grid.spotlight.write")
        #endif
        spotlight = next
    }

    private func dimming(pointer: DateInterval?, focus: DateInterval?) -> HistoryGridDimming {
        HistoryGridDimming(span: pointer ?? focus, block: block, grid: grid)
    }

    /// A click target only when the month has a row in the tree.
    @ViewBuilder private func monthName(_ block: HistoryGridBlock) -> some View {
        let label = Text(HistoryGridWords.monthLabel(block, calendar: calendar))
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
        if HistoryOverviewGrid.reachesMonths(rootLevel) {
            let fullName = HistoryGridWords.blockLabel(block, calendar: calendar)
            Button { HistoryOverviewGrid.openMonth(block.month, in: navigation, rootLevel: rootLevel) } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.mark))
            .help("Open \(fullName)")
            .accessibilityLabel("Open \(fullName)")
        } else {
            label.accessibilityHidden(true)
        }
    }
}

enum HistoryGridDimming: Equatable {
    case clear, dimmed, partial(Range<Int>)

    init(span: DateInterval?, block: HistoryGridBlock, grid: HistoryDayGrid) {
        guard let span else {
            self = .clear
            return
        }
        if span.start < block.month.end, block.month.start < span.end,
           let first = block.cells.firstIndex(where: { span.holds($0.day) }),
           let last = block.cells.lastIndex(where: { span.holds($0.day) }) {
            self = first == 0 && last == block.cells.count - 1 ? .clear : .partial(first ..< (last + 1))
        } else {
            self = grid.containsDay(in: span) ? .dimmed : .clear
        }
    }

    func lowers(_ index: Int) -> Bool {
        switch self {
        case .clear: return false
        case .dimmed: return true
        case .partial(let visible): return !visible.contains(index)
        }
    }
}

/// A slot includes half the gap on each side. The grid always has seven rows.
struct HistoryGridDays: Equatable {
    let leadingBlanks: Int
    let hitSize: CGFloat

    func size(count: Int) -> CGSize {
        CGSize(width: CGFloat((leadingBlanks + count + 6) / 7) * hitSize, height: hitSize * 7)
    }

    func origin(at index: Int) -> CGPoint {
        let slot = leadingBlanks + index
        return CGPoint(x: CGFloat(slot / 7) * hitSize, y: CGFloat(slot % 7) * hitSize)
    }

    func hitRect(at index: Int) -> CGRect {
        CGRect(origin: origin(at: index), size: CGSize(width: hitSize, height: hitSize))
    }

    func index(at point: CGPoint, count: Int) -> Int? {
        guard hitSize > 0, CGRect(origin: .zero, size: size(count: count)).contains(point) else { return nil }
        let week = Int(point.x / hitSize)
        let weekday = Int(point.y / hitSize)
        guard weekday < 7 else { return nil }
        let index = week * 7 + weekday - leadingBlanks
        return (0..<count).contains(index) ? index : nil
    }

    /// Partial spotlights cover consecutive days, including any gaps between them.
    func columnRects(for indices: Range<Int>) -> [CGRect] {
        var rects: [CGRect] = []
        var index = indices.lowerBound
        while index < indices.upperBound {
            let end = min(indices.upperBound, index + 7 - (leadingBlanks + index) % 7)
            var rect = hitRect(at: index)
            rect.size.height *= CGFloat(end - index)
            rects.append(rect)
            index = end
        }
        return rects
    }
}

/// One pointer subscription per month. Only today and a pointed recorded day
/// have strokes, and moving between days leaves the buttons alone.
private struct HistoryGridOutlines: View {
    let block: HistoryGridBlock
    let link: HistoryGridLink
    let days: HistoryGridDays
    let cellSize: CGFloat
    let lowering: HistoryGridDimming
    @State private var pointedDay: Date?

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.overlay.body")
        #endif
        ZStack(alignment: .topLeading) {
            if let today = block.cells.firstIndex(where: \.isToday) {
                outline(at: today, ink: pointedDay == block.cells[today].day ? StoryStyle.focus : .primary)
            }
            if let pointedDay, let index = block.cells.firstIndex(where: { $0.day == pointedDay }),
               !block.cells[index].isToday, block.cells[index].kind != .toCome {
                outline(at: index, ink: .primary.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(link.$day.map { day -> Date? in
            guard let day, block.month.holds(day) else { return nil }
            return day
        }.removeDuplicates()) { day in
            if day != pointedDay { pointedDay = day }
        }
    }

    private func outline(at index: Int, ink: Color) -> some View {
        let point = days.origin(at: index)
        let day = block.cells[index].day
        #if DAYBOOK_VERIFICATION
        link.outlinedDays?.insert(day)
        #endif
        return HistoryGridOutline(day: day, ink: ink, cellSize: cellSize, dimmed: lowering.lowers(index))
            .frame(width: days.hitSize, height: days.hitSize)
            .padding(.leading, point.x)
            .padding(.top, point.y)
    }
}

private struct HistoryGridOutline: View {
    let day: Date
    let ink: Color
    let cellSize: CGFloat
    let dimmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.outline.body")
        #endif
        return RoundedRectangle(cornerRadius: 3.zoomed, style: .continuous)
            .strokeBorder(ink, lineWidth: 1.5.zoomed)
            .frame(width: cellSize, height: cellSize)
            .opacity(dimmed ? 0.4 : 1)
            .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion), value: dimmed)
    }
}

/// At rest the readout describes today or the last drawn day.
private struct HistoryGridReadout: View {
    let grid: HistoryDayGrid
    let link: HistoryGridLink
    let calendar: Calendar
    @State private var pointedDay: Date?

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.readout.body")
        #endif
        let shown = pointedDay.flatMap { day in
            grid.blocks.first { $0.month.holds(day) }?.cells.first { $0.day == day }
        } ?? grid.blocks.lazy.flatMap(\.cells).first(where: \.isToday) ?? grid.blocks.last?.cells.last
        Text(shown.map { HistoryGridWords.readout($0, calendar: calendar) } ?? "")
            .font(Tokens.Typography.body)
            .monospacedDigit()
            .foregroundStyle(StoryStyle.supportingInk)
            .lineLimit(1)
            .onReceive(link.$day.removeDuplicates()) { pointedDay = $0 }
    }
}

/// Lays its views out left to right in rows that wrap between whole views,
/// using `HistoryDayGridView.rows`, so a view keeps its own size.
private struct GridFlow: Layout {
    let spacing: CGFloat
    let mostPerRow: Int

    // Layout's default updateCache calls makeCache again when the children
    // change, including a new label, font or zoom.
    func makeCache(subviews: Subviews) -> HistoryGridFlowCache { HistoryGridFlowCache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout HistoryGridFlowCache) -> CGSize {
        plan(fitting: proposal.width, subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout HistoryGridFlowCache) {
        let frames = plan(fitting: bounds.width, subviews, cache: &cache).frames
        for (frame, subview) in zip(frames, subviews) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func plan(fitting width: CGFloat?, _ subviews: Subviews,
                      cache: inout HistoryGridFlowCache) -> HistoryGridFlowCache.Plan {
        cache.plan(fitting: width, spacing: spacing, mostPerRow: mostPerRow) {
            subviews.map { $0.sizeThatFits(.unspecified) }
        }
    }
}

/// SwiftUI tries several widths before placing a flow. A child's natural
/// size is independent of those proposals. Only the wrap points can change.
struct HistoryGridFlowCache {
    struct Plan {
        let frames: [CGRect]
        let size: CGSize
    }

    private var sizes: [CGSize]?
    private var spacing: CGFloat?
    private var mostPerRow: Int?
    private var plans: [CGFloat: Plan] = [:]

    mutating func plan(fitting width: CGFloat?, spacing: CGFloat, mostPerRow: Int,
                       measure: () -> [CGSize]) -> Plan {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("grid.layout")
        defer { HistoryPerformance.end("grid.layout", measurement) }
        #endif
        if self.spacing != spacing || self.mostPerRow != mostPerRow {
            self.spacing = spacing
            self.mostPerRow = mostPerRow
            self.sizes = nil
            plans.removeAll(keepingCapacity: true)
        }
        let width = width ?? .infinity
        if let plan = plans[width] { return plan }
        #if DAYBOOK_VERIFICATION
        HistoryPerformance.count("grid.layout.build")
        #endif
        let sizes: [CGSize]
        if let measured = self.sizes {
            sizes = measured
        } else {
            #if DAYBOOK_VERIFICATION
            let start = HistoryPerformance.begin("grid.measure")
            defer { HistoryPerformance.end("grid.measure", start) }
            #endif
            sizes = measure()
            self.sizes = sizes
        }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for row in HistoryDayGridView.rows(blockWidths: sizes.map(\.width), fitting: width,
                                           gap: spacing, mostPerRow: mostPerRow) {
            var x: CGFloat = 0
            for index in row {
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: sizes[index])
                frames.append(frame)
                x = frame.maxX + spacing
            }
            y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
        }
        let plan = Plan(frames: frames, size: frames.reduce(CGRect.zero) { $0.union($1) }.size)
        // Bound the cache while someone drags the window edge.
        if plans.count >= 4 { plans.removeAll(keepingCapacity: true) }
        plans[width] = plan
        return plan
    }
}
