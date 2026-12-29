import Foundation

extension Snapshotter {
    static func parkWorkStore(for scenario: SnapshotScenario,
                              presentation: SnapshotPresentation = .comfortable) -> SessionStore {
        switch scenario {
        case .focusParking:
            let store = FixtureFactory.store(for: .running)
            let surface: ParkCaptureSurface = presentation == .popover ? .popover : .focus
            _ = store.parkRunningWork(on: surface)
            store.parkDraft?.text = "Check retry handling on the webhook parser"
            return store
        case .focusParked:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            let moment = store.now()
            let record = SessionRecord(
                name: "Webhook parser",
                workType: .deepWork,
                start: moment.addingTimeInterval(-3_120),
                end: moment.addingTimeInterval(-720),
                workSeconds: 2_400
            )
            store.engine.archive.append(record)
            _ = store.changeNextStep(.park("Finish retry backoff tests on line 84", at: record.end),
                                     for: record.id, expecting: nil)
            store.setDashboardVisible(true)
            store.refresh()
            return store
        case .focusParkedMultiple:
            let store = FixtureFactory.store(for: .idleWithHistory, accurateUsage: true)
            let moment = store.now()
            let older = SessionRecord(
                name: "Q4 notes",
                workType: .admin,
                start: moment.addingTimeInterval(-7_200),
                end: moment.addingTimeInterval(-5_400),
                workSeconds: 1_800
            )
            let middle = SessionRecord(
                name: "Design review",
                workType: .learning,
                start: moment.addingTimeInterval(-4_500),
                end: moment.addingTimeInterval(-2_700),
                workSeconds: 1_800
            )
            let newest = SessionRecord(
                name: "Webhook parser",
                workType: .deepWork,
                start: moment.addingTimeInterval(-2_100),
                end: moment.addingTimeInterval(-480),
                workSeconds: 1_620
            )
            store.engine.archive.append(older)
            store.engine.archive.append(middle)
            store.engine.archive.append(newest)
            _ = store.changeNextStep(.park("", at: older.end), for: older.id, expecting: nil)
            _ = store.changeNextStep(.park("Compare spacing notes with Sam", at: middle.end),
                                     for: middle.id, expecting: nil)
            _ = store.changeNextStep(.park("Finish retry backoff tests on line 84", at: newest.end),
                                     for: newest.id, expecting: nil)
            store.setDashboardVisible(true)
            store.refresh()
            return store
        default:
            return FixtureFactory.store(for: .firstRun)
        }
    }
}
