#if DAYBOOK_VERIFICATION
import Foundation

extension FixtureFactory {
    static func awardsStore() -> SessionStore {
        let store = self.store(for: .firstRun, accurateUsage: true)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: store.now())
        let names = ["Draft the next chapter", "Assemble the field notes", "Review the illustrations"]
        store.engine.store.dailyGoal = 2 * 3_600
        for daysAgo in (0...34).reversed() {
            guard let date = calendar.date(byAdding: .day, value: -daysAgo, to: today),
                  let start = calendar.date(bySettingHour: daysAgo == 0 ? 6 : 9, minute: 0, second: 0, of: date) else { continue }
            let seconds: TimeInterval = Double(3 * 60 + (daysAgo % 4) * 12) * 60
            let end = start.addingTimeInterval(seconds)
            store.engine.archive.append(SessionRecord(name: names[daysAgo % names.count], workType: .deepWork,
                                                       start: start, end: end, workSeconds: seconds))
            store.usage?.record(AppUsageSession(bundleID: "com.example.editor", appName: "Editor", start: start, end: end))
        }
        store.observeEarnedAwards(force: true)
        return store
    }
}
#endif
