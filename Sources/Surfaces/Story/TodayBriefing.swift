import Combine
import SwiftUI

/// The one card above the day’s figures, when the record has something to say.
struct TodayBriefing: View {
    @ObservedObject var store: SessionStore
    var openReview: (Date) -> Void
    @State private var reading: TodayCardReading?
    @State private var lastCause: TodayCardReading.Cause?

    var body: some View {
        Group {
            if let reading {
                if let yesterday = reading.yesterday {
                    YesterdayNotice(ribbon: reading.ribbon, goal: reading.goal, headline: reading.headline,
                                    onReview: { openReview(yesterday.start) }, onDismiss: {
                        store.dismissYesterdayNote(yesterday)
                        self.reading = nil
                    })
                    .id(yesterday.id)
                } else {
                    VStack(alignment: .leading, spacing: Tokens.Space.s) {
                        Text("Your day so far")
                            .font(Tokens.Typography.rowTitle)
                            .accessibilityAddTraits(.isHeader)
                        Text(reading.headline)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Day Review") { openReview(reading.date) }
                            .buttonStyle(StoryLinkStyle())
                    }
                    .railCard()
                }
            }
        }
        .onChange(of: TodayCardReading.cause(store: store), initial: true) { _, cause in
            refresh(cause)
        }
        .onReceive(store.clock.$storyMinute.dropFirst()) { _ in
            refresh(TodayCardReading.cause(store: store))
        }
    }

    private func refresh(_ cause: TodayCardReading.Cause) {
        guard lastCause != cause else { return }
        lastCause = cause
        reading = store.todayCardReading()
    }
}
