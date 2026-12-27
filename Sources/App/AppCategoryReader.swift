import AppKit

/// The category an app declares about itself — `LSApplicationCategoryType`
/// from its Info.plist ("public.app-category.developer-tools" and friends).
/// Self-reported, optional, and often missing outside the App Store (Dia and
/// Chrome declare nothing), so it is a hint of last resort behind
/// `PurposeMap`'s rules and the user's overrides. Cached because the lookup
/// touches the disk, and consulted only for apps the rules do not know.
/// Main-thread only, like every caller of `PurposeMap.purpose`.
final class AppCategoryReader {
    static let shared = AppCategoryReader()
    private var cache: [String: String?] = [:]
    private var browsers: [String: Bool] = [:]
    private var linkApps: (ids: Set<String>, readAt: Date)?

    /// Whether an app the rules do not list is a browser: macOS offers it for web links, and what it declares
    /// about itself does not name another kind of app (a download manager or a player can open links too).
    func isBrowser(_ bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        if let known = browsers[key] { return known }
        let ids: Set<String>
        // Read again for an app first seen later, which may have been installed since.
        if let read = linkApps, Date().timeIntervalSince(read.readAt) < 60 {
            ids = read.ids
        } else {
            ids = Set(WebLinkApps.current().map { $0.bundleID.lowercased() })
            linkApps = (ids, Date())
        }
        var isBrowser = ids.contains(key)
        if isBrowser, let declared = PurposeMap.categoryFallback(category(for: bundleID)) {
            isBrowser = declared == .writingAI || declared == .research
        }
        browsers[key] = isBrowser
        return isBrowser
    }

    func category(for bundleID: String) -> String? {
        if let cached = cache[bundleID] { return cached }
        let value = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .flatMap { Bundle(url: $0) }
            .flatMap { $0.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        cache[bundleID] = value
        return value
    }
}
