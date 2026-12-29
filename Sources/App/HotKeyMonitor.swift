import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut registered via Carbon's `RegisterEventHotKey`,
/// which needs no Accessibility grant — unlike `NSEvent.addGlobalMonitorForEvents`.
/// Verified: registration returns `noErr` with no TCC prompt.
///
/// Control-Option chords (such as ⌃⌥Space) are also VoiceOver's own VO modifier.
/// Held while VoiceOver runs, they would steal that command from every app, so
/// any Control-Option chord is let go for as long as VoiceOver is on and taken
/// back when it turns off.
///
/// Multiple `HotKeyMonitor` instances may coexist with distinct `hotKeyID`s,
/// sharing one Carbon event handler that dispatches on `EventHotKeyID`.
///
/// Registration failure (another app owns the combination) is logged and
/// recorded in `status`; the feature is simply absent and nothing else breaks.
final class HotKeyMonitor: ObservableObject {

    enum Status: Equatable {
        /// Not started, or stopped at quit.
        case off
        /// The chord is registered with macOS and active.
        case registered
        /// Let go because VoiceOver is running; it comes back when VoiceOver stops.
        case yieldedToVoiceOver
        /// Another app owns the combination, or the handler could not be installed.
        case unavailable
    }

    @Published private(set) var status: Status = .off
    /// The chord held, or nil while the shortcut is turned off.
    private(set) var shortcut: GlobalShortcut?

    /// Let go while a new shortcut is being typed: held, the chord would act
    /// instead of being recorded.
    private(set) var isSuspended = false
    private let hotKeyID: UInt32
    private var hotKeyRef: EventHotKeyRef?
    private var isRegisteredWithDispatcher = false
    private var voiceOverObservation: NSKeyValueObservation?

    private static let signature: OSType = 0x4643_5459   // 'FCTY'
    private static let dispatcherLock = NSLock()
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var sharedHandlerRef: EventHandlerRef?

    init(hotKeyID: UInt32 = 1, initialShortcut: GlobalShortcut? = .standard) {
        self.hotKeyID = hotKeyID
        self.shortcut = initialShortcut
    }

    /// Returns whether the chord is held now. False when VoiceOver is running
    /// as well as on failure; `status` says which.
    @discardableResult
    func register(_ shortcut: GlobalShortcut?, onFire: @escaping () -> Void) -> Bool {
        guard !isRegisteredWithDispatcher else { return status == .registered }
        self.shortcut = shortcut

        guard Self.installHandler(for: hotKeyID, onFire: onFire) else {
            status = .unavailable
            return false
        }
        isRegisteredWithDispatcher = true

        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            DispatchQueue.main.async { self?.holdUnlessVoiceOverRuns() }
        }
        holdUnlessVoiceOverRuns()
        return status == .registered
    }

    /// Takes a new chord, or none. When macOS refuses the new one (another
    /// app holds it) the old one is taken back and false is returned.
    @discardableResult
    func apply(_ next: GlobalShortcut?) -> Bool {
        let previous = shortcut
        releaseChord()
        shortcut = next
        holdUnlessVoiceOverRuns()
        guard next != nil, status == .unavailable else { return true }
        shortcut = previous
        holdUnlessVoiceOverRuns()
        return false
    }

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        if suspended {
            releaseChord()
        } else {
            holdUnlessVoiceOverRuns()
        }
    }

    private func holdUnlessVoiceOverRuns() {
        guard isRegisteredWithDispatcher, !isSuspended else { return }
        guard let shortcut else {
            releaseChord()
            status = .off
            return
        }
        if NSWorkspace.shared.isVoiceOverEnabled, shortcut.isVoiceOverChord {
            releaseChord()
            status = .yieldedToVoiceOver
            return
        }
        guard hotKeyRef == nil else { return }
        let eventID = EventHotKeyID(signature: HotKeyMonitor.signature, id: hotKeyID)
        let result = RegisterEventHotKey(shortcut.keyCode,
                                         shortcut.modifiers,
                                         eventID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if result == noErr {
            status = .registered
        } else {
            Diagnostics.log("hot key \(hotKeyID) registration failed (\(result)); shortcut unavailable")
            hotKeyRef = nil
            status = .unavailable
        }
    }

    private func releaseChord() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    func unregister() {
        voiceOverObservation?.invalidate()
        voiceOverObservation = nil
        releaseChord()
        if isRegisteredWithDispatcher {
            isRegisteredWithDispatcher = false
            Self.removeHandler(for: hotKeyID)
        }
        status = .off
    }

    deinit {
        unregister()
    }

    // MARK: - Shared Carbon Event Handler

    private static func installHandler(for id: UInt32, onFire: @escaping () -> Void) -> Bool {
        dispatcherLock.lock()
        defer { dispatcherLock.unlock() }
        if sharedHandlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            var ref: EventHandlerRef?
            let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var pressedID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &pressedID)
                guard paramStatus == noErr, pressedID.signature == HotKeyMonitor.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = pressedID.id
                DispatchQueue.main.async { HotKeyMonitor.dispatch(id: id) }
                return noErr
            }, 1, &spec, nil, &ref)
            guard installStatus == noErr, let ref else {
                Diagnostics.log("hot key handler install failed: \(installStatus)")
                return false
            }
            sharedHandlerRef = ref
        }
        handlers[id] = onFire
        return true
    }

    private static func removeHandler(for id: UInt32) {
        dispatcherLock.lock()
        handlers.removeValue(forKey: id)
        let refToRemove: EventHandlerRef?
        if handlers.isEmpty {
            refToRemove = sharedHandlerRef
            sharedHandlerRef = nil
        } else {
            refToRemove = nil
        }
        dispatcherLock.unlock()
        if let refToRemove {
            RemoveEventHandler(refToRemove)
        }
    }

    private static func dispatch(id: UInt32) {
        dispatcherLock.lock()
        let action = handlers[id]
        dispatcherLock.unlock()
        action?()
    }
}
