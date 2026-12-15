import AppKit
import SwiftUI

/// Appearance variant for Daybook's own Light and Dark B01 app icons.
enum AppIconAppearance: String, CaseIterable, Equatable {
    case light
    case dark

    /// Resolves the macOS OS appearance even when Daybook's own in-app
    /// Appearance setting explicitly overrides `NSApplication.appearance`.
    /// When the app follows System (`hasAppOverride == false`), AppKit's live
    /// `effectiveAppearance` is authoritative (covering automatic Light/Dark
    /// schedules). When the app overrides its own window appearance, macOS's
    /// global `AppleInterfaceStyle` tells us the OS setting directly.
    static func resolve(osInterfaceStyle: String?,
                        effectiveAppearanceName: NSAppearance.Name?,
                        hasAppOverride: Bool) -> AppIconAppearance {
        if !hasAppOverride, let effectiveAppearanceName {
            return effectiveAppearanceName == .darkAqua ? .dark : .light
        }
        if let style = osInterfaceStyle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return style == "dark" ? .dark : .light
        }
        return .light
    }

    static func currentOS(application: NSApplication) -> AppIconAppearance {
        let globalStyle = UserDefaults.standard
            .persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
        let effective = application.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let hasOverride = application.appearance != nil
        return resolve(osInterfaceStyle: globalStyle,
                       effectiveAppearanceName: effective,
                       hasAppOverride: hasOverride)
    }

    var applicationIconResourceName: String {
        self == .dark ? "AppIconDark" : "AppIconLight"
    }

    var tileResourceName: String {
        self == .dark ? "AppIconTileDark" : "AppIconTileLight"
    }
}

/// Loads Daybook's bundled Light and Dark B01 app icons and keeps the running
/// process icon (`NSApp.applicationIconImage`) synchronised with macOS
/// Appearance settings alongside the compiled `Assets.car` icon bundle.
enum DaybookAppIcon {
    private static let cache = NSCache<NSString, NSImage>()

    static func applicationImage(for appearance: AppIconAppearance,
                                 bundle: Bundle = .main) -> NSImage? {
        load(resourceName: appearance.applicationIconResourceName, bundle: bundle)
    }

    static func tileImage(for appearance: AppIconAppearance,
                          bundle: Bundle = .main) -> NSImage? {
        load(resourceName: appearance.tileResourceName, bundle: bundle)
            ?? load(resourceName: appearance.applicationIconResourceName, bundle: bundle)
    }

    /// On macOS 26+, the OS renders the compiled `Assets.car` icon natively
    /// across Light, Dark, Clear, and Tinted Liquid Glass appearances; setting
    /// `NSApp.applicationIconImage` at runtime would override and break that
    /// native rendering. Runtime icon syncing runs only on macOS 14–15.
    static var usesNativeAssetCatalogIcon: Bool {
        if #available(macOS 26, *) {
            return true
        }
        return false
    }

    static func shouldSyncApplicationIcon(osMajorVersion: Int) -> Bool {
        osMajorVersion < 26
    }

    @discardableResult
    static func syncApplicationIcon(for application: NSApplication,
                                    bundle: Bundle = .main,
                                    usesNativeCatalog: Bool = usesNativeAssetCatalogIcon) -> AppIconAppearance {
        let appearance = AppIconAppearance.currentOS(application: application)
        guard !usesNativeCatalog else { return appearance }
        if let image = applicationImage(for: appearance, bundle: bundle) {
            application.applicationIconImage = image
        }
        return appearance
    }

    private static func load(resourceName: String, bundle: Bundle) -> NSImage? {
        let key = "\(bundle.bundlePath)#\(resourceName)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let url = bundle.url(forResource: resourceName, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Renders Daybook's B01 app icon inside Settings (sidebar footer and About &
/// Updates) using the crisp full-bleed Light or Dark tile that matches the
/// active appearance, with a hairline rim for clean separation on both light
/// porcelain and dark obsidian surfaces.
struct DaybookAppIconView: View {
    @Environment(\.colorScheme) private var colorScheme
    let dimension: CGFloat
    let cornerRadius: CGFloat

    private var appearance: AppIconAppearance {
        colorScheme == .dark ? .dark : .light
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let tile = DaybookAppIcon.tileImage(for: appearance) {
                Image(nsImage: tile)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: dimension, height: dimension)
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(
                            OLEDAppearanceModel.shared.isOLED
                                ? Color.white.opacity(0.28)
                                : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)),
                            lineWidth: 1
                        )
                    )
            } else {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: dimension, height: dimension)
                    .clipShape(shape)
            }
        }
        .accessibilityHidden(true)
    }
}
