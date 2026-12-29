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
        let columns = (block.leadingBlanks + block.cells.count + 6) / 7
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            monthName(block)
            HStack(alignment: .top, spacing: 0) {
                ForEach(0..<columns, id: \.self) { column in
                    VStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { row in
                            let index = column * 7 + row - block.leadingBlanks
                            if block.cells.indices.contains(index) {
                                dayCell(block.cells[index], lowering: lowering)
                            } else {
                                Color.clear.frame(width: hitSize, height: hitSize)
                            }
                        }
                    }
                }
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
                if let day = link.day, block.month.contains(day) { link.day = nil }
            }
        }
        .onReceive(link.$span.combineLatest(link.$focusedSpan)
            .map { dimming(pointer: $0.0, focus: $0.1) }.removeDuplicates()) { spotlight = $0 }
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
            HistoryGridOutline(cell: cell, link: link)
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

/// Only the old and new cells need to change their outlines on a pointer move.
private struct HistoryGridOutline: View {
    let cell: HistoryGridCell
    let link: HistoryGridLink
    @State private var hovered = false

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.drawOutline(cell.day)
        #endif
        let ink: Color
        if cell.isToday {
            ink = hovered ? StoryStyle.focus : .primary
        } else if hovered, cell.kind != .toCome {
            ink = Color.primary.opacity(0.65)
        } else {
            ink = .clear
        }
        return RoundedRectangle(cornerRadius: 3.zoomed, style: .continuous)
            .strokeBorder(ink, lineWidth: 1.5.zoomed)
            .onReceive(link.$day.map { $0 == cell.day }.removeDuplicates()) { hovered = $0 }
            .allowsHitTesting(false)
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
        let cells = grid.blocks.flatMap(\.cells)
        let shown = pointedDay.flatMap { day in cells.first { $0.day == day } }
            ?? cells.first(where: \.isToday) ?? cells.last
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
struct GridFlow: Layout {
    let spacing: CGFloat
    let mostPerRow: Int

    struct Cache {
        let spacing: CGFloat
        let mostPerRow: Int
        let sizes: [CGSize]
        var framesByWidth: [CGFloat: [CGRect]] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("grid.measure")
        defer { HistoryPerformance.end("grid.measure", measurement) }
        #endif
        return Cache(spacing: spacing, mostPerRow: mostPerRow, sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        placement(fitting: proposal.width, subviews: subviews, cache: &cache)
            .reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let frames = placement(fitting: bounds.width, subviews: subviews, cache: &cache)
        for (frame, subview) in zip(frames, subviews) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func placement(fitting width: CGFloat?, subviews: Subviews, cache: inout Cache) -> [CGRect] {
        if cache.spacing != spacing || cache.mostPerRow != mostPerRow {
            updateCache(&cache, subviews: subviews)
        }
        return frames(fitting: width, cache: &cache)
    }

    func frames(fitting proposal: CGFloat?, cache: inout Cache) -> [CGRect] {
        let width = proposal ?? .infinity
        if let frames = cache.framesByWidth[width] { return frames }
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("grid.layout")
        defer { HistoryPerformance.end("grid.layout", measurement) }
        #endif
        let sizes = cache.sizes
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
        if cache.framesByWidth.count == 8 { cache.framesByWidth.removeAll(keepingCapacity: true) }
        cache.framesByWidth[width] = frames
        return frames
    }
}
