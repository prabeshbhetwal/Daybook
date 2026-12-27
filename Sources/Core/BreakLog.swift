import Foundation

/// Which prompt a reminder showed: the buttonless eyes glance, the main break
/// prompt, the long break (phase 2's Pomodoro; nothing produces it yet) or the
/// long-stretch guard.
enum BreakPromptKind: String, Codable {
    case eyes, main, long, stretchGuard

    /// Every kind a reminder of `tier` is logged as: the main tier also raises
    /// the long break.
    static func kinds(of tier: BreakTier) -> [BreakPromptKind] {
        tier == .cognitive ? [.main, .long] : [of(tier)]
    }

    static func of(_ tier: BreakTier) -> BreakPromptKind {
        switch tier {
        case .micro: return .eyes
        case .cognitive: return .main
        case .ultradian: return .stretchGuard
        }
    }
}

/// What became of a shown reminder. `later` is the state between a Later and
/// whatever answer follows it.
enum BreakPromptOutcome: String, Codable {
    case started, left, later, skipped, unanswered, held, credited
}

/// One reminder that was shown, how often it was put off, and how it ended.
struct BreakPromptEntry: Codable, Equatable, Identifiable {
    /// The latest showing's id: a reminder that returns after a Later is the
    /// same row under the new showing's id.
    var id: UUID
    let kind: BreakPromptKind
    let due: Date
    let shown: Date
    var laterCount = 0
    var outcome: BreakPromptOutcome?
    var outcomeAt: Date?
    /// When the latest showing came, if it was not the first (a reminder that
    /// returned after a Later). `shown` stays the first showing.
    var lastShown: Date?

    /// The newest moment this reminder was in front of the person.
    var latestShowing: Date { lastShown ?? shown }
}

/// The break rhythm in force on one day. `preset` is a `BreakPreset` raw value
/// or "off" (no main rhythm that day); nil means a phase-1 build wrote it, from
/// the three switches alone.
struct BreakRhythmSnapshot: Codable, Equatable {
    var workMinutes: Int?
    var breakMinutes: Int?
    var eyes: Bool
    /// The guard as configured, not when it comes: the guard actually comes at
    /// `BreakPlan.workLength(.ultradian)` (ruling 3), later than this when it
    /// is set at or past the rhythm's work block. Phase 4 must re-apply that
    /// rule when it reads the figure.
    var guardMinutes: Int?
    var override: String?
    var preset: String?
    var longEvery: Int?
    var longMinutes: Int?

    /// No main rhythm, no Eyes, no guard.
    static let off = BreakRhythmSnapshot(eyes: false, preset: "off")
}

/// One day: its rhythm, and how many eyes prompts it showed.
struct BreakDay: Codable, Equatable {
    let day: Date
    var rhythm: BreakRhythmSnapshot
    var eyesPrompts: Int
}

/// Every break reminder shown, its Later count and outcome, and the rhythm in
/// force each day, in `break-log.json` for the break analytics to read.
///
/// Modelled on `AmbientPowerLog`: a versioned document, an atomic write, and a
/// file that cannot be read is left alone. Entries older than
/// `retentionDays` go on each write, counted from the moment that write
/// carries, so the log needs no clock of its own. `Core` only.
final class BreakLog {
    private struct Document: Codable {
        let version: Int
        var prompts: [BreakPromptEntry]
        var days: [BreakDay]
    }

    static let fileName = "break-log.json"
    static let setAsidePrefix = "break-log-unreadable-"
    static let retentionDays = 400
    /// A day's rhythm whose save was refused is tried again after this long.
    static let retryAfterRefusal: TimeInterval = 60

    private let directory: URL
    private let fileURL: URL
    private let calendar: Calendar
    private let writeOverride: ((Data) -> String?)?
    private(set) var prompts: [BreakPromptEntry] = []
    private(set) var days: [BreakDay] = []
    /// Why the file on disk could not be read. It may be the only copy of the
    /// log, so while this is set nothing is written over it.
    private var loadFailure: String?
    /// Why the last save was refused; nil once one goes through.
    private var lastError: String?
    /// Why breaks are not being kept right now, for Settings.
    var trouble: String? { loadFailure ?? lastError }
    /// Set while the last save was refused: the moment from which a rhythm
    /// that was noted but never reached the disk is written again. Given by
    /// the caller's moments, so the log needs no clock of its own.
    private var retryAfter: Date?

    init(directory: URL = SessionArchive.defaultDirectory, calendar: Calendar = .current,
         writeOverride: ((Data) -> String?)? = nil) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(Self.fileName)
        self.calendar = calendar
        self.writeOverride = writeOverride
        load()
    }

    /// A reminder that comes back after a Later is the same reminder: when
    /// `returning` (the caller knows this showing is the break that was put
    /// off, not a later one), the newest row of this kind, if it was put off,
    /// takes the new showing's id and waits for its answer again. Its Later
    /// count, `due` and `shown` stay, so one reminder is one row however often
    /// it is put off. Any other showing is a row of its own.
    @discardableResult
    func recordShown(_ entry: BreakPromptEntry, returning: Bool = false) -> String? {
        if let loadFailure { return loadFailure }
        guard !prompts.contains(where: { $0.id == entry.id }) else { return nil }
        if returning, let index = prompts.lastIndex(where: { $0.kind == entry.kind }),
           prompts[index].outcome == .later {
            prompts[index].id = entry.id
            prompts[index].outcome = nil
            prompts[index].outcomeAt = nil
            prompts[index].lastShown = entry.shown
            return commit(at: entry.shown)
        }
        prompts.append(entry)
        prompts.sort { $0.shown < $1.shown }
        return commit(at: entry.shown)
    }

    @discardableResult
    func setOutcome(_ outcome: BreakPromptOutcome, for id: UUID, at moment: Date) -> String? {
        if let loadFailure { return loadFailure }
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return unknown(id) }
        prompts[index].outcome = outcome
        prompts[index].outcomeAt = moment
        return commit(at: moment)
    }

    /// A Later: counts it and leaves the reminder in the `later` state until
    /// the answer that follows.
    @discardableResult
    func noteLater(for id: UUID, at moment: Date) -> String? {
        if let loadFailure { return loadFailure }
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return unknown(id) }
        prompts[index].laterCount += 1
        prompts[index].outcome = .later
        prompts[index].outcomeAt = moment
        return commit(at: moment)
    }

    /// A reminder put off whose break ended without it coming back (a rest
    /// arrived, or the run it belonged to ended): the newest row of each kind
    /// still in `later` is `credited`, so a later reminder starts a row of its own.
    @discardableResult
    func closeLater(of kinds: [BreakPromptKind], at moment: Date) -> String? {
        if let loadFailure { return loadFailure }
        var changed = false
        for kind in kinds {
            guard let index = prompts.lastIndex(where: { $0.kind == kind }),
                  prompts[index].outcome == .later else { continue }
            prompts[index].outcome = .credited
            prompts[index].outcomeAt = moment
            changed = true
        }
        return changed ? commit(at: moment) : nil
    }

    /// An answer for a reminder the log does not hold (it aged out, or never
    /// reached the log): nothing changes, and the log says so once.
    private func unknown(_ id: UUID) -> String? {
        Diagnostics.log("break log: no reminder \(id) to answer")
        return nil
    }

    /// The rhythm in force on `moment`'s day, as `calendar` counts days (the
    /// log's own if none is given). A day already holding this rhythm is not
    /// written again, unless the last save was refused: then it is, once a
    /// minute, until the disk takes it.
    @discardableResult
    func noteRhythm(_ rhythm: BreakRhythmSnapshot, on moment: Date, calendar: Calendar? = nil) -> String? {
        if let loadFailure { return loadFailure }
        let day = (calendar ?? self.calendar).startOfDay(for: moment)
        if let index = days.firstIndex(where: { $0.day == day }) {
            guard days[index].rhythm != rhythm else {
                guard let retryAfter, moment >= retryAfter else { return nil }
                return commit(at: moment)
            }
            days[index].rhythm = rhythm
        } else {
            days.append(BreakDay(day: day, rhythm: rhythm, eyesPrompts: 0))
            days.sort { $0.day < $1.day }
        }
        return commit(at: moment)
    }

    /// An eyes prompt on `moment`'s day, as `calendar` counts days (the log's
    /// own if none is given). A day nobody noted a rhythm for yet starts from
    /// the latest earlier rhythm, or one that records only that Eyes was on.
    @discardableResult
    func noteEyesPrompt(at moment: Date, calendar: Calendar? = nil) -> String? {
        if let loadFailure { return loadFailure }
        let day = (calendar ?? self.calendar).startOfDay(for: moment)
        if let index = days.firstIndex(where: { $0.day == day }) {
            days[index].eyesPrompts += 1
        } else {
            let inherited = days.last(where: { $0.day < day })?.rhythm
                ?? BreakRhythmSnapshot(eyes: true)
            days.append(BreakDay(day: day, rhythm: inherited, eyesPrompts: 1))
            days.sort { $0.day < $1.day }
        }
        return commit(at: moment)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            loadFailure = "The break log couldn't be read. The original file was kept. Reopen Daybook to try again."
            Diagnostics.log("\(loadFailure ?? ""): \(error)")
            return
        }
        // A newer version may shape its records differently, so its number is read first.
        guard (SavedVersion.read(in: data) ?? 1) == 1 else {
            loadFailure = "The break log was written by a newer version of Daybook and is read-only. Update Daybook to change it."
            Diagnostics.log(loadFailure ?? "")
            return
        }
        if let document = try? JSONDecoder().decode(Document.self, from: data) {
            prompts = document.prompts.sorted { $0.shown < $1.shown }
            days = document.days.sorted { $0.day < $1.day }
            return
        }
        // Damaged: keep it whole beside the log, and go on with every record that still reads.
        prompts = SalvagedList<BreakPromptEntry>("prompts", in: data).records.sorted { $0.shown < $1.shown }
        days = SalvagedList<BreakDay>("days", in: data).records.sorted { $0.day < $1.day }
        if let why = UnreadableFile.recover(fileURL, prefix: Self.setAsidePrefix, at: Date(), replace: { write() }) {
            loadFailure = "The break log is damaged and couldn't be repaired. \(why.endingInFullStop) The original file was kept. Reopen Daybook to try again."
            Diagnostics.log(loadFailure ?? "")
        }
    }

    /// Nil once the log is on disk.
    private func write() -> String? {
        do {
            let data = try JSONEncoder().encode(Document(version: 1, prompts: prompts, days: days))
            if let writeOverride { return writeOverride(data) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return nil
        } catch {
            return "The break log couldn't be saved. \(error.localizedDescription.endingInFullStop) Check free space and folder access, then try again."
        }
    }

    private func commit(at moment: Date) -> String? {
        if let loadFailure { return loadFailure }
        if let horizon = calendar.date(byAdding: .day, value: -Self.retentionDays,
                                       to: calendar.startOfDay(for: moment)) {
            prompts.removeAll { $0.shown < horizon }
            days.removeAll { $0.day < horizon }
        }
        if let failure = write() {
            return refused(failure, logging: "break log not saved: \(failure)", at: moment)
        }
        retryAfter = nil
        lastError = nil
        return nil
    }

    /// A save the disk turned away. The next rhythm note after a minute tries
    /// again; only the first refusal of a run is logged, so a disk that stays
    /// away does not fill the log.
    private func refused(_ message: String, logging line: String, at moment: Date) -> String {
        if retryAfter == nil { Diagnostics.log(line) }
        retryAfter = moment.addingTimeInterval(Self.retryAfterRefusal)
        lastError = message
        return message
    }
}
