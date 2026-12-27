import Foundation

/// App use that moves with a changed clock: it is saved whole or not at all, and work is read
/// from it whatever order it is stored in.
enum Pro147ClockMoveChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Quitting while app use moves with the clock never counts any of it twice", moveIsWholeOrNothing),
        ("Recent work is read from app use that is stored out of order", outOfOrderWorkIsRead),
    ]

    private static let xcode = "com.apple.dt.Xcode"
    private static let mail = "com.apple.mail"

    private static func at(_ minutes: Double) -> Date { SelfTest.base.addingTimeInterval(minutes * 60) }

    private static func visit(_ app: String, _ from: Double, _ to: Double) -> AppUsageSession {
        AppUsageSession(bundleID: app, appName: app, start: at(from), end: at(to))
    }

    private static func open(_ folder: URL) -> AppUsageArchive {
        let moment = at(95)
        return AppUsageArchive(directory: folder, now: { moment })
    }

    /// Every record as its app and minutes, so one counted twice shows.
    private static func spans(_ archive: AppUsageArchive) -> [String] {
        archive.sessions.map { record -> String in
            let from = Int((record.start.timeIntervalSince(SelfTest.base) / 60).rounded())
            let to = Int((record.end.timeIntervalSince(SelfTest.base) / 60).rounded())
            return "\(record.bundleID) \(from) to \(to)"
        }.sorted()
    }

    private static func journalLines(_ folder: URL) -> [Data] {
        let journal = folder.appendingPathComponent("app-usage-journal.jsonl")
        guard let data = try? Data(contentsOf: journal) else { return [] }
        return data.split(separator: 0x0A).map { Data($0) }
    }

    /// Xcode was open ten minutes before the session began at 0, and Mail follows it.
    private static func seeded() -> (folder: URL, archive: AppUsageArchive)? {
        let folder = SelfTest.scratchDirectory()
        let archive = open(folder)
        guard archive.record(visit(xcode, -10, 30)), archive.record(visit(mail, 30, 35)) else { return nil }
        return (folder, archive)
    }

    private static let session = DateInterval(start: SelfTest.base, duration: 35 * 60)
    private static let before = ["\(xcode) -10 to 30", "\(mail) 30 to 35"].sorted()
    private static let after = ["\(xcode) -10 to 0", "\(xcode) 60 to 90", "\(mail) 90 to 95"].sorted()

    private static func moveIsWholeOrNothing() -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        guard let first = seeded(), let second = seeded() else { return ["could not save app use"] }

        let already = journalLines(first.folder).count
        first.archive.clockMoved(by: 3_600, during: session)
        expect(spans(first.archive) == after, "the move left \(spans(first.archive)), not \(after)", &problems)
        expect(spans(open(first.folder)) == after, "a relaunch after the move reads \(spans(open(first.folder)))", &problems)

        // Quit after each line the move wrote, if it wrote any.
        let lines = journalLines(first.folder)
        for count in min(already, lines.count)...lines.count {
            let copy = SelfTest.scratchDirectory()
            do {
                try manager.copyItem(at: first.folder, to: copy)
                if !lines.isEmpty {
                    var kept = Data()
                    for line in lines.prefix(count) {
                        kept.append(line)
                        kept.append(0x0A)
                    }
                    try kept.write(to: copy.appendingPathComponent("app-usage-journal.jsonl"))
                }
            } catch {
                return problems + ["could not copy the folder: \(error)"]
            }
            let read = spans(open(copy))
            expect(read == before || read == after, "a quit after line \(count) leaves \(read)", &problems)
        }

        // A folder that takes no new file refuses the save.
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: second.folder.path)
        second.archive.clockMoved(by: 3_600, during: session)
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: second.folder.path)
        let held = spans(second.archive), saved = spans(open(second.folder))
        expect(held == before || held == after, "a refused save leaves \(held)", &problems)
        expect(held == saved, "after a refused save the app shows \(held) and a relaunch reads \(saved)", &problems)
        return problems
    }

    private static func outOfOrderWorkIsRead() -> [String] {
        var problems: [String] = []
        // The fifteen minutes before 88 are all Xcode. Mail ended before them, and is stored after most of them.
        let stored = [visit(xcode, -10, 0), visit(xcode, 70, 85), visit(mail, 60, 70), visit(xcode, 85, 88)]
        let archive = open(SelfTest.scratchDirectory())
        for record in stored {
            guard archive.record(record) else { return ["could not save app use"] }
        }
        let usage = AppUsageSnapshot(archive: archive)
        expect(!usage.isEndOrdered, "the records are in order, so nothing was tested", &problems)

        let scorer = FocusScorer()
        let inOrder = usage.sessions.sorted { $0.end < $1.end }
        let window = (start: at(73), end: at(88))
        let read = scorer.score(segments: usage.sessions, activity: .active, window: window,
                                endOrdered: usage.isEndOrdered)
        SelfTest.expectClose(read.signals.attended, 15 * 60, "the work in the last fifteen minutes", &problems)
        expect(read == scorer.score(segments: inOrder, activity: .active, window: window, endOrdered: true),
               "the order app use is stored in changes the score", &problems)

        let start = scorer.startScore(segments: usage.sessions, activity: .active, at: at(88), lookBack: 15 * 60,
                                      endOrdered: usage.isEndOrdered)
        SelfTest.expectClose(start.signals.workBegan?.timeIntervalSince(at(73)) ?? -1, 0,
                             "the work going on began at the start of the look back", &problems)
        return problems
    }
}
