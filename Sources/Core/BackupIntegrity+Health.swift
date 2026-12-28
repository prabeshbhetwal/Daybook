import Foundation

extension BackupIntegrity {
    /// Read-only report on a Daybook data folder. Missing optional files are
    /// fine. Nothing is moved, rewritten, or set aside.
    struct Health: Equatable {
        var folderPresent: Bool
        var files: [FileHealth]
        var setAside: [String]
        var migrationCopies: [String]
        var issues: [String]

        var summary: String {
            if !folderPresent { return "The data folder is not there yet." }
            if issues.isEmpty && setAside.isEmpty { return "Local files that are present can be read." }
            if !issues.isEmpty { return issues[0] }
            return "Some unreadable files were set aside earlier."
        }

        var needsAttention: Bool { !folderPresent || !issues.isEmpty || !setAside.isEmpty }
    }

    struct FileHealth: Equatable {
        var name: String
        var present: Bool
        var readable: Bool
        var parsed: Bool
        var detail: String
    }

    /// History files Daybook keeps in the data folder. Optional ones may be
    /// absent on a new install.
    static let healthFileNames = [
        "sessions.json",
        "app-usage.json",
        "app-usage-journal.jsonl",
        "session-metadata.json",
        "session-metadata-journal.jsonl",
        "break-log.json",
        "pomodoro-log.json",
        "machine-events.jsonl",
        "ambient-power.json",
        "correction-history.json",
        "leisure.json",
        "corrections.json",
        "ai-labels.json",
        AwardArchive.fileName, AwardArchive.recoveryName,
        ProjectHistoryArchive.fileName, WorkPatterns.sidecarFileName,
        SharingWorkspace.sidecarFileName, SharingWorkspace.pendingFileName, SharingWorkspace.undoFileName
    ]

    static func health(of dataDirectory: URL, fileManager: FileManager = .default) -> Health {
        var isDirectory: ObjCBool = false
        if isSymbolicLink(dataDirectory, fileManager: fileManager) {
            return Health(folderPresent: true, files: [], setAside: [], migrationCopies: [],
                          issues: ["The data folder is a symbolic link."])
        }
        guard fileManager.fileExists(atPath: dataDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return Health(folderPresent: false, files: [], setAside: [], migrationCopies: [],
                          issues: ["The data folder is not there yet."])
        }

        var files: [FileHealth] = []
        var issues: [String] = []
        for name in healthFileNames {
            let url = dataDirectory.appendingPathComponent(name)
            files.append(inspectHealthFile(url, name: name, fileManager: fileManager, issues: &issues))
        }

        var setAside: [String] = []
        var migrationCopies: [String] = []
        var seen = 0
        if let enumerator = fileManager.enumerator(at: dataDirectory,
                                                   includingPropertiesForKeys: [.isRegularFileKey],
                                                   options: [.skipsSubdirectoryDescendants]) {
            while let item = enumerator.nextObject() as? URL {
                seen += 1
                if seen > Limits.maxHealthDirectoryEntries { break }
                let name = item.lastPathComponent
                if name.hasPrefix("app-usage-v1-backup-") {
                    migrationCopies.append(name)
                } else if name.contains("-corrupt-") || name.contains("-unreadable-")
                            || name.hasPrefix("sessions-unreadable-") {
                    setAside.append(name)
                }
            }
        }

        return Health(folderPresent: true, files: files, setAside: setAside.sorted(),
                      migrationCopies: migrationCopies.sorted(), issues: issues)
    }

    private static func inspectHealthFile(_ url: URL, name: String, fileManager: FileManager,
                                          issues: inout [String]) -> FileHealth {
        if isSymbolicLink(url, fileManager: fileManager) {
            issues.append("\(name) is a symbolic link.")
            return FileHealth(name: name, present: true, readable: false, parsed: false,
                              detail: "Symbolic link")
        }
        guard fileManager.fileExists(atPath: url.path) else {
            return FileHealth(name: name, present: false, readable: true, parsed: true,
                              detail: "Not present")
        }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            issues.append("\(name) is not a regular file.")
            return FileHealth(name: name, present: true, readable: false, parsed: false,
                              detail: "Not a regular file")
        }
        let size = values?.fileSize ?? 0
        if size > Limits.maxHealthFileBytes {
            issues.append("\(name) is larger than Daybook will inspect.")
            return FileHealth(name: name, present: true, readable: true, parsed: false,
                              detail: "Too large to inspect")
        }
        if name.hasSuffix(".jsonl") {
            return inspectJSONL(url, name: name, issues: &issues)
        }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            issues.append("\(name) cannot be read.")
            return FileHealth(name: name, present: true, readable: false, parsed: false,
                              detail: "Unreadable")
        }
        if data.isEmpty {
            issues.append("\(name) is empty.")
            return FileHealth(name: name, present: true, readable: true, parsed: false, detail: "Empty")
        }
        switch validateArchive(name: name, data: data) {
        case .ok:
            return FileHealth(name: name, present: true, readable: true, parsed: true, detail: "Readable")
        case .unsupported(let reason):
            issues.append("\(name): \(reason)")
            return FileHealth(name: name, present: true, readable: true, parsed: false, detail: reason)
        case .invalid:
            issues.append("\(name) is not a readable Daybook file.")
            return FileHealth(name: name, present: true, readable: true, parsed: false,
                              detail: "Not a readable Daybook file")
        }
    }

    private enum ArchiveCheck {
        case ok
        case invalid
        case unsupported(String)
    }

    /// Side-effect-free format checks matching the production archives.
    private static func validateArchive(name: String, data: Data) -> ArchiveCheck {
        let decoder = JSONDecoder()
        switch name {
        case AwardArchive.fileName, AwardArchive.recoveryName:
            if let version = AwardArchive.version(of: data), version != 1 {
                return .unsupported("Awards were written by a newer Daybook.")
            }
            return AwardArchive.decode(data) == nil ? .invalid : .ok
        case "sessions.json":
            return (try? decoder.decode([SessionRecord].self, from: data)) != nil ? .ok : .invalid
        case "app-usage.json":
            struct Envelope: Decodable {
                var metadata: AppUsageMetadata
                var sessions: [AppUsageSession]
            }
            if let envelope = try? decoder.decode(Envelope.self, from: data) {
                return envelope.metadata.schemaVersion == 2
                    ? .ok
                    : .unsupported("App use was written by a newer Daybook.")
            }
            return (try? decoder.decode([AppUsageSession].self, from: data)) != nil ? .ok : .invalid
        case "session-metadata.json":
            struct Document: Decodable {
                var version: Int
                var entries: [SessionMetadata]
            }
            if let document = try? decoder.decode(Document.self, from: data) {
                return SessionMetadataArchive.supportedVersions.contains(document.version)
                    ? .ok
                    : .unsupported("Session notes were written by a newer Daybook.")
            }
            return (try? decoder.decode([SessionMetadata].self, from: data)) != nil ? .ok : .invalid
        case "break-log.json":
            struct Document: Decodable {
                var version: Int
                var prompts: [BreakPromptEntry]
                var days: [BreakDay]
            }
            guard let document = try? decoder.decode(Document.self, from: data) else { return .invalid }
            return document.version == 1 ? .ok : .unsupported("The break log was written by a newer Daybook.")
        case "pomodoro-log.json":
            struct Document: Decodable {
                var version: Int
                var entries: [PomodoroRoundEntry]
            }
            let pomodoro = JSONDecoder()
            pomodoro.dateDecodingStrategy = .iso8601
            guard let document = try? pomodoro.decode(Document.self, from: data) else { return .invalid }
            return document.version == 1 ? .ok : .unsupported("The Pomodoro log was written by a newer Daybook.")
        case "ambient-power.json":
            struct Document: Decodable {
                var version: Int
                var observations: [PowerObservation]
            }
            guard let document = try? decoder.decode(Document.self, from: data) else { return .invalid }
            return document.version == 1 ? .ok : .unsupported("Power readings were written by a newer Daybook.")
        case "correction-history.json":
            struct Stamp: Decodable { var version: Int? }
            if let version = (try? decoder.decode(Stamp.self, from: data))?.version, version != 1 {
                return .unsupported("Correction history was written by a newer Daybook.")
            }
            return (try? decoder.decode(DecisionHistory.Document.self, from: data)) != nil ? .ok : .invalid
        case "leisure.json":
            struct File: Decodable {
                var version: Int
                var blocks: [LeisureBlock]
            }
            struct Stamp: Decodable { var version: Int? }
            if let version = (try? decoder.decode(Stamp.self, from: data))?.version, version != 1 {
                return .unsupported("Leisure was written by a newer Daybook.")
            }
            return (try? decoder.decode(File.self, from: data)) != nil ? .ok : .invalid
        case "corrections.json":
            struct Stamp: Decodable { var version: Int? }
            if let version = (try? decoder.decode(Stamp.self, from: data))?.version, version != 1 {
                return .unsupported("Remembered category choices were written by a newer Daybook.")
            }
            return (try? decoder.decode(CategoryCorrections.self, from: data)) != nil ? .ok : .invalid
        case ProjectHistoryArchive.fileName:
            decoder.dateDecodingStrategy = .iso8601
            guard let document = try? decoder.decode(ProjectHistoryArchive.Document.self, from: data) else {
                return .invalid
            }
            return ProjectHistoryArchive.supportedVersions.contains(document.version)
                ? .ok : .unsupported("Unknown project history version")
        case WorkPatterns.sidecarFileName:
            struct Patterns: Decodable {
                let version: Int
                let keptFixedDurations: Bool
                let experiment: WorkPatterns.ExperimentRecord?
            }
            guard let patterns = try? decoder.decode(Patterns.self, from: data) else { return .invalid }
            if let experiment = patterns.experiment, experiment.version != WorkPatterns.ExperimentRecord.currentVersion {
                return .unsupported("Unknown experiment version")
            }
            return patterns.version == WorkPatterns.sidecarVersion ? .ok : .unsupported("Unknown patterns version")
        case SharingWorkspace.sidecarFileName:
            return (try? SharingWorkspace.decoder().decode(SharingWorkspace.Settings.self, from: data)) != nil ? .ok : .invalid
        case SharingWorkspace.pendingFileName:
            return (try? decoder.decode(SharingWorkspace.PendingImport.self, from: data)) != nil ? .ok : .invalid
        case SharingWorkspace.undoFileName:
            return (try? decoder.decode(SharingWorkspace.UndoReceipt.self, from: data)) != nil ? .ok : .invalid
        case "ai-labels.json":
            return (try? decoder.decode(AILabelBook.self, from: data)) != nil ? .ok : .invalid
        default:
            return (try? JSONSerialization.jsonObject(with: data)) != nil ? .ok : .invalid
        }
    }

    private static func inspectJSONL(_ url: URL, name: String, issues: inout [String]) -> FileHealth {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            issues.append("\(name) cannot be read.")
            return FileHealth(name: name, present: true, readable: false, parsed: false, detail: "Unreadable")
        }
        defer { try? handle.close() }
        var buffer = Data()
        var lines = 0
        var sawContent = false
        do {
            while true {
                let chunk = try handle.read(upToCount: Limits.hashChunkBytes) ?? Data()
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.subdata(in: buffer.startIndex..<newline)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if line.isEmpty { continue }
                    sawContent = true
                    lines += 1
                    if lines > Limits.maxJSONLLines {
                        issues.append("\(name) has more lines than Daybook will inspect.")
                        return FileHealth(name: name, present: true, readable: true, parsed: false,
                                          detail: "Too many lines")
                    }
                    if line.count > Limits.maxJSONLLineBytes {
                        issues.append("\(name) has a line that is too long to inspect.")
                        return FileHealth(name: name, present: true, readable: true, parsed: false,
                                          detail: "Line too long")
                    }
                    if !jsonlLineIsValid(line, name: name) {
                        issues.append("\(name) has a record Daybook cannot read.")
                        return FileHealth(name: name, present: true, readable: true, parsed: false,
                                          detail: "A record could not be decoded")
                    }
                }
                if buffer.count > Limits.maxJSONLLineBytes {
                    issues.append("\(name) has a line that is too long to inspect.")
                    return FileHealth(name: name, present: true, readable: true, parsed: false,
                                      detail: "Line too long")
                }
            }
            if !buffer.isEmpty {
                sawContent = true
                lines += 1
                if buffer.count > Limits.maxJSONLLineBytes || !jsonlLineIsValid(buffer, name: name) {
                    issues.append("\(name) has a record Daybook cannot read.")
                    return FileHealth(name: name, present: true, readable: true, parsed: false,
                                      detail: "A record could not be decoded")
                }
            }
        } catch {
            issues.append("\(name) cannot be read.")
            return FileHealth(name: name, present: true, readable: false, parsed: false, detail: "Unreadable")
        }
        if !sawContent {
            return FileHealth(name: name, present: true, readable: true, parsed: true, detail: "Empty")
        }
        return FileHealth(name: name, present: true, readable: true, parsed: true, detail: "Readable")
    }

    private static func jsonlLineIsValid(_ line: Data, name: String) -> Bool {
        switch name {
        case "machine-events.jsonl": return (try? JSONDecoder().decode(MachineEvent.self, from: line)) != nil
        case "session-metadata-journal.jsonl": return SessionMetadataArchive.canDecodeJournalLine(line)
        case "app-usage-journal.jsonl": return AppUsageArchive.canDecodeJournalLine(line)
        default: return false
        }
    }
}
