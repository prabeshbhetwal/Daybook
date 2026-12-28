import Foundation

enum DayReviewCompletionChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Replacing and clearing reminders keeps completed work on its review day", completedWorkStays),
        ("Erasing the source session removes its completed steps from review and disk", erasureClearsCompletions),
        ("The metadata archive protects completions from older writers without upgrading ordinary notes", protectedCompletions),
        ("On-device AI help places written review notes in History", historyNoteHelp)
    ]

    private static func completedWorkStays() -> [String] {
        MainActor.assumeIsolated {
            let f = ContinuationChecks.Fixture(); defer { f.close() }
            let store = f.store
            let day = f.clock.value
            let record = f.record(start: day.addingTimeInterval(-600), end: day, worked: 600)
            var problems: [String] = []
            func change(_ change: NextStepChange) -> Bool {
                store.changeNextStep(change, for: record.id,
                                     expecting: store.sessionMetadata(for: record.id)?.nextStep) == .saved
            }
            guard change(.save("Check the labels")), change(.complete),
                  change(.save("Confirm the route")) else { return ["could not replace a completed reminder"] }
            var review = store.dailyReviewSnapshot(on: day)
            expect(review.completedSteps.map(\.value.text) == ["Check the labels"],
                   "saving the next reminder lost an earlier completion", &problems)
            expect(review.openSteps.map(\.value.text) == ["Confirm the route"],
                   "the new reminder was not open", &problems)
            f.clock.advance(1)
            guard change(.complete), change(.clear) else { return problems + ["could not complete and clear the second reminder"] }

            let reopened = SessionStore(engine: f.engine, schedulesTicker: false,
                                        metadataArchive: SessionMetadataArchive(directory: f.directory),
                                        now: { f.clock.value })
            review = reopened.dailyReviewSnapshot(on: day)
            expect(review.completedSteps.map(\.value.text) == ["Confirm the route", "Check the labels"],
                   "completed work after reopening: \(review.completedSteps.map(\.value.text))", &problems)
            expect(Set(review.completedSteps.map(\.id)).count == 2 && review.openSteps.isEmpty,
                   "two completions share a row or the cleared reminder is still open", &problems)
            if let tomorrow = store.periodCalendar.date(byAdding: .day, value: 1, to: day) {
                expect(reopened.dailyReviewSnapshot(on: tomorrow).completedSteps.isEmpty,
                       "a completion leaked onto another day", &problems)
            }
            return problems
        }
    }

    private static func erasureClearsCompletions() -> [String] {
        MainActor.assumeIsolated {
            let f = ContinuationChecks.Fixture(); defer { f.close() }
            let day = f.clock.value
            let record = f.record(start: day.addingTimeInterval(-600), end: day, worked: 600)
            let id = record.id
            let store = f.store
            guard store.changeNextStep(.save("Proofread the trail map"), for: id, expecting: nil) == .saved,
                  let active = store.sessionMetadata(for: id)?.nextStep,
                  store.changeNextStep(.complete, for: id, expecting: active) == .saved,
                  let completed = store.sessionMetadata(for: id)?.nextStep,
                  store.changeNextStep(.clear, for: id, expecting: completed) == .saved else {
                return ["could not archive a completed reminder"]
            }
            var problems: [String] = []
            expect(store.dailyReviewSnapshot(on: day).completedSteps.count == 1,
                   "the archived completion was missing before erasure", &problems)
            guard store.removeSession(f.row(for: record)) else { return problems + ["could not remove the source session"] }
            expect(store.dailyReviewSnapshot(on: day).completedSteps.isEmpty,
                   "the removed session still appears in Day Review", &problems)
            f.clock.advance(SessionStoreCorrectionState.removalUndoPeriod + 1)
            store.refresh()
            let reloaded = SessionMetadataArchive(directory: f.directory)
            expect(reloaded.metadata(for: id)?.completedSteps.isEmpty != false,
                   "completion reappeared after metadata replay", &problems)
            let retained = ["session-metadata.json", "session-metadata-journal.jsonl"].compactMap {
                try? String(contentsOf: f.directory.appendingPathComponent($0), encoding: .utf8)
            }
            expect(!retained.contains { $0.contains("Proofread the trail map") },
                   "an erased completion was still on disk", &problems)
            return problems
        }
    }

    private static func protectedCompletions() -> [String] {
        let directory = SelfTest.scratchDirectory()
        var canWrite = true
        let archive = SessionMetadataArchive(directory: directory,
                                             writeOverride: { _ in canWrite ? nil : "Cannot stamp the snapshot" })
        let file = directory.appendingPathComponent("session-metadata.json")
        struct Stamp: Decodable { let version: Int }
        func version() -> Int? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return (try? JSONDecoder().decode(Stamp.self, from: data))?.version
        }
        let id = UUID()
        var problems: [String] = []
        expect(archive.saveNote("Keep the original note", for: id) == .saved && version() == 2,
               "saving an ordinary note made it unreadable to older Daybook", &problems)
        let step = SessionNextStep(text: "Mapped the route", savedAt: SelfTest.base, dismissed: true, completedAt: SelfTest.base)
        canWrite = false
        let refused = archive.update(id) { $0.nextStep = step }
        expect(refused != .saved && archive.metadata(for: id)?.nextStep == nil && version() == 2,
               "a failed upgrade exposed a completion under the old stamp", &problems)
        canWrite = true
        expect(archive.update(id) { $0.nextStep = step } == .saved && version() == 3,
               "the completion was written under an older app's writable stamp", &problems)
        let reopened = SessionMetadataArchive(directory: directory)
        expect(reopened.metadata(for: id)?.completedSteps == [step]
               && reopened.metadata(for: id)?.note == "Keep the original note",
               "the upgraded snapshot and journal lost a completion or an existing note", &problems)
        return problems
    }

    private static func historyNoteHelp() -> [String] {
        let help = SettingsHelpText.onDeviceAI.text
        return help.contains("review notes in History") ? [] : ["AI help does not say that written review notes are in History"]
    }
}
