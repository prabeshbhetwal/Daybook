import AppKit
import Foundation

/// What the user chooses when quitting tries to save written session notes or
/// recorded app usage and persistence fails (e.g. disk full or read-only storage).
enum QuitNoteSaveChoice: Equatable {
    /// Cancel the quit and keep the app running with unsaved work intact.
    case cancelQuit
    /// Retry saving the unsaved session note drafts and recorded app usage.
    case retrySave
    /// Discard the failed writes and quit anyway.
    case quitAnyway
}

/// Details of unsaved session note and/or recorded app-usage writes that failed
/// during termination.
struct QuitNoteSaveFailure: Equatable {
    let failedCount: Int
    let firstError: String?
    let usageSaveFailed: Bool
    /// How many of `failedCount` are next steps rather than session notes.
    let failedNextSteps: Int
    /// How many of `failedCount` are "First thing tomorrow" reminders.
    let failedReminders: Int

    init(failedCount: Int = 0, firstError: String? = nil, usageSaveFailed: Bool = false,
         failedNextSteps: Int = 0, failedReminders: Int = 0) {
        self.failedCount = failedCount
        self.failedNextSteps = failedNextSteps
        self.failedReminders = failedReminders
        self.firstError = firstError
        self.usageSaveFailed = usageSaveFailed
    }
}

/// Coordinates quit-time note draft persistence, usage flushing and interactive
/// recovery when saving notes or usage fails. Pure decision helpers let headless
/// checks verify every branch without opening a modal `NSAlert`.
enum QuitTerminationGuard {
    /// Whether a previously observed `NSWorkspace.willPowerOffNotification` is
    /// still active at `now` (within `MachineEventRecorder.powerOffGrace`, and
    /// not in the future after a backwards clock step).
    static func isPowerOffAnnounced(since announcedAt: Date?, at now: Date) -> Bool {
        guard let announcedAt else { return false }
        let elapsed = now.timeIntervalSince(announcedAt)
        return elapsed >= 0 && elapsed <= MachineEventRecorder.powerOffGrace
    }

    /// System shutdown, restart or log-out Apple events (as well as loginwindow
    /// quits and an active `NSWorkspace.willPowerOffNotification` fallback)
    /// must never be blocked by a modal alert.
    static func isSystemQuit(_ quit: MachineEventRecorder.QuitRequest?,
                             powerOffAnnounced: Bool = false) -> Bool {
        MachineEventRecorder.confirmedNextLaunch.contains(
            MachineEventRecorder.exit(for: quit, powerOffAnnounced: powerOffAnnounced).kind)
    }

    /// Whether launch arguments disable interactive quit prompts. Verification
    /// launch modes (`--selftest`, `--snapshot`, `--gallery`, `--fixture-window`)
    /// exist only in `DAYBOOK_VERIFICATION` builds (matching `Entry.main` in
    /// `DaybookApp.swift`), so shipping release builds never recognise them as
    /// an exemption.
    static func suppressesInteractivePrompt(forArguments arguments: [String]) -> Bool {
        #if DAYBOOK_VERIFICATION
        return arguments.contains("--selftest") || arguments.contains("--snapshot")
            || arguments.contains("--gallery") || arguments.contains("--fixture-window")
        #else
        return false
        #endif
    }

    /// True only when running as an interactive desktop app on the main thread
    /// (never during headless `--selftest`, `--snapshot`, `--gallery`, or
    /// `--fixture-window` runs in verification builds).
    static var isInteractiveSession: Bool {
        guard Thread.isMainThread else { return false }
        if suppressesInteractivePrompt(forArguments: CommandLine.arguments) {
            return false
        }
        guard NSApp?.isRunning == true else { return false }
        return NSApp?.activationPolicy() != .prohibited
    }

    static func alertCopy(for failure: QuitNoteSaveFailure) -> (title: String, message: String) {
        let hasNoteFailures = failure.failedCount > 0
        let steps = failure.failedNextSteps
        let reminders = failure.failedReminders
        let text = steps == 0 && reminders == 0 ? "note text" : "text"
        let subject: String
        if failure.failedCount == 1 {
            if reminders == 1 {
                subject = "Your first thing tomorrow reminder"
            } else {
                subject = steps == 1 ? "Your next step" : "Your session note"
            }
        } else if steps == 0 && reminders == 0 {
            subject = "\(failure.failedCount) session notes"
        } else if steps == failure.failedCount {
            subject = "\(failure.failedCount) next steps"
        } else if reminders == failure.failedCount {
            subject = "\(failure.failedCount) reminders"
        } else if reminders == 0 {
            subject = "\(failure.failedCount) notes and next steps"
        } else {
            subject = "\(failure.failedCount) unsaved drafts"
        }
        let title: String
        let recovery: String
        switch (hasNoteFailures, failure.usageSaveFailed) {
        case (true, true):
            title = "\(subject) and recorded app usage couldn’t be saved."
            recovery = "Quitting now will lose the unsaved \(text) and app usage. "
                + "You can try saving again, cancel quitting to keep Daybook running, or quit anyway."
        case (true, false):
            title = "\(subject) couldn’t be saved."
            recovery = "Quitting now will lose the unsaved \(text). "
                + "You can try saving again, cancel quitting to keep your draft open, or quit anyway."
        case (false, true):
            title = "Your recorded app usage couldn’t be saved."
            recovery = "Quitting now will lose the unsaved app usage. "
                + "You can try saving again, cancel quitting to keep Daybook running, or quit anyway."
        case (false, false):
            title = "Unsaved work couldn’t be saved."
            recovery = "Quitting now will lose unsaved work. "
                + "You can try saving again, cancel quitting to keep Daybook running, or quit anyway."
        }
        if let error = failure.firstError?.trimmingCharacters(in: .whitespacesAndNewlines),
           !error.isEmpty {
            return (title, "\(error)\n\n\(recovery)")
        }
        return (title, recovery)
    }

    static func choice(for response: NSApplication.ModalResponse) -> QuitNoteSaveChoice {
        switch response {
        case .alertFirstButtonReturn: return .retrySave
        case .alertSecondButtonReturn: return .cancelQuit
        case .alertThirdButtonReturn: return .quitAnyway
        default: return .cancelQuit
        }
    }

    static func presentSaveFailureAlert(_ failure: QuitNoteSaveFailure) -> QuitNoteSaveChoice {
        let copy = alertCopy(for: failure)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = copy.message
        _ = alert.addButton(withTitle: "Try Again")
        let cancelButton = alert.addButton(withTitle: "Cancel Quit")
        cancelButton.keyEquivalent = "\u{1b}"
        let quitButton = alert.addButton(withTitle: "Quit Anyway")
        quitButton.hasDestructiveAction = true
        NSApp?.activate(ignoringOtherApps: true)
        return choice(for: alert.runModal())
    }

    /// Flushes any pending usage closes and checkpoints the active stretch
    /// without suspending live tracking. Returns `true` when there is nothing
    /// to persist or persistence succeeded, and `false` when durable writes
    /// failed.
    @discardableResult
    static func flushUsage(_ tracker: AppUsageTracker?) -> Bool {
        guard let tracker else { return true }
        return tracker.flush()
    }

    /// Runs the termination pre-flight: flush usage and save written note drafts.
    /// If either fails during an interactive non-system quit, prompt for
    /// Retry / Cancel / Quit Anyway instead of silently losing notes or usage.
    static func evaluate(
        quit: MachineEventRecorder.QuitRequest?,
        powerOffAnnounced: Bool = false,
        isInteractive: Bool = isInteractiveSession,
        saveNotes: () -> (allSaved: Bool, failedCount: Int, firstError: String?, failedNextSteps: Int, failedReminders: Int),
        flushUsage: () -> (saved: Bool, error: String?),
        prompt: ((QuitNoteSaveFailure) -> QuitNoteSaveChoice)? = nil
    ) -> NSApplication.TerminateReply {
        func attemptPersistence() -> QuitNoteSaveFailure? {
            let usage = flushUsage()
            let notes = saveNotes()
            if usage.saved && notes.allSaved {
                return nil
            }
            let failedNoteCount = notes.allSaved ? 0 : max(1, notes.failedCount)
            let noteError = notes.allSaved ? nil : notes.firstError
            let firstError = noteError ?? (usage.saved ? nil : usage.error)
            return QuitNoteSaveFailure(
                failedCount: failedNoteCount,
                firstError: firstError,
                usageSaveFailed: !usage.saved,
                failedNextSteps: notes.allSaved ? 0 : notes.failedNextSteps,
                failedReminders: notes.allSaved ? 0 : notes.failedReminders)
        }

        guard var failure = attemptPersistence() else {
            return .terminateNow
        }
        guard isInteractive, !isSystemQuit(quit, powerOffAnnounced: powerOffAnnounced) else {
            Diagnostics.log(
                "Quit persistence failed (notes=\(failure.failedCount), usageFailed=\(failure.usageSaveFailed)) during non-interactive or system quit; continuing termination")
            return .terminateNow
        }
        let ask = prompt ?? presentSaveFailureAlert
        while true {
            switch ask(failure) {
            case .cancelQuit:
                return .terminateCancel
            case .quitAnyway:
                _ = flushUsage()
                return .terminateNow
            case .retrySave:
                guard let nextFailure = attemptPersistence() else {
                    return .terminateNow
                }
                failure = nextFailure
            }
        }
    }
}

extension SessionStore {
    /// Result of attempting to save all dirty non-blank note drafts during one
    /// quit pre-flight pass. Only drafts that failed in this attempt are
    /// counted, ignoring stale errors from earlier unrelated or restored drafts.
    struct QuitNoteSaveAttempt: Equatable {
        let allSaved: Bool
        let failedCount: Int
        let firstError: String?
        var failedNextSteps = 0
        var failedReminders = 0
    }

    /// Something a relaunch would lose: a note being written, the away
    /// question being answered, an automatic session being named, a pinned
    /// activity, a break's name or an unsaved project history draft being
    /// written. An update's countdown waits for it rather than restart the
    /// app under the reader.
    var holdsUnsavedWork: Bool {
        !sessionNoteDrafts.isEmpty || !expandedNoteEditorIDs.isEmpty
            || hasUnresolvedAwayDecision || isNamingAutomaticSession || openForms.anyOpen
    }

    /// Saves every open note draft that differs from its saved text and is not
    /// blank, in deterministic `UUID` order, reporting only failures from this
    /// attempt. Leaves `saveNoteDraftsBeforeQuit()` unchanged for existing callers.
    func saveNoteDraftsForQuit() -> QuitNoteSaveAttempt {
        let draftIDs = sessionNoteDrafts.keys.sorted { $0.uuidString < $1.uuidString }
        var failedCount = 0
        var failedNextSteps = 0
        var failedReminders = 0
        var firstError: String?
        for recordID in draftIDs {
            guard let draft = sessionNoteDrafts[recordID] else { continue }
            let saved = metadataArchive.metadata(for: recordID)?.note ?? ""
            guard draft != saved,
                  !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            if !saveNote(for: recordID) {
                failedCount += 1
                if firstError == nil,
                   let error = sessionNoteErrors[recordID]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !error.isEmpty {
                    firstError = error
                }
            }
        }
        // A half-typed next step is saved as a half-typed note is.
        let steps = inlineDrafts.nextSteps.sorted { $0.key.recordID.uuidString < $1.key.recordID.uuidString }
        for (place, draft) in steps {
            guard let typed = draft.unsavedText else { continue }
            if sessionMetadata(for: place.recordID)?.nextStep?.text == typed { draft.close(); continue }
            switch changeNextStep(.save(typed), for: place.recordID, expecting: draft.original) {
            case .saved:
                draft.close()
            case .failed(let message):
                failedCount += 1
                failedNextSteps += 1
                draft.error = message
                if firstError == nil { firstError = message }
            }
        }
        // A half-typed "First thing tomorrow" reminder (or intentional blank
        // clear) is saved on quit, without replacing a reminder saved for a
        // later target day.
        let reminders = inlineDrafts.tomorrowIntentions.sorted { $0.key < $1.key }
        for (_, draft) in reminders {
            guard let typed = draft.unsavedText else { continue }
            guard let target = FinishLine.nextDay(after: draft.reviewedDay, calendar: periodCalendar) else { continue }
            if let existing = engine.store.firstThingTomorrow, existing.forDay > target {
                draft.isLoaded = false
                draft.error = ""
                continue
            }
            if (tomorrowIntentionText(from: draft.reviewedDay) ?? "") == typed {
                draft.markSaved(typed)
                continue
            }
            switch saveTomorrowIntention(typed, from: draft.reviewedDay) {
            case .saved:
                draft.markSaved(typed)
            case .failed(let message):
                failedCount += 1
                failedReminders += 1
                draft.error = message
                if firstError == nil { firstError = message }
            }
        }
        if let draft = parkDraft, draft.needsSave {
            let current = sessionMetadata(for: draft.recordID)?.nextStep
            let normalized = ParkedWork.normalizedText(draft.text)
            if current?.parkedAt == draft.parkedAt && current?.text == normalized {
                closeParkField()
            } else {
                switch changeNextStep(.park(draft.text, at: draft.parkedAt),
                                      for: draft.recordID,
                                      expecting: draft.original) {
                case .saved:
                    closeParkField()
                case .failed(let message):
                    failedCount += 1
                    failedNextSteps += 1
                    draft.error = message
                    if firstError == nil { firstError = message }
                }
            }
        }
        return QuitNoteSaveAttempt(
            allSaved: failedCount == 0,
            failedCount: failedCount,
            firstError: firstError,
            failedNextSteps: failedNextSteps,
            failedReminders: failedReminders)
    }

    /// Flushes pending usage closes and checkpoints the live stretch before
    /// termination, leaving tracking active if quit is later cancelled.
    /// Returns `true` when there is nothing to persist or persistence succeeded.
    @discardableResult
    func flushUsageBeforeQuit(tracker overrideTracker: AppUsageTracker? = nil) -> Bool {
        QuitTerminationGuard.flushUsage(overrideTracker ?? tracker)
    }

    /// Termination pre-flight for `applicationShouldTerminate`: flushes
    /// pending usage closes and saves written note drafts before allowing the
    /// app to quit, prompting on note or usage save failure during interactive
    /// non-system quits.
    func prepareForTermination(
        quit: MachineEventRecorder.QuitRequest?,
        powerOffAnnounced: Bool = false,
        tracker overrideTracker: AppUsageTracker? = nil,
        isInteractive: Bool = QuitTerminationGuard.isInteractiveSession,
        confirmLosingProjectDrafts: (() -> Bool)? = nil,
        prompt: ((QuitNoteSaveFailure) -> QuitNoteSaveChoice)? = nil
    ) -> NSApplication.TerminateReply {
        if projectHistoryForm.hasUnsavedEdits, isInteractive,
           !QuitTerminationGuard.isSystemQuit(quit, powerOffAnnounced: powerOffAnnounced),
           !(confirmLosingProjectDrafts ?? Self.confirmLosingProjectDrafts)() {
            return .terminateCancel
        }
        let activeTracker = overrideTracker ?? tracker
        return QuitTerminationGuard.evaluate(
            quit: quit,
            powerOffAnnounced: powerOffAnnounced,
            isInteractive: isInteractive,
            saveNotes: {
                let attempt = self.saveNoteDraftsForQuit()
                return (attempt.allSaved, attempt.failedCount, attempt.firstError,
                        attempt.failedNextSteps, attempt.failedReminders)
            },
            flushUsage: {
                let saved = self.flushUsageBeforeQuit(tracker: activeTracker)
                let error = (!saved && activeTracker?.isArchiveReadOnly == true)
                    ? "App usage history is read-only right now."
                    : nil
                return (saved, error)
            },
            prompt: prompt)
    }

    private static func confirmLosingProjectDrafts() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "You have unsaved project text."
        alert.informativeText = "Cancel quitting to keep working on your drafts in History › Projects."
        let cancel = alert.addButton(withTitle: "Cancel Quit")
        cancel.keyEquivalent = "\r"
        let quit = alert.addButton(withTitle: "Discard and Quit")
        quit.hasDestructiveAction = true
        quit.keyEquivalent = ""
        NSApp?.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
