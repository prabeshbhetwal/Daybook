import Foundation

/// Phase D's site kind is the only signal; Phase A reads none.
enum SignalKind: String, Codable, CaseIterable { case siteKind }

extension SignalKind {
    /// [.siteKind] when any slice of any beat carries a site; else [].
    static func carried(by beats: [Beat]) -> Set<SignalKind> {
        beats.contains { $0.slices.contains { $0.site != nil } } ? [.siteKind] : []
    }
}

/// A signal claims nothing until a committed probe report shows it reads true
/// on a macOS major. Evidence, not hope, turns one on: a line is added to
/// `passing` (and `verifiedSiteBrowsers` when only a verified subset passed) in
/// the same commit as its passing report under `docs/debug/`.
enum SignalGate {
    /// Signal to the macOS majors a committed probe report passed on.
    #if MAS_BUILD
    static let passing: [SignalKind: Set<Int>] = [:]
    #else
    static let passing: [SignalKind: Set<Int>] = [
        .siteKind: [27],
    ]
    #endif

    /// Verified browser bundle identifiers per macOS major for `.siteKind`.
    /// When a macOS major has an entry here, only those verified browsers may
    /// be offered in Site signal setup or read at runtime.
    #if MAS_BUILD
    static let verifiedSiteBrowsers: [Int: Set<String>] = [:]
    #else
    static let verifiedSiteBrowsers: [Int: Set<String>] = [
        27: ["com.apple.Safari", "company.thebrowser.dia"],
    ]
    #endif

    static func isOn(_ signal: SignalKind, macOSMajor: Int) -> Bool {
        passing[signal]?.contains(macOSMajor) ?? false
    }

    static func allowedBrowsers(for macOSMajor: Int) -> Set<String>? {
        guard isOn(.siteKind, macOSMajor: macOSMajor) else { return [] }
        return verifiedSiteBrowsers[macOSMajor]
    }

    static func allowsSiteBrowser(_ bundleID: String, macOSMajor: Int) -> Bool {
        guard isOn(.siteKind, macOSMajor: macOSMajor) else { return false }
        guard let verified = verifiedSiteBrowsers[macOSMajor] else { return true }
        return verified.contains(bundleID)
    }
}
