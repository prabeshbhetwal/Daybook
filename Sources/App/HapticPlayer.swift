import AppKit
import SwiftUI

/// Where the mouse link stands, as Try reports it.
enum MouseLinkStatus: Equatable {
    case closed, ready, noMouse, hapticsOff, notPermitted, noReply

    /// The line under Settings' Try button. The trackpad always gets the
    /// pulse; it is felt only under a resting finger, which the system does
    /// not report, so each line says where the pulse went, not what was felt.
    var tryMessage: String {
        #if MAS_BUILD
        return "Sent to the trackpad: rest a finger on it to feel the pulse."
        #else
        switch self {
        case .ready:
            return "Sent to the MX Master 4 and the trackpad."
        case .noMouse, .closed:
            return "No MX Master 4 connected over Bluetooth. Sent to the trackpad: rest a finger on it to feel the pulse."
        case .hapticsOff:
            return "The MX Master 4 has haptics turned off. Turn them on in Logi Options+."
        case .notPermitted:
            return "macOS blocked access to the mouse. Allow Daybook in System Settings › Privacy & Security › Input Monitoring."
        case .noReply:
            return "The MX Master 4 did not answer. Move it to wake it, then try again."
        }
        #endif
    }
    /// True when macOS Input Monitoring refused access to the mouse.
    var isPermissionBlocked: Bool { self == .notPermitted }
}

/// The mouse half of the player: the MX Master 4 in the app, a fake in checks.
protocol MouseHapticLink: AnyObject {
    func open()
    func close()
    /// Fire and forget; silent when the mouse cannot play it.
    func play(_ waveform: UInt8)
    /// Plays `waveform` and invokes `completion` with whether it was delivered
    /// once the serial work queue finishes (after any discovery or reconnect).
    func play(_ waveform: UInt8, completion: @escaping (Bool) -> Void)
    /// Reads the mouse afresh, then reports on the main thread.
    func rediscover(completion: @escaping (MouseLinkStatus) -> Void)
}

extension MouseHapticLink {
    func play(_ waveform: UInt8, completion: @escaping (Bool) -> Void) {
        play(waveform)
        completion(true)
    }
}

/// No-op mouse link injected in builds without Bluetooth HID mouse haptics
/// (Mac App Store builds). Trackpad haptics continue working natively.
final class NoOpMouseHapticLink: MouseHapticLink {
    func open() {}
    func close() {}
    func play(_ waveform: UInt8) {}
    func play(_ waveform: UInt8, completion: @escaping (Bool) -> Void) { completion(false) }
    func rediscover(completion: @escaping (MouseLinkStatus) -> Void) { completion(.closed) }
}

/// Sends each haptic moment to the trackpad and the mouse while the setting
/// is on. Whichever device has the person's hand on it is felt; the other
/// pulse goes nowhere. Every failure is silent: haptics accompany a notice
/// that is already on screen, they never carry it alone.
final class HapticPlayer {
    private let isEnabled: () -> Bool
    private let profile: () -> HapticProfile
    private let mouse: MouseHapticLink
    private let trackpad: (TrackpadPattern) -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let sequenceLock = NSLock()
    private var sequence: UInt64 = 0

    init(isEnabled: @escaping () -> Bool, mouse: MouseHapticLink,
         profile: @escaping () -> HapticProfile = { .standard },
         trackpad: @escaping (TrackpadPattern) -> Void = HapticPlayer.performOnTrackpad,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = HapticPlayer.scheduleOnMain) {
        self.isEnabled = isEnabled
        self.profile = profile
        self.mouse = mouse
        self.trackpad = trackpad
        self.schedule = schedule
    }

    /// Opening when the switch turns on puts any macOS permission prompt
    /// beside the switch, not at a random notice later.
    func setEnabled(_ on: Bool) {
        if on {
            mouse.open()
        } else {
            _ = nextSequence()
            mouse.close()
        }
    }

    func play(_ moment: HapticMoment) {
        guard isEnabled() else { return }
        let steps = moment.steps(profile: profile())
        guard let first = steps.first else { return }
        let token = moment.isAlert ? nextSequence() : currentSequence()
        let remaining = Array(steps.dropFirst())

        runSteps(steps, isAlert: moment.isAlert, requireEnabled: true, token: token) { [weak self] step in
            self?.trackpad(step.trackpadPattern)
        }

        guard !remaining.isEmpty else {
            let fireMouse = { [weak self] in
                guard let self, self.isEnabled() else { return }
                if moment.isAlert, self.currentSequence() != token { return }
                self.mouse.play(first.mouseWaveform)
            }
            if first.delay <= 0 {
                fireMouse()
            } else {
                schedule(first.delay, fireMouse)
            }
            return
        }

        // Schedule follow-up mouse beats relative to when the first pulse finishes
        // (after any discovery or reconnect) so a slow Bluetooth wake cannot
        // collapse later beats back-to-back behind the serial HID queue.
        let startMouse = { [weak self] in
            guard let self, self.isEnabled() else { return }
            if moment.isAlert, self.currentSequence() != token { return }
            self.mouse.play(first.mouseWaveform) { [weak self] delivered in
                guard let self, delivered, self.isEnabled() else { return }
                if moment.isAlert, self.currentSequence() != token { return }
                let shifted = remaining.map {
                    HapticPulseStep(delay: max(0, $0.delay - first.delay),
                                    mouseWaveform: $0.mouseWaveform,
                                    trackpadPattern: $0.trackpadPattern)
                }
                self.runSteps(shifted, isAlert: moment.isAlert, requireEnabled: true, token: token) { [weak self] step in
                    self?.mouse.play(step.mouseWaveform)
                }
            }
        }
        if first.delay <= 0 {
            startMouse()
        } else {
            schedule(first.delay, startMouse)
        }
    }

    /// The Try button: plays the current profile on both devices and reports
    /// what the mouse said.
    func tryPulse(for moment: HapticMoment = .goalReached,
                  completion: @escaping (MouseLinkStatus) -> Void) {
        let steps = moment.steps(profile: profile())
        let token = nextSequence()
        runSteps(steps, token: token) { [weak self] step in
            self?.trackpad(step.trackpadPattern)
        }
        mouse.rediscover { [weak self] status in
            if status == .ready {
                self?.runSteps(steps, token: token) { [weak self] step in
                    self?.mouse.play(step.mouseWaveform)
                }
            }
            completion(status)
        }
    }

    private func runSteps(_ steps: [HapticPulseStep],
                          isAlert: Bool = true,
                          requireEnabled: Bool = false,
                          token: UInt64,
                          perform: @escaping (HapticPulseStep) -> Void) {
        for step in steps {
            let fire = { [weak self] in
                guard let self else { return }
                if requireEnabled, !self.isEnabled() { return }
                if isAlert, self.currentSequence() != token { return }
                perform(step)
            }
            if step.delay <= 0 {
                fire()
            } else {
                schedule(step.delay, fire)
            }
        }
    }

    private func nextSequence() -> UInt64 {
        sequenceLock.withLock {
            sequence &+= 1
            return sequence
        }
    }

    private func currentSequence() -> UInt64 {
        sequenceLock.withLock { sequence }
    }

    static func scheduleOnMain(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Felt only while a finger rests on the trackpad: the system drops the
    /// pulse otherwise, so there is nothing to check for first.
    static func performOnTrackpad(_ pattern: TrackpadPattern) {
        let perform = {
            MainActor.assumeIsolated {
                NSHapticFeedbackManager.defaultPerformer.perform(pattern.feedbackPattern,
                                                                 performanceTime: .now)
            }
        }
        if Thread.isMainThread { perform() } else { DispatchQueue.main.async(execute: perform) }
    }
}

private extension TrackpadPattern {
    var feedbackPattern: NSHapticFeedbackManager.FeedbackPattern {
        switch self {
        case .generic: return .generic
        case .levelChange: return .levelChange
        case .alignment: return .alignment
        }
    }
}

private struct HapticsKey: EnvironmentKey {
    static let defaultValue: (HapticMoment) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Set on the main window's root; a no-op everywhere else, so fixtures,
    /// the gallery and snapshots never pulse.
    var haptics: (HapticMoment) -> Void {
        get { self[HapticsKey.self] }
        set { self[HapticsKey.self] = newValue }
    }
}
