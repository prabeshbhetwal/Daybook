import Foundation

/// Per-store owner of the work-patterns snapshot and decoded sidecar.
final class WorkPatternsCache {
    struct Entry {
        var revision: Int
        var day: Date
        var calendarIdentifier: String
        var timeZoneIdentifier: String
        var minute: Int
        var liveStart: Date?
        var schedule: BreakSchedule
        var workTypeGeneration: UInt64
        var sidecarGeneration: UInt64
        var snapshot: WorkPatterns.Snapshot
    }

    var entry: Entry?
    var sidecar: SidecarMemory?
    var sidecarGeneration: UInt64 = 0
    var lastMutationError: String?

    enum SidecarMemory {
        case missing
        case loaded(SessionStore.WorkPatternsSidecar)
        case unreadable
        case unsupported(Int)
    }
}

/// Cached work-pattern snapshot and the opt-in experiment sidecar. Reads
/// archive records and local preferences; never writes session history and
/// never changes break or Pomodoro lengths unless the view asks Settings.
extension SessionStore {
    struct WorkPatternsSidecar: Codable, Equatable {
        var version: Int
        var keptFixedDurations: Bool
        var experiment: WorkPatterns.ExperimentRecord?

        static let empty = WorkPatternsSidecar(version: WorkPatterns.sidecarVersion,
                                               keptFixedDurations: false,
                                               experiment: nil)
    }

    /// Figures for the work-patterns sheet. Served from this store's cache
    /// until the archive, calendar day, schedule, catalogue or sidecar memory
    /// changes. A hit does not read the sidecar file.
    func workPatternsSnapshot(calendar: Calendar? = nil) -> WorkPatterns.Snapshot {
        let calendar = (calendar ?? periodCalendar).forPeriods
        let live = liveWorkPatternsFocus()
        let minute = live == nil ? 0 : Int(now().timeIntervalSinceReferenceDate / 60)
        let day = calendar.startOfDay(for: now())
        let schedule = engine.store.breakSchedule
        if let cached = workPatternsCache.entry,
           cached.revision == engine.archive.revision,
           cached.day == day,
           cached.calendarIdentifier == String(describing: calendar.identifier),
           cached.timeZoneIdentifier == calendar.timeZone.identifier,
           cached.minute == minute,
           cached.liveStart == live?.start,
           cached.schedule == schedule,
           cached.workTypeGeneration == WorkTypeCatalog.shared.generation,
           cached.sidecarGeneration == workPatternsCache.sidecarGeneration {
            return cached.snapshot
        }

        let sidecar = rememberedSidecar()
        let rhythm = WorkPatterns.currentRhythm(schedule: schedule, on: now(), calendar: calendar)
        let snapshot = WorkPatterns.snapshot(
            records: engine.archive.records,
            liveFocus: live,
            now: now(),
            calendar: calendar,
            rhythm: rhythm,
            experiment: sidecar.experiment,
            keptFixedDurations: sidecar.keptFixedDurations,
            sidecarNote: sidecar.note,
            mutationError: workPatternsCache.lastMutationError
        )
        workPatternsCache.entry = WorkPatternsCache.Entry(
            revision: engine.archive.revision,
            day: day,
            calendarIdentifier: String(describing: calendar.identifier),
            timeZoneIdentifier: calendar.timeZone.identifier,
            minute: minute,
            liveStart: live?.start,
            schedule: schedule,
            workTypeGeneration: WorkTypeCatalog.shared.generation,
            sidecarGeneration: workPatternsCache.sidecarGeneration,
            snapshot: snapshot
        )
        return snapshot
    }

    /// Starts the five-working-day experiment and stores the baseline.
    /// Lengths stay as they are. A running experiment is left in place.
    @discardableResult
    func startWorkPatternsExperiment(calendar: Calendar? = nil) -> WorkPatterns.Snapshot {
        let calendar = (calendar ?? periodCalendar).forPeriods
        let current = workPatternsSnapshot(calendar: calendar)
        if current.experiment.phase == .running || current.experiment.phase == .readyToReview {
            return current
        }
        guard sidecarAllowsWrite() else { return current }
        let now = now()
        let weekdays = current.workingWeekdays
        let days = WorkPatterns.workingDays(endingOn: calendar.date(byAdding: .day, value: -1, to: now) ?? now,
                                            count: WorkPatterns.experimentWorkingDays,
                                            calendar: calendar, weekdays: weekdays)
        let pomo = WorkPatterns.pomodoroLengths(preset: engine.store.pomodoroPreset,
                                                custom: engine.store.pomodoroCustom)
        let rhythm = WorkPatterns.currentRhythm(schedule: engine.store.breakSchedule, on: now, calendar: calendar)
        let record = WorkPatterns.ExperimentRecord(
            version: WorkPatterns.ExperimentRecord.currentVersion,
            status: WorkPatterns.ExperimentPhase.running.rawValue,
            startedAt: now,
            baselineSettings: WorkPatterns.SettingsBaseline(
                breakPreset: engine.store.breakSchedule.rhythm.rawValue,
                focusMinutes: rhythm.focusMinutes,
                breakMinutes: rhythm.breakMinutes,
                pomodoroPreset: engine.store.pomodoroPreset.rawValue,
                pomodoroFocusMinutes: pomo.focus,
                pomodoroBreakMinutes: pomo.brk
            ),
            baselineMetrics: WorkPatterns.metrics(records: engine.archive.records,
                                                  days: days, calendar: calendar),
            keptFixedDurations: rememberedSidecar().keptFixedDurations,
            reviewedAt: nil,
            cancelledAt: nil,
            reviewedMetrics: nil,
            observesFrom: WorkPatterns.nextWorkingDay(after: now, calendar: calendar, weekdays: weekdays),
            weekdays: weekdays.sorted()
        )
        var sidecar = rememberedSidecar().writable ?? .empty
        sidecar.experiment = record
        persistSidecar(sidecar)
        return workPatternsSnapshot(calendar: calendar)
    }

    /// Ends the experiment without changing focus or break lengths.
    @discardableResult
    func cancelWorkPatternsExperiment(calendar: Calendar? = nil) -> WorkPatterns.Snapshot {
        let calendar = (calendar ?? periodCalendar).forPeriods
        guard sidecarAllowsWrite() else { return workPatternsSnapshot(calendar: calendar) }
        let memory = rememberedSidecar()
        if var record = memory.experiment,
           record.status == WorkPatterns.ExperimentPhase.running.rawValue
            || record.status == WorkPatterns.ExperimentPhase.readyToReview.rawValue {
            record.status = WorkPatterns.ExperimentPhase.cancelled.rawValue
            record.cancelledAt = now()
            var sidecar = memory.writable ?? .empty
            sidecar.experiment = record
            persistSidecar(sidecar)
        }
        return workPatternsSnapshot(calendar: calendar)
    }

    /// Marks the stored baseline as reviewed and freezes the observation metrics.
    @discardableResult
    func markWorkPatternsExperimentReviewed(calendar: Calendar? = nil) -> WorkPatterns.Snapshot {
        let calendar = (calendar ?? periodCalendar).forPeriods
        guard sidecarAllowsWrite() else { return workPatternsSnapshot(calendar: calendar) }
        let memory = rememberedSidecar()
        if var record = memory.experiment,
           record.status == WorkPatterns.ExperimentPhase.running.rawValue
            || record.status == WorkPatterns.ExperimentPhase.readyToReview.rawValue {
            let days = WorkPatterns.experimentDays(record, calendar: calendar)
            let interval = WorkPatterns.experimentObservationInterval(record, calendar: calendar)
            guard let interval, now() >= interval.end else { return workPatternsSnapshot(calendar: calendar) }
            record.status = WorkPatterns.ExperimentPhase.reviewed.rawValue
            record.reviewedAt = now()
            record.reviewedMetrics = WorkPatterns.metrics(records: engine.archive.records,
                                                          days: days, calendar: calendar,
                                                          interval: interval,
                                                          asBefore: record.countsAsBefore)
            var sidecar = memory.writable ?? .empty
            sidecar.experiment = record
            persistSidecar(sidecar)
        }
        return workPatternsSnapshot(calendar: calendar)
    }

    /// Records that the person is keeping the current lengths.
    func keepWorkPatternsDurations() {
        guard sidecarAllowsWrite() else { return }
        var sidecar = rememberedSidecar().writable ?? .empty
        sidecar.keptFixedDurations = true
        persistSidecar(sidecar)
    }

    /// Writes the suggested lengths into Custom break rhythm. Pomodoro
    /// lengths stay as they are. Call only from an explicit Adopt action.
    func adoptWorkPatternsSuggestions(settings: SettingsModel) {
        let snapshot = workPatternsSnapshot()
        guard let focus = snapshot.suggestions.focusMinutes,
              let brk = snapshot.suggestions.breakMinutes else { return }
        var custom = settings.customRhythm
        custom.workMinutes = focus
        custom.breakMinutes = brk
        settings.customRhythm = custom.clamped()
        settings.breakRhythm = .custom
        guard sidecarAllowsWrite() else { return }
        var sidecar = rememberedSidecar().writable ?? .empty
        sidecar.keptFixedDurations = false
        persistSidecar(sidecar)
    }

    // MARK: - Live session, sidecar, cache

    /// Changes when the best focus hours could have: new evidence, or another
    /// quarter hour of the session in progress.
    struct BestHoursCause: Equatable {
        let evidence: EvidenceRevision
        let quarterHour: Int?
    }

    var bestHoursCause: BestHoursCause {
        BestHoursCause(evidence: evidenceRevision,
                       quarterHour: liveWorkPatternsFocus() == nil
                           ? nil : Int(now().timeIntervalSinceReferenceDate / 900))
    }

    private func liveWorkPatternsFocus() -> WorkPatterns.LiveFocus? {
        guard engine.state != .idle, engine.activeWorkType.countsAsFocus else { return nil }
        return WorkPatterns.LiveFocus(start: engine.sessionStartDate,
                                      workType: engine.activeWorkType) { [engine] interval in
            engine.elapsed(in: (interval.start, interval.end))
        }
    }

    private struct RememberedSidecar {
        var experiment: WorkPatterns.ExperimentRecord?
        var keptFixedDurations: Bool
        var note: String?
        var writable: WorkPatternsSidecar?
        var allowsWrite: Bool
    }

    private func sidecarURL() -> URL {
        engine.archive.dataDirectoryURL.appendingPathComponent(WorkPatterns.sidecarFileName)
    }

    private func rememberedSidecar() -> RememberedSidecar {
        if workPatternsCache.sidecar == nil {
            workPatternsCache.sidecar = loadSidecarFromDisk()
        }
        switch workPatternsCache.sidecar ?? .missing {
        case .missing:
            return RememberedSidecar(experiment: nil, keptFixedDurations: false, note: nil,
                                     writable: .empty, allowsWrite: true)
        case .loaded(let sidecar):
            return RememberedSidecar(experiment: sidecar.experiment,
                                     keptFixedDurations: sidecar.keptFixedDurations,
                                     note: nil, writable: sidecar, allowsWrite: true)
        case .unreadable:
            return RememberedSidecar(experiment: nil, keptFixedDurations: false,
                                     note: "The work-patterns file could not be read. Existing data was left in place.",
                                     writable: nil, allowsWrite: false)
        case .unsupported(let version):
            return RememberedSidecar(experiment: nil, keptFixedDurations: false,
                                     note: "The work-patterns file uses version \(version), which this build does not write over.",
                                     writable: nil, allowsWrite: false)
        }
    }

    private func sidecarAllowsWrite() -> Bool {
        workPatternsCache.sidecar = loadSidecarFromDisk()
        workPatternsCache.entry = nil
        return rememberedSidecar().allowsWrite
    }

    private func loadSidecarFromDisk() -> WorkPatternsCache.SidecarMemory {
        let url = sidecarURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data: Data
        do {
            let resource = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard resource.isRegularFile == true, resource.isSymbolicLink != true,
                  let bytes = resource.fileSize, bytes <= 1_048_576 else { return .unreadable }
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable
        }
        guard let sidecar = try? JSONDecoder().decode(WorkPatternsSidecar.self, from: data) else {
            return .unreadable
        }
        if sidecar.version != WorkPatterns.sidecarVersion {
            return .unsupported(sidecar.version)
        }
        if let experiment = sidecar.experiment, experiment.version != WorkPatterns.ExperimentRecord.currentVersion {
            return .unsupported(experiment.version)
        }
        return .loaded(sidecar)
    }

    private func persistSidecar(_ sidecar: WorkPatternsSidecar) {
        let url = sidecarURL()
        let directory = engine.archive.dataDirectoryURL
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(sidecar)
            try data.write(to: url, options: .atomic)
            workPatternsCache.sidecar = .loaded(sidecar)
            workPatternsCache.sidecarGeneration &+= 1
            workPatternsCache.lastMutationError = nil
            workPatternsCache.entry = nil
            objectWillChange.send()
        } catch {
            workPatternsCache.lastMutationError = "The work-patterns file could not be saved. The previous file was left in place."
            workPatternsCache.entry = nil
            objectWillChange.send()
        }
    }
}
