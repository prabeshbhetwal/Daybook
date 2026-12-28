import SwiftUI

/// The day in eight 3-hour columns: solid app-use blue for focus, stripes of
/// the same blue for other app use, the leading app's icon underneath, and an
/// outline for hours still to come. What it means is behind the tile's info
/// mark; the headline above it says when focus peaked.
struct TimeOfDayChart: View {
    let blocks: [RhythmBlock]
    var bestHours: WorkPatterns.FocusWindow?
    var height: CGFloat = 60.zoomed
    /// The chart's width, measured, so the icons appear only where they fit.
    @State private var width: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var contrast
    /// Narrow enough that eight columns still hold an app icon in a rail card.
    private static var gap: CGFloat { 6.zoomed }

    var body: some View {
        VStack(spacing: Tokens.Space.xs) {
            // What a full-height column stands for.
            if let scale = Self.scaleLabel(blocks) {
                Text(scale)
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .bottom, spacing: Self.gap) {
                ForEach(blocks) { block in
                    column(block)
                        .timingTip(Self.range(block), Self.readout(block))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(DurationText.spoken(in: Self.detail(block)))
                }
            }
            .frame(height: height, alignment: .bottom)
            .background {
                if let band = Self.bestHoursBand(bestHours) {
                    bestHoursLayer(band) {
                        RoundedRectangle(cornerRadius: Tokens.Radius.mark)
                            .fill(StoryStyle.focus.opacity(contrast == .increased ? 0.23 : 0.13))
                    }
                }
            }
            .overlay {
                if let band = Self.bestHoursBand(bestHours) {
                    bestHoursLayer(band) {
                        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.mark)
                        shape.strokeBorder(StoryStyle.card.opacity(0.9), lineWidth: 2.zoomed)
                            .overlay(shape.strokeBorder(
                                StoryStyle.supportingInk,
                                style: StrokeStyle(lineWidth: 1, dash: [3.zoomed, 2.zoomed])))
                    }
                }
            }
            .overlay(alignment: .top) {
                if let bestHours, let band = Self.bestHoursBand(bestHours) {
                    GeometryReader { proxy in
                        let span = bandSpan(band, width: proxy.size.width)
                        Color.clear.frame(width: span.upperBound - span.lowerBound)
                            .contentShape(Rectangle())
                            .offset(x: span.lowerBound)
                            .help("Usual best hours · \(bestHours.title)")
                    }
                    .frame(height: 7.zoomed)
                    .accessibilityHidden(true)
                }
            }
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
                        .timingTip(Self.range(block), Self.readout(block))
                    }
                }
                .accessibilityHidden(true)
            }
            HStack(spacing: Self.gap) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    Color.clear.frame(height: 1).overlay(alignment: .leading) { // zoom: fixed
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
            .padding(.top, Tokens.Space.s)
            .font(Tokens.Typography.caption)
            .foregroundStyle(StoryStyle.supportingInk)
            .accessibilityHidden(true)
            if let bestHours, Self.bestHoursBand(bestHours) != nil {
                Label("Best hours · \(bestHours.title)", systemImage: "rectangle.dashed")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(bestHours.sentence)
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
        .accessibilityLabel("Focus and app use by time of day")
    }

    static func bestHoursBand(_ window: WorkPatterns.FocusWindow?) -> Range<CGFloat>? {
        guard let window, window.startHour >= 0, window.endHour <= 24,
              window.startHour < window.endHour else { return nil }
        return CGFloat(window.startHour) / 24 ..< CGFloat(window.endHour) / 24
    }

    private func bestHoursLayer<Layer: View>(_ band: Range<CGFloat>,
                                             @ViewBuilder layer: @escaping () -> Layer) -> some View {
        GeometryReader { proxy in
            let span = bandSpan(band, width: proxy.size.width)
            layer()
                .frame(width: span.upperBound - span.lowerBound)
                .offset(x: span.lowerBound)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bandSpan(_ band: Range<CGFloat>, width: CGFloat) -> ClosedRange<CGFloat> {
        let pitch = width + Self.gap
        let lower = min(width, max(0, pitch * band.lowerBound - Self.gap / 2))
        let upper = min(width, pitch * band.upperBound - Self.gap / 2)
        return lower...max(lower, upper)
    }

    @ViewBuilder private func column(_ block: RhythmBlock) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.mark, style: .continuous)
        if block.isAhead {
            shape.strokeBorder(StoryStyle.emptyMark, style: StrokeStyle(lineWidth: 1, dash: [3.zoomed, 2.zoomed])) // zoom: fixed
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } else {
            VStack(spacing: 0) {
                HatchFill(ink: Tokens.Palette.appUse.opacity(0.45))
                    .frame(height: height * share(block.otherSeconds))
                Tokens.Palette.appUse
                    .frame(height: height * share(block.focusSeconds))
            }
            .frame(minHeight: 3.zoomed, alignment: .bottom)
            .background(alignment: .bottom) {
                if block.seconds <= 0 { shape.fill(StoryStyle.emptyMark).frame(height: 3.zoomed) }
            }
            .clipShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
        }
    }

    private func share(_ seconds: TimeInterval) -> CGFloat {
        CGFloat(min(1, seconds / Self.scaleMaximum(blocks)))
    }

    /// At least an hour, so one quiet block does not fill the chart.
    private static func scaleMaximum(_ blocks: [RhythmBlock]) -> TimeInterval {
        max(3_600, blocks.map(\.seconds).max() ?? 0)
    }

    /// "Up to 2h 30m", the value of a full-height column; nil with none drawn.
    static func scaleLabel(_ blocks: [RhythmBlock]) -> String? {
        guard blocks.contains(where: { $0.seconds > 0 }) else { return nil }
        return "Up to " + Tokens.duration(scaleMaximum(blocks))
    }

    private var showsIcons: Bool {
        let count = CGFloat(blocks.count)
        guard count > 0, blocks.contains(where: { $0.seconds > 0 && $0.topBundleID != nil }) else { return false }
        let column = (width - Self.gap * (count - 1)) / count
        return AppMarkLayout.showsIcon(width: Double(column), scale: ZoomModel.shared.scale)
    }

    /// "12 am – 3 am · 1h 10m focus · 15m other · top app: Claude", for the
    /// pointer and VoiceOver alike.
    static func detail(_ block: RhythmBlock) -> String {
        "\(range(block)) · \(readout(block))"
    }

    static func readout(_ block: RhythmBlock) -> String {
        if block.isAhead { return "still to come" }
        guard block.seconds > 0 else { return "nothing recorded" }
        return "\(Tokens.preciseDuration(block.focusSeconds)) focus · "
            + "\(Tokens.preciseDuration(block.otherSeconds)) other"
            + (block.topAppName.map { " · top app: \($0)" } ?? "")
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

    static let help: [HelpEntry] = [
        HelpEntry("Columns", "Each column is 3 hours. Solid blue is app use during focus; "
                  + "striped blue is other app use."),
        HelpEntry("Icons", "The app used most in those hours."),
        HelpEntry("Outlines", "Hours still to come today."),
    ]
}
