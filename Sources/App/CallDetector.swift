import CoreAudio
import CoreMediaIO
import Foundation

/// Whether the person is in a call: a microphone or a camera is in use, or a
/// calling app is keeping the display awake. The system answers all three
/// without a permission. Which app holds the microphone decides only whether
/// it is a person's call; it is not stored, and nothing is ever heard or seen.
enum CallDetector {
    /// Apple's own listeners. Dictation, Siri and Voice Control open the
    /// microphone with nobody on the other end, some of them all day.
    private static let listenerWords = ["speech", "siri", "assistant", "voicecontrol", "dictation"]

    static func isPersonalListener(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id.hasPrefix("com.apple.") && listenerWords.contains { id.contains($0) }
    }

    /// `capturing` names the processes recording sound (empty for one without
    /// a bundle), or is nil where the system cannot say, and then a running
    /// microphone is all there is to go on.
    static func isCall(capturing: [String]?, microphoneRunning: () -> Bool,
                       cameraRunning: () -> Bool, watchedApps: () -> Set<String>,
                       overrides: [String: String] = [:]) -> Bool {
        if let capturing {
            if capturing.contains(where: { !isPersonalListener($0) }) { return true }
        } else if microphoneRunning() {
            return true
        }
        if cameraRunning() { return true }
        return watchedApps().contains {
            PurposeMap.knownPurpose(for: $0, activity: .passive, overrides: overrides) == .communication
        }
    }

    static func read(overrides: [String: String] = [:]) -> Bool {
        isCall(capturing: capturingProcesses(), microphoneRunning: microphoneRunning,
               cameraRunning: cameraRunning,
               watchedApps: { WatchDetector.read(overrides: overrides).watchedApps },
               overrides: overrides)
    }

    // MARK: - Microphones

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var wanted = address(selector)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &wanted, 0, nil, &size) == noErr else { return nil }
        var found = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !found.isEmpty else { return [] }
        guard AudioObjectGetPropertyData(system, &wanted, 0, nil, &size, &found) == noErr else { return nil }
        return Array(found.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var wanted = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &wanted, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func bundleID(_ object: AudioObjectID) -> String {
        var wanted = address(kAudioProcessPropertyBundleID)
        var value: UnsafeRawPointer?
        var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        guard AudioObjectGetPropertyData(object, &wanted, 0, nil, &size, &value) == noErr,
              let value else { return "" }
        return Unmanaged<CFString>.fromOpaque(value).takeRetainedValue() as String
    }

    /// Nil before macOS 14.2, and wherever the system will not say.
    private static func capturingProcesses() -> [String]? {
        guard #available(macOS 14.2, *),
              let processes = objects(kAudioHardwarePropertyProcessObjectList),
              !processes.isEmpty else { return nil }
        let own = UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)
        return processes
            .filter { number($0, kAudioProcessPropertyIsRunningInput) == 1
                && number($0, kAudioProcessPropertyPID) != own }
            .map(bundleID)
    }

    private static func hasStreams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var wanted = address(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &wanted, 0, nil, &size) == noErr && size > 0
    }

    /// Only devices that record and do not play: a headset that is one device
    /// is running whenever it plays music.
    private static func microphoneRunning() -> Bool {
        (objects(kAudioHardwarePropertyDevices) ?? []).contains {
            hasStreams($0, kAudioObjectPropertyScopeInput) && !hasStreams($0, kAudioObjectPropertyScopeOutput)
                && number($0, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
        }
    }

    // MARK: - Cameras

    private static func cameraRunning() -> Bool {
        func address(_ selector: Int) -> CMIOObjectPropertyAddress {
            CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                      mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                      mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        }
        var devices = address(Int(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr, size > 0 else { return false }
        var cameras = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &devices, 0, nil, size, &used, &cameras) == noErr else { return false }
        return cameras.contains { camera in
            var running = address(Int(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var value: UInt32 = 0
            return CMIOObjectGetPropertyData(camera, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size),
                                             &used, &value) == noErr && value == 1
        }
    }
}
