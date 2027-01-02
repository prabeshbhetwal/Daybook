import SwiftUI

/// The day in eight 3-hour columns: solid app-use blue for focus, stripes of
/// the same blue for other app use, the leading app's icon underneath, and an
/// dashed outline for hours still to come, with solid outlines for meetings.
/// What it means is behind the tile's info
/// mark; the headline above it says when focus peaked.
struct TimeOfDayChart: View {
    let blocks: [RhythmBlock]
    var bestHours: WorkPatterns.FocusWindow?
    var meetingSeconds: [Date: TimeInterval] = [:]
    var height: CGFloat = 60.zoomed
    /// The chart's width, measured, so the icons appear only where they fit.
    @State private var width: CGFloat = 0
    /// Narrow enough that eight columns still hold an app icon in a rail card.
    private static var gap: CGFloat { 6.zoomed }

    var body: some View {
        let scale = Self.scaleMaximum(blocks, meetingSeconds: meetingSeconds)
        let hasMeetings = blocks.contains { meetingSeconds[$0.id] != nil }
        return VStack(spacing: Tokens.Space.xs) {
            // What a full-height column stands for.
            if let label = Self.scaleLabel(blocks, meetingSeconds: meetingSeconds) {
                Text(label)
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .bottom, spacing: Self.gap) {
                ForEach(blocks) { block in
                    let meetings = meetingSeconds[block.id] ?? 0
                    column(block, meetings: meetings, scale: scale)
                        .timingTip(Self.range(block), Self.readout(block, meetings: meetings))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(DurationText.spoken(in: Self.detail(block, meetings: meetings)))
                }
            }
            .frame(height: height, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Tokens.Colour.line).frame(height: 1) } // zoom: fixed
            if showsIcons {
                HStack(spacing: Self.gap) {
                    ForEach(blocks) { block in
                        Group {
                            if block.seconds > 0, let bundleID = block.topBundleID {
                                AppIcon(bundleID: bundleID, size: AppMarkLayout.iconPoints.zoomed,
                                        appName: block.topAppName ?? "")
                            } else {
                                Color.clear
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: AppMarkLayout.iconPoints.zoomed)
                        .contentShape(Rectangle())
                        .timingTip(Self.range(block), Self.readout(block, meetings: meetingSeconds[block.id] ?? 0))
                    }
                }
                .accessibilityHidden(true)
            }
            HStack(spacing: Self.gap) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    Color.clear.frame(height: 14.zoomed).overlay(alignment: .leading) {
                        if index % 2 == 0 {
                            Text(DateFormats.hourLabel(block.start)).fixedSize()
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if index == blocks.count - 1 {
                            Text(DateFormats.hourLabel(block.end)).fixedSize()
                        }
                    }
                }
            }
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
            if let bestHours, let band = Self.bestHoursBand(bestHours) {
                bestHoursBracket(band, window: bestHours)
                HStack(spacing: Tokens.Space.xs) {
                    bracket.frame(width: 12.zoomed, height: 5.zoomed)
                        .accessibilityHidden(true)
                    Text("Best hours · \(bestHours.title)")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                .padding(.top, Tokens.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(bestHours.sentence)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Usual best hours, \(bestHours.title)")
                .accessibilityHint(DurationText.spoken(in: bestHours.sentence))
            }
        }
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { width = proxy.size.width }
                .onChange(of: proxy.size.width) { _, new in width = new }
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(hasMeetings ? "Focus, app use and upcoming meetings by time of day"
                                        : "Focus and app use by time of day")
    }

    static func bestHoursBand(_ window: WorkPatterns.FocusWindow?) -> Range<CGFloat>? {
        guard let window, window.startHour >= 0, window.endHour <= 24,
              window.startHour < window.endHour else { return nil }
        return CGFloat(window.startHour) / 24 ..< CGFloat(window.endHour) / 24
    }

    private var bracket: some View {
        HoursBracket().strokeBorder(StoryStyle.focus, lineWidth: 1.5.zoomed)
    }

    private func bestHoursBracket(_ band: Range<CGFloat>, window: WorkPatterns.FocusWindow) -> some View {
        GeometryReader { proxy in
            let span = bandSpan(band, width: proxy.size.width)
            bracket
                .frame(width: span.upperBound - span.lowerBound)
                .contentShape(Rectangle())
                .offset(x: span.lowerBound)
                .help(window.sentence)
        }
        .frame(height: 7.zoomed)
        .accessibilityHidden(true)
    }

    private struct HoursBracket: InsettableShape {
        var insetAmount: CGFloat = 0

        func path(in rect: CGRect) -> Path {
            let box = rect.insetBy(dx: insetAmount, dy: insetAmount)
            guard box.width > 0, box.height > 0 else { return Path() }
            var path = Path()
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
            return path
        }

        func inset(by amount: CGFloat) -> Self { Self(insetAmount: insetAmount + amount) }
    }

    private func bandSpan(_ band: Range<CGFloat>, width: CGFloat) -> ClosedRange<CGFloat> {
        let pitch = width + Self.gap
        let lower = min(width, max(0, pitch * band.lowerBound - Self.gap / 2))
        let upper = min(width, pitch * band.upperBound - Self.gap / 2)
        return lower...max(lower, upper)
    }

    @ViewBuilder private func column(_ block: RhythmBlock, meetings: TimeInterval, scale: TimeInterval) -> some View {
        let meetingHeight = height * CGFloat(meetings / scale)
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.mark, style: .continuous)
        if block.isAhead {
            shape.strokeBorder(StoryStyle.emptyMark, style: StrokeStyle(lineWidth: 1, dash: [3.zoomed, 2.zoomed])) // zoom: fixed
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if meetings > 0 { meetingOutline(height: meetingHeight) }
                }
                .contentShape(Rectangle())
        } else {
            VStack(spacing: 0) {
                if meetings > 0 { meetingOutline(height: meetingHeight) }
                HatchFill(ink: Tokens.Palette.appUse.opacity(0.45))
                    .frame(height: height * CGFloat(block.otherSeconds / scale))
                Tokens.Palette.appUse
                    .frame(height: height * CGFloat(block.focusSeconds / scale))
            }
            .frame(minHeight: 3.zoomed, alignment: .bottom)
            .background(alignment: .bottom) {
                if block.seconds <= 0 && meetings <= 0 {
                    shape.fill(StoryStyle.emptyMark).frame(height: 3.zoomed)
                }
            }
            .clipShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
        }
    }

    private func meetingOutline(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: Tokens.Radius.mark, style: .continuous)
            .strokeBorder(StoryStyle.supportingInk, lineWidth: min(1.zoomed, height / 2))
            .frame(height: height)
            .padding(.horizontal, 2.zoomed)
            .allowsHitTesting(false)
    }

    /// At least an hour, so one quiet block does not fill the chart.
    private static func scaleMaximum(_ blocks: [RhythmBlock], meetingSeconds: [Date: TimeInterval]) -> TimeInterval {
        let totals = blocks.map { $0.seconds + (meetingSeconds[$0.id] ?? 0) }
        return max(3_600, totals.max() ?? 0)
    }

    /// "Up to 2h 30m", the value of a full-height column; nil with none drawn.
    static func scaleLabel(_ blocks: [RhythmBlock], meetingSeconds: [Date: TimeInterval] = [:]) -> String? {
        guard blocks.contains(where: { $0.seconds > 0 || meetingSeconds[$0.id] != nil }) else { return nil }
        return "Up to " + Tokens.duration(scaleMaximum(blocks, meetingSeconds: meetingSeconds))
    }

    private var showsIcons: Bool {
        let count = CGFloat(blocks.count)
        guard count > 0, blocks.contains(where: { $0.seconds > 0 && $0.topBundleID != nil }) else { return false }
        let column = (width - Self.gap * (count - 1)) / count
        return AppMarkLayout.showsIcon(width: Double(column), scale: ZoomModel.shared.scale)
    }

    /// "12 am – 3 am · 1h 10m focus · 15m other · top app: Claude", for the
    /// pointer and VoiceOver alike.
    static func detail(_ block: RhythmBlock, meetings: TimeInterval = 0) -> String {
        "\(range(block)) · \(readout(block, meetings: meetings))"
    }

    static func readout(_ block: RhythmBlock, meetings: TimeInterval = 0) -> String {
        let duration = meetings < 60 ? "under a minute" : Tokens.duration(meetings)
        let upcoming = meetings > 0 ? "still to come · \(duration) of meetings" : "still to come"
        if block.isAhead { return upcoming }
        if block.seconds <= 0 { return meetings > 0 ? upcoming : "nothing recorded" }
        let recorded = "\(Tokens.preciseDuration(block.focusSeconds)) focus · "
            + "\(Tokens.preciseDuration(block.otherSeconds)) other"
            + (block.topAppName.map { " · top app: \($0)" } ?? "")
        return meetings > 0 ? recorded + " · " + upcoming : recorded
    }

    static func range(_ block: RhythmBlock) -> String {
        let calendar = Calendar.current
        return DateFormats.wholeHourRange(calendar.component(.hour, from: block.start),
                                          calendar.component(.hour, from: block.end))
    }

    /// "Most focus 12 am – 3 am"; with no focus, the busiest block.
    static func headline(_ blocks: [RhythmBlock]) -> String? {
        guard let standout = Rhythm.standout(blocks) else { return nil }
        let lead = standout.isFocus ? "Most focus" : "Most app use"
        return "\(lead) \(range(standout.block))"
    }

    /// "Top app: Claude", in the hours the headline names.
    static func topApp(_ blocks: [RhythmBlock]) -> String? {
        guard let standout = Rhythm.standout(blocks) else { return nil }
        let app = standout.isFocus ? standout.block.focusAppName : standout.block.topAppName
        return app.map { "Top app: \($0)" }
    }

    static func help(hasMeetings: Bool) -> [HelpEntry] {
        let outlines = hasMeetings
            ? "Dashed outlines show hours still to come today. Solid outlines show time booked in meetings, on the same scale as app use."
            : "Hours still to come today."
        return [
            HelpEntry("Columns", "Each column is 3 hours. Solid blue is app use during focus; "
                      + "striped blue is other app use."),
            HelpEntry("Icons", "The app used most in those hours."),
            HelpEntry("Outlines", outlines),
        ]
    }
}
