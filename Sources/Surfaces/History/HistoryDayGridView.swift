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
    private var gap: CGFloat { 3.zoomed }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.month.body")
        #endif
        let lowering = spotlight ?? dimming(pointer: link.span, focus: link.focusedSpan)
        let geometry = HistoryGridGeometry(block: block, cellSize: 12.zoomed, gap: gap)
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            monthName(block)
            HistoryGridPaint(block: block, link: link, geometry: geometry,
                             opacity: HistoryGridOpacity(block.cells.map { lowering.lowers($0.day) ? 0.4 : 1 }))
                .animation(Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion), value: lowering)
                .overlay {
                    // The drawing and its native controls share the same fixed hit rectangles.
                    HistoryGridTargets(geometry: geometry) {
                        ForEach(Array(block.cells.enumerated()), id: \.element.day) { _, cell in dayTarget(cell) }
                    }
                    .onContinuousHover { phase in
                        if case .active(let point) = phase, let index = geometry.index(at: point) {
                            let day = block.cells[index].day
                            if link.day != day { link.day = day }
                        }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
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

    private func dayTarget(_ cell: HistoryGridCell) -> some View {
        let target = Color.clear.contentShape(Rectangle())
        return Group {
            if cell.kind != .toCome {
                Button { onPickDay(cell.day) } label: { target }
                    .buttonStyle(.plain)
            } else {
                target
            }
        }
        .help(HistoryGridWords.readout(cell, calendar: calendar))
    }
}

/// Monday is the first row. Each day's target includes half the gap on all sides.
struct HistoryGridGeometry {
    let block: HistoryGridBlock
    let cellSize: CGFloat
    let gap: CGFloat
    var pitch: CGFloat { cellSize + gap }
    private var weekdays: Int { HistoryDayGridBuilder.weekdayLetters.count }
    var columns: Int { (block.leadingBlanks + block.cells.count + weekdays - 1) / weekdays }
    var size: CGSize { CGSize(width: CGFloat(columns) * pitch, height: CGFloat(weekdays) * pitch) }

    func target(for index: Int) -> CGRect {
        let slot = index + block.leadingBlanks
        return CGRect(x: CGFloat(slot / weekdays) * pitch, y: CGFloat(slot % weekdays) * pitch,
                      width: pitch, height: pitch)
    }

    func index(at point: CGPoint) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        let index = Int(point.x / pitch) * weekdays + Int(point.y / pitch) - block.leadingBlanks
        return block.cells.indices.contains(index) ? index : nil
    }
}

private struct HistoryGridTargets: Layout {
    let geometry: HistoryGridGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        geometry.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, view) in subviews.enumerated() {
            let target = geometry.target(for: index)
            view.place(at: CGPoint(x: bounds.minX + target.minX, y: bounds.minY + target.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(target.size))
        }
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

/// One drawing and one pointer subscription for a month. The buttons lie
/// above this canvas, so focus, menus, help and VoiceOver are native.
private struct HistoryGridPaint: View, Animatable {
    let block: HistoryGridBlock
    let link: HistoryGridLink
    let geometry: HistoryGridGeometry
    var opacity: HistoryGridOpacity
    @State private var pointedDay: Date?
    @Environment(\.colorSchemeContrast) private var contrast
    var animatableData: HistoryGridOpacity {
        get { opacity }
        set { opacity = newValue }
    }

    var body: some View {
        #if DAYBOOK_VERIFICATION
        let _ = HistoryPerformance.count("grid.paint.body")
        #endif
        let shape = RoundedRectangle(cornerRadius: 3.zoomed, style: .continuous)
        let point = pointedDay
        return Canvas { context, _ in
            let alpha = opacity.values[0]
            if alpha < 1, block.cells.indices.allSatisfy({ opacity.values[$0] == alpha }) {
                // Cells do not overlap. A whole faded month can share one layer.
                var faded = context
                faded.opacity = alpha
                faded.drawLayer { paintCells(shape: shape, pointedDay: point, context: $0, applyCellOpacity: false) }
            } else {
                paintCells(shape: shape, pointedDay: point, context: context, applyCellOpacity: true)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(link.$day.map { day in day.flatMap { block.month.holds($0) ? $0 : nil } }
            .removeDuplicates()) { day in
                #if DAYBOOK_VERIFICATION
                if day != pointedDay {
                    if let pointedDay { HistoryPerformance.drawOutline(pointedDay) }
                    if let day { HistoryPerformance.drawOutline(day) }
                }
                #endif
                pointedDay = day
            }
    }

    private func paintCells(shape: RoundedRectangle, pointedDay: Date?, context: GraphicsContext,
                            applyCellOpacity: Bool) {
        for (index, cell) in block.cells.enumerated() {
            let rect = geometry.target(for: index).insetBy(dx: geometry.gap / 2, dy: geometry.gap / 2)
            let pointed = pointedDay == cell.day
            let alpha = applyCellOpacity ? opacity.values[index] : 1
            var ink = context
            ink.opacity = alpha
            if alpha < 1, cell.isToday || (cell.kind != .toCome && (pointed || contrast == .increased)) {
                // Only overlapping fill and outline need to be composited first.
                ink.drawLayer { paint(cell, in: rect, shape: shape, pointed: pointed, context: $0) }
            } else {
                paint(cell, in: rect, shape: shape, pointed: pointed, context: ink)
            }
        }
    }

    private func paint(_ cell: HistoryGridCell, in rect: CGRect, shape: RoundedRectangle, pointed: Bool,
                       context: GraphicsContext) {
        func outline(_ color: Color, width: CGFloat) {
            context.stroke(shape.inset(by: width / 2).path(in: rect), with: .color(color), lineWidth: width)
        }
        switch cell.kind {
        case .toCome:
            outline(FocusRamp.toCome, width: 1) // zoom: fixed, a hairline
        case .recorded(let step):
            context.fill(shape.path(in: rect), with: .color(FocusRamp.fill(step)))
            if step != .none, contrast == .increased {
                outline(Tokens.Colour.line, width: 1) // zoom: fixed, a hairline
            }
        }
        if cell.isToday {
            outline(pointed ? StoryStyle.focus : .primary, width: 1.5.zoomed)
        } else if pointed, cell.kind != .toCome {
            outline(Color.primary.opacity(0.65), width: 1.5.zoomed)
        }
    }
}

/// A month has at most 31 days. Interpolating their opacity together keeps
/// the existing spotlight fade for whole months and partial weeks alike.
private struct HistoryGridOpacity: VectorArithmetic {
    var values: SIMD32<Double>

    init(_ values: [Double]) {
        self.values = .zero
        for (index, value) in values.enumerated() { self.values[index] = value }
    }

    private init(_ values: SIMD32<Double>) { self.values = values }
    static let zero = Self(SIMD32<Double>.zero)
    static func + (lhs: Self, rhs: Self) -> Self { Self(lhs.values + rhs.values) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(lhs.values - rhs.values) }
    mutating func scale(by rhs: Double) { values *= rhs }
    var magnitudeSquared: Double {
        (0..<SIMD32<Double>.scalarCount).reduce(0) { $0 + values[$1] * values[$1] }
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
private struct GridFlow: Layout {
    let spacing: CGFloat
    let mostPerRow: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(fitting: proposal.width, subviews).reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (frame, subview) in zip(frames(fitting: bounds.width, subviews), subviews) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(fitting width: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        #if DAYBOOK_VERIFICATION
        let measurement = HistoryPerformance.begin("grid.layout")
        defer { HistoryPerformance.end("grid.layout", measurement) }
        #endif
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for row in HistoryDayGridView.rows(blockWidths: sizes.map(\.width), fitting: width ?? .infinity,
                                           gap: spacing, mostPerRow: mostPerRow) {
            var x: CGFloat = 0
            for index in row {
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: sizes[index])
                frames.append(frame)
                x = frame.maxX + spacing
            }
            y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
        }
        return frames
    }
}
