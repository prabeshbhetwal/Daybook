import Foundation

/// What taking a session out of the record would take: how many stretches, how
/// much time, and the days they ran on.
struct SessionRemovalScope: Equatable {
    let stretches: Int
    let seconds: TimeInterval
    /// Every day a stretch touches, oldest first.
    let days: [Date]
    /// The day of the card Remove was pressed on.
    let shownDay: Date
    let calendar: Calendar

    var reachesAnotherDay: Bool { days.contains { $0 != shownDay } }

    /// The confirmation's words.
    func sentence(name: String, now: Date = Date(), locale: Locale = .current) -> String {
        let named = days.map { DateFormats.fullDay($0, now: now, calendar: calendar, locale: locale) }
        let when: String
        switch named.count {
        case 0: when = ""
        case 1: when = ", on \(named[0])"
        case 2: when = ", on \(named[0]) and \(named[1])"
        default: when = ", across \(named.count) days from \(named[0]) to \(named[named.count - 1])"
        }
        let count = stretches == 1 ? "1 stretch" : "\(stretches) stretches"
        return "“\(name)” leaves the record: \(count), \(DurationText.spoken(in: DurationText.precise(seconds)))\(when). "
            + "That time reads as outside sessions. App use stays. You can undo this for 7 days; then the session and its note are erased."
    }
}
