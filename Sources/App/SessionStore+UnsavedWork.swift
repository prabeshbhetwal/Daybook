import AppKit
import Foundation

/// What the user chooses when quitting tries to save written session notes
/// and the write fails (e.g. disk full or read-only storage).
enum QuitNoteSaveChoice: Equatable {
    /// Cancel the quit and keep the app running with unsaved drafts intact.
    case cancelQuit
    /// Retry saving the unsaved session note drafts.
    case retrySave
    /// Discard the failed writes and quit anyway.
    case quitAnyway
}

/// Details of unsaved session note writes that failed during termination.
struct QuitNoteSaveFailure: Equatable {
    let failedCount: Int
    let firstError: String?
}

/// Coordinates quit-time note draft persistence, usage flushing and interactive
/// recovery when saving notes fails. Pure decision helpers let headless checks
/// verify every branch without opening a modal `NSAlert`.
enum QuitTerminationGuard {
    /// System shutdown, restart or log-out Apple events (and loginwindow quits)
    /// must never be blocked by a modal alert.
    static func isSystemQuit(_ quit: MachineEventRecorder.QuitRequest?) -> Bool {
        guard let quit else { return false }
        return MachineEventRecorder.confirmedNextLaunch.contains(
            MachineEventRecorder.exit(for: quit, powerOffAnnounced: false).kind)
    }

    /// True only when running as an interactive desktop app on the main thread
    /// (never during headless `--selftest`, `--snapshot`, `--gallery`, or
    /// `--fixture-window` runs).
    static var isInteractiveSession: Bool {
        guard Thread.isMainThread else { return false }
        let args = CommandLine.arguments
        if args.contains("--selftest") || args.contains("--snapshot")
            || args.contains("--gallery") || args.contains("--fixture-window") {
            return false
        }
        guard NSApp?.isRunning == true else { return false }
        return NSApp?.activationPolicy() != .prohibited
    }

    static func alertCopy(for failure: QuitNoteSaveFailure) -> (title: String, message: String) {
        let title = failure.failedCount == 1
            ? "Your session note couldn’t be saved."
            : "\(failure.failedCount) session notes couldn’t be saved."
        let recovery = "Quitting now will lose the unsaved note text. "
            + "You can try saving again, cancel quitting to keep your draft open, or quit anyway."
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

    /// Flushes any pending usage closes without suspending live tracking, then
    /// checkpoints the active stretch if draining pending closes resumed one.
    static func flushUsage(_ tracker: AppUsageTracker?) {
        guard let tracker else { return }
        let before = tracker.overlayRevision
        tracker.flush()
        if tracker.overlayRevision != before,
           tracker.unpersistedSeconds() >= AppUsageConstants.minimumSegment {
            tracker.flush()
        }
    }

    /// Runs the termination pre-flight: flush usage, save written note drafts,
    /// and if saving notes fails during an interactive user quit, prompt for
    /// Retry / Cancel / Quit Anyway instead of silently losing text.
    static func evaluate(
        quit: MachineEventRecorder.QuitRequest?,
        isInteractive: Bool = isInteractiveSession,
        saveNotes: () -> Bool,
        failureSummary: () -> QuitNoteSaveFailure,
        flushUsage: () -> Void,
        prompt: ((QuitNoteSaveFailure) -> QuitNoteSaveChoice)? = nil
    ) -> NSApplication.TerminateReply {
        flushUsage()
        if saveNotes() {
            return .terminateNow
        }
        guard isInteractive, !isSystemQuit(quit) else {
            Diagnostics.log(
                "Quit note save failed during non-interactive or system quit; continuing termination")
            return .terminateNow
        }
        let ask = prompt ?? presentSaveFailureAlert
        while true {
            switch ask(failureSummary()) {
            case .cancelQuit:
                return .terminateCancel
            case .quitAnyway:
                flushUsage()
                return .terminateNow
            case .retrySave:
                flushUsage()
                if saveNotes() {
                    return .terminateNow
                }
            }
        }
    }
}

extension SessionStore {
    /// Something a relaunch would lose: a note being written, the away
    /// question being answered, an automatic session being named, a pinned
    /// activity, a break's name or an unsaved project history draft being
    /// written. An update's countdown waits for it rather than restart the
    /// app under the reader.
    var holdsUnsavedWork: Bool {
        !sessionNoteDrafts.isEmpty || !expandedNoteEditorIDs.isEmpty
            || hasUnresolvedAwayDecision || isNamingAutomaticSession || openForms.anyOpen
    }

    /// Summary of drafts whose write failed during `saveNoteDraftsBeforeQuit()`.
    var failedNoteDraftSummary: QuitNoteSaveFailure {
        let failedIDs = sessionNoteDrafts.keys
            .filter { sessionNoteErrors[$0] != nil }
            .sorted { $0.uuidString < $1.uuidString }
        let count = max(failedIDs.count, sessionNoteErrors.count)
        let firstError = failedIDs.compactMap { sessionNoteErrors[$0] }.first
            ?? sessionNoteErrors.values.first
        return QuitNoteSaveFailure(failedCount: max(1, count), firstError: firstError)
    }

    /// Flushes pending usage closes and checkpoints the live stretch before
    /// termination, leaving tracking active if quit is later cancelled.
    func flushUsageBeforeQuit(tracker overrideTracker: AppUsageTracker? = nil) {
        QuitTerminationGuard.flushUsage(overrideTracker ?? tracker)
    }

    /// Termination pre-flight for `applicationShouldTerminate`: flushes
    /// pending usage closes and saves written note drafts before allowing the
    /// app to quit, prompting on note save failure during interactive quits.
    func prepareForTermination(
        quit: MachineEventRecorder.QuitRequest?,
        tracker overrideTracker: AppUsageTracker? = nil,
        isInteractive: Bool = QuitTerminationGuard.isInteractiveSession,
        prompt: ((QuitNoteSaveFailure) -> QuitNoteSaveChoice)? = nil
    ) -> NSApplication.TerminateReply {
        QuitTerminationGuard.evaluate(
            quit: quit,
            isInteractive: isInteractive,
            saveNotes: { self.saveNoteDraftsBeforeQuit() },
            failureSummary: { self.failedNoteDraftSummary },
            flushUsage: { self.flushUsageBeforeQuit(tracker: overrideTracker) },
            prompt: prompt)
    }
}
