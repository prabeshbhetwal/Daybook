import AppKit
import Carbon.HIToolbox

/// A global chord, ⌃⌥Space unless the user recorded another (or unset by
/// default for optional shortcuts), via Carbon's `RegisterEventHotKey`, which
/// needs no Accessibility grant — unlike `NSEvent.addGlobalMonitorForEvents`.
/// Verified: registration returns `noErr` with no TCC prompt.
///
/// ⌃⌥Space is also VoiceOver's own VO-Space, "activate this item". Held while
/// VoiceOver runs, it would take that command from every app and start or
/// stop a session instead, so the chord is let go for as long as VoiceOver
/// is on and taken back when it turns off.
///
/// Registration failure (another app owns the combination) is logged and
/// recorded in `status`; the feature is simply absent and nothing else breaks.
final class HotKeyMonitor: ObservableObject {

    enum Status: Equatable {
        /// Not started, or stopped at quit.
        case off
        /// The shortcut is active from any app.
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
    private var isRegistered = false
    private var hotKeyRef: EventHotKeyRef?
    private var voiceOverObservation: NSKeyValueObservation?
    private static var sharedHandlerRef: EventHandlerRef?
    private static var handlers: [UInt32: () -> Void] = [:]

    private static let signature: OSType = 0x4643_5459   // 'FCTY'

    init(id: UInt32 = 1, defaultShortcut: GlobalShortcut? = .standard) {
        self.hotKeyID = id
        self.shortcut = defaultShortcut
    }

    /// Returns whether the chord is held now. False when VoiceOver is running
    /// as well as on failure; `status` says which.
    @discardableResult
    func register(_ shortcut: GlobalShortcut?, onFire: @escaping () -> Void) -> Bool {
        guard !isRegistered else { return status == .registered }
        self.shortcut = shortcut

        if HotKeyMonitor.sharedHandlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var firedID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &firedID
                )
                guard paramStatus == noErr, firedID.signature == HotKeyMonitor.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = firedID.id
                DispatchQueue.main.async { HotKeyMonitor.handlers[id]?() }
                return noErr
            }, 1, &spec, nil, &HotKeyMonitor.sharedHandlerRef)

            guard installStatus == noErr else {
                Diagnostics.log("hot key handler install failed: \(installStatus)")
                status = .unavailable
                return false
            }
        }

        HotKeyMonitor.handlers[hotKeyID] = onFire
        isRegistered = true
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
        guard isRegistered, !isSuspended else { return }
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
        let hotKeyID = EventHotKeyID(signature: HotKeyMonitor.signature, id: self.hotKeyID)
        let result = RegisterEventHotKey(shortcut.keyCode,
                                         shortcut.modifiers,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if result == noErr {
            status = .registered
        } else {
            Diagnostics.log("hot key registration failed (\(result)); shortcut unavailable")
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
        if isRegistered {
            isRegistered = false
            HotKeyMonitor.handlers.removeValue(forKey: hotKeyID)
            if HotKeyMonitor.handlers.isEmpty, let ref = HotKeyMonitor.sharedHandlerRef {
                RemoveEventHandler(ref)
                HotKeyMonitor.sharedHandlerRef = nil
            }
        }
        status = .off
    }

    deinit {
        unregister()
    }
}
