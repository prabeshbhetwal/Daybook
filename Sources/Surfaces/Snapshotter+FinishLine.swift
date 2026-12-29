import Foundation
import SwiftUI

extension Snapshotter {
    static func finishLineStore(for scenario: SnapshotScenario) -> SessionStore {
        let baseScenario: SnapshotScenario
        switch scenario {
        case .finishLineRibbon: baseScenario = .storyDayMidday
        case .finishLineQuiet: baseScenario = .storyDayEvening
        case .finishLineReview: baseScenario = .dailyReview
        case .finishLineMorning: baseScenario = .storyBriefing
        default: baseScenario = .storyDayMidday
        }
        let store = dayReadingStore(for: baseScenario)
        store.engine.store.finishLineMinute = 17 * 60 + 30
        if scenario == .finishLineQuiet {
            store.engine.store.dailyGoal = 4 * 3_600
            store.engine.store.streakMinimum = 5 * 3_600
            store.engine.store.finishLineSettledDays = [CalendarDay(store.now(), calendar: store.periodCalendar)]
            // Enable Activity Rules with an uncovered focused stretch outside
            // sessions today, so the quiet fixture verifies the factual reason
            // stays while the "Open a stretch below to log it." invitation goes quiet.
            store.engine.store.activityRuleAutomationEnabled = true
            store.engine.store.guessUnassignedApps = false
            let cal = store.periodCalendar
            let today = cal.startOfDay(for: store.now())
            let outsideStart = cal.date(bySettingHour: 16, minute: 15, second: 0, of: today) ?? today
            let outsideEnd = cal.date(bySettingHour: 16, minute: 40, second: 0, of: today) ?? outsideStart
            _ = store.usage?.record(AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                                                    start: outsideStart, end: outsideEnd))
            // Create a real next-step prompt on today's latest unnamed focus
            // stretch: it goes quiet after the finish line while the earlier
            // saved next step stays offered.
            if let promptTarget = store.engine.archive.records(on: store.now()).last(where: {
                $0.countsAsFocus && store.sessionMetadata(for: $0.id)?.hasStoredNextStep != true
            }) {
                store.nextStepPromptID = promptTarget.id
            }
        } else if scenario == .finishLineReview {
            _ = store.saveTomorrowIntention("Finish the field guide maps before lunch", from: store.now())
        } else if scenario == .finishLineMorning {
            let today = CalendarDay(store.now(), calendar: store.periodCalendar)
            store.engine.store.firstThingTomorrow = TomorrowIntention(
                text: "Finish the field guide maps before lunch",
                forDay: today,
                dismissed: false)
        }
        store.refresh()
        return store
    }

    static func finishLineMomentView() -> some View {
        let store = finishLineStore(for: .finishLineReview)
        let content = store.finishLineMomentContent(at: store.now())
            ?? (title: "That's the day",
                detail: "4h 10m focused. Your longest unbroken stretch lasted 2h 30m.",
                day: store.now())
        return RewardHUD.snapshotViewForFinishLine(title: content.title, detail: content.detail)
    }
}
