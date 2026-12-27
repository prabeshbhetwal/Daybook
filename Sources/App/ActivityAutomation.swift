import Foundation

protocol ActivityDeadlineCancellation: AnyObject { func cancel() }
protocol ActivityDeadlineScheduling {
    func schedule(at date: Date, _ action: @escaping () -> Void) -> ActivityDeadlineCancellation
}

private final class DispatchActivityDeadline: ActivityDeadlineCancellation {
    let item: DispatchWorkItem
    init(_ item: DispatchWorkItem) { self.item = item }
    func cancel() { item.cancel() }
}

struct MainActivityDeadlineScheduler: ActivityDeadlineScheduling {
    func schedule(at date: Date, _ action: @escaping () -> Void) -> ActivityDeadlineCancellation {
        let item = DispatchWorkItem(block: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow),
                                      execute: item)
        return DispatchActivityDeadline(item)
    }
}

final class ActivityAutomation {
    private var detector = ActivityRuleDetector()
    private let scheduler: ActivityDeadlineScheduling
    private let inputProvider: () -> ActivityRuleInput
    private let applyResult: (ActivityRuleResult) -> Void
    private var cancellation: ActivityDeadlineCancellation?
    private var scheduledDeadline: ActivityQualifyingDeadline?
    private(set) var pendingChoice: ActivityQuietChoice?

    init(scheduler: ActivityDeadlineScheduling,
         input: @escaping () -> ActivityRuleInput,
         apply: @escaping (ActivityRuleResult) -> Void) {
        self.scheduler = scheduler
        self.inputProvider = input
        self.applyResult = apply
    }

    deinit { cancellation?.cancel() }

    func cancel() {
        cancellation?.cancel()
        cancellation = nil
        scheduledDeadline = nil
        pendingChoice = nil
        detector.reset()
    }

    func observe(_ input: ActivityRuleInput) {
        if let choice = pendingChoice, !choiceStillValid(choice, under: input) {
            pendingChoice = nil
            applyResult(.none)
        }
        let result = detector.evaluate(input)
        switch result {
        case .deadline(let deadline):
            guard deadline != scheduledDeadline else { return }
            cancellation?.cancel()
            scheduledDeadline = deadline
            cancellation = scheduler.schedule(at: deadline.fireAt) { [weak self] in
                guard let self, self.scheduledDeadline == deadline else { return }
                self.cancellation = nil
                self.scheduledDeadline = nil
                // Re-enter `observe` so an early timer wakeup or backward clock
                // slew that returns another `.deadline` reschedules cleanly.
                self.observe(self.inputProvider())
            }
        case .none:
            cancellation?.cancel()
            cancellation = nil
            scheduledDeadline = nil
        default:
            cancellation?.cancel()
            cancellation = nil
            scheduledDeadline = nil
            consume(result)
        }
    }

    private func choiceStillValid(_ choice: ActivityQuietChoice, under input: ActivityRuleInput) -> Bool {
        input.automationEnabled && input.trackingEnabled && input.presence == .present
            && !input.pendingManualState && input.ruleVersion == choice.ruleVersion
            && input.foregroundGeneration == choice.foregroundGeneration
            && input.ownership == .none
    }

    private func consume(_ result: ActivityRuleResult) {
        if case .ambiguous(let choice) = result {
            pendingChoice = choice
        } else if case .start = result {
            pendingChoice = nil
        }
        if result != .none { applyResult(result) }
    }

    /// Daybook's own foreground time is not evidence for either
    /// candidate. The already-observed external interval is frozen verbatim.
    func freezeChoiceForControls(at date: Date, input: ActivityRuleInput? = nil) -> ActivityQuietChoice? {
        guard let choice = pendingChoice else { return nil }
        cancellation?.cancel()
        cancellation = nil
        scheduledDeadline = nil
        if let input, !choiceStillValid(choice, under: input) {
            pendingChoice = nil
            applyResult(.none)
            return nil
        }
        // A backwards wall-clock step (NTP or manual clock change) can place
        // `date` before `choice.evidence.start`, which would trap
        // `DateInterval(start:end:)`. Drop the invalidated choice safely.
        guard date >= choice.evidence.start, choice.evidence.end >= choice.evidence.start else {
            pendingChoice = nil
            detector.reset()
            applyResult(.none)
            return nil
        }
        let frozenEnd = min(date, choice.evidence.end)
        let frozen = ActivityQuietChoice(id: choice.id, candidates: choice.candidates,
            evidence: DateInterval(start: choice.evidence.start, end: frozenEnd),
            ruleVersion: choice.ruleVersion, generation: choice.generation,
            foregroundGeneration: choice.foregroundGeneration)
        pendingChoice = frozen
        return frozen
    }

    func choose(ruleID: UUID, using input: ActivityRuleInput) -> ActivityRuleResult? {
        guard let choice = pendingChoice,
              choiceStillValid(choice, under: input),
              input.controlsAreForeground,
              choice.candidates.contains(where: { $0.ruleID == ruleID }),
              let rule = input.rules.first(where: { $0.id == ruleID && $0.isEnabled })
        else {
            if pendingChoice != nil {
                pendingChoice = nil
                applyResult(.none)
            }
            return nil
        }
        let result = ActivityRuleResult.start(ActivityAutomaticAction(
            ruleID: rule.id, ruleName: rule.name, workType: rule.workType,
            evidence: choice.evidence,
            reason: "\(rule.name) chosen for the recorded application interval",
            ruleVersion: choice.ruleVersion, generation: choice.generation,
            expectedRecordID: nil))
        pendingChoice = nil
        applyResult(result)
        return result
    }
}
