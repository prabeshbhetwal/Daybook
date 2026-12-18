import Foundation
import SwiftUI
import AppKit
import IOKit.ps

extension SessionMetadataChecks {
    static func storyPowerChanges() -> [String] {
        let start = Date(timeIntervalSince1970: 1_788_665_000)
        let day = DateInterval(start: start, duration: 86_400)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        func sample(_ seconds: Double, _ source: PowerSourceKind,
                    _ boundary: PowerCoverageBoundary? = .sourceChanged,
                    charging: PowerChargingState = .notCharging) -> PowerObservation {
            PowerObservation(timestamp: at(seconds), source: source, percentage: seconds == 10 ? 69 : 70,
                             charging: charging, boundary: boundary)
        }
        let samples = [
            sample(-10, .battery, nil), sample(0, .external), sample(10, .external),
            sample(20, .external, charging: .charging), sample(30, .battery),
            sample(40, .external, nil), sample(50, .external, .stretchStarted),
            sample(90, .battery, .coverageResumed), sample(100, .battery),
            sample(110, .unknown), sample(120, .external), sample(86_400, .battery)
        ]
        let events = [MachineEvent(kind: .quit, at: at(35)), MachineEvent(kind: .daybookStarted, at: at(41)),
                      MachineEvent(kind: .systemSleep, at: at(60)), MachineEvent(kind: .wake, at: at(91))]
        let trace = StoryPowerTrace(interval: day, observations: samples.reversed(), events: events)
        var problems: [String] = []
        expect(trace.changes.map(\.at) == [at(0), at(30), at(90)]
               && trace.changes.map(\.title) == ["Plugged in", "On battery", "On battery · observed after sleep"],
               "changes included a baseline, level, charging tick or an exact unplug time during sleep", &problems)
        expect(trace.summary(within: DateInterval(start: at(62), end: at(88))) == nil,
               "a quiet block borrowed power across sleep", &problems)
        // The collector appends the previous day's reading after the
        // in-range samples. Both the pins and the quiet summary need time order.
        let carried = StoryPowerTrace(interval: day, observations: [
            sample(10, .external, nil), sample(0, .external), sample(-10, .battery, nil)
        ], events: [])
        let steady = carried.summary(within: DateInterval(start: at(12), end: at(18)))
        expect(carried.changes.map(\.at) == [at(0)] && steady?.lastReading?.spoken == "Plugged in, 69%",
               "The prior reading displaced a later measurement or hid the first switch", &problems)
        let quiet = [0.0, 15, 30].reversed().map {
            StoryTimelineItem.moment(.appUse(DateInterval(start: at($0), duration: 15), seconds: 15))
        }.groupingQuietRuns()
        let lines = DayStory.Line.merging(quiet, changes: trace.changes)
        expect(quiet.count == 1 && lines.count == 4 && lines.map(\.order) == [at(90), at(30), at(30), at(0)],
               "power pins broke the folded run or changed chronological order", &problems)
        expect(trace.summary(within: DateInterval(start: start, end: at(30)))?.detail?.contains("stretch") == true,
               "outside-session power detail described a session", &problems)
        return problems
    }

    static func powerOnlyDay() -> [String] {
        MainActor.assumeIsolated {
            let folder = directory(), suite = "com.prabesh.daybook.power-only.\(UUID())"
            defer { try? FileManager.default.removeItem(at: folder); MemoryDefaults.remove(named: suite) }
            let clock = TestClock(SelfTest.base)
            let (store, _, _, monitor) = makePowerFixture(clock, folder: folder, suite: suite,
                sample: PowerObservation(timestamp: clock.value, source: .external, percentage: 90, charging: .charging))
            clock.advance(60)
            monitor.handler?(PowerObservation(timestamp: clock.value, source: .battery, percentage: 90,
                                              charging: .notCharging, boundary: .sourceChanged))
            var problems: [String] = []
            expect(store.storyTimelineItems.isEmpty && store.storyPower(on: clock.value).changes.count == 1,
                   "Expected an otherwise empty day with one power change", &problems)
            let view = DayStory(store: store, opened: StoryDisclosureState())
            let drawn = ActivityRuleChecks.renderEvidence(AnyView(view), width: 640, height: 480)
            expect(drawn.contains(.dayStartFocus), "A power change hid Start Focus on an empty day", &problems)
            let history = DayStory(store: store, isHistory: true, opened: StoryDisclosureState())
            let past = ActivityRuleChecks.renderEvidence(AnyView(history), width: 640, height: 480)
            expect(!past.contains(.dayStartFocus), "History offered to start a session", &problems)
            return problems
        }
    }

    static func backdatedPower() -> [String] {
        MainActor.assumeIsolated {
            let folder = directory(), suite = "com.prabesh.daybook.metadata.backdated.\(UUID())"
            defer { try? FileManager.default.removeItem(at: folder); MemoryDefaults.remove(named: suite) }
            let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_788_665_000))
            let clock = TestClock(midnight.addingTimeInterval(-900))
            let (store, engine, metadata, monitor) = makePowerFixture(clock, folder: folder, suite: suite,
                sample: PowerObservation(timestamp: clock.value, source: .battery, percentage: 70, charging: .notCharging))
            var problems: [String] = []
            func change(_ source: PowerSourceKind) -> PowerObservation {
                let reading = PowerObservation(timestamp: clock.value, source: source, percentage: 70,
                                               charging: .notCharging, boundary: .sourceChanged)
                monitor.sample = reading
                monitor.handler?(reading)
                return reading
            }
            engine.start(workType: .deepWork, intent: "Power")
            store.refresh()
            let id = engine.activeRecordID
            clock.advance(300)
            let plug = change(.external)
            let today = store.storyPower(on: clock.value)
            expect(today.changes.map(\.id) == [plug.id], "the running session lost its plug event", &problems)
            clock.advance(300)
            let stop = clock.value
            store.togglePause()
            clock.advance(360)
            let unplug = change(.battery)
            clock.advance(120)
            _ = engine.stop(endingAt: stop)
            store.refresh()
            let overnight = DateInterval(start: plug.timestamp, end: unplug.timestamp)
            let summary = store.ambientPowerSummary(within: overnight)
            expect(summary?.headline == "Power changed" && summary?.lastReading?.spoken == "On battery, 70%",
                   "An overnight summary missed the reading at its end after midnight", &problems)
            let late = DateInterval(start: midnight.addingTimeInterval(-60), end: midnight.addingTimeInterval(30))
            let log = MachineEventLog(directory: folder)
            store.machineEventLog = log
            expect(store.ambientPowerSummary(within: late, trace: today)?.headline.contains("Plugged in") == true,
                   "The last known reading was missing before a sleep", &problems)
            log.append([MachineEvent(kind: .systemSleep, at: midnight.addingTimeInterval(10))])
            expect(store.ambientPowerSummary(within: late, trace: today) == nil,
                   "An overnight quiet block carried a reading through sleep", &problems)
            store.machineEventLog = nil
            let quiet = DateInterval(start: midnight, end: clock.value)
            expect(store.ambientPowerSummary(within: quiet)?.headline.contains("Using battery") == true
                   && metadata.metadata(for: id)?.power.contains(unplug) == true,
                   "a delayed end lost the paused observation or changed its owner", &problems)
            clock.advance(120)
            let idle = change(.external)
            clock.advance(120)
            store.refresh()
            let trace = store.storyPower(on: midnight)
            expect(trace.changes.map(\.id) == [unplug.id, idle.id]
                   && store.storyPower(on: stop).changes.map(\.id) == [plug.id],
                   "a midnight change was lost, duplicated or assigned to the wrong day", &problems)
            let steady = DateInterval(start: idle.timestamp.addingTimeInterval(5), end: clock.value)
            expect(trace.summary(within: steady)?.headline.contains("Plugged in") == true,
                   "steady mains between readings had no context", &problems)
            engine.start(workType: .deepWork, intent: "Below minimum")
            store.refresh()
            let shortID = engine.activeRecordID
            let shortStart = clock.value
            store.togglePause()
            clock.advance(120)
            let shortChange = change(.battery)
            clock.advance(60)
            _ = engine.stop(endingAt: shortStart)
            store.refresh()
            expect(metadata.metadata(for: shortID) == nil
                   && AmbientPowerLog(directory: folder).observations.filter { $0.id == shortChange.id }.count == 1,
                   "a discarded short stretch lost its paused reading or left an orphan sidecar", &problems)
            let bytes = sidecarBytes(in: folder)
            let reloaded = SessionStore(engine: engine, schedulesTicker: false,
                metadataArchive: SessionMetadataArchive(directory: folder), now: { clock.value })
            expect(reloaded.storyPower(on: midnight).changes.map(\.id) == [unplug.id, idle.id, shortChange.id]
                   && sidecarBytes(in: folder) == bytes,
                   "reload changed the power trace or rewrote the archived readings", &problems)
            return problems
        }
    }

    static func failedIdlePowerWrite() -> [String] {
        discardedPowerRecovery(blockSession: false) + discardedPowerRecovery(blockSession: true)
    }

    private static func discardedPowerRecovery(blockSession: Bool) -> [String] {
        MainActor.assumeIsolated {
            let folder = directory(), suite = "com.prabesh.daybook.metadata.idle.retry.\(UUID())"
            defer { try? FileManager.default.removeItem(at: folder); MemoryDefaults.remove(named: suite) }
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no scratch preferences"] }
            let clock = TestClock(SelfTest.base)
            func makeEngine() -> SessionEngine {
                SessionEngine(store: PersistenceStore(defaults: defaults),
                              archive: SessionArchive(directory: folder, now: { clock.value }),
                              schedulesDwell: false, now: { clock.value })
            }
            var problems: [String] = []
            let start = clock.value
            let monitor = FakePowerMonitor(sample: PowerObservation(timestamp: start, source: .battery,
                                                                   percentage: 60, charging: .notCharging))
            let engine = makeEngine()
            let archive = blockSession ? SessionMetadataArchive(directory: folder, writeOverride: { _ in "Disk full" }) : nil
            let idle = blockSession ? nil : AmbientPowerLog(directory: folder, writeOverride: { _ in "Disk full" })
            let store = SessionStore(engine: engine, schedulesTicker: false,
                metadataArchive: archive, ambientPower: idle,
                powerMonitor: monitor, now: { clock.value })
            engine.start(workType: .deepWork, intent: "Short")
            store.refresh()
            let id = engine.activeRecordID
            store.togglePause()
            clock.advance(120)
            let plug = PowerObservation(timestamp: clock.value, source: .external, percentage: 60,
                                        charging: .charging, boundary: .sourceChanged)
            monitor.sample = plug
            monitor.handler?(plug)
            clock.advance(60)
            _ = engine.stop(endingAt: start)
            store.refresh()
            let queued = engine.store.pendingPowerObservations.contains { $0.observation == plug }
            let kept = SessionMetadataArchive(directory: folder).metadata(for: id)?.power.contains(plug) == true
            expect(engine.store.pendingAmbientPowerOwners == [id] && (blockSession ? queued : kept),
                   "a discarded stretch lost its queue or its only saved copy", &problems)

            let reopened = SessionStore(engine: makeEngine(), schedulesTicker: false, now: { clock.value })
            reopened.refresh()
            expect(reopened.engine.store.pendingAmbientPowerOwners.isEmpty
                   && SessionMetadataArchive(directory: folder).metadata(for: id) == nil
                   && AmbientPowerLog(directory: folder).observations.filter { $0 == plug }.count == 1
                   && reopened.storyPower(on: start).changes.map(\.id) == [plug.id],
                   "cold-start replay lost or duplicated a power change", &problems)
            return problems
        }
    }

    static func tickBoundaryTagging() -> [String] {
        let moment = Date(timeIntervalSince1970: 1_788_665_000)
        func sample(_ source: PowerSourceKind, _ percentage: Double, _ charging: PowerChargingState) -> PowerObservation {
            PowerObservation(timestamp: moment, source: source, percentage: percentage, charging: charging)
        }
        var problems: [String] = []
        expect(PowerSourceMonitor.boundary(for: sample(.battery, 64, .notCharging), after: nil) == nil,
               "a first notification claimed a change from nothing", &problems)
        expect(PowerSourceMonitor.boundary(for: sample(.battery, 63, .notCharging),
                                           after: sample(.battery, 64, .notCharging)) == nil,
               "a battery level step was tagged as a source change", &problems)
        expect(PowerSourceMonitor.boundary(for: sample(.external, 63, .notCharging),
                                           after: sample(.battery, 63, .notCharging)) == .sourceChanged,
               "plugging in was not tagged as a source change", &problems)
        expect(PowerSourceMonitor.boundary(for: sample(.external, 63, .charging),
                                           after: sample(.external, 63, .notCharging)) == .sourceChanged,
               "charging beginning was not tagged as a change", &problems)
        return problems
    }

    /// Readings while idle go to the day's log, not to a record; readings
    /// while running go to the record, not to the day. Each session boundary
    /// seeds the quiet side, and a quiet block reads its span.
    static func ambientPowerBetweenSessions() -> [String] {
        MainActor.assumeIsolated {
            let folder = directory(), suite = "com.prabesh.daybook.metadata.ambient.\(UUID())"
            defer {
                try? FileManager.default.removeItem(at: folder)
                MemoryDefaults.remove(named: suite)
            }
            let clock = TestClock(Date(timeIntervalSince1970: 1_788_680_000))
            let idleStart = clock.value
            let fixture = makePowerFixture(clock, folder: folder, suite: suite,
                sample: PowerObservation(timestamp: clock.value, source: .battery,
                    percentage: 70, charging: .notCharging))
            let (store, engine, metadata, monitor) = fixture
            var problems: [String] = []

            store.refresh()
            expect(store.ambientPower.observations.count == 1 && metadata.allMetadata.isEmpty,
                   "Idle launch needs one baseline reading without waiting for a change", &problems)

            clock.advance(600)
            monitor.sample = PowerObservation(timestamp: clock.value, source: .battery,
                                              percentage: 68, charging: .notCharging)
            engine.start(workType: .deepWork, intent: "Between")
            store.refresh()
            let recordID = engine.activeRecordID
            let sessionStart = clock.value
            let justBefore = DateInterval(start: idleStart, end: sessionStart.addingTimeInterval(-0.1))
            expect(store.ambientPowerSummary(within: justBefore)?.headline.contains("68%") == true,
                   "the idle end sample missed a slightly earlier commit boundary", &problems)
            expect(metadata.metadata(for: recordID)?.power.first?.boundary == .stretchStarted,
                   "the stretch did not get its own start reading", &problems)
            expect(store.ambientPower.observations.count == 2
                   && store.ambientPower.observations.last?.timestamp == sessionStart,
                   "the quiet block ending at the start was not given a last reading", &problems)
            let before = store.ambientPowerSummary(within: DateInterval(start: idleStart, end: sessionStart))
            expect(before?.headline == "Using battery · 70% → 68%",
                   "the quiet block before the session read \(before?.headline ?? "nothing")", &problems)

            clock.advance(600)
            monitor.handler?(PowerObservation(timestamp: clock.value, source: .battery,
                percentage: 66, charging: .notCharging))
            expect(store.ambientPower.observations.count == 2
                   && metadata.metadata(for: recordID)?.power.contains(where: { $0.percentage == 66 }) == true,
                   "a running reading went to the day instead of the record", &problems)

            clock.advance(600)
            monitor.sample = PowerObservation(timestamp: clock.value, source: .external,
                                              percentage: 66, charging: .charging, adapterWatts: 96)
            _ = engine.stop(endingAt: clock.value)
            store.refresh()
            let sessionEnd = clock.value
            expect(store.ambientPower.observations.count == 3
                   && store.ambientPower.observations.last?.timestamp == sessionEnd,
                   "going idle did not give the next quiet block a first reading", &problems)
            clock.advance(300)
            monitor.handler?(PowerObservation(timestamp: clock.value, source: .external,
                percentage: 67, charging: .charging, adapterWatts: 96))
            let after = store.ambientPowerSummary(within: DateInterval(start: sessionEnd, end: clock.value))
            expect(after?.headline == "Plugged in, charging · 96 W · 66% → 67%",
                   "the quiet block after the session read \(after?.headline ?? "nothing")", &problems)
            expect(store.ambientPowerSummary(within: DateInterval(start: sessionStart, end: sessionEnd))?
                    .headline != "Using battery · 66% → 66%"
                   || metadata.metadata(for: recordID)?.power.isEmpty == false,
                   "a session span was read from the day's log", &problems)

            clock.advance(300)
            monitor.sample = PowerObservation(timestamp: clock.value, source: .battery,
                                              percentage: 68, charging: .notCharging)
            store.noteMachineWake()
            store.refresh()
            store.refresh()
            expect(store.ambientPower.observations.count == 5
                   && store.ambientPower.observations.last?.source == .battery,
                   "An idle wake should record the new source once", &problems)

            // Kept by date, reloaded whole, and never lost to a failed write.
            let reloaded = AmbientPowerLog(directory: folder)
            expect(reloaded.observations.count == store.ambientPower.observations.count,
                   "the day's log did not survive a reload", &problems)
            let stale = PowerObservation(timestamp: clock.value.addingTimeInterval(-31 * 24 * 3_600),
                                         source: .battery, percentage: 50, charging: .notCharging)
            store.ambientPower.append(stale, now: clock.value)
            expect(!store.ambientPower.observations.contains(where: { $0.id == stale.id }),
                   "a reading older than the retention window was kept", &problems)
            let blocked = AmbientPowerLog(directory: folder, writeOverride: { _ in "blocked" })
            let held = PowerObservation(timestamp: clock.value, source: .battery, percentage: 60, charging: .notCharging)
            if case .saved = blocked.append(held, now: clock.value) {
                problems.append("a blocked write reported success")
            }
            expect(blocked.lastError == "blocked" && blocked.observations.contains(where: { $0.id == held.id }),
                   "a reading was lost to a failed write", &problems)
            return problems
        }
    }

    static func duplicateSidecarsFailClosed() -> [String] {
        func isFailure(_ result: SessionMetadataWriteResult) -> Bool {
            if case .failed = result { return true }
            return false
        }
        var problems: [String] = []
        let recordID = UUID(), observationID = UUID()
        let moment = Date(timeIntervalSince1970: 1_788_650_000)
        let duplicateEntries = [SessionMetadata(recordID: recordID, note: "First"),
                                SessionMetadata(recordID: recordID, note: "Second")]
        let conflicting = SessionMetadata(recordID: UUID(), power: [
            PowerObservation(id: observationID, timestamp: moment, source: .battery,
                             percentage: 78, charging: .notCharging),
            PowerObservation(id: observationID, timestamp: moment, source: .external,
                             percentage: 64, charging: .charging)
        ])
        let shared = PowerObservation(id: UUID(), timestamp: moment, source: .battery,
                                      percentage: 70, charging: .notCharging)
        let crossOwner = [
            SessionMetadata(recordID: UUID(), power: [shared]),
            SessionMetadata(recordID: UUID(), power: [shared])
        ]

        let payloads: [(String, Data?)] = [
            ("versioned duplicate records", try? JSONEncoder().encode(
                DuplicateDocument(version: 1, entries: duplicateEntries))),
            ("unversioned duplicate records", try? JSONEncoder().encode(duplicateEntries)),
            ("conflicting duplicate observations", try? JSONEncoder().encode(
                DuplicateDocument(version: 1, entries: [conflicting]))),
            ("versioned cross-record observation owner", try? JSONEncoder().encode(
                DuplicateDocument(version: 1, entries: crossOwner))),
            ("unversioned cross-record observation owner", try? JSONEncoder().encode(crossOwner))
        ]
        for (label, payload) in payloads {
            let folder = directory(), file = folder.appendingPathComponent("session-metadata.json")
            defer { try? FileManager.default.removeItem(at: folder) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let payload else { problems.append("could not encode \(label)"); continue }
            try? payload.write(to: file, options: .atomic)
            let archive = SessionMetadataArchive(directory: folder)
            let original = try? Data(contentsOf: file)
            let note = archive.saveNote("Mutation", for: recordID)
            let power = archive.appendPower(PowerObservation(timestamp: moment,
                source: .battery, percentage: 50, charging: .notCharging), for: recordID)
            let retention = archive.retain(recordIDs: [recordID])
            expect(isFailure(note) && isFailure(power) && isFailure(retention),
                   "\(label) did not fail every mutation closed", &problems)
            expect((try? Data(contentsOf: file)) == original,
                   "\(label) changed original sidecar bytes", &problems)
            expect(archive.allMetadata.isEmpty,
                   "\(label) published ambiguous cache evidence", &problems)
        }
        return problems
    }
}
