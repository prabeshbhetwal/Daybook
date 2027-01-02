import SwiftUI

/// A stretch of the day as one thin bar: clear time filled, meetings striped.
/// The figures beside it say the rest, so it is hidden from VoiceOver.
struct MeetingBar: View {
    let stretch: CalendarStretch

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / max(1, stretch.range.duration)
            ZStack(alignment: .leading) {
                Rectangle().fill(StoryStyle.focus.opacity(0.35))
                ForEach(stretch.busy, id: \.start) { meeting in
                    MeetingStripes()
                        .frame(width: max(2.zoomed, meeting.duration * scale))
                        .offset(x: meeting.start.timeIntervalSince(stretch.range.start) * scale)
                }
            }
        }
        .frame(height: 6.zoomed)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// Diagonal stripes: taken, and not by focus. Told apart by pattern as well
/// as colour.
private struct MeetingStripes: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Tokens.Colour.surface))
            let gap: CGFloat = 4.zoomed
            var lines = Path()
            var x = -size.height
            while x < size.width {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += gap
            }
            context.stroke(lines, with: .color(StoryStyle.supportingInk), lineWidth: 1.5.zoomed)
        }
    }
}
