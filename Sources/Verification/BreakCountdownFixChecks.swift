import Foundation

/// Regression checks for break countdown honesty:
/// 1. Eyes (`.micro`) never counts down when a deeper break will silence it
///    before Eyes can ever come due (Pomodoro 25m, short Custom blocks, or
///    short idle pauses that reset Eyes while a deeper tier keeps running).
/// 2. The popover break countdown (`SessionStore.breakLabel`) rounds minutes up
///    like `BreakCountdown.text` instead of flooring via `Tokens.preciseDuration`.
enum BreakCountdownFixChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Eyes never counts down when a deeper break will silence it before it comes due",
         eyesNeverCountsDownWhenSilencedBeforeDue),
        ("The popover break countdown rounds minutes up and splits hours cleanly",
         breakLabelRoundsUpAndSplitsHours),
    ]

    private static let start = SelfTest.base

    private static func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private static func stretch(_ fromMinutes: Double, _ toMinutes: Double) -> AppUsageSession {
        AppUsageSession(bundleID: "com.a", appName: "Alpha",
                        start: at(fromMinutes), end: at(toMinutes))
    }

    private static func plan(_ preset: BreakPreset?, eyes: Bool = true, guardMinutes: Int? = 90,
                             custom: CustomRhythm = CustomRhythm()) -> BreakPlan {
        BreakPlan(rhythm: preset.map { BreakRhythm($0, custom: custom) }, eyes: eyes,
                  guardLength: guardMinutes.map { TimeInterval($0 * 60) }, override: nil)
    }

    private static func eyesNeverCountsDownWhenSilencedBeforeDue() -> [String] {
        var problems: [String] = []
        let pomodoro = plan(.pomodoro)

        // Under Pomodoro (25m) with Eyes (20m), Eyes would always be silenced at 20m
        // (5m before the main break), so it must never claim to be next.
        let p0 = BreakReminder.evaluate([], now: start, last: nil, plan: pomodoro)
        expect(p0.due == nil && p0.next?.tier == .cognitive && p0.next?.seconds == 1_500,
               "Pomodoro at 0m names cognitive (25m), not Eyes; got \(String(describing: p0.next))", &problems)

        let p10 = BreakReminder.evaluate([stretch(0, 10)], now: at(10), last: nil, plan: pomodoro)
        expect(p10.due == nil && p10.next?.tier == .cognitive && p10.next?.seconds == 900,
               "Pomodoro at 10m names cognitive (15m), got \(String(describing: p10.next))", &problems)

        let p1955End = start.addingTimeInterval(1_195)
        let p1955 = BreakReminder.evaluate(
            [AppUsageSession(bundleID: "com.a", appName: "Alpha", start: start, end: p1955End)],
            now: p1955End, last: nil, plan: pomodoro)
        expect(p1955.due == nil && p1955.next?.tier == .cognitive && p1955.next?.seconds == 305,
               "Pomodoro at 19m55s names cognitive (305s), got \(String(describing: p1955.next))", &problems)

        // Sub-second fractional duration where naive `(1500 - s) - (1200 - s)` exceeds 300.0 by 1 ULP.
        let fracEnd = start.addingTimeInterval(176.1)
        let pFrac = BreakReminder.evaluate(
            [AppUsageSession(bundleID: "com.a", appName: "Alpha", start: start, end: fracEnd)],
            now: fracEnd, last: nil, plan: pomodoro)
        expect(pFrac.due == nil && pFrac.next?.tier == .cognitive,
               "Pomodoro at fractional 176.1s must not flicker back to Eyes, got \(String(describing: pFrac.next))",
               &problems)

        // Skipping the main break under Pomodoro pushes it 25m away, so Eyes (already at 26m) is live.
        var skippedPomo = BreakClock()
        skippedPomo.skip(.cognitive, at: at(25))
        let afterSkip = BreakReminder.evaluate([stretch(0, 26)], now: at(26), last: nil,
                                               plan: pomodoro, clock: skippedPomo)
        expect(afterSkip.due == .micro,
               "skipping Pomodoro's main break lets Eyes come due, got \(String(describing: afterSkip.due))",
               &problems)

        // Custom boundary: 22m and 25m quiet Eyes from 0m; 26m lets Eyes show and fire at 20m.
        let custom22 = plan(.custom, custom: CustomRhythm(workMinutes: 22, breakMinutes: 5))
        let custom25 = plan(.custom, custom: CustomRhythm(workMinutes: 25, breakMinutes: 5))
        let custom26 = plan(.custom, custom: CustomRhythm(workMinutes: 26, breakMinutes: 5))
        expect(BreakReminder.evaluate([], now: start, last: nil, plan: custom22).next?.tier == .cognitive,
               "Custom 22m quiets Eyes from 0m", &problems)
        expect(BreakReminder.evaluate([], now: start, last: nil, plan: custom25).next?.tier == .cognitive,
               "Custom 25m quiets Eyes from 0m", &problems)
        expect(BreakReminder.evaluate([], now: start, last: nil, plan: custom26).next?.tier == .micro,
               "Custom 26m keeps Eyes from 0m", &problems)
        expect(BreakReminder.evaluate([stretch(0, 20)], now: at(20), last: nil, plan: custom26).due == .micro,
               "Custom 26m still fires Eyes at 20m (6m before main break)", &problems)

        // Steady (50m) from a fresh start still shows Eyes and fires it at 20m,
        // then advances cleanly to the next countdown once Eyes has fired.
        let steady0 = BreakReminder.evaluate([], now: start, last: nil, plan: .standard)
        expect(steady0.next?.tier == .micro && steady0.next?.seconds == 1_200,
               "Steady at 0m still counts down to Eyes (20m)", &problems)
        let steady20 = BreakReminder.evaluate([stretch(0, 20)], now: at(20), last: nil, plan: .standard)
        expect(steady20.due == .micro && steady20.prompt?.tier == .micro,
               "Steady at 20m fires Eyes", &problems)
        let steady21 = BreakReminder.evaluate([stretch(0, 21)], now: at(21),
                                              last: BreakNotice(tier: .micro, at: at(20), work: 1_200),
                                              plan: .standard)
        expect(steady21.due == nil && steady21.prompt == nil
               && steady21.next?.tier == .micro && steady21.next?.seconds == 19 * 60,
               "Steady at 21m after Eyes fired advances to next Eyes countdown (19m), got due=\(String(describing: steady21.due)) next=\(String(describing: steady21.next))",
               &problems)

        // Short 3m idle gap under Steady resets Eyes while cognitive keeps counting:
        // - 26m worked + 3m idle -> Eyes 20m left, cognitive 24m left (4m apart <= 5m) -> cognitive wins.
        // - 25m worked + 3m idle -> Eyes 20m left, cognitive 25m left (5m apart <= 5m) -> cognitive wins.
        // - 24m worked + 3m idle -> Eyes 20m left, cognitive 26m left (6m apart > 5m)  -> Eyes wins.
        let steadyGap26 = BreakReminder.evaluate([stretch(0, 26)], now: at(29), last: nil, plan: .standard)
        expect(steadyGap26.next?.tier == .cognitive && steadyGap26.next?.seconds == 24 * 60,
               "Steady after 26m + 3m idle names cognitive (24m), got \(String(describing: steadyGap26.next))",
               &problems)
        let steadyGap25 = BreakReminder.evaluate([stretch(0, 25)], now: at(28), last: nil, plan: .standard)
        expect(steadyGap25.next?.tier == .cognitive && steadyGap25.next?.seconds == 25 * 60,
               "Steady after 25m + 3m idle names cognitive (25m), got \(String(describing: steadyGap25.next))",
               &problems)
        let steadyGap24 = BreakReminder.evaluate([stretch(0, 24)], now: at(27), last: nil, plan: .standard)
        expect(steadyGap24.next?.tier == .micro && steadyGap24.next?.seconds == 20 * 60,
               "Steady after 24m + 3m idle still names Eyes (20m), got \(String(describing: steadyGap24.next))",
               &problems)

        // Deep work (90m) and guard-only (No main rhythm + 90m guard) after a 3m idle gap at 66m:
        // Eyes 20m left vs deeper tier 24m left -> deeper tier wins.
        let deepGap66 = BreakReminder.evaluate([stretch(0, 66)], now: at(69), last: nil, plan: plan(.deepWork))
        expect(deepGap66.next?.tier == .cognitive && deepGap66.next?.seconds == 24 * 60,
               "Deep work after 66m + 3m idle names cognitive (24m), got \(String(describing: deepGap66.next))",
               &problems)
        let guardGap66 = BreakReminder.evaluate([stretch(0, 66)], now: at(69), last: nil, plan: plan(nil))
        expect(guardGap66.next?.tier == .ultradian && guardGap66.next?.seconds == 24 * 60,
               "Guard-only after 66m + 3m idle names guard (24m), got \(String(describing: guardGap66.next))",
               &problems)

        // Eyes-only plan still counts down normally.
        let eyesOnly = BreakReminder.evaluate([], now: start, last: nil, plan: plan(nil, eyes: true, guardMinutes: nil))
        expect(eyesOnly.next?.tier == .micro && eyesOnly.next?.seconds == 1_200,
               "Eyes-only plan counts down 20m", &problems)

        return problems
    }

    private static func breakLabelRoundsUpAndSplitsHours() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let origin = BreakRhythmStoreChecks.oct(21, 9, 0)

            @MainActor func label(preset: BreakPreset?, eyes: Bool, guardMinutes: Int? = 90,
                                  workedSeconds: TimeInterval) -> (tier: BreakTier?, label: String) {
                guard let f = BreakRhythmStoreChecks.make(at: origin.addingTimeInterval(workedSeconds)) else {
                    problems.append("could not create isolated preferences")
                    return (nil, "")
                }
                defer { f.close() }
                BreakRhythmStoreChecks.save(f) { schedule in
                    if let preset {
                        schedule.rhythm = preset
                    } else {
                        schedule.weekdays = Array(repeating: .off, count: 7)
                    }
                }
                f.persistence.breakEyes = eyes
                f.persistence.breakGuardEnabled = guardMinutes != nil
                if let guardMinutes { f.persistence.breakGuardMinutes = guardMinutes }
                if workedSeconds > 0 {
                    BreakRhythmStoreChecks.use(f, from: origin, to: origin.addingTimeInterval(workedSeconds))
                }
                f.store.refresh()
                return (f.store.nextBreakTier, f.store.breakLabel)
            }

            // Pomodoro (25m = 1500s) with Eyes on: never shows phantom Look away, and rounds up minutes.
            let p5s = label(preset: .pomodoro, eyes: true, workedSeconds: 5) // 1495s left -> 25m
            expect(p5s.tier == .cognitive && p5s.label == "Break in 25m",
                   "Pomodoro at 5s worked (24m55s left) reads Break in 25m, got \(p5s.label)", &problems)
            let p1955 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_195) // 305s left -> 6m
            expect(p1955.tier == .cognitive && p1955.label == "Break in 6m",
                   "Pomodoro at 19m55s worked (5m05s left) reads Break in 6m, got \(p1955.label)", &problems)
            let p2000 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_200) // 300s left -> 5m
            expect(p2000.tier == .cognitive && p2000.label == "Break in 5m",
                   "Pomodoro at 20m00s worked (5m00s left) reads Break in 5m, got \(p2000.label)", &problems)
            let p2005 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_205) // 295s left -> 5m (not 4m!)
            expect(p2005.tier == .cognitive && p2005.label == "Break in 5m",
                   "Pomodoro at 20m05s worked (4m55s left) reads Break in 5m, got \(p2005.label)", &problems)
            let p2305 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_385) // 115s left -> 2m (not 1m!)
            expect(p2305.tier == .cognitive && p2305.label == "Break in 2m",
                   "Pomodoro at 23m05s worked (1m55s left) reads Break in 2m, got \(p2305.label)", &problems)
            let p2400 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_440) // 60s left -> 60s
            expect(p2400.tier == .cognitive && p2400.label == "Break in 60s",
                   "Pomodoro at 24m00s worked (60s left) reads Break in 60s, got \(p2400.label)", &problems)
            let p2455 = label(preset: .pomodoro, eyes: true, workedSeconds: 1_495) // 5s left -> 5s
            expect(p2455.tier == .cognitive && p2455.label == "Break in 5s",
                   "Pomodoro at 24m55s worked (5s left) reads Break in 5s, got \(p2455.label)", &problems)

            // Hours and minutes (>= 60m) round up cleanly too.
            let g5s = label(preset: nil, eyes: false, guardMinutes: 90, workedSeconds: 5) // 5395s -> 1h 30m
            expect(g5s.tier == .ultradian && g5s.label == "Long break in 1h 30m",
                   "90m guard at 5s worked (89m55s left) reads Long break in 1h 30m, got \(g5s.label)", &problems)
            let g3005 = label(preset: nil, eyes: false, guardMinutes: 90, workedSeconds: 1_805) // 3595s -> 1h
            expect(g3005.tier == .ultradian && g3005.label == "Long break in 1h",
                   "90m guard at 30m05s worked (59m55s left) reads Long break in 1h, got \(g3005.label)", &problems)
            let g3100 = label(preset: nil, eyes: false, guardMinutes: 90, workedSeconds: 1_860) // 3540s -> 59m
            expect(g3100.tier == .ultradian && g3100.label == "Long break in 59m",
                   "90m guard at 31m00s worked (59m00s left) reads Long break in 59m, got \(g3100.label)", &problems)

            // Direct formatter boundaries and totality (never traps on damaged inputs).
            let directCases: [(TimeInterval, String)] = [
                (0, "0s"), (-5, "0s"), (0.1, "1s"), (1, "1s"), (59.1, "60s"), (60, "60s"),
                (60.5, "2m"), (61, "2m"), (115, "2m"), (120, "2m"), (295, "5m"), (300, "5m"),
                (3_540, "59m"), (3_541, "1h"), (3_600, "1h"), (3_601, "1h 1m"),
                (5_395, "1h 30m"), (5_400, "1h 30m"), (10_800, "3h"),
            ]
            for (seconds, expected) in directCases {
                let got = BreakCountdown.until(remaining: seconds)
                expect(got == expected,
                       "BreakCountdown.until(\(seconds)) expected \(expected), got \(got)", &problems)
            }
            for damaged: TimeInterval in [.nan, .infinity, -.infinity, 1e300, -1e300] {
                let got = BreakCountdown.until(remaining: damaged)
                expect(!got.isEmpty, "BreakCountdown.until(\(damaged)) must stay total", &problems)
            }

            return problems
        }
    }
}
