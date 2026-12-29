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
            store.engine.store.finishLineSettledDay = CalendarDay(store.now(), calendar: store.periodCalendar)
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
