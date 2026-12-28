import Foundation

extension Snapshotter {
    /// Seeds the History example without invoking an on-device model.
    static func presentHistoryNote(on navigation: MainWindowModel, store: SessionStore) -> HistoryPlace? {
        guard let writer = navigation.notes,
              let yesterday = store.periodCalendar.date(byAdding: .day, value: -1, to: store.now()) else { return nil }
        let place = store.notePlace(forDayContaining: yesterday)
        writer.responder = { _ in throw CocoaError(.featureUnsupported) }
        writer.present(WrittenNote(story: "Review evidence was the whole day: one session of 1h 25m from 9:00 am.",
                                   pattern: "The most focus came in the morning, between 5 am and noon: 1h 25m."),
                       for: place)
        return place
    }
}
