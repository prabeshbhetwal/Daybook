import SwiftUI

/// Where the picked app was in front along one session: the session as a
/// well, the app's moments marked on it. The card and the rail draw the same
/// bar from the same figures.
struct HistoryAppMomentsBar: View {
    let use: HistoryAppLens.SessionUse
    var body: some View {
        let length = max(use.span.duration, 1)
        // Read here, not in the reader's closure, so a zoom change draws the bar again.
        let thinnest = 2.zoomed
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(StoryStyle.well)
                ForEach(Array(use.moments.enumerated()), id: \.offset) { _, moment in
                    Rectangle()
                        .fill(Tokens.Palette.appUse)
                        .frame(width: max(thinnest, geometry.size.width * moment.duration / length))
                        .offset(x: geometry.size.width * moment.start.timeIntervalSince(use.span.start) / length)
                        .help(Tokens.timeRange(moment.start, moment.end))
                }
            }
        }
        .frame(height: 10.zoomed)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}
