import AppKit
import Combine
import FoundationModels

/// Ask Daybook's state: the chat so far, one turn for each question, and the
/// on-device model's session. Nothing here writes; the model reaches the
/// history only through the store's lookups, one `AskGate` for each answer.
/// Answering, Stop and the retry after a full context are in `AskModel+Answer`.
@MainActor final class AskModel: ObservableObject {
    /// The chat, oldest first. Only the last turn can be in progress, and the
    /// turns before it never change.
    @Published private(set) var turns: [AskTurn] = []
    /// Why Ask cannot answer at all, such as no model on this Mac. An answer
    /// that fails shows its notice on its own turn.
    @Published private(set) var notice: AskNotice?
    /// Draft question text kept across close and panel↔sheet fallback so the
    /// user never loses a half-typed question.
    @Published var draftText: String = ""
    /// Whether the on-device model can be asked now (`ModelGate.modelAvailable`),
    /// as of the last time Ask checked: `prepare()`, `ask(_:)` and `newChat()`.
    /// Read from here by the views, since asking Apple's model costs more than a view should.
    @Published private(set) var canAsk: Bool

    private(set) weak var store: SessionStore?
    private(set) weak var settings: SettingsModel?
    /// A `LanguageModelSession`, held untyped so this class compiles below macOS 26.
    private var session: AnyObject?
    /// The answer in progress: its gate, and the task that works it out. Both
    /// are nil between answers. Only `AskModel+Answer` sets them.
    var gate: AskGate?
    var answering: Task<Void, Never>?
    /// Counts the sessions dropped so far. A session's tools carry the number
    /// it was built under, and their lookups reach an answer only while it is
    /// still current, so a late lookup cannot write into the next answer.
    private(set) var generation = 0
    /// The day the session was built under, as its "Today is …" says. A
    /// menu-bar app keeps the chat for days.
    private(set) var sessionDay: Date?
    /// The last two finished turns of a session that was dropped, for the next
    /// session to be told. Nothing is carried past midnight or a new chat.
    private(set) var carried: [AskTurn] = []
    /// The day those turns were asked on, while no session dates them.
    private var carriedDay: Date?
    /// Where today's turns begin in `turns`: the first one asked since a session
    /// was dropped for a new day. Earlier turns stay on screen, but they are never
    /// carried, because their "today" and "yesterday" mean other days now.
    var firstTurnToday = 0
    /// Checks only: stands in for the model's session. It gets the question and
    /// a callback for the answer so far, may call `lookup` as a tool would, and
    /// may throw. Nothing in the app sets it.
    var responder: (@MainActor (String, (String) -> Void) async throws -> Void)?

    init(store: SessionStore, settings: SettingsModel? = nil) {
        self.store = store
        self.settings = settings
        canAsk = ModelGate.modelAvailable
    }

    /// Applies a pending setting-change offer after the user explicitly clicks Apply.
    @discardableResult
    func applyOffer(_ offerID: UUID, in turnID: UUID) -> Bool {
        guard let store,
              let turnIndex = turns.firstIndex(where: { $0.id == turnID }),
              let offerIndex = turns[turnIndex].offers.firstIndex(where: { $0.id == offerID }),
              turns[turnIndex].offers[offerIndex].status == .pending,
              case let .change(key, proposedRaw, previousRaw) = turns[turnIndex].offers[offerIndex].kind else { return false }
        guard AskSettingCatalog.holds(previousRaw, forKey: key, store: store) else {
            turns[turnIndex].offers[offerIndex].error = "This setting has changed since you asked, so nothing was applied. Ask again to change it."
            return false
        }
        let applied = AskSettingCatalog.applyValue(proposedRaw, forKey: key, store: store, settings: settings)
        if applied {
            turns[turnIndex].offers[offerIndex].status = .applied
            turns[turnIndex].offers[offerIndex].error = nil
        } else {
            turns[turnIndex].offers[offerIndex].error = "Could not apply this setting change."
        }
        return applied
    }

    /// Reverts an applied setting-change offer back to its captured `previousRaw`.
    @discardableResult
    func undoOffer(_ offerID: UUID, in turnID: UUID) -> Bool {
        guard let store,
              let turnIndex = turns.firstIndex(where: { $0.id == turnID }),
              let offerIndex = turns[turnIndex].offers.firstIndex(where: { $0.id == offerID }),
              turns[turnIndex].offers[offerIndex].status == .applied,
              case let .change(key, proposedRaw, previousRaw) = turns[turnIndex].offers[offerIndex].kind else { return false }
        guard AskSettingCatalog.holds(proposedRaw, forKey: key, store: store) else {
            turns[turnIndex].offers[offerIndex].error = "This setting has changed since you applied this, so it was left as it is."
            return false
        }
        let reverted = AskSettingCatalog.applyValue(previousRaw, forKey: key, store: store, settings: settings)
        if reverted {
            turns[turnIndex].offers[offerIndex].status = .undone
            turns[turnIndex].offers[offerIndex].error = nil
        } else {
            turns[turnIndex].offers[offerIndex].error = "Could not restore the earlier value."
        }
        return reverted
    }

    func dismissOffer(_ offerID: UUID, in turnID: UUID) {
        guard let turnIndex = turns.firstIndex(where: { $0.id == turnID }),
              let offerIndex = turns[turnIndex].offers.firstIndex(where: { $0.id == offerID }) else { return }
        turns[turnIndex].offers[offerIndex].status = .dismissed
    }

    var isAnswering: Bool { turns.last?.state.isInProgress == true }

    /// Reads the check Ask shares with the written notes again. It can change
    /// while the app runs, so it is read when Ask opens and when a chat starts
    /// or a question is asked, not each time a view is drawn.
    func refreshAvailability() {
        let available = ModelGate.modelAvailable
        if canAsk != available { canAsk = available }
    }

    /// When the sheet appears: say what is missing, or start the model loading.
    func prepare() {
        refreshAvailability()
        retireStaleSession()
        guard #available(macOS 26, *) else { notice = Self.needsNewerMacOS; return }
        notice = Self.notice(for: SystemLanguageModel.default.availability)
        if notice == nil { liveSession().prewarm() }
    }

    func ask(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAnswering else { return }
        refreshAvailability()
        retireStaleSession()
        guard #available(macOS 26, *) else { notice = Self.needsNewerMacOS; return }
        if responder == nil, let missing = Self.notice(for: SystemLanguageModel.default.availability) {
            notice = missing
            return
        }
        notice = nil
        draftText = ""
        let turn = AskTurn(question: trimmed)
        turns.append(turn)
        begin(turn.id, question: trimmed, retrying: false)
    }

    /// Whether "Try Again" is offered on this turn: only on the last turn, and
    /// only when it failed or was stopped. An earlier failed turn has been
    /// asked about since, or the person moved on, so a button on it would add
    /// a second copy of a question the chat has already left behind.
    func offersTryAgain(_ id: UUID) -> Bool {
        guard let last = turns.last, last.id == id else { return false }
        switch last.state {
        case .failed, .stopped: return true
        case .lookingUp, .answering, .answered: return false
        }
    }

    /// "Try Again" on the last turn when it failed or was stopped: asks its
    /// stored question once more through `ask(_:)`, so it is refused while an
    /// answer is in progress and meets the same availability check. The answer
    /// goes in a new turn at the end of the chat, because only the last turn
    /// can be in progress and the turns before it never change; the turn it
    /// retries stays as it was.
    func tryAgain(_ id: UUID) {
        guard offersTryAgain(id), let turn = turns.last else { return }
        ask(turn.question)
    }

    /// Cancels any answer, empties the chat and drops the session.
    func newChat() {
        closeRun()
        dropSession(carrying: false)
        draftText = ""
        turns = []
        firstTurnToday = 0
        notice = nil
        refreshAvailability()
    }

    /// Changes one turn, for the answer working it out; a turn no longer there is left alone.
    func update(_ id: UUID, _ change: (inout AskTurn) -> Void) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        change(&turns[index])
    }

    /// What a tool asks for. An answer in progress, asked in the session it began
    /// under, goes through its gate. Any other lookup, such as a tool of a session
    /// that was dropped, still gets its figure but is recorded nowhere.
    /// The synchronous lookup rebuilds History's day index when it is behind, so
    /// this is called only when a tool runs.
    func lookup(name: String, arguments: [String: String], generation: Int) -> String {
        if generation == self.generation, isAnswering, let gate, gate.isOpen {
            return gate.lookup(name: name, arguments: arguments)
        }
        let closed = makeGate()
        closed.isOpen = false
        return closed.lookup(name: name, arguments: arguments)
    }

    /// The period a tool's text names, read in the store's calendar and clock,
    /// so "monday" is the Monday the lookups mean; nil when it names none.
    func range(_ raw: String) -> AskRange? {
        AskRange.asked(raw, now: store?.now() ?? Date(), calendar: store?.periodCalendar ?? Calendar.current.forPeriods)
    }

    /// The session carries the date it was built under, so one kept across
    /// midnight is dropped when the sheet opens and when a question is asked,
    /// unless an answer is being worked out, and nothing it said is carried
    /// into the next. A sheet left open past midnight is not opened again. What
    /// the sheet shows stays; the next ask builds a session under today's date.
    func retireStaleSession() {
        guard !isAnswering, let built = sessionDay ?? carriedDay, built != dayStart() else { return }
        dropSession(carrying: false)
        firstTurnToday = turns.count
    }

    /// Forgets the model's session, so a tool still running for it is stale.
    /// `carrying` keeps the last two finished turns of today, for the next
    /// session to be told what was said; without it nothing is carried.
    func dropSession(carrying: Bool) {
        carried = carrying ? Array(turns.dropFirst(firstTurnToday).filter { $0.state == .answered }.suffix(2)) : []
        carriedDay = carrying ? sessionDay ?? dayStart() : nil
        session = nil
        sessionDay = nil
        generation += 1
    }

    /// After an answer: the next question gets a session that never saw this
    /// one's lookups, so asking again looks again. Kept in one session, a figure
    /// from the morning was repeated in the afternoon as if it were current, and
    /// the lookups of a few answers filled the model's context. The last two
    /// turns are carried, without their figures (`instructions`). An answer that
    /// finished after midnight is left to `retireStaleSession`.
    func renewSession() {
        guard let day = sessionDay, day == dayStart() else { return }
        dropSession(carrying: true)
        sessionDay = day
        // Built while the answer is read, so the next question does not wait for it.
        if #available(macOS 26, *), responder == nil { liveSession().prewarm() }
    }

    /// An answer started under today's date dates the session it belongs to.
    func stampSessionDay() {
        sessionDay = sessionDay ?? dayStart()
    }

    func openIntelligenceSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// For snapshots and fixtures only: shows a chat without asking the model.
    func present(turns: [AskTurn]) {
        closeRun()
        self.turns = turns
        firstTurnToday = 0
    }

    // MARK: - The model

    @available(macOS 26, *)
    func liveSession() -> LanguageModelSession {
        if let existing = session as? LanguageModelSession { return existing }
        let tools = AskLookups.all.compactMap { try? AskOnDeviceTool($0, model: self, generation: generation) }
        let instructions = Self.instructions(today: today(), carrying: carried)
        let fresh = LanguageModelSession(tools: tools, instructions: instructions)
        session = fresh
        sessionDay = dayStart()
        carried = []
        carriedDay = nil
        return fresh
    }

    /// Today in the calendar the periods are worked out in, so "this week"
    /// means the same day to the model as to the lookups.
    func today() -> String {
        let calendar = store?.periodCalendar ?? Calendar.current.forPeriods
        let format = DateFormats.australian("EEEE d MMMM yyyy", in: calendar.timeZone)
        return format.string(from: store?.now() ?? Date())
    }

    func dayStart() -> Date {
        (store?.periodCalendar ?? Calendar.current.forPeriods).startOfDay(for: store?.now() ?? Date())
    }

    /// Each rule answers a way the on-device model went wrong in a probe of
    /// twenty questions (2026-10-10): a month given as the best day, a past
    /// period in the present tense, September's figures given for August,
    /// sums and averages of its own that were wrong, and today's figures
    /// taken for a habit. Every session after the first is told the last two
    /// turns, as plain text with no lookup output and without their figures,
    /// which may have changed. The locale is said in the words Apple gives for it.
    static func instructions(today: String, carrying: [AskTurn] = [],
                             locale: String = Locale.current.identifier) -> String {
        let said = carrying.map {
            " Earlier in this chat the user asked “\($0.question)” and you answered "
                + "“\(AskEvidence.withoutFigures($0.answer))”."
        }
        return "You are Ask Daybook, answering strictly about the user's Daybook data, how Daybook works, "
            + "and Daybook settings. Politely decline unrelated topics and steer back to Daybook. Today is \(today). "
            + "The person's locale is \(locale). Answer in the language of the question, but always give the "
            + "tools the period, topic, setting and value in English: “letzte Woche” is last week. "
            + "Look figures, rules, and settings up with the tools and answer only from what they return. "
            + "Give the tools the period as the question says it, such as this week, monday, august, "
            + "last tuesday, last 7 days, 3 october or 2025, and let the tools work out the dates. "
            + "Look every figure up again for each question, even one asked before: figures change during the day. "
            + "When the question names no period, use all time; questions about habits, such as "
            + "when do I focus best, cover all time. "
            + "To compare two periods, use compareFocus with each period as the question says it. "
            + "Use daybookGuide to explain how Daybook counts time or read current settings, and use "
            + "proposeSettingChange to offer a one-click button when the user wants to change a setting. "
            + "Never confuse app time (live frontmost active window time, paused after 3m idle), "
            + "focus time (timed focus sessions), and goal credit (focus time with active app use). "
            + "If a tool says a date does not exist or a period could not be read, tell the user so. "
            + "Answer what was asked: a question about a day is answered with a day, not a week or a month. "
            + "Copy durations, dates, clock ranges, and names exactly as the tools give them—never mistake "
            + "a duration like 4h 25m for a clock time like 4:25pm. "
            + "Never add, subtract, average or compare numbers yourself; the tools give totals, averages, "
            + "the longest session and the difference between two periods. "
            + "Speak of days and periods that are over in the past tense. "
            + "On follow-up questions, address the user's new angle directly and never repeat an earlier reply word-for-word. "
            + "If the tools find nothing, say so plainly. Answer concisely in one to four sentences."
            + said.joined()
    }
}
