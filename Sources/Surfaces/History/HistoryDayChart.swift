import SwiftUI

/// Physical top-left layout, bar segments, batched hatch geometry, and LTR/RTL
/// hit-testing for `HistoryResultChart`. Mirroring happens here once; callers
/// keep the plot in one physical left-to-right coordinate space.
struct HistoryDayChartLayout: Equatable {
    struct BarSegments: Equatable {
        let bar: CGRect
        let primary: CGRect
        let secondary: CGRect

        var hasOutsideHatch: Bool { secondary.height > 0 }
    }

    let count: Int
    let size: CGSize
    let spacing: CGFloat
    let isRTL: Bool
    var minBarHeight: CGFloat = 4
    var emptyBarHeight: CGFloat = 2

    static func spacing(for count: Int, scale: CGFloat = ZoomModel.shared.scale) -> CGFloat {
        count > 240 ? 0 : count > 120 ? 1 : 2 * scale
    }

    var effectiveSpacing: CGFloat {
        guard count > 1, spacing > 0 else { return 0 }
        return spacing * CGFloat(count - 1) < size.width ? spacing : 0
    }

    var slotWidth: CGFloat {
        guard count > 0, size.width > 0 else { return 0 }
        return max(0, (size.width - effectiveSpacing * CGFloat(count - 1)) / CGFloat(count))
    }

    func slotRect(at index: Int) -> CGRect {
        guard index >= 0, index < count, size.width > 0, size.height > 0 else { return .zero }
        let visual = isRTL ? (count - 1 - index) : index
        return CGRect(
            x: CGFloat(visual) * (slotWidth + effectiveSpacing),
            y: 0,
            width: slotWidth,
            height: size.height
        )
    }

    func barSegments(at index: Int, value: HistoryResultChart.Value?, peak: TimeInterval) -> BarSegments {
        let slot = slotRect(at: index)
        guard slot.width > 0, slot.height > 0 else {
            return BarSegments(bar: .zero, primary: .zero, secondary: .zero)
        }
        guard let value, value.total > 0 else {
            let h = min(size.height, emptyBarHeight)
            return BarSegments(
                bar: CGRect(x: slot.minX, y: size.height - h, width: slot.width, height: h),
                primary: .zero,
                secondary: .zero
            )
        }
        let barH = min(size.height, max(minBarHeight, size.height * CGFloat(value.total / max(peak, 1))))
        let barY = size.height - barH
        let primaryH = value.primary > 0 ? barH * CGFloat(value.primary / value.total) : 0
        let secondaryH = value.secondary > 0 ? barH * CGFloat(value.secondary / value.total) : 0
        return BarSegments(
            bar: CGRect(x: slot.minX, y: barY, width: slot.width, height: barH),
            primary: primaryH > 0
                ? CGRect(x: slot.minX, y: size.height - primaryH, width: slot.width, height: primaryH)
                : .zero,
            secondary: secondaryH > 0
                ? CGRect(x: slot.minX, y: barY, width: slot.width, height: secondaryH)
                : .zero
        )
    }

    func index(at point: CGPoint) -> Int? {
        guard count > 0, size.width > 0, size.height > 0,
              point.x >= 0, point.x <= size.width,
              point.y >= 0, point.y <= size.height else {
            return nil
        }
        let step = slotWidth + effectiveSpacing
        guard step > 0 else { return nil }
        let visual = min(count - 1, max(0, Int(floor((point.x + effectiveSpacing / 2) / step))))
        return isRTL ? (count - 1 - visual) : visual
    }

    func positiveDay(at point: CGPoint, in drawing: HistoryResultChart.Drawing) -> Date? {
        guard let idx = index(at: point), idx < drawing.days.count else { return nil }
        let day = drawing.days[idx]
        return (drawing.values[day]?.total ?? 0) > 0 ? day : nil
    }

    static func hatchPath(in rect: CGRect, step: CGFloat) -> Path {
        guard rect.width > 0, rect.height > 0, step > 0 else { return Path() }
        var path = Path()
        var x = -rect.height
        while x <= rect.width {
            path.move(to: CGPoint(x: rect.minX + x, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + x + rect.height, y: rect.minY))
            x += step
        }
        return path
    }

    /// Returns `true` when at least one plot-wide diagonal hatch line
    /// (`x + y = k * step`) passes through `rect`.
    static func plotHatchIntersects(_ rect: CGRect, step: CGFloat) -> Bool {
        guard rect.width > 0, rect.height > 0, step > 0 else { return false }
        let minSum = rect.minX + rect.minY
        let maxSum = rect.maxX + rect.maxY
        return ceil(minSum / step) <= floor(maxSum / step)
    }

    /// Tiny segments between two plot-wide strokes still need a visible stripe.
    static func clippedDiagonalStripe(in rect: CGRect, lineWidth: CGFloat) -> Path {
        guard !rect.isEmpty, lineWidth > 0 else { return Path() }
        let reach = max(rect.width, rect.height)
        var stripe = Path()
        stripe.move(to: CGPoint(x: rect.midX - reach, y: rect.midY + reach))
        stripe.addLine(to: CGPoint(x: rect.midX + reach, y: rect.midY - reach))
        let width = min(lineWidth, (rect.width + rect.height) / 2)
        return stripe.strokedPath(StrokeStyle(lineWidth: width)).intersection(Path(rect))
    }
}

/// Date-identified hover, press/cancel, and keyboard-focus state kept separate
/// from the static canvas so pointer movement never redraws all bars.
struct HistoryDayChartInteraction: Equatable {
    enum ReadoutSource: Equatable { case pointer, keyboard }

    var hoveredDay: Date?
    var focusedDay: Date?
    var readoutSource: ReadoutSource = .pointer
    private(set) var lastHoverPoint: CGPoint?
    private(set) var pressOriginDay: Date?
    private(set) var isPressInside = false
    private(set) var pressCycleActive = false
    private var pressCancelled = false

    var activePressedDay: Date? { isPressInside ? pressOriginDay : nil }

    var readoutDay: Date? {
        if let pressed = activePressedDay { return pressed }
        return readoutSource == .keyboard ? (focusedDay ?? hoveredDay) : (hoveredDay ?? focusedDay)
    }

    mutating func updateHover(_ day: Date?, point: CGPoint? = nil) {
        lastHoverPoint = point
        guard hoveredDay != day else { return }
        hoveredDay = day
        if day != nil { readoutSource = .pointer }
    }

    mutating func updatePress(startDay: Date?, currentDay: Date?) {
        if !pressCycleActive {
            pressCycleActive = true
            pressCancelled = false
            pressOriginDay = startDay
            isPressInside = (startDay != nil && currentDay == startDay)
            if startDay != nil { readoutSource = .pointer }
        } else if !pressCancelled {
            isPressInside = (pressOriginDay != nil && currentDay == pressOriginDay)
        }
    }

    mutating func endPress(currentDay: Date?) -> Date? {
        let picked = (!pressCancelled && pressOriginDay != nil && currentDay == pressOriginDay)
            ? pressOriginDay
            : nil
        clearPressCycle()
        return picked
    }

    mutating func cancelPress() {
        if pressCycleActive { pressCancelled = true }
        pressOriginDay = nil
        isPressInside = false
    }

    /// Resets an interrupted drag whose gesture ended without firing `onEnded`.
    mutating func clearPressCycle() {
        pressCycleActive = false
        pressCancelled = false
        pressOriginDay = nil
        isPressInside = false
    }

    mutating func setKeyboardFocused(_ focused: Bool, in drawing: HistoryResultChart.Drawing) {
        guard focused else {
            focusedDay = nil
            return
        }
        if focusedDay.flatMap({ drawing.positiveValue(for: $0) }) == nil {
            focusedDay = drawing.positiveDays.last
        }
        if focusedDay != nil { readoutSource = .keyboard }
    }

    @discardableResult
    mutating func stepFocus(
        visualDirection: Int,
        in drawing: HistoryResultChart.Drawing,
        isRTL: Bool
    ) -> Date? {
        let positives = drawing.positiveDays
        guard !positives.isEmpty else {
            focusedDay = nil
            return nil
        }
        let delta = isRTL ? -visualDirection : visualDirection
        if let current = focusedDay, let pos = positives.firstIndex(of: current) {
            focusedDay = positives[min(positives.count - 1, max(0, pos + delta))]
        } else {
            focusedDay = delta > 0 ? positives.first : positives.last
        }
        readoutSource = .keyboard
        return focusedDay
    }

    @discardableResult
    mutating func focusBoundary(leading: Bool, in drawing: HistoryResultChart.Drawing) -> Date? {
        focusedDay = leading ? drawing.positiveDays.first : drawing.positiveDays.last
        if focusedDay != nil { readoutSource = .keyboard }
        return focusedDay
    }

    /// Consumes Return/Space whenever the plot owns focus — even with no
    /// selected day — so activation never bubbles to a parent History handler.
    func activateFocusedDay(
        isPlotFocused: Bool,
        in drawing: HistoryResultChart.Drawing
    ) -> (picked: Date?, handled: Bool) {
        guard isPlotFocused else { return (nil, false) }
        if let focused = focusedDay, drawing.positiveValue(for: focused) != nil {
            return (focused, true)
        }
        return (nil, true)
    }

    /// A new total keeps its press. Moving the slot or removing the value cancels it.
    mutating func reconcile(
        with drawing: HistoryResultChart.Drawing,
        slotsChanged: Bool,
        layout: HistoryDayChartLayout? = nil
    ) {
        if let day = pressOriginDay, slotsChanged || drawing.positiveValue(for: day) == nil {
            cancelPress()
        }
        if let focused = focusedDay, drawing.positiveValue(for: focused) == nil {
            focusedDay = nil
        }
        if let point = lastHoverPoint, let layout {
            hoveredDay = layout.positiveDay(at: point, in: drawing)
        } else if slotsChanged {
            hoveredDay = nil
        } else if let hovered = hoveredDay, drawing.positiveValue(for: hovered) == nil {
            hoveredDay = nil
        }
    }
}

/// One bar per day from the first day on record to the last day searched,
/// today when the search names no period. The highest bar's figure stands over
/// the chart, so a height can be read as a time. A day with a
/// figure can be clicked: a search brings it into view below, the overview
/// opens it. Every bar is one ink.
struct HistoryResultChart: View {
    struct Value: Equatable {
        let primary: TimeInterval
        let secondary: TimeInterval
        var total: TimeInterval { primary + secondary }
    }

    let firstDay: Date
    let today: Date
    let values: [Date: Value]
    let isLens: Bool
    var appBundleID: String?
    var calendar: Calendar = .current
    var searchedSpan: DateInterval?
    let onPick: (Date) -> Void

    static var height: CGFloat { 64.zoomed }
    static let maximumDays = 1_000

    /// The newest `maximumDays` days, oldest first. Each step uses the day's
    /// real end so DST transitions keep exact midnight identity.
    private var days: [Date] {
        let end = calendar.startOfDay(for: lastDay)
        let earliest = calendar.date(byAdding: .day, value: -(Self.maximumDays - 1), to: end) ?? end
        var cursor = calendar.startOfDay(for: max(firstDay, earliest))
        var result: [Date] = []
        while cursor <= end, result.count < Self.maximumDays {
            result.append(cursor)
            guard let next = calendar.dateInterval(of: .day, for: cursor)?.end else { break }
            cursor = calendar.startOfDay(for: next)
        }
        return result
    }

    struct Drawing: Equatable {
        let days: [Date]
        let values: [Date: Value]
        let peak: TimeInterval
        let scale: String?
        let positiveDays: [Date]
        let indexByDay: [Date: Int]

        init(days: [Date], values: [Date: Value], peak: TimeInterval, scale: String?) {
            self.days = days
            self.values = values
            self.peak = peak
            self.scale = scale
            var positives: [Date] = []
            var indices: [Date: Int] = Dictionary(minimumCapacity: days.count)
            for (index, day) in days.enumerated() {
                indices[day] = index
                if (values[day]?.total ?? 0) > 0 {
                    positives.append(day)
                }
            }
            self.positiveDays = positives
            self.indexByDay = indices
        }

        func positiveValue(for day: Date) -> Value? {
            guard indexByDay[day] != nil, let value = values[day], value.total > 0 else { return nil }
            return value
        }

        static func == (lhs: Drawing, rhs: Drawing) -> Bool {
            lhs.days == rhs.days
                && lhs.values == rhs.values
                && lhs.peak == rhs.peak
                && lhs.scale == rhs.scale
        }
    }

    var drawing: Drawing {
        let days = self.days
        var drawn: [Date: Value] = [:]
        for day in days { drawn[day] = values[day] }
        return Drawing(
            days: days,
            values: drawn,
            peak: max(drawn.values.map(\.total).max() ?? 0, 1),
            scale: Self.scaleLabel(drawn)
        )
    }

    private var lastDay: Date { Self.lastDay(firstDay: firstDay, today: today, searched: searchedSpan) }

    static func lastDay(firstDay: Date, today: Date, searched: DateInterval?) -> Date {
        guard let searched else { return today }
        return min(today, max(firstDay, searched.end.addingTimeInterval(-1)))
    }

    static func scaleLabel(_ values: [Date: Value]) -> String? {
        guard let most = values.values.map(\.total).max(), most > 0 else { return nil }
        return "Most \(HistorySessionRow.figure(most))"
    }

    static func tooltip(for day: Date, value: Value, isLens: Bool, timeZone: TimeZone) -> String {
        let dayLabel = DateFormats.shortDay(day, in: timeZone)
        let total = Tokens.preciseDuration(value.total)
        guard isLens else { return "\(dayLabel) · \(total) · click to jump to day" }
        let detail: String
        if value.primary > 0 && value.secondary > 0 {
            detail = " (\(Tokens.preciseDuration(value.primary)) in session, \(Tokens.preciseDuration(value.secondary)) outside)"
        } else if value.primary > 0 {
            detail = " (in session)"
        } else {
            detail = " (outside sessions)"
        }
        return "\(dayLabel) · \(total)\(detail) · click to jump to day"
    }

    static func readout(for day: Date, value: Value, timeZone: TimeZone) -> String {
        "\(DateFormats.shortDay(day, in: timeZone)) · \(Tokens.preciseDuration(value.total))"
    }

    static func spokenSummary(_ values: [Date: Value], timeZone: TimeZone = .current) -> String {
        let used = values.filter { $0.value.total > 0 }
        guard let best = used.max(by: { $0.value.total < $1.value.total }) else {
            return "nothing recorded"
        }
        let count = used.count == 1 ? "1 day" : "\(used.count) days"
        return "\(count), the most on \(DateFormats.longDate(best.key, in: timeZone)), "
            + Tokens.duration(best.value.total)
    }

    static func accessibilityDayLabel(
        for day: Date,
        value: Value,
        timeZone: TimeZone = .current
    ) -> String {
        DurationText.spoken(in: "\(DateFormats.longDate(day, in: timeZone)), " + Tokens.duration(value.total))
    }

    private func axisLabel(_ day: Date) -> String {
        calendar.isDate(day, inSameDayAs: today) ? "Today" : DateFormats.dayMonth(day, in: calendar.timeZone)
    }

    var body: some View {
        let drawing = self.drawing
        let timeZone = calendar.timeZone
        HistoryDayChartPlotCard(
            drawing: drawing,
            leadingAxis: DateFormats.dayMonth(drawing.days.first ?? firstDay, in: timeZone),
            trailingAxis: axisLabel(drawing.days.last ?? lastDay),
            singleAxis: axisLabel(drawing.days.first ?? lastDay),
            isLens: isLens,
            timeZone: timeZone,
            onPick: onPick
        )
        .padding(StoryStyle.tileInsets)
        .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StoryStyle.tileRadius, style: .continuous)
                .strokeBorder(Tokens.Colour.line, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Each day")
        .accessibilityValue(DurationText.spoken(in: Self.spokenSummary(drawing.values, timeZone: timeZone)))
        .accessibilityChildren {
            ForEach(drawing.positiveDays, id: \.self) { day in
                if let value = drawing.values[day] {
                    Button(Self.accessibilityDayLabel(for: day, value: value, timeZone: timeZone)) { onPick(day) }
                }
            }
        }
    }
}

/// Hosts header readout, static canvas, and narrow interactive overlay so
/// hover/press never re-evaluates `HistoryResultChart.drawing` or redraws all bars.
private struct HistoryDayChartPlotCard: View {
    let drawing: HistoryResultChart.Drawing
    let leadingAxis: String
    let trailingAxis: String
    let singleAxis: String
    let isLens: Bool
    let timeZone: TimeZone
    let onPick: (Date) -> Void

    @State private var interaction = HistoryDayChartInteraction()
    @State private var plotSize: CGSize = .zero
    @GestureState private var isDragging = false
    @FocusState private var isPlotFocused: Bool
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeReadout: String? {
        guard let day = interaction.readoutDay, let value = drawing.positiveValue(for: day) else { return nil }
        return HistoryResultChart.readout(for: day, value: value, timeZone: timeZone)
    }

    private var hoveredTooltip: String {
        guard let day = interaction.hoveredDay, let value = drawing.positiveValue(for: day) else { return "" }
        return HistoryResultChart.tooltip(for: day, value: value, isLens: isLens, timeZone: timeZone)
    }

    private func layout(for size: CGSize, isRTL: Bool) -> HistoryDayChartLayout {
        HistoryDayChartLayout(
            count: drawing.days.count,
            size: size,
            spacing: HistoryDayChartLayout.spacing(for: drawing.days.count),
            isRTL: isRTL,
            minBarHeight: 4.zoomed,
            emptyBarHeight: 2.zoomed
        )
    }

    var body: some View {
        let isRTL = layoutDirection == .rightToLeft
        let isOLED = OLEDAppearanceModel.shared.isOLED
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text("Each day")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .layoutPriority(1)
                if let activeReadout {
                    Text(durations: activeReadout)
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: Tokens.Space.s)
                if let scale = drawing.scale {
                    Text(durations: scale)
                        .font(Tokens.Typography.body.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            // One physical left-to-right coordinate space for both static canvas
            // and overlay; RTL mirroring is applied once in `HistoryDayChartLayout`.
            ZStack {
                HistoryDayChartStaticCanvas(
                    drawing: drawing,
                    zoomPercent: ZoomModel.shared.percent,
                    isRTL: isRTL,
                    isOLED: isOLED,
                    colorScheme: colorScheme,
                    contrast: contrast
                )
                .equatable()
                interactiveOverlay(isRTL: isRTL, isOLED: isOLED)
            }
            .environment(\.layoutDirection, .leftToRight)
            .frame(height: HistoryResultChart.height, alignment: .bottom)
            HStack {
                if drawing.days.count <= 1 {
                    Spacer(minLength: 0)
                    Text(singleAxis)
                    Spacer(minLength: 0)
                } else {
                    Text(leadingAxis)
                    Spacer(minLength: Tokens.Space.s)
                    Text(trailingAxis)
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            if isLens {
                HStack(spacing: Tokens.Space.m) {
                    swatch("In a session") { Tokens.Palette.appUse }
                    swatch("Outside sessions") {
                        ZStack {
                            HatchFill()
                            Tokens.Palette.appUse.opacity(0.42)
                        }
                    }
                }
            }
        }
    }

    private func interactiveOverlay(isRTL: Bool, isOLED: Bool) -> some View {
        let cornerRadius = 2.zoomed
        let minBarHeight = 4.zoomed
        let slotShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return GeometryReader { proxy in
            let currentLayout = layout(for: proxy.size, isRTL: isRTL)
            let pointerDay = interaction.activePressedDay ?? interaction.hoveredDay
            let isPressed = interaction.activePressedDay != nil
            let focusedDay = isPlotFocused ? interaction.focusedDay : nil

            ZStack(alignment: .topLeading) {
                Color.clear
                if let pointerDay,
                   let idx = drawing.indexByDay[pointerDay],
                   let value = drawing.positiveValue(for: pointerDay) {
                    let slot = currentLayout.slotRect(at: idx)
                    let bar = currentLayout.barSegments(at: idx, value: value, peak: drawing.peak).bar
                    slotShape
                        .fill(Tokens.Colour.hover)
                        .overlay {
                            if contrast == .increased && focusedDay != pointerDay {
                                slotShape.strokeBorder(Tokens.Colour.line, lineWidth: 1)
                            }
                        }
                        .frame(width: slot.width, height: slot.height)
                        .offset(x: slot.minX, y: slot.minY)
                        .animation(
                            Tokens.Motion.animation(Tokens.Motion.hover, reduceMotion: reduceMotion),
                            value: pointerDay
                        )
                    // 40% card wash matches `StoryPressStyle` 0.6 opacity on solid and hatched bars alike.
                    slotShape
                        .fill(isPressed ? StoryStyle.card.opacity(0.4) : Color.white.opacity(0.06))
                        .frame(width: bar.width, height: bar.height)
                        .scaleEffect(isPressed && !reduceMotion ? 0.985 : 1, anchor: .bottom)
                        .animation(
                            Tokens.Motion.animation(
                                isPressed ? Tokens.Motion.press : Tokens.Motion.release,
                                reduceMotion: reduceMotion
                            ),
                            value: isPressed
                        )
                        .offset(x: bar.minX, y: bar.minY)
                }
                if let focusedDay,
                   let idx = drawing.indexByDay[focusedDay],
                   drawing.positiveValue(for: focusedDay) != nil {
                    let slot = currentLayout.slotRect(at: idx)
                    let ringWidth = max(slot.width, minBarHeight)
                    let ringX = max(0, min(proxy.size.width - ringWidth, slot.midX - ringWidth / 2))
                    if focusedDay != pointerDay {
                        slotShape
                            .fill(Tokens.Colour.hover)
                            .frame(width: slot.width, height: slot.height)
                            .offset(x: slot.minX, y: slot.minY)
                    }
                    slotShape
                        .strokeBorder(
                            isOLED ? Color.white.opacity(0.45) : Color(nsColor: .keyboardFocusIndicatorColor),
                            lineWidth: isOLED ? 2.zoomed : 2.5.zoomed
                        )
                        .frame(width: ringWidth, height: slot.height)
                        .offset(x: ringX, y: slot.minY)
                }
            }
            .contentShape(Rectangle())
            .onAppear { plotSize = proxy.size }
            .onChange(of: proxy.size) { _, newSize in
                plotSize = newSize
                let updated = layout(for: newSize, isRTL: isRTL)
                interaction.reconcile(with: drawing, slotsChanged: true, layout: updated)
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    interaction.updateHover(currentLayout.positiveDay(at: point, in: drawing), point: point)
                case .ended:
                    interaction.updateHover(nil, point: nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { gesture in
                        interaction.updatePress(
                            startDay: currentLayout.positiveDay(at: gesture.startLocation, in: drawing),
                            currentDay: currentLayout.positiveDay(at: gesture.location, in: drawing)
                        )
                    }
                    .onEnded { gesture in
                        let current = currentLayout.positiveDay(at: gesture.location, in: drawing)
                        if let picked = interaction.endPress(currentDay: current) {
                            onPick(picked)
                        }
                    }
            )
        }
        .help(hoveredTooltip)
        .focusable(!drawing.positiveDays.isEmpty)
        .focusEffectDisabled()
        .focused($isPlotFocused)
        .keyboardFocusRing(isPlotFocused && interaction.focusedDay == nil, cornerRadius: cornerRadius)
        .onKeyPress(.leftArrow) {
            interaction.stepFocus(visualDirection: -1, in: drawing, isRTL: isRTL) != nil ? .handled : .ignored
        }
        .onKeyPress(.rightArrow) {
            interaction.stepFocus(visualDirection: 1, in: drawing, isRTL: isRTL) != nil ? .handled : .ignored
        }
        .onKeyPress(.home) {
            interaction.focusBoundary(leading: true, in: drawing) != nil ? .handled : .ignored
        }
        .onKeyPress(.end) {
            interaction.focusBoundary(leading: false, in: drawing) != nil ? .handled : .ignored
        }
        .onKeyPress(.return) { activateFocusedDay() }
        .onKeyPress(.space) { activateFocusedDay() }
        .onKeyPress(.escape) {
            if interaction.pressCycleActive {
                interaction.cancelPress()
                return .handled
            }
            guard interaction.focusedDay != nil else { return .ignored }
            interaction.focusedDay = nil
            return .handled
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging && interaction.pressCycleActive {
                interaction.clearPressCycle()
            }
        }
        .onChange(of: isPlotFocused) { _, focused in
            interaction.setKeyboardFocused(focused, in: drawing)
        }
        .onChange(of: drawing) { oldDrawing, newDrawing in
            let currentLayout = plotSize.width > 0 ? layout(for: plotSize, isRTL: isRTL) : nil
            interaction.reconcile(
                with: newDrawing,
                slotsChanged: oldDrawing.days != newDrawing.days,
                layout: currentLayout
            )
        }
        .onChange(of: isRTL) { _, nextRTL in
            let currentLayout = plotSize.width > 0 ? layout(for: plotSize, isRTL: nextRTL) : nil
            interaction.reconcile(with: drawing, slotsChanged: true, layout: currentLayout)
        }
        .onDisappear { interaction = HistoryDayChartInteraction() }
    }

    private func activateFocusedDay() -> KeyPress.Result {
        let action = interaction.activateFocusedDay(isPlotFocused: isPlotFocused, in: drawing)
        if let day = action.picked {
            onPick(day)
        }
        return action.handled ? .handled : .ignored
    }

    private func swatch<Fill: View>(_ label: String, @ViewBuilder fill: () -> Fill) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            fill()
                .frame(width: 9.zoomed, height: 9.zoomed)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.bar, style: .continuous))
            Text(label)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
        }
    }
}

/// Static single-canvas bar renderer. Batches blank marks, solid bars, and all
/// outside-session hatch stripes in one pass (no per-bar context copies).
private struct HistoryDayChartStaticCanvas: View, Equatable {
    let drawing: HistoryResultChart.Drawing
    let zoomPercent: Int
    let isRTL: Bool
    let isOLED: Bool
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    var body: some View {
        let spacing = HistoryDayChartLayout.spacing(for: drawing.days.count)
        let cornerRadius = 2.zoomed
        let minBarHeight = 4.zoomed
        let emptyBarHeight = 2.zoomed
        let hatchStep = 4.zoomed
        let hatchLineWidth = 1.5.zoomed

        Canvas { context, size in
            let layout = HistoryDayChartLayout(
                count: drawing.days.count,
                size: size,
                spacing: spacing,
                isRTL: isRTL,
                minBarHeight: minBarHeight,
                emptyBarHeight: emptyBarHeight
            )
            var emptyPath = Path()
            var solidPath = Path()
            var hatchedClip = Path()
            var outsideRects = Path()
            var fallbackStripes = Path()
            var mixedPrimary = Path()

            for (index, day) in drawing.days.enumerated() {
                let value = drawing.values[day]
                let segments = layout.barSegments(at: index, value: value, peak: drawing.peak)
                guard segments.bar.width > 0, segments.bar.height > 0 else { continue }
                if let value, value.total > 0 {
                    let rounded = Path(roundedRect: segments.bar, cornerRadius: cornerRadius, style: .continuous)
                    if segments.hasOutsideHatch {
                        hatchedClip.addPath(rounded)
                        outsideRects.addRect(segments.secondary)
                        if !HistoryDayChartLayout.plotHatchIntersects(segments.secondary, step: hatchStep) {
                            fallbackStripes.addPath(
                                HistoryDayChartLayout.clippedDiagonalStripe(
                                    in: segments.secondary,
                                    lineWidth: hatchLineWidth
                                )
                            )
                        }
                        if segments.primary.height > 0 {
                            mixedPrimary.addRect(segments.primary)
                        }
                    } else {
                        solidPath.addPath(rounded)
                    }
                } else {
                    emptyPath.addPath(Path(roundedRect: segments.bar, cornerRadius: 1, style: .continuous))
                }
            }

            if !emptyPath.isEmpty {
                context.fill(emptyPath, with: .color(StoryStyle.line))
            }
            if !solidPath.isEmpty {
                context.fill(solidPath, with: .color(Tokens.Palette.appUse))
            }
            if !outsideRects.isEmpty {
                context.drawLayer { layer in
                    layer.clip(to: hatchedClip)
                    layer.fill(outsideRects, with: .color(StoryStyle.card))
                    layer.drawLayer { hatch in
                        hatch.clip(to: outsideRects)
                        hatch.stroke(
                            HistoryDayChartLayout.hatchPath(in: CGRect(origin: .zero, size: size), step: hatchStep),
                            with: .color(StoryStyle.macHatch),
                            lineWidth: hatchLineWidth
                        )
                        if !fallbackStripes.isEmpty {
                            hatch.fill(fallbackStripes, with: .color(StoryStyle.macHatch))
                        }
                    }
                    layer.fill(outsideRects, with: .color(Tokens.Palette.appUse.opacity(0.42)))
                    if !mixedPrimary.isEmpty {
                        layer.fill(mixedPrimary, with: .color(Tokens.Palette.appUse))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
