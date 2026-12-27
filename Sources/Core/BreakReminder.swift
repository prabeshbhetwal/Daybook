import Foundation

/// Continuous computer use, measured from the usage stretches rather than from
/// session time: the case that actually hurts is grinding for hours without
/// ever pressing Start. The usage tracker already excludes idle time, so this is
/// real work, not a frontmost app on an untouched machine.
///
/// Pure and headless. Every threshold rule is tested against an injected clock.
struct BreakReminder {

    /// Two prompts closer together than this are noise, whatever the tiers say.
    /// Guards the boundary case where the deepest due tier flickers between two
    /// levels as a gap ages past one tier's reset length but not another's.
    static let minimumSpacing: TimeInterval = 60

    /// The least time between two cards that each ask for a real break: the
    /// main one and the long-stretch guard.
    static let largeSpacing: TimeInterval = 15 * 60

    /// Everything the surfaces need, from one sort of the archive.
    ///
    /// The pieces below are each cheap once the stretches are ordered — every
    /// walk stops at the first qualifying gap, so it touches only the current
    /// run — but the sort is not, and this runs on a timer. Calling `dueTier`,
    /// `next` and `prompt` separately re-sorted twenty thousand records three
    /// times a tick.
    struct Evaluation {
        let due: BreakTier?
        let next: (tier: BreakTier, seconds: TimeInterval)?
        let prompt: BreakPrompt?
        /// The clock the answer was worked from: the one passed in, less the
        /// floors and the Later that could not be believed. A caller that keeps
        /// the clock compares it with its own to keep what was dropped dropped.
        let clock: BreakClock
        /// What Start break would begin with right now.
        let breakLength: TimeInterval
    }

    /// A notice dated after `now` (or non-finite) comes from a clock that
    /// stepped backward and must not silence break reminders until wall time
    /// catches up.
    static func sanitizedNotice(_ last: BreakNotice?, now: Date) -> BreakNotice? {
        guard let last, last.at.timeIntervalSinceReferenceDate.isFinite, last.at <= now else {
            return nil
        }
        return last
    }

    /// Remaining seconds before a buttonless Eyes (`.micro`) notice may speak
    /// again under `last` and `clock.snooze`. Zero when Eyes is free to fire now.
    private static func microHoldRemaining(plan: BreakPlan, now: Date,
                                           last: BreakNotice?, clock: BreakClock) -> TimeInterval {
        guard let work = plan.workLength(.micro) else { return 0 }
        var hold: TimeInterval = 0
        var afterLater = false
        if let snooze = clock.snooze {
            if BreakTier.micro <= snooze.tier, now < snooze.until {
                hold = max(hold, snooze.until.timeIntervalSince(now))
            }
            afterLater = snooze.tier == .micro
        }
        if let last, !(afterLater && last.at < (clock.snooze?.until ?? .distantPast)) {
            let since = now.timeIntervalSince(last.at)
            if since < minimumSpacing {
                hold = max(hold, minimumSpacing - since)
            }
            let lastWork = plan.workLength(last.tier)
                ?? (last.tier == .cognitive ? plan.rhythm?.work : nil)
                ?? last.tier.workThreshold
            let sameRhythm = last.work.map { $0 == lastWork } ?? true
            if BreakTier.micro <= last.tier, since < work, sameRhythm {
                hold = max(hold, work - since)
            }
        }
        return hold
    }

    /// What is due and what to say about it, under `plan`: every length and
    /// rest comes from the plan, none from the tier.
    ///
    /// Eyes (`.micro`) restarts after a gap at the idle cutoff; the main
    /// rhythm (`.cognitive`) and the guard (`.ultradian`) after a credited
    /// rest, or under Flow after a gap that reaches the suggestion for the
    /// work before it. Skip and Later live in the clock.
    static func evaluate(_ stretches: [AppUsageSession],
                         now: Date,
                         last: BreakNotice?,
                         plan: BreakPlan = .standard,
                         clock: BreakClock = BreakClock(),
                         endOrdered: Bool = false) -> Evaluation {
        // Floors, a Later, and any future notice that cannot be genuine are
        // dropped here, not left to the caller: see `BreakClock.sanitized`.
        var clock = clock.sanitized(now: now)
        let notice = sanitizedNotice(last, now: now)
        let tiers = plan.tiers
        let ordered = latestRun(stretches, now: now, reaching: plan.reach, endOrdered: endOrdered)
        var counted: [BreakTier: BreakRun] = [:]
        var left: [BreakTier: TimeInterval] = [:]
        for tier in tiers {
            let found = count(tier, plan: plan, ordered: ordered, clock: clock, now: now)
            counted[tier] = found
            left[tier] = max(0, (plan.workLength(tier) ?? 0) - found.seconds)
        }
        // Track whether each tier's raw work crossed its threshold before
        // advancing an already-delivered buttonless Eyes notice to its next
        // repeat window, so an active Later snooze is judged against real work.
        let rawDue = tiers.reversed().first { left[$0] == 0 }
        var snoozeDue = rawDue
        var snoozeRunStart = clock.snooze.flatMap { counted[$0.tier]?.start }
        // When Pomodoro mutes only `.cognitive` delivery, keep an active
        // `.cognitive` Later snooze intact unless the user actually took a rest.
        if plan.mainRhythmMuted, clock.snooze?.tier == .cognitive, let work = plan.rhythm?.work {
            let mainRun = count(.cognitive, plan: plan, ordered: ordered, clock: clock, now: now)
            if mainRun.seconds >= work {
                snoozeDue = max(snoozeDue ?? .cognitive, .cognitive)
                snoozeRunStart = mainRun.start
            }
        }
        clock.dropStaleSnooze(due: snoozeDue, runStart: snoozeRunStart)

        // Eyes has no buttons and a 30s look-away leaves no 3m idle gap, so
        // once it has been delivered (or is held by repeat spacing / snooze)
        // its remaining time advances to when it can next speak instead of
        // staying stuck at 0 ("Break due") until the next deeper break.
        if let rawMicroLeft = left[.micro] {
            let hold = microHoldRemaining(plan: plan, now: now, last: notice, clock: clock)
            if hold > rawMicroLeft {
                left[.micro] = hold
            }
        }

        // Eyes keeps out of the way of a main break or the guard that is due,
        // about to be, or would quiet Eyes before it can come due: for this
        // answer it counts as off, neither due nor next.
        var live = tiers
        if let eyesLeft = left[.micro], tiers.contains(where: {
            $0 != .micro && (left[$0] ?? .infinity) - eyesLeft <= BreakPlan.eyesQuietBefore + 1e-9
        }) {
            live.removeAll { $0 == .micro }
        }
        // Nor does it speak in a block of work that began with a break the
        // person took, until that block's own break. Taking every break used
        // to bring twice the cards that ignoring them all did.
        if tiers.contains(.cognitive), let rested = clock.floors[.cognitive], clock.credits.contains(rested),
           (counted[.cognitive]?.start).map({ $0.timeIntervalSince(rested) < plan.rest(.cognitive) }) ?? true {
            live.removeAll { $0 == .micro }
        }
        let due = live.reversed().first { left[$0] == 0 }

        // Written out rather than chained: the inferred tuple type defeats the
        // type checker inside a `map`/`min` pipeline.
        var next: (tier: BreakTier, seconds: TimeInterval)?
        for tier in live {
            let remaining: TimeInterval = left[tier] ?? 0
            guard let best = next else {
                next = (tier: tier, seconds: remaining)
                continue
            }
            // Ties go to the deeper tier: reaching both at once means the
            // serious one, not the thirty-second one.
            if remaining < best.seconds || (remaining == best.seconds && tier > best.tier) {
                next = (tier: tier, seconds: remaining)
            }
        }
        // Flow suggests its break from the guard's run, whether or not the
        // guard itself is on.
        let flowWork = plan.isFlow
            ? (counted[.ultradian] ?? count(.ultradian, plan: plan, ordered: ordered, clock: clock, now: now)).seconds
            : 0
        // Pomodoro's long break, once enough cycles are behind.
        let longBreak = BreakCycles.longBreakNext(plan: plan, ordered: ordered, now: now,
                                                  credits: clock.credits)
        var shown: BreakPrompt?
        if let tier = due, let found = counted[tier] {
            shown = prompt(for: tier, run: found, plan: plan, ordered: ordered,
                           now: now, last: notice, clock: clock, longBreak: longBreak)
        }
        return Evaluation(due: due, next: next, prompt: shown, clock: clock,
                          breakLength: longBreak ?? plan.breakLength(flowWork: flowWork))
    }

    /// What `tier` has counted since its floor, up to the first gap that
    /// restarts it. The guard under Flow follows Flow's own rest rule.
    private static func count(_ tier: BreakTier, plan: BreakPlan, ordered: [AppUsageSession],
                              clock: BreakClock, now: Date) -> BreakRun {
        let mine = BreakClock.clip(ordered, at: clock.floors[tier])
        if tier == .ultradian, plan.isFlow { return BreakCycles.flowRun(mine, now: now) }
        return run(sorted: mine, now: now, restingAtLeast: plan.rest(tier))
    }

    /// How far back the walks below are expected to reach. A person rests
    /// within a day; a run that does not is still read in full, just slower.
    static let runLookback: TimeInterval = 24 * 3600

    /// The stretches newest-end first, as far as any walk here can read them.
    ///
    /// Every walk stops at the first gap of at least its rest, and none rests
    /// longer than `rest`, so the walks only ever read the latest run. History
    /// is uncapped: sorting all of it every five seconds grew without bound,
    /// about 43 ms a check at 80,000 records. Only the last day is sorted, and
    /// the whole history only when the run could reach past it. Filtering
    /// keeps the original order, so a tie sorts exactly as it would in full.
    private static func latestRun(_ stretches: [AppUsageSession], now: Date,
                                  reaching rest: TimeInterval,
                                  endOrdered: Bool = false) -> [AppUsageSession] {
        let horizon = now.addingTimeInterval(-runLookback)
        let recent: [AppUsageSession]
        if endOrdered {
            var tail: [AppUsageSession] = []
            for stretch in stretches.reversed() {
                if stretch.end < horizon { break }
                tail.append(stretch)
            }
            recent = tail
        } else {
            recent = stretches.filter { $0.end >= horizon }.sorted { $0.end > $1.end }
        }
        var boundary = now
        for stretch in recent {
            if boundary.timeIntervalSince(stretch.end) >= rest { return recent }
            boundary = stretch.start
        }
        // Everything left ends before the horizon, so a gap at least this long
        // follows the run and every walk stops inside it.
        if boundary.timeIntervalSince(horizon) >= rest { return recent }
        return endOrdered ? Array(stretches.reversed()) : stretches.sorted { $0.end > $1.end }
    }

    /// Walks backwards from now, summing attended time, stopping at the first
    /// gap long enough to count as rest at this depth. Gap time is never added —
    /// only work is.
    static func worked(_ stretches: [AppUsageSession],
                       now: Date,
                       restingAtLeast rest: TimeInterval) -> TimeInterval {
        worked(sorted: stretches.sorted { $0.end > $1.end }, now: now, restingAtLeast: rest)
    }

    private static func worked(sorted ordered: [AppUsageSession],
                               now: Date,
                               restingAtLeast rest: TimeInterval) -> TimeInterval {
        run(sorted: ordered, now: now, restingAtLeast: rest).seconds
    }

    /// The work behind `worked` and when that unbroken run began, nil when
    /// there is none.
    private static func run(sorted ordered: [AppUsageSession],
                            now: Date,
                            restingAtLeast rest: TimeInterval) -> BreakRun {
        var total: TimeInterval = 0
        var boundary = now
        var start: Date?
        for stretch in ordered {
            if boundary.timeIntervalSince(stretch.end) >= rest { break }
            total += stretch.seconds
            boundary = stretch.start
            start = stretch.start
        }
        return (total, start)
    }

    // The three below are conveniences over `evaluate`, not second copies of it.
    // Writing them out again is how the goal bar and the archive ended up with
    // two versions of one rule that disagreed; there is one implementation here
    // and these are windows onto it.

    /// The deepest tier currently due, or nil.
    static func dueTier(_ stretches: [AppUsageSession], now: Date) -> BreakTier? {
        evaluate(stretches, now: now, last: nil).due
    }

    /// The prompt to show, or nil when nothing is due or it was said recently.
    ///
    /// Escalation is immediate — reaching ninety minutes should not wait out the
    /// fifty-minute tier's quiet period — but anything at or below the last tier
    /// waits for that tier's own interval to pass. A tier that fires, is
    /// ignored, and stays due therefore repeats at its own cadence rather than
    /// continuously.
    static func prompt(_ stretches: [AppUsageSession],
                       now: Date,
                       last: BreakNotice?) -> BreakPrompt? {
        evaluate(stretches, now: now, last: last).prompt
    }

    /// Whichever app took a majority of the continuous stretch, and how much
    /// of it. A scattered stretch with no majority names nothing rather than
    /// picking whatever happened to be frontmost when the timer expired — and
    /// "most" means more than half, not the 40% it used to mean.
    static func dominantApp(_ stretches: [AppUsageSession],
                            now: Date,
                            within rest: TimeInterval) -> String? {
        dominant(stretches, now: now, within: rest)?.name
    }

    static func dominant(_ stretches: [AppUsageSession],
                         now: Date,
                         within rest: TimeInterval) -> (name: String, share: Double)? {
        let ordered = stretches.sorted { $0.end > $1.end }
        var totals: [String: (name: String, seconds: TimeInterval)] = [:]
        var boundary = now
        var overall: TimeInterval = 0
        for stretch in ordered {
            if boundary.timeIntervalSince(stretch.end) >= rest { break }
            let existing = totals[stretch.bundleID]
            totals[stretch.bundleID] = (stretch.appName,
                                        (existing?.seconds ?? 0) + stretch.seconds)
            overall += stretch.seconds
            boundary = stretch.start
        }
        guard overall > 0,
              // Deterministic on a tie, so the same stretch never names two
              // different apps on two consecutive evaluations.
              let top = totals.max(by: {
                  ($0.value.seconds, $1.key) < ($1.value.seconds, $0.key)
              }),
              top.value.seconds / overall > 0.5 else { return nil }
        let name = top.value.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.lowercased() != "unknown" else { return nil }
        return (name, top.value.seconds / overall)
    }

    /// The next tier to come due and how long until it does — for the menu bar
    /// countdown. The soonest one, which is not always the shallowest: after a
    /// short pause the eye-strain clock has restarted while the deeper ones
    /// have not, so the deeper break is the one arriving first.
    static func next(_ stretches: [AppUsageSession],
                     now: Date) -> (tier: BreakTier, seconds: TimeInterval)? {
        evaluate(stretches, now: now, last: nil).next
    }
}
