import Foundation

extension SessionStore {
    /// Why something is not being kept right now, for Settings.
    var recordTroubles: [String] {
        [metadataArchive.loadFailure, breakLog.trouble, pomodoroLog.trouble, ambientPower.trouble].compactMap { $0 }
    }

    /// Puts every session and app-use record the set-aside copies still hold whole back in the history, then
    /// moves the copies to a folder of their own, so what waited for a complete history goes on. Nothing is
    /// deleted, and a step that fails leaves its copies where they were. Returns what to tell the person.
    func bringBackSetAsideCopies() -> String {
        let folder = engine.archive.dataDirectoryURL
        var said: [String] = [], failures: [String] = []

        if engine.archive.hasSetAsideCopies {
            let leaving = engine.removedSessionIDs.union(sharingMemory.removedIDs)
            let (done, failure) = engine.archive.settleSetAsideCopies(leaving: leaving) { present in
                // Notes of sessions that did not come back are let go of once nothing is missing, so they
                // are kept beside the copies first.
                do {
                    let known = present.union(leaving).union([self.engine.activeRecordID])
                    guard let notes = try self.metadataArchive.entriesOutside(known) else { return nil }
                    let name = "\(SessionMetadataArchive.settledPrefix)\(Int(self.now().timeIntervalSince1970)).json"
                    return SettledCopies.write(notes, named: name, in: folder)
                } catch {
                    return error.localizedDescription
                }
            }
            if done.broughtBack > 0 { said.append("\(done.broughtBack) \(done.broughtBack == 1 ? "session is" : "sessions are") back.") }
            if done.overlapping > 0 {
                said.append("\(done.overlapping) overlapped work recorded since, so \(done.overlapping == 1 ? "it was" : "they were") left in the copy.")
            }
            if let failure { failures.append(failure) }
        }
        if let usage {
            let (count, failure) = usage.settleSetAsideCopies()
            if count > 0 { said.append("\(count) app-use \(count == 1 ? "record is" : "records are") back.") }
            if let failure { failures.append(failure) }
        }
        if let failure = metadataArchive.settleSetAsideCopies() { failures.append(failure) }
        let logs = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { name in
            [BreakLog.setAsidePrefix, PomodoroLog.setAsidePrefix, AmbientPowerLog.setAsidePrefix].contains { name.hasPrefix($0) }
        }
        if let failure = SettledCopies.move(logs, from: folder) { failures.append(failure) }

        if !failures.isEmpty {
            return (said + ["Not everything could be done."] + failures.map(\.endingInFullStop)).joined(separator: " ")
        }
        if said.isEmpty { said.append("There was nothing more to bring back.") }
        said.append("The original files are in \(SettledCopies.folderName) in the data folder.")
        return said.joined(separator: " ")
    }
}
