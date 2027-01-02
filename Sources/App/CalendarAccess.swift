import EventKit
import Foundation

/// Small boundary over EventKit so headless checks and snapshots use an
/// in-memory fake and never touch live calendars or TCC.
protocol CalendarEventReading: AnyObject {
    func authorizationStatus() -> CalendarAuthorizationStatus
    func requestFullAccess(completion: @escaping (Bool) -> Void)
    /// Runs off the main thread. Reads only calendar identifiers, titles and accounts, and
    /// event titles, start/end times, status, availability and current-user
    /// declined state. Calendar content stays in memory only.
    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent])
    /// Observes external calendar changes (`EKEventStoreChanged`) and returns a
    /// closure that removes the observer.
    func observeChanges(_ handler: @escaping () -> Void) -> () -> Void
}

/// Live macOS 14+ EventKit reader. Never creates an `EKEventStore` until
/// calendar access is explicitly requested, observed or read, and never shares
/// an `EKEventStore` instance across threads.
final class EventKitCalendarReader: CalendarEventReading {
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
        let requester = EKEventStore()
        requester.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func fetchSnapshot(from start: Date, to end: Date) -> (calendars: [CalendarInfo], events: [CalendarEvent]) {
        guard authorizationStatus().canReadEvents, end > start else { return ([], []) }
        // Fresh store on the background fetch queue avoids any cross-thread
        // EKEventStore sharing and always reflects newly granted access.
        let eventStore = EKEventStore()
        let ekCalendars = eventStore.calendars(for: .event)
        let calendars = ekCalendars
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "") }
            .sorted {
                // Same-named calendars keep one order from read to read.
                let byTitle = $0.title.localizedCaseInsensitiveCompare($1.title)
                if byTitle != .orderedSame { return byTitle == .orderedAscending }
                return ($0.account, $0.id) < ($1.account, $1.id)
            }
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
        // Keep a dedicated main-thread observer store alive only while
        // calendar reading is on and authorized so EKEventStoreChanged fires.
        let observerStore = EKEventStore()
        let token = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: observerStore,
            queue: .main
        ) { _ in
            handler()
        }
        return {
            NotificationCenter.default.removeObserver(token)
            _ = observerStore
        }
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
/// off-main-thread cached reading. Makes zero EventKit calls while the setting
/// is off, never adds a repeating timer, never prompts at launch and never writes
/// calendar content to disk, logs or backups.
final class CalendarAccess: ObservableObject {
    /// How long cached events remain valid before the app's existing refresh
    /// triggers a quiet background re-read (`EKEventStoreChanged` refreshes sooner).
    static let cacheTTL: TimeInterval = 5 * 60
    /// How far back to fetch so long ongoing meetings are still detected.
    static let fetchLookback: TimeInterval = 12 * 3_600
    /// How far ahead Focus needs (buffer beyond its 3-hour lookahead). The
    /// fetch reaches the end of tomorrow when that is later.
    static let fetchHorizon: TimeInterval = 6 * 3_600

    @Published private(set) var authorization: CalendarAuthorizationStatus
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var events: [CalendarEvent] = []

    /// When to read again with nothing else asking: with app recording off and
    /// no meeting in range the ticker rests, and one beyond the range would
    /// otherwise come within Focus's three hours unread.
    static let renewalDelay: TimeInterval = fetchHorizon - BeforeMeeting.lookahead - cacheTTL

    /// Called on the main thread whenever authorization, calendars or events change.
    var onUpdated: (() -> Void)?

    private let reader: CalendarEventReading
    private let isEnabled: () -> Bool
    private let now: () -> Date
    private let workQueue: (@escaping () -> Void) -> Void
    private let deliver: (@escaping () -> Void) -> Void
    private let notificationCenter: NotificationCenter
    /// Runs one block on the main thread after a delay and returns its cancel.
    private let runLater: (TimeInterval, @escaping () -> Void) -> () -> Void
    private var cancelRenewal: (() -> Void)?

    /// Synchronises request invalidation between the main thread and `workQueue`
    /// so a read queued before switching off neither starts nor publishes, and
    /// an out-of-order older fetch can never overwrite a newer one.
    private let gate = NSLock()
    private var activeEnabled: Bool
    private var activeRequestID: UInt64 = 0

    private var inFlightRequestID: UInt64?
    private var cachedRange: (start: Date, end: Date)?
    private var cachedAt: Date?
    private var stopObserving: (() -> Void)?
    private var systemObservers: [NSObjectProtocol] = []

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
            },
            runLater: { delay, block in
                let item = DispatchWorkItem(block: block)
                DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
                return { item.cancel() }
            }
        )
    }

    init(reader: CalendarEventReading,
         isEnabled: @escaping () -> Bool,
         now: @escaping () -> Date = Date.init,
         workQueue: @escaping (@escaping () -> Void) -> Void,
         deliver: @escaping (@escaping () -> Void) -> Void,
         notificationCenter: NotificationCenter = .default,
         runLater: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void = { _, _ in {} }) {
        self.reader = reader
        self.isEnabled = isEnabled
        self.now = now
        self.workQueue = workQueue
        self.deliver = deliver
        self.notificationCenter = notificationCenter
        self.runLater = runLater
        let enabled = isEnabled()
        self.activeEnabled = enabled
        // With the option off, make zero EventKit calls (including authorizationStatus).
        self.authorization = enabled ? reader.authorizationStatus() : .notDetermined
        if enabled, authorization.canReadEvents {
            startObservingIfNeeded()
            refreshIfNeeded(force: true)
        }
    }

    deinit {
        cancelRenewal?()
        stopAllObservers()
    }

    var permissionStatus: PermissionStatus {
        BeforeMeeting.permissionStatus(enabled: isEnabled(), authorization: authorization)
    }

    /// Reads authorization once when the user explicitly clicks "Use my calendar"
    /// from off to on in Settings, before deciding whether to show the consent alert.
    @discardableResult
    func probeAuthorizationForOptIn() -> CalendarAuthorizationStatus {
        let latest = reader.authorizationStatus()
        if latest != authorization { authorization = latest }
        return latest
    }

    /// Re-reads macOS authorization without prompting, only while the option is on.
    /// Makes zero EventKit calls when off. Drops the old snapshot immediately on
    /// any access change.
    func refreshAuthorization() {
        guard isEnabled() else {
            let cleared = clearCacheAndObserver(enabled: false)
            if cleared { onUpdated?() }
            return
        }
        let latest = reader.authorizationStatus()
        let changed = latest != authorization
        if changed { authorization = latest }
        guard authorization.canReadEvents else {
            let cleared = clearCacheAndObserver(enabled: true)
            if changed || cleared { onUpdated?() }
            return
        }
        startObservingIfNeeded()
        if changed {
            dropSnapshotAndBumpRequest(enabled: true)
            refreshIfNeeded(force: true)
            onUpdated?()
        } else if cachedAt == nil {
            refreshIfNeeded(force: true)
        }
    }

    /// Called when the user turns "Use my calendar" on or off in Settings.
    /// Never prompts on its own; prompting goes through `requestAccess`.
    /// Turning off makes zero EventKit calls and cancels any queued or in-flight read.
    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            _ = clearCacheAndObserver(enabled: false)
            onUpdated?()
            return
        }
        let latest = reader.authorizationStatus()
        let changed = latest != authorization
        if changed { authorization = latest }
        guard authorization.canReadEvents else {
            _ = clearCacheAndObserver(enabled: true)
            onUpdated?()
            return
        }
        dropSnapshotAndBumpRequest(enabled: true)
        startObservingIfNeeded()
        // The read is queued before listeners hear, here and below: Focus asks
        // for a refresh when told, and would otherwise queue the same read twice.
        refreshIfNeeded(force: true)
        onUpdated?()
    }

    /// Explicit opt-in prompt invoked only when turning on "Use my calendar" in Settings.
    func requestAccess(completion: ((Bool) -> Void)? = nil) {
        reader.requestFullAccess { [weak self] _ in
            guard let self else {
                completion?(false)
                return
            }
            self.deliver {
                guard self.isEnabled() else {
                    _ = self.clearCacheAndObserver(enabled: false)
                    self.onUpdated?()
                    completion?(false)
                    return
                }
                let latest = self.reader.authorizationStatus()
                self.authorization = latest
                if latest.canReadEvents {
                    self.dropSnapshotAndBumpRequest(enabled: true)
                    self.startObservingIfNeeded()
                    self.refreshIfNeeded(force: true)
                    self.onUpdated?()
                } else {
                    _ = self.clearCacheAndObserver(enabled: true)
                    self.onUpdated?()
                }
                completion?(latest.canReadEvents)
            }
        }
    }

    /// Fetches fresh events if enabled and authorized. Called on
    /// `EKEventStoreChanged`, wake, day change and time-zone change. What was
    /// read before stays until the new read lands a moment later: a calendar
    /// sync posts many changes, and clearing for each made Focus and Settings
    /// blink. Losing access still clears at once. Makes zero EventKit calls when off.
    func invalidateAndRefreshIfEnabled() {
        guard isEnabled() else {
            let cleared = clearCacheAndObserver(enabled: false)
            if cleared { onUpdated?() }
            return
        }
        refreshIfNeeded(force: true)
    }

    /// Triggers an off-main-thread read only when calendar use is enabled,
    /// access is granted and the in-memory cache is missing or stale.
    func refreshIfNeeded(force: Bool = false) {
        guard isEnabled() else {
            let cleared = clearCacheAndObserver(enabled: false)
            if cleared { onUpdated?() }
            return
        }
        let latest = reader.authorizationStatus()
        let statusChanged = latest != authorization
        if statusChanged { authorization = latest }
        guard authorization.canReadEvents else {
            let cleared = clearCacheAndObserver(enabled: true)
            if statusChanged || cleared { onUpdated?() }
            return
        }
        if statusChanged {
            dropSnapshotAndBumpRequest(enabled: true)
        }
        startObservingIfNeeded()
        let moment = now()
        if !force, !statusChanged, isCacheFresh(at: moment) {
            return
        }
        if !force, !statusChanged, let inFlightRequestID, isCurrentRequest(inFlightRequestID) {
            return
        }
        let requestID = beginRequest()
        inFlightRequestID = requestID
        let start = moment.addingTimeInterval(-Self.fetchLookback)
        let end = Self.fetchEnd(from: moment)
        let reader = self.reader
        workQueue { [weak self] in
            // A read queued before switching off or superseded by a newer request
            // must neither start reading EventKit nor publish.
            guard let self, self.isCurrentRequest(requestID) else { return }
            let snapshot = reader.fetchSnapshot(from: start, to: end)
            self.deliver { [weak self] in
                guard let self else { return }
                if self.inFlightRequestID == requestID {
                    self.inFlightRequestID = nil
                }
                guard self.isCurrentRequest(requestID),
                      self.isEnabled(),
                      self.authorization.canReadEvents else {
                    return
                }
                if self.calendars != snapshot.calendars { self.calendars = snapshot.calendars }
                if self.events != snapshot.events { self.events = snapshot.events }
                self.cachedRange = (start, end)
                self.cachedAt = self.now()
                self.cancelRenewal?()
                self.cancelRenewal = self.runLater(Self.renewalDelay) { [weak self] in
                    self?.refreshIfNeeded()
                }
                self.onUpdated?()
            }
        }
        if statusChanged { onUpdated?() }
    }

    /// The end of tomorrow, for Day Review's look at it, and never less than
    /// the horizon Focus needs.
    static func fetchEnd(from moment: Date, calendar: Calendar = .current) -> Date {
        let horizon = moment.addingTimeInterval(fetchHorizon)
        guard let dayAfter = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: moment)) else {
            return horizon
        }
        return max(horizon, dayAfter)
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
        if stopObserving == nil {
            stopObserving = reader.observeChanges { [weak self] in
                self?.invalidateAndRefreshIfEnabled()
            }
        }
        if systemObservers.isEmpty {
            let names: [Notification.Name] = [.NSCalendarDayChanged, .NSSystemTimeZoneDidChange]
            systemObservers = names.map { name in
                notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.invalidateAndRefreshIfEnabled()
                }
            }
        }
    }

    private func stopAllObservers() {
        stopObserving?()
        stopObserving = nil
        for token in systemObservers {
            notificationCenter.removeObserver(token)
        }
        systemObservers.removeAll()
    }

    private func beginRequest() -> UInt64 {
        gate.lock()
        defer { gate.unlock() }
        activeEnabled = true
        activeRequestID &+= 1
        return activeRequestID
    }

    private func isCurrentRequest(_ id: UInt64) -> Bool {
        gate.lock()
        defer { gate.unlock() }
        return activeEnabled && activeRequestID == id
    }

    @discardableResult
    private func dropSnapshotAndBumpRequest(enabled: Bool) -> Bool {
        gate.lock()
        activeEnabled = enabled
        activeRequestID &+= 1
        gate.unlock()
        inFlightRequestID = nil
        cancelRenewal?()
        cancelRenewal = nil
        let hadData = !events.isEmpty || !calendars.isEmpty || cachedAt != nil
        if !events.isEmpty { events = [] }
        if !calendars.isEmpty { calendars = [] }
        cachedRange = nil
        cachedAt = nil
        return hadData
    }

    @discardableResult
    private func clearCacheAndObserver(enabled: Bool) -> Bool {
        stopAllObservers()
        return dropSnapshotAndBumpRequest(enabled: enabled)
    }
}
