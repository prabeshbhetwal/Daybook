import SwiftUI

struct DayRibbonView: View {
    let ribbon: DayRibbon
    var open: ((String) -> Void)? = nil
    var showsPace = true

    func action(for segment: DayRibbon.Segment) -> (() -> Void)? {
        guard let target = segment.target, let open else { return nil }
        return { open(target) }
    }

    var body: some View {
        let displaySpan = ribbon.displaySpan
        let duration = max(1, displaySpan.duration)
        return HStack(spacing: Tokens.Space.xs) {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    Capsule().fill(StoryStyle.emptyMark.opacity(0.5))
                        .frame(width: geometry.size.width, height: 2.zoomed)
                        .offset(y: 11.zoomed)
                        .accessibilityHidden(true)
                    ForEach(Array(ribbon.segments.enumerated()), id: \.offset) { _, segment in
                        let lane = segment.kind == .agent
                        let x = segment.span.start.timeIntervalSince(displaySpan.start) / duration
                        let width = segment.span.duration / duration
                        mark(segment)
                            .frame(width: geometry.size.width * width, height: lane ? 6.zoomed : 24.zoomed)
                            .offset(x: geometry.size.width * x, y: lane ? 18.zoomed : 0)
                    }
                    if let finishLine = ribbon.finishLine {
                        let fraction = min(1, max(0, finishLine.timeIntervalSince(displaySpan.start) / duration))
                        finishFlag(at: finishLine, in: geometry.size.width, fraction: fraction)
                    }
                }
            }
            .frame(height: 24.zoomed)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Day ribbon")
            if showsPace, let pace = ribbon.pace { paceMark(pace) }
        }
    }

    private func finishFlag(at finishLine: Date, in width: CGFloat, fraction: Double) -> some View {
        let flagWidth = 10.zoomed
        let rawX = width * fraction
        let clampedX = min(max(rawX, flagWidth / 2), max(flagWidth / 2, width - flagWidth / 2))
        let timeText = Tokens.timeOfDay(finishLine)
        return VStack(spacing: 0) {
            Image(systemName: "flag.checkered")
                .font(Tokens.Typography.micro)
                .foregroundStyle(StoryStyle.supportingInk)
            Rectangle()
                .fill(StoryStyle.supportingInk.opacity(0.6))
                .frame(width: 1, height: 10.zoomed)
        }
        .frame(width: flagWidth, height: 24.zoomed, alignment: .bottom)
        .offset(x: clampedX - flagWidth / 2, y: 0)
        .help("Finish line · \(timeText)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finish line at \(timeText)")
    }

    @ViewBuilder private func mark(_ segment: DayRibbon.Segment) -> some View {
        let period = Tokens.timeRange(segment.span.start, segment.span.end)
        let label = "\(segment.title), \(period), \(DurationText.compact(segment.span.duration))"
        if let activate = action(for: segment) {
            Button(action: activate) {
                shape(segment.kind).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(label)
            .accessibilityLabel(DurationText.spoken(in: label))
            .accessibilityHint("Opens this entry on the timeline")
        } else {
            shape(segment.kind).help(label)
                .accessibilityLabel(DurationText.spoken(in: label))
        }
    }

    private func shape(_ kind: DayRibbon.Segment.Kind) -> some View {
        let ink: Color
        let height: CGFloat
        switch kind {
        case .focus(let category):
            ink = Tokens.Palette.workType(category)
            height = 8.zoomed
        case .quiet:
            ink = StoryStyle.emptyMark
            height = 4.zoomed
        case .gap:
            ink = .clear
            height = 4.zoomed
        case .agent:
            ink = StoryStyle.action
            height = 2.zoomed
        }
        return RoundedRectangle(cornerRadius: Tokens.Radius.bar)
            .fill(ink)
            .frame(height: height)
    }

    private func paceMark(_ pace: DayRibbon.Pace) -> some View {
        let title: String
        let icon: String
        switch pace.direction {
        case .ahead: (title, icon) = ("Ahead of usual", "arrow.up.right")
        case .level: (title, icon) = ("Level with usual", "equal")
        case .behind: (title, icon) = ("Behind usual", "arrow.down.right")
        }
        let scope = pace.byNow ? "by this time" : "for a full day"
        let detail = "\(title). Goal credit \(DurationText.compact(pace.actual)), usually \(DurationText.compact(pace.typical)) \(scope)."
        return Image(systemName: icon)
            .font(Tokens.Typography.label)
            .foregroundStyle(pace.direction == .ahead ? StoryStyle.successInk : StoryStyle.supportingInk)
            .help(detail)
            .accessibilityLabel(DurationText.spoken(in: detail))
    }
}
