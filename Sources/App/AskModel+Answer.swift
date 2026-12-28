import Foundation
import FoundationModels

/// Working out one answer, and the ways it ends. Every answer has a gate of
/// its own, and a gate that is closed is the whole of how an answer that is
/// over stays over: its stream, its progress and its lookups all check the gate
/// before they touch a turn, so nothing from a stopped, ended or replaced
/// answer can land in the one that followed it.
extension AskModel {
    /// A gate for the lookups of one answer. With no handlers, and closed, it
    /// reads the store and records nothing.
    func makeGate(onProgress: @escaping (String) -> Void = { _ in }, onEnd: @escaping () -> Void = {}) -> AskGate {
        AskGate(store: store, period: { [weak self] in self?.range($0) }, onProgress: onProgress, onEnd: onEnd)
    }

    /// Greedy: the same question over the same history gets the same tools
    /// and the same answer. Sampled, one question picked a different tool
    /// from run to run, sometimes the wrong one (probe, 2026-10-10). The
    /// macOS 27 SDK renames the argument and deprecates the old name.
    @available(macOS 26, *)
    private static var options: GenerationOptions {
        #if compiler(>=6.4)
        GenerationOptions(samplingMode: .greedy)
        #else
        GenerationOptions(sampling: .greedy)
        #endif
    }

    // MARK: - Starting

    /// Starts working out `question` for the turn `id`, under a gate of its own.
    /// `retrying`: this is the second try, after the context was full or the
    /// first looked nothing up. `nudged`: the model is told to look it up.
    @available(macOS 26, *)
    func begin(_ id: UUID, question: String, retrying: Bool, nudged: Bool = false) {
        stampSessionDay()
        let gate = makeGate(
            onProgress: { [weak self] line in self?.update(id) { $0.state = .lookingUp(line) } },
            // The gate calls this on the eighth lookup, while it is open.
            onEnd: { [weak self] in self?.end(.failed(AskModel.keptLooking)) })
        gate.evidence = AskEvidence(question: question, today: today())
        self.gate = gate
        answering = Task { [weak self] in
            await self?.respond(to: question, turn: id, gate: gate, retrying: retrying, nudged: nudged)
        }
    }

    @available(macOS 26, *)
    private func respond(to text: String, turn id: UUID, gate: AskGate, retrying: Bool, nudged: Bool) async {
        // Stopped between asking and starting: the model is not asked at all.
        guard gate.isOpen else { return }
        var failure: Error?
        var latest = ""
        let show: (String) -> Void = { [weak self] partial in
            guard gate.isOpen, !partial.isEmpty else { return }
            latest = partial
            // A figure no lookup returned is never on screen, not even while the answer is written.
            guard gate.evidence.unheld(in: partial).isEmpty else { return }
            self?.update(id) { $0.answer = partial; $0.state = .answering }
        }
        do {
            if let responder {
                try await responder(text, show)
            } else {
                let prompt = nudged ? text + "\n" + Self.lookItUp : text
                for try await snapshot in liveSession().streamResponse(to: prompt, options: Self.options) {
                    if Task.isCancelled { break }
                    show(snapshot.content)
                }
            }
        } catch {
            failure = error
        }
        // Stopped, ended or replaced while it ran: that already settled the turn.
        guard gate.isOpen else { return }
        if let failure {
            fail(failure, turn: id, question: text, retrying: retrying)
        } else if latest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A stream that ends with no words is no answer: shown as one, it
            // was a blank reply with nothing to try again.
            end(.failed(Self.cannotAnswer))
        } else {
            settle(latest, turn: id, question: text, gate: gate, retrying: retrying)
        }
    }

    /// Said after the question when a first try looked nothing up.
    private static let lookItUp = "Look this up with the tools before you answer, even if it was asked before."

    /// Shows a finished answer only as far as its lookups bear it out. One with
    /// a figure they did not return, or a figure beside the wrong name, is
    /// replaced by their own wording. One that looked nothing up but gives a
    /// figure, or that answers from memory a question answered with lookups
    /// before, is asked again once and then refused: History may have moved on
    /// since. Asked again, a question about what was recorded needs a lookup of
    /// that, not the guide, and when none is one it rested on before, what the
    /// lookups say is shown, which names what they read.
    @available(macOS 26, *)
    private func settle(_ answer: String, turn id: UUID, question: String, gate: AskGate, retrying: Bool) {
        let supported = gate.evidence.unheld(in: answer).isEmpty
        let earlier = earlierLookups(for: question, before: id)
        let before = Set((earlier ?? []).filter(AskRequest.readsRecord))
        let now = gate.provenance.filter(AskRequest.readsRecord)
        let fromMemory = gate.evidence.isEmpty && (!supported || earlier != nil)
        if fromMemory || (!before.isEmpty && now.isEmpty) {
            if retrying { end(.failed(Self.notLookedUp)) } else { retry(id, question: question, nudged: true) }
            return
        }
        let related = before.isEmpty || !before.isDisjoint(with: now)
        update(id) {
            $0.answer = supported && related ? answer : gate.evidence.wording
            $0.readSomethingElse = !related
        }
        complete(id, gate: gate)
    }

    /// What today's earlier answers to the same question looked up, leaving
    /// out one that read something else; nil when none looked anything up.
    private func earlierLookups(for question: String, before id: UUID) -> [String]? {
        let asked = SearchWords.words(in: question)
        let same = turns.dropFirst(firstTurnToday).filter {
            $0.id != id && $0.state == .answered && !$0.readSomethingElse && !$0.provenance.isEmpty
                && SearchWords.words(in: $0.question) == asked
        }
        return same.isEmpty ? nil : same.flatMap(\.provenance)
    }

    // MARK: - Ending

    /// The send button while answering. The turn keeps what had streamed.
    func stop() {
        end(.stopped)
    }

    /// Shuts the gate and cancels the task of the answer in progress. Whatever
    /// either still does after this is ignored.
    func closeRun() {
        gate?.isOpen = false
        gate = nil
        answering?.cancel()
        answering = nil
    }

    /// Ends the answer in progress as `state`. A failed turn shows its notice
    /// and no half-answer; a stopped one keeps its text. Neither has sources.
    /// However it ends, the session is dropped and the last two finished turns
    /// of today are carried into the next, so a lookup the answer had begun
    /// cannot land in an answer of the session that follows.
    func end(_ state: AskTurnState) {
        guard isAnswering, let id = turns.last?.id else { return }
        let provenance = gate?.provenance ?? []
        closeRun()
        update(id) {
            if case .failed = state { $0.answer = "" }
            $0.state = state
            $0.provenance = provenance
        }
        dropSession(carrying: true)
    }

    /// The model finished: the sources are picked from the answer as it stands,
    /// read against the day it was asked on.
    private func complete(_ id: UUID, gate: AskGate) {
        update(id) {
            $0.state = .answered
            $0.provenance = gate.provenance
            $0.sources = AskSourcePicker.sources(answer: $0.answer, lookups: gate.lookups,
                                                 calendar: gate.calendar, now: gate.asked)
            $0.offers = gate.offers
        }
        closeRun()
        renewSession()
    }

    @available(macOS 26, *)
    private func fail(_ error: Error, turn id: UUID, question: String, retrying: Bool) {
        guard Self.isContextFull(error) else {
            end(.failed(Self.notice(for: error)))
            return
        }
        if retrying { end(.failed(Self.contextFull)) } else { retry(id, question: question) }
    }

    /// The context is full, or the answer rested on no lookup: a fresh session,
    /// told the last two finished turns, is asked the same question once more,
    /// without telling the reader.
    @available(macOS 26, *)
    private func retry(_ id: UUID, question: String, nudged: Bool = false) {
        let sameDay = (sessionDay ?? dayStart()) == dayStart()
        closeRun()
        dropSession(carrying: sameDay)
        if !sameDay { firstTurnToday = max(0, turns.count - 1) }
        update(id) {
            $0.answer = ""
            $0.provenance = []
            $0.state = .lookingUp(nil)
        }
        begin(id, question: question, retrying: true, nudged: nudged)
    }
}
