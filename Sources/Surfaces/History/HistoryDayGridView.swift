import Combine
import SwiftUI

/// History's first view: a block of day cells per month, each shaded by the
/// focus it held, then a legend and a one-line readout of the day pointed at.
/// Pointing at a month, or at a row of the tree, lowers the days outside it.
struct HistoryDayGridView: View {
    let grid: HistoryDayGrid
    let link: HistoryGridLink
    let focusedSpan: DateInterval?       // the row keyboard focus is on
    let onPickDay: (Date) -> Void
    /// Nil when a month's name opens nothing, so the name is no click target.
    let onPickMonth: ((DateInterval) -> Void)?
    /// Names days in the zone the grid was built in.
    let calendar: Calendar

    static let mostPerRow = 6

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
        guard let span else { return false }
        let inside = { (date: Date) in date >= span.start && date < span.end }
        guard !inside(day) else { return false }
        return grid.blocks.contains { $0.cells.contains { inside($0.day) } }
    }

    /// The days a block offers as buttons: every recorded day, none to come.
    static func recordedCells(_ block: HistoryGridBlock) -> [HistoryGridCell] {
        block.cells.filter { $0.kind != .toCome }
    }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.body")
        let _ = HistoryPerformance.capture(link)
        #endif
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .top, spacing: gap) {
                weekdayLetters
                GridFlow(spacing: blockGap, mostPerRow: Self.mostPerRow) {
                    ForEach(grid.blocks) { block in
                        HistoryGridMonth(block: block, grid: grid, link: link, focusedSpan: focusedSpan,
                                         calendar: calendar, onPickDay: onPickDay, onPickMonth: onPickMonth)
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

/// A month only redraws when the spotlight changes which of its days are dimmed.
/// Moving the pointer among cells uses the outlines and readout below.
private struct HistoryGridMonth: View {
    let block: HistoryGridBlock
    let grid: HistoryDayGrid
    let link: HistoryGridLink
    let focusedSpan: DateInterval?
    let calendar: Calendar
    let onPickDay: (Date) -> Void
    let onPickMonth: ((DateInterval) -> Void)?

    @State private var spotlight: HistoryGridDimming?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var cellSize: CGFloat { 12.zoomed }
    private var gap: CGFloat { 3.zoomed }
    /// A day answers over half the gap on each side too.
    private var hitSize: CGFloat { cellSize + gap }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.month.body")
        #endif
        let lowering = spotlight ?? dimming(pointer: link.span, focus: link.focusedSpan)
        let days = HistoryGridDays(leadingBlanks: block.leadingBlanks, hitSize: hitSize)
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            monthName(block)
            days {
                ForEach(block.cells, id: \.day) { cell in dayCell(cell, lowering: lowering) }
            }
            .overlay(alignment: .topLeading) {
                HistoryGridOutlines(block: block, link: link, days: days, cellSize: cellSize, lowering: lowering)
            }
            // The outer half gaps lie outside the block, so nothing moves.
            .padding(-gap / 2)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                link.span = block.month
            } else {
                if link.span == block.month { link.span = nil }
                if let day = link.day, block.month.holds(day) { link.day = nil }
            }
        }
        .onReceive(link.$span.combineLatest(link.$focusedSpan)
            .map { dimming(pointer: $0.0, focus: $0.1) }.removeDuplicates()) { next in
                // The initial publication usually matches the first drawing.
                if next != (spotlight ?? lowering) { spotlight = next }
            }
        .onChange(of: grid) { spotlight = dimming(pointer: link.span, focus: link.focusedSpan) }
        .onChange(of: focusedSpan) { spotlight = dimming(pointer: link.span, focus: link.focusedSpan) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HistoryGridWords.blockLabel(block, calendar: calendar))
        .accessibilityValue(HistoryGridWords.blockValue(block))
        .accessibilityChildren {
            if let onPickMonth {
                Button("Open \(HistoryGridWords.blockLabel(block, calendar: calendar))") {
                    onPickMonth(block.month)
                }
            }
            ForEach(HistoryDayGridView.recordedCells(block), id: \.day) { cell in
                Button(HistoryGridWords.spokenDay(cell, calendar: calendar)) { onPickDay(cell.day) }
            }
        }
    }

    private func dimming(pointer: DateInterval?, focus: DateInterval?) -> HistoryGridDimming {
        HistoryGridDimming(span: pointer ?? focus ?? focusedSpan, block: block, grid: grid)
    }

    /// A click target only when `onPickMonth` has somewhere to go.
    @ViewBuilder private func monthName(_ block: HistoryGridBlock) -> some View {
        let label = Text(HistoryGridWords.monthLabel(block, calendar: calendar))
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
        if let onPickMonth {
            let fullName = HistoryGridWords.blockLabel(block, calendar: calendar)
            Button { onPickMonth(block.month) } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.mark))
            .help("Open \(fullName)")
            .accessibilityLabel("Open \(fullName)")
        } else {
            label
        }
    }

    private func dayCell(_ cell: HistoryGridCell, lowering: HistoryGridDimming) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3.zoomed, style: .continuous)
        let dimmed = lowering.lowers(cell.day)
        let readout = HistoryGridWords.readout(cell, calendar: calendar)
        let tile = ZStack {
            switch cell.kind {
            case .toCome:
                shape.strokeBorder(FocusRamp.toCome, lineWidth: 1) // zoom: fixed, a hairline
            case .recorded(let step):
                shape.fill(FocusRamp.fill(step))
                if step != .none, contrast == .increased {
                    shape.strokeBorder(Tokens.Colour.line, lineWidth: 1) // zoom: fixed, a hairline
                }
            }
        }
        .frame(width: cellSize, height: cellSize)
        .opacity(dimmed ? 0.4 : 1)
        .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion), value: dimmed)
        .frame(width: hitSize, height: hitSize)
        .contentShape(Rectangle())
        return Group {
            if cell.kind != .toCome {
                Button { onPickDay(cell.day) } label: { tile }
                    .buttonStyle(.plain)
            } else {
                tile
            }
        }
        // Leaving a cell keeps it in the readout until the pointer leaves the
        // month, so crossing a blank corner does not flicker.
        .onHover { inside in if inside { link.day = cell.day } }
        .help(readout)
    }
}

private enum HistoryGridDimming: Equatable {
    case clear, dimmed, partial(DateInterval)

    init(span: DateInterval?, block: HistoryGridBlock, grid: HistoryDayGrid) {
        guard let span, grid.blocks.contains(where: { $0.cells.contains { span.holds($0.day) } }) else {
            self = .clear
            return
        }
        if block.cells.allSatisfy({ span.holds($0.day) }) {
            self = .clear
        } else if block.cells.contains(where: { span.holds($0.day) }) {
            self = .partial(span)
        } else {
            self = .dimmed
        }
    }

    func lowers(_ day: Date) -> Bool {
        switch self {
        case .clear: return false
        case .dimmed: return true
        case .partial(let span): return !span.holds(day)
        }
    }
}

/// Each button occupies one square, including half the gap on each side.
/// Sizing a month needs no measurements of its buttons or placeholder views.
struct HistoryGridDays: Layout {
    let leadingBlanks: Int
    let hitSize: CGFloat

    func size(count: Int) -> CGSize {
        CGSize(width: CGFloat((leadingBlanks + count + 6) / 7) * hitSize, height: hitSize * 7)
    }

    func origin(at index: Int) -> CGPoint {
        let slot = leadingBlanks + index
        return CGPoint(x: CGFloat(slot / 7) * hitSize, y: CGFloat(slot % 7) * hitSize)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size(count: subviews.count)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let square = ProposedViewSize(width: hitSize, height: hitSize)
        for index in subviews.indices {
            let point = origin(at: index)
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: square)
        }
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
        return HistoryGridOutline(day: day, ink: ink, cellSize: cellSize, dimmed: lowering.lowers(day))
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
