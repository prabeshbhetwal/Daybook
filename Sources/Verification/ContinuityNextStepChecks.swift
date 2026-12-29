import SwiftUI

/// Uses the same in-memory preferences, archive and controllable clock as
/// ContinuationChecks. All app activation, storage and backup targets are fakes.
enum ContinuityNextStepChecks {
    private typealias Fixture = ContinuationChecks.Fixture

    static let tests: [(String, () -> [String])] = [
        ("Continue has one fixed setting in Ask, help and old preferences", fixedRule),
        ("Ask keeps Continue from overriding a more specific topic", guideRouting),
        ("A grouped session continues its last stretch until exactly 60 minutes", grouped),
        ("Focus and Today use the same subtraction at the one-hour edge", preciseEdge),
        ("Active work, superseded reminders and restored reminders stay distinct", ownership),
        ("Unreadable next steps survive note changes without blocking other sessions", unreadableStep),
        ("Saved next steps survive midnight, relaunch, backup and reset without copying into notes", persistence),
        ("A reminder rechecks expiry, starts a fresh thread and never launches an app", expiry),
        ("Next step edits, dismissal, deletion and Undo respect the owning record", lifecycle),
        ("Away, discarded work and failed writes cannot change a next step", guarded),
        ("Merge Back and Undo cannot silently discard a next step", split),
        ("Next step actions fit the menu and Focus at small and large zoom", layout)
    ]

    private static func fixedRule() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let key = "fc.continueWindow"
            f.defaults.set(86_400, forKey: key)
            let now = f.clock.value
            let record = f.record(start: now.addingTimeInterval(-3_661), end: now.addingTimeInterval(-3_601), worked: 60)
            f.store.refresh()
            var failures: [String] = []
            if f.store.canContinue(f.row(for: record)) || !f.store.continuableThreads.isEmpty {
                failures.append("a retired preference widened the one-hour window")
            }
            let guide = AskDaybookGuide.lookup(topic: "Continue a session", store: f.store)
            let change = AskSettingCatalog.evaluate(setting: "Offer to continue for", value: "24h", store: f.store)
            let help = SettingsHelpText.startingAndEnding.first { $0.name == "Continue and Start Again" }
            let search = SettingsSearchEngine.catalog.first { $0.id == "focus.continue" }
            let texts = [guide.text, change.text, help?.text ?? "", search?.subtitle ?? ""]
            if !texts.allSatisfy({ $0.contains("60 minutes") && $0.contains("Start Again") }) || !change.offers.isEmpty {
                failures.append("Ask, help or search still offers a configurable cutoff")
            }
            if AskSettingCatalog.applyValue("21600", forKey: "continueWindow", store: f.store, settings: nil)
                || f.defaults.integer(forKey: key) != 86_400 || f.engine.store.backupSnapshot[key] != nil {
                failures.append("a saved Ask offer wrote the obsolete preference or it entered a new backup")
            }
            return failures
        }
    }

    private static func guideRouting() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            func guide(_ topic: String) -> String {
                AskDaybookGuide.lookup(topic: topic, store: f.store).text
            }
            let direct = guide("Continue a session")
            var failures: [String] = []
            for topic in ["Pomodoro", "pomo", "away", "idle", "break", "streak", "goal", "app time", "count"] {
                let specific = guide(topic)
                if specific == direct || guide("Continue \(topic)") != specific {
                    failures.append("Continue took over the \(topic) guide")
                }
            }
            for topic in ["continuation after a break", "Start Again after idle", "next step after a break"] {
                if guide(topic) != direct { failures.append("Ask lost the explicit \(topic) guide") }
            }
            return failures
        }
    }

    /// Subtracting an hour from now gives zero here. Subtracting the tiny
    /// negative end from now rounds to exactly one hour, the action boundary.
    private static func preciseEdge() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let end = Date(timeIntervalSinceReferenceDate: -Double.ulpOfOne)
            f.clock.value = Date(timeIntervalSinceReferenceDate: 3_600)
            let record = f.record(start: end.addingTimeInterval(-60), end: end, worked: 60)
            f.store.refresh()
            guard f.store.canContinue(f.row(for: record)),
                  f.store.continuableThreads.first?.threadID == record.threadID else {
                return ["Focus or Today excluded the inclusive edge"]
            }
            f.clock.value = Date(timeIntervalSinceReferenceDate: Double(3_600).nextUp)
            return !f.store.canContinue(f.row(for: record)) && f.store.continuableThreads.isEmpty
                ? [] : ["an action survived past the next representable instant"]
        }
    }

    private static func ownership() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let now = f.clock.value
            let old = f.record(name: "Plan review", start: now.addingTimeInterval(-120),
                               end: now.addingTimeInterval(-60), worked: 60)
            let row = f.row(for: old)
            guard f.store.changeNextStep(.save("Review plan"), for: old.id, expecting: nil) == .saved,
                  let offer = f.store.focusNextStep else { return ["could not prepare reminder"] }
            let other = UUID()
            f.engine.start(workType: .deepWork, intent: " PLAN   review ", threadID: other)
            for paused in [false, true] {
                if paused { f.store.togglePause() }
                let state = f.engine.state
                f.store.startNewSession(from: row)
                f.store.startFromNextStep(offer)
                guard f.store.focusNextStep == nil, !f.store.canStartNewSession(row), !f.store.canContinue(row),
                      f.engine.activeThreadID == other, f.engine.state == state else {
                    return ["a duplicate action replaced running or paused work"]
                }
            }
            f.engine.discard()
            f.store.refresh()
            guard f.store.focusNextStep == offer else { return ["discarding unrecorded work consumed the step"] }
            let newer = f.record(name: "Plan  REVIEW", start: old.end, end: now, worked: 60, threadID: other)
            // A click before the next refresh must see the new archive revision.
            f.store.startFromNextStep(offer)
            f.store.refresh()
            guard f.engine.state == .idle, f.store.focusNextStep == nil,
                  f.store.continuableThreads.map(\.threadID) == [other],
                  f.store.removeSession(f.row(for: newer)), f.store.focusNextStep == offer,
                  f.store.undoLastCorrection(), f.store.focusNextStep == nil,
                  f.store.sessionMetadata(for: old.id)?.nextStep == offer.step else {
                return ["a superseded reminder launched, resurfaced or was lost during removal and Undo"]
            }
            return []
        }
    }

    private static func grouped() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let noon = Calendar.current.startOfDay(for: f.clock.value).addingTimeInterval(43_200)
            f.clock.value = noon
            let a = f.record(start: noon.addingTimeInterval(-5_400), end: noon.addingTimeInterval(-4_800), worked: 600)
            let b = f.record(start: noon.addingTimeInterval(-4_200), end: noon.addingTimeInterval(-3_600),
                             worked: 600, threadID: a.threadID)
            f.store.refresh()
            guard case .session(let row)? = SessionDigest.entries(records: f.archive.records, running: nil,
                                                                  now: noon, day: noon).first,
                  row.id == a.id, row.recordIDs.last == b.id,
                  f.store.canContinue(row), f.store.continuableThreads.first?.totalWorked == 1_200,
                  f.store.changeNextStep(.save("Test the grouped row"), for: b.id, expecting: nil) == .saved,
                  let offer = f.store.focusNextStep, offer.action == .continueThread else {
                return ["the last stretch of a grouped row was not eligible at exactly 60 minutes"]
            }
            f.store.startFromNextStep(offer)
            guard f.engine.activeThreadID == a.threadID, f.engine.sessionStartDate == noon else {
                return ["Continue lost the thread or started in the gap"]
            }
            f.clock.advance(60)
            f.store.stop()
            guard f.store.focusNextStep == nil, f.store.continuableThreads.map(\.threadID) == [a.threadID],
                  f.store.sessionMetadata(for: b.id)?.nextStep == offer.step,
                  reload(f, at: f.directory).focusNextStep == nil else {
                return ["the previous step competed with Continue after the next stretch stopped"]
            }
            return f.archive.records.map(\.workSeconds).reduce(0, +) == 1_260
                ? [] : ["Continue credited the gap"]
        }
    }

    private static func unreadableStep() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let now = f.clock.value
            let legacy = f.record(name: "Legacy", start: now.addingTimeInterval(-180),
                                  end: now.addingTimeInterval(-120), worked: 60)
            let blank = f.record(name: "Blank", start: legacy.end, end: now.addingTimeInterval(-60), worked: 60)
            let unknown = f.record(name: "Unknown", start: blank.end, end: now, worked: 60)
            let date = JSONValue.int(Int(now.timeIntervalSinceReferenceDate))
            let unreadable = JSONValue.object(["text": .string("Retain original"), "savedAt": date,
                                               "dismissed": .array([.string("unknown")])])
            func entry(_ id: UUID, note: String, step: JSONValue) -> JSONValue {
                .object(["recordID": .string(id.uuidString), "power": .array([]),
                         "note": .string(note), "nextStep": step])
            }
            let entries = [
                entry(legacy.id, note: "Unrelated", step: .object(["text": .string("Legacy step"), "savedAt": date])),
                entry(blank.id, note: "Separate", step: .object(["text": .string(" \n "), "savedAt": date])),
                entry(unknown.id, note: "Before edit", step: unreadable)
            ]
            let document = JSONValue.object(["version": .int(2), "entries": .array(entries)])
            do {
                try JSONEncoder().encode(document).write(to: f.directory.appendingPathComponent("session-metadata.json"))
                let store = reload(f, at: f.directory)
                guard !store.metadataArchive.isReadOnly,
                      store.focusNextStep?.source.id == legacy.id, store.focusNextStep?.step.dismissed == false,
                      store.sessionMetadata(for: blank.id)?.nextStep == nil,
                      store.sessionMetadata(for: unknown.id)?.hasUnreadableNextStep == true,
                      store.changeNextStep(.save("Replace"), for: unknown.id, expecting: nil) != .saved,
                      store.changeNextStep(.clear, for: unknown.id, expecting: nil) != .saved else {
                    return ["an unreadable field blocked other steps or was offered for replacement"]
                }
                store.beginNoteEditing(for: unknown.id)
                store.setNoteDraft("Edited note", for: unknown.id)
                guard store.saveNote(for: unknown.id),
                      store.metadataArchive.saveNote(nil, for: blank.id) == .saved else {
                    return ["an unreadable reminder blocked an ordinary note edit"]
                }
                let restored = SessionMetadataArchive(directory: f.directory)
                guard !restored.isReadOnly, restored.metadata(for: legacy.id)?.note == "Unrelated",
                      restored.metadata(for: blank.id)?.hasUnreadableNextStep == true,
                      let kept = restored.metadata(for: unknown.id), kept.note == "Edited note",
                      let saved = try? JSONEncoder().encode(kept),
                      case .object(let raw) = try JSONDecoder().decode(JSONValue.self, from: saved),
                      raw["nextStep"] == unreadable else {
                    return ["journal replay lost an unknown reminder or overwrote another session's note"]
                }
                return []
            } catch { return ["could not round-trip isolated session metadata"] }
        }
    }

    private static func persistence() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let clock = f.clock
            clock.value = Calendar.current.startOfDay(for: clock.value).addingTimeInterval(-120)
            f.engine.start(workType: .deepWork, intent: "Proof")
            let id = f.engine.activeRecordID
            clock.advance(60)
            f.store.stop()
            guard f.store.nextStepPrompt?.id == id, f.store.focusNextStep == nil else {
                return ["Stop did not offer the recorded stretch or invented a next step"]
            }
            f.store.beginNoteEditing(for: id)
            f.store.setNoteDraft("Ordinary note", for: id)
            guard f.store.saveNote(for: id),
                  f.store.changeNextStep(.save("  Check fixture Δ  "), for: id, expecting: nil) == .saved,
                  f.store.nextStepPrompt == nil else { return ["could not save both fields"] }
            clock.advance(9 * 3_600)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let backup = try DataBackup.make(from: f.directory, preferences: f.engine.store.backupSnapshot,
                                                 into: directory, at: clock.value, isICloudDrive: false)
                for path in [f.directory, backup] {
                    let store = reload(f, at: path)
                    guard let offer = store.focusNextStep, offer.action == .startAgain,
                          offer.source.id == id, offer.step.text == "Check fixture Δ",
                          store.sessionMetadata(for: id)?.note == "Ordinary note",
                          store.isIdle, store.intent.isEmpty, store.nextStepPrompt == nil,
                          FocusHero.underlineHasContent(store),
                          !AskDaybookGuide.lookup(topic: "next step", store: store).text.contains("fixture Δ")
                    else { return ["a cold start or backup lost, exposed or launched the next step"] }
                }
                try FileManager.default.removeItem(at: f.directory)
                let empty = reload(f, at: f.directory)
                return empty.focusNextStep == nil && empty.sessionMetadata(for: id) == nil
                    ? [] : ["removing the isolated data folder left a reminder in preferences"]
            } catch { return ["isolated next step backup or reset failed: \(error)"] }
        }
    }

    private static func reload(_ f: Fixture, at path: URL, refuseWrites: Bool = false) -> SessionStore {
        let clock = f.clock
        let engine = SessionEngine(store: PersistenceStore(defaults: f.defaults),
                                   archive: SessionArchive(directory: path, now: { clock.value }),
                                   ownBundleID: "fc.continuation.reload", schedulesDwell: false, now: { clock.value })
        let metadata = SessionMetadataArchive(directory: path, writeOverride: { _ in refuseWrites ? "Refused" : nil })
        return SessionStore(engine: engine, schedulesTicker: false, metadataArchive: metadata,
                            applicationIsRunning: { _ in false }, activateApplication: { _, _ in },
                            now: { clock.value }, frontmostApplication: { nil })
    }

    private static func expiry() -> [String] {
        MainActor.assumeIsolated {
            var activated = false
            let f = Fixture(activate: { _, _ in activated = true }); defer { f.close() }
            let now = f.clock.value
            let record = f.record(start: now.addingTimeInterval(-3_660), end: now.addingTimeInterval(-3_600), worked: 60)
            let usage = AppUsageArchive(directory: f.directory, now: { now })
            usage.record(AppUsageSession(bundleID: "fixture.editor", appName: "Editor", start: record.start, end: record.end))
            f.store.usage = usage
            f.store.refresh()
            let quick = QuickStart(id: "recent", name: " coding ", workType: .deepWork)
            guard f.store.changeNextStep(.save("Draft"), for: record.id, expecting: nil) == .saved,
                  let old = f.store.focusNextStep, old.action == .continueThread,
                  let thread = f.store.continuableThreads.first,
                  FocusContinuationSource.rows(threads: [thread], quickStarts: [quick], limit: 3, featured: old).isEmpty
            else { return ["the menu missed or duplicated a saved step"] }
            f.clock.advance(0.01)
            f.store.startFromNextStep(old)
            f.store.continueThread(thread)
            f.store.continueSession(f.row(for: record))
            guard !activated, f.engine.state == .idle, f.store.continuableThreads.isEmpty,
                  let fresh = f.store.focusNextStep, fresh.action == .startAgain else {
                return ["an expired action changed work or did not switch to Start Again"]
            }
            f.store.startFromNextStep(fresh)
            let newID = f.engine.activeThreadID
            f.clock.advance(60)
            f.store.startFromNextStep(fresh)
            guard newID != record.threadID, f.engine.activeThreadID == newID, f.engine.sessionName == record.name,
                  f.engine.elapsed == 60, !activated, f.store.focusNextStep == nil else {
                return ["Start Again kept the old thread, launched an app, or a second click restarted work"]
            }
            f.store.stop()
            guard f.store.focusNextStep == nil, let latest = f.store.continuableThreads.first,
                  latest.threadID == newID, f.store.sessionMetadata(for: record.id)?.nextStep == fresh.step,
                  reload(f, at: f.directory).focusNextStep == nil else {
                return ["the expired step competed with a later stretch of the same activity"]
            }
            let renamed = ThreadSummary(threadID: record.threadID, name: "Changed", workType: .admin,
                                        totalWorked: 60, segments: 1, firstStart: record.start, lastEnd: record.end,
                                        isRunning: false)
            for featured in [old, fresh] {
                let rows = FocusContinuationSource.rows(threads: [latest, renamed], quickStarts: [quick],
                                                        limit: 3, featured: featured)
                if !rows.isEmpty { return ["Focus repeated a featured thread or normalised activity"] }
            }
            return f.archive.records.map(\.workSeconds) == [60, 60] ? [] : ["Start Again changed the original or counted the gap"]
        }
    }

    private static func lifecycle() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let now = f.clock.value
            let record = f.record(start: now.addingTimeInterval(-300), end: now, worked: 300)
            let id = record.id
            guard f.store.changeNextStep(.save("First"), for: id, expecting: nil) == .saved,
                  let first = f.store.focusNextStep,
                  f.store.changeNextStep(.save("Second"), for: id, expecting: first.step) == .saved,
                  let second = f.store.focusNextStep,
                  f.store.changeNextStep(.clear, for: id, expecting: first.step) != .saved,
                  f.store.removeSession(f.row(for: record)), f.store.focusNextStep == nil,
                  f.store.changeNextStep(.save("Stale"), for: id, expecting: second.step) != .saved
            else { return ["stale edit or deletion bypassed next step ownership"] }
            f.store.startFromNextStep(second)
            guard f.engine.state == .idle, f.store.undoLastCorrection(),
                  f.store.focusNextStep?.step.text == "Second",
                  f.store.changeNextStep(.dismiss, for: id, expecting: second.step) == .saved else {
                return ["removal started work, lost the step on Undo, or refused dismissal"]
            }
            let reloaded = reload(f, at: f.directory)
            guard reloaded.focusNextStep == nil, let hidden = reloaded.sessionMetadata(for: id)?.nextStep,
                  hidden.text == "Second", hidden.dismissed,
                  reloaded.changeNextStep(.save("Updated"), for: id, expecting: hidden) == .saved,
                  let updated = reloaded.focusNextStep, updated.step.text == "Updated",
                  reloaded.metadataArchive.saveNote("Keep this", for: id) == .saved,
                  reloaded.changeNextStep(.clear, for: id, expecting: updated.step) == .saved,
                  let saved = SessionMetadataArchive(directory: f.directory).metadata(for: id),
                  saved.note == "Keep this", saved.nextStep == nil else {
                return ["dismiss, reopen or clear damaged a step or the ordinary session note"]
            }
            return []
        }
    }

    private static func guarded() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            f.engine.start(workType: .deepWork, intent: "Discard")
            f.store.stop()
            guard f.store.nextStepPrompt == nil else { return ["Stop offered a discarded stretch"] }
            f.engine.start(workType: .deepWork, intent: "Work")
            f.clock.advance(60)
            _ = f.store.performSessionHotKeyAction()
            guard let record = f.store.nextStepPrompt else { return ["hotkey Stop omitted prompt"] }
            f.store.dismissNextStepPrompt(for: record.id)
            guard f.store.nextStepPrompt == nil,
                  f.store.changeNextStep(.save("  "), for: record.id, expecting: nil) != .saved,
                  f.store.changeNextStep(.save("Saved"), for: record.id, expecting: nil) == .saved,
                  let offer = f.store.focusNextStep else { return ["prompt dismissal or blank step handling failed"] }
            let blocked = reload(f, at: f.directory, refuseWrites: true)
            guard blocked.changeNextStep(.clear, for: record.id, expecting: offer.step) == .failed("Refused"),
                  blocked.focusNextStep == offer, reload(f, at: f.directory).focusNextStep == offer else {
                return ["a refused metadata write changed a saved next step"]
            }
            f.engine.start(workType: .admin, intent: "Other")
            f.clock.advance(600)
            f.engine.transition(on: .awayBegan(trigger: .screenLock))
            f.clock.advance(1_200)
            f.engine.transition(on: .awayEnded)
            let before = f.engine.state
            f.store.startFromNextStep(offer)
            f.store.startNewSession(from: f.row(for: record))
            return f.store.hasUnresolvedAwayDecision && f.store.focusNextStep == nil
                && f.store.continuableThreads.isEmpty && f.engine.state == before
                && f.store.changeNextStep(.dismiss, for: record.id, expecting: offer.step) != .saved
                ? [] : ["a pending Away decision exposed or accepted a step"]
        }
    }

    private static func split() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let now = f.clock.value
            let source = f.record(start: now.addingTimeInterval(-600), end: now, worked: 600)
            let tailID = UUID()
            let tail = SplitTail(name: "Part two", workType: .learning, source: .user, nameByApp: false)
            guard f.store.splitSession(recordID: source.id, at: now.addingTimeInterval(-300), tail: tail, tailID: tailID),
                  f.store.canMergeBack(recordID: tailID),
                  f.store.changeNextStep(.save("Keep"), for: tailID, expecting: nil) == .saved else {
                return ["could not prepare a split with a next step"]
            }
            return !f.store.canMergeBack(recordID: tailID) && !f.store.undoLastCorrection()
                && f.store.focusNextStep?.source.id == tailID ? [] : ["a split discarded its tail's next step"]
        }
    }

    private static func layout() -> [String] {
        MainActor.assumeIsolated {
            let f = Fixture(); defer { f.close() }
            let text = String(repeating: "Detailed synthetic reminder ", count: 12)
            let end = f.clock.value
            let record = f.record(name: text, start: end.addingTimeInterval(-60), end: end, worked: 60)
            f.store.refresh()
            guard f.store.changeNextStep(.save(text), for: record.id, expecting: nil) == .saved else {
                return ["could not prepare the next step layout"]
            }
            var failures: [String] = []
            for age in [0.0, 3_601.0] {
                f.clock.value = end.addingTimeInterval(age)
                for percent in [80, 100, 160] {
                    InterfaceZoomChecks.withZoom(percent) {
                        let metrics = PopoverMetrics.fitting(CGSize(width: 1_440, height: 900))
                        let menu = metrics.width - 2 * (metrics.outerPadding + Tokens.Space.l)
                        for compact in [true, false] {
                            let budget = compact ? menu : 900.zoomed
                            let view = VStack { FocusNextSteps(store: f.store, surface: compact ? .popover : .focus,
                                                            compact: compact) }.zoomRoot()
                            let size = NSHostingController(rootView: view).sizeThatFits(
                                in: CGSize(width: budget, height: 2_000))
                            if size.width > budget + 1 || size.height < AccessibilityMetrics.minimumTargetSize {
                                failures.append("Next step at \(percent)% needed \(size) within \(budget) pt")
                            }
                        }
                    }
                }
            }
            return failures
        }
    }
}
