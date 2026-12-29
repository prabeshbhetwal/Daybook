import EventKit
import Foundation

/// Small boundary over EventKit so headless checks and snapshots use an
/// in-memory fake and never touch live calendars or TCC.
protocol CalendarEventReading: AnyObject {
    func authorizationStatus() -> CalendarAuthorizationStatus
    func requestFullAccess(completion: @escaping (Bool) -> Void)
    /// Runs off the main thread. Reads only calendar identifiers/titles and
    /// event titles, start/end times, status, availability and current-user
    /// declined state. Calendar content stays in memory only.
    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent])
    /// Observes external calendar changes (`EKEventStoreChanged`) and returns a
    /// closure that removes the observer.
    func observeChanges(_ handler: @escaping () -> Void) -> () -> Void
}

/// Live macOS 14+ EventKit reader. Lazily constructs `EKEventStore` only when
/// calendar access is actually requested, observed or read, so keeping
/// "Use my calendar" off touches nothing in EventKit at launch.
final class EventKitCalendarReader: CalendarEventReading {
    private let lock = NSLock()
    private var eventStore: EKEventStore?

    private func store() -> EKEventStore {
        lock.lock()
        defer { lock.unlock() }
        if let existing = eventStore { return existing }
        let created = EKEventStore()
        eventStore = created
        return created
    }

    private func resetStore() {
        lock.lock()
        let existing = eventStore
        lock.unlock()
        existing?.reset()
    }

    func authorizationStatus() -> CalendarAuthorizationStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .fullAccess
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    func requestFullAccess(completion: @escaping (Bool) -> Void) {
        let eventStore = store()
        eventStore.requestFullAccessToEvents { [weak self] granted, _ in
            if granted { self?.resetStore() }
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
        guard authorizationStatus().canReadEvents, end > start else { return ([], []) }
        let eventStore = store()
        let ekCalendars = eventStore.calendars(for: .event)
        let calendars = ekCalendars
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        guard !ekCalendars.isEmpty else { return ([], []) }
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: ekCalendars)
        let events = eventStore.events(matching: predicate).compactMap { ek -> CalendarEvent? in
            guard let startDate = ek.startDate, let endDate = ek.endDate, endDate > startDate else {
                return nil
            }
            let declined = ek.attendees?.contains {
                $0.isCurrentUser && $0.participantStatus == .declined
            } ?? false
            return CalendarEvent(
                title: ek.title ?? "",
                start: startDate,
                end: endDate,
                calendarID: ek.calendar?.calendarIdentifier ?? "",
                isAllDay: ek.isAllDay,
                isCancelled: ek.status == .canceled,
                isDeclined: declined,
                isFree: ek.availability == .free
            )
        }
        return (calendars, events)
    }

    func observeChanges(_ handler: @escaping () -> Void) -> () -> Void {
        let eventStore = store()
        let token = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { _ in
            handler()
        }
        return { NotificationCenter.default.removeObserver(token) }
    }
}

/// Inert reader for previews, snapshots and standalone models that never touch EventKit.
final class InertCalendarReader: CalendarEventReading {
    func authorizationStatus() -> CalendarAuthorizationStatus { .notDetermined }
    func requestFullAccess(completion: @escaping (Bool) -> Void) { completion(false) }
    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent]) { ([], []) }
    func observeChanges(_ handler: @escaping () -> Void) -> () -> Void { {} }
}

/// Coordinates EventKit authorization, `EKEventStoreChanged` observation and
/// off-main-thread cached reading. Never adds a timer, never prompts at launch
/// and never writes calendar content to disk, logs or backups.
final class CalendarAccess: ObservableObject {
    /// How long cached events remain valid before the app's existing refresh
    /// triggers a quiet background re-read (`EKEventStoreChanged` refreshes sooner).
    static let cacheTTL: TimeInterval = 5 * 60
    /// How far back to fetch so long ongoing meetings are still detected.
    static let fetchLookback: TimeInterval = 12 * 3_600
    /// How far ahead to fetch (buffer beyond the 3-hour Focus lookahead).
    static let fetchHorizon: TimeInterval = 6 * 3_600

    @Published private(set) var authorization: CalendarAuthorizationStatus
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var events: [CalendarEvent] = []

    /// Called on the main thread whenever authorization, calendars or events change.
    var onUpdated: (() -> Void)?

    private let reader: CalendarEventReading
    private let isEnabled: () -> Bool
    private let now: () -> Date
    private let workQueue: (@escaping () -> Void) -> Void
    private let deliver: (@escaping () -> Void) -> Void

    private var cachedRange: (start: Date, end: Date)?
    private var cachedAt: Date?
    private var stopObserving: (() -> Void)?
    private var generation: UInt64 = 0
    private var isFetching = false
    private var needsRefetch = false

    static let inert = CalendarAccess(
        reader: InertCalendarReader(),
        isEnabled: { false },
        workQueue: { $0() },
        deliver: { $0() }
    )

    static func live(isEnabled: @escaping () -> Bool,
                     now: @escaping () -> Date = Date.init) -> CalendarAccess {
        let queue = DispatchQueue(label: "com.prabesh.daybook.calendar", qos: .utility)
        return CalendarAccess(
            reader: EventKitCalendarReader(),
            isEnabled: isEnabled,
            now: now,
            workQueue: { queue.async(execute: $0) },
            deliver: { block in
                if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
            }
        )
    }

    init(reader: CalendarEventReading,
         isEnabled: @escaping () -> Bool,
         now: @escaping () -> Date = Date.init,
         workQueue: @escaping (@escaping () -> Void) -> Void,
         deliver: @escaping (@escaping () -> Void) -> Void) {
        self.reader = reader
        self.isEnabled = isEnabled
        self.now = now
        self.workQueue = workQueue
        self.deliver = deliver
        self.authorization = reader.authorizationStatus()
        if isEnabled(), authorization.canReadEvents {
            startObservingIfNeeded()
            refreshIfNeeded(force: true)
        }
    }

    deinit {
        stopObserving?()
    }

    var permissionStatus: PermissionStatus {
        BeforeMeeting.permissionStatus(enabled: isEnabled(), authorization: authorization)
    }

    /// Re-reads macOS authorization without prompting. Clears the in-memory
    /// cache immediately if access was revoked or the setting was turned off.
    func refreshAuthorization() {
        let latest = reader.authorizationStatus()
        let changed = latest != authorization
        if changed { authorization = latest }
        guard isEnabled(), authorization.canReadEvents else {
            let cleared = clearCacheAndObserver()
            if changed || cleared { onUpdated?() }
            return
        }
        startObservingIfNeeded()
        if changed || cachedAt == nil {
            refreshIfNeeded(force: true)
        }
    }

    /// Called when the user turns "Use my calendar" on or off in Settings.
    /// Never prompts on its own; prompting goes through `requestAccess`.
    func setEnabled(_ enabled: Bool) {
        let latest = reader.authorizationStatus()
        let changed = latest != authorization
        if changed { authorization = latest }
        if !enabled || !authorization.canReadEvents {
            let cleared = clearCacheAndObserver()
            if changed || cleared || !enabled { onUpdated?() }
            return
        }
        startObservingIfNeeded()
        refreshIfNeeded(force: true)
    }

    /// Explicit opt-in prompt invoked only when turning on "Use my calendar" in Settings.
    func requestAccess(completion: ((Bool) -> Void)? = nil) {
        reader.requestFullAccess { [weak self] _ in
            guard let self else {
                completion?(false)
                return
            }
            self.deliver {
                let latest = self.reader.authorizationStatus()
                self.authorization = latest
                if self.isEnabled(), latest.canReadEvents {
                    self.startObservingIfNeeded()
                    self.refreshIfNeeded(force: true)
                } else {
                    _ = self.clearCacheAndObserver()
                    self.onUpdated?()
                }
                completion?(latest.canReadEvents)
            }
        }
    }

    /// Triggers an off-main-thread read only when calendar use is enabled,
    /// access is granted and the in-memory cache is missing or stale.
    func refreshIfNeeded(force: Bool = false) {
        let latest = reader.authorizationStatus()
        let statusChanged = latest != authorization
        if statusChanged { authorization = latest }
        guard isEnabled(), authorization.canReadEvents else {
            let cleared = clearCacheAndObserver()
            if statusChanged || cleared { onUpdated?() }
            return
        }
        startObservingIfNeeded()
        let moment = now()
        if !force, !statusChanged, isCacheFresh(at: moment) {
            return
        }
        if isFetching {
            needsRefetch = true
            return
        }
        isFetching = true
        needsRefetch = false
        let fetchGeneration = generation
        let start = moment.addingTimeInterval(-Self.fetchLookback)
        let end = moment.addingTimeInterval(Self.fetchHorizon)
        let reader = self.reader
        workQueue { [weak self] in
            let snapshot = reader.fetchSnapshot(from: start, to: end)
            self?.deliver { [weak self] in
                guard let self else { return }
                self.isFetching = false
                guard fetchGeneration == self.generation,
                      self.isEnabled(),
                      self.authorization.canReadEvents else {
                    self.needsRefetch = false
                    return
                }
                self.calendars = snapshot.calendars
                self.events = snapshot.events
                self.cachedRange = (start, end)
                self.cachedAt = self.now()
                self.onUpdated?()
                if self.needsRefetch {
                    self.needsRefetch = false
                    self.refreshIfNeeded(force: true)
                }
            }
        }
    }

    private func isCacheFresh(at moment: Date) -> Bool {
        guard let range = cachedRange, let cachedAt else { return false }
        guard moment >= range.start,
              range.end.timeIntervalSince(moment) >= BeforeMeeting.lookahead else {
            return false
        }
        return abs(moment.timeIntervalSince(cachedAt)) < Self.cacheTTL
    }

    private func startObservingIfNeeded() {
        guard stopObserving == nil else { return }
        stopObserving = reader.observeChanges { [weak self] in
            self?.refreshIfNeeded(force: true)
        }
    }

    @discardableResult
    private func clearCacheAndObserver() -> Bool {
        generation &+= 1
        needsRefetch = false
        stopObserving?()
        stopObserving = nil
        let hadData = !events.isEmpty || !calendars.isEmpty || cachedAt != nil
        if !events.isEmpty { events = [] }
        if !calendars.isEmpty { calendars = [] }
        cachedRange = nil
        cachedAt = nil
        return hadData
    }
}
