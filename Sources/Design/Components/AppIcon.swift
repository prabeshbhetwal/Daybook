import SwiftUI
import AppKit

/// bundleID → icon, resolved once and cached. Uninstalled apps still appear in
/// history, so a miss is normal, not an error — verified on this machine, where
/// Xcode is absent and exercises the fallback.
final class AppIconProvider {
    private final class CachedIcon {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    static let shared = AppIconProvider()
    private let cache: NSCache<NSString, CachedIcon> = {
        let cache = NSCache<NSString, CachedIcon>()
        cache.countLimit = 400
        return cache
    }()

    /// Rasterised once at the size actually drawn, then the original is dropped.
    ///
    /// `NSWorkspace.icon(forFile:)` hands back an `NSImage` carrying 32
    /// representations up to 2048×2048 — roughly 53 MB per icon if fully decoded.
    /// Caching those whole is what took the app from 17 MB to 49 MB. A 40px
    /// bitmap costs about 6 KB.
    func icon(for bundleID: String, size: CGFloat = 20.zoomed) -> NSImage? {
        let key = "\(bundleID)@\(Int(size))" as NSString
        if let cached = cache.object(forKey: key) { return cached.image }

        let rasterised: NSImage? = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: bundleID)
            .map { Self.rasterise(NSWorkspace.shared.icon(forFile: $0.path), size: size) }
        cache.setObject(CachedIcon(rasterised), forKey: key)
        return rasterised
    }

    /// The same, for an app known by where it is rather than by its id — the
    /// installed-app lists, which can hold two copies of one bundle.
    /// Kept in an evicting cache: scrolling every installed app would
    /// otherwise pin a thousand icons for the life of the process.
    func icon(forFile path: String, size: CGFloat) -> NSImage {
        let key = "\(path)@\(Int(size))" as NSString
        if let cached = fileCache.object(forKey: key) { return cached }
        let rasterised = Self.rasterise(NSWorkspace.shared.icon(forFile: path), size: size)
        fileCache.setObject(rasterised, forKey: key)
        return rasterised
    }
    private let fileCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    private static func rasterise(_ source: NSImage, size: CGFloat) -> NSImage {
        let target = NSSize(width: size, height: size)
        let scale: CGFloat = 2
        let pixels = max(1, Int((size * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return source }
        rep.size = target
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: target),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        let image = NSImage(size: target)
        image.addRepresentation(rep)
        return image
    }
}

struct AppIcon: View {
    let bundleID: String
    var size: CGFloat = 20.zoomed
    /// Used only for the fallback. An uninstalled app has no icon to load, and
    /// an empty dashed square says nothing about which app it stands for — the
    /// initial at least identifies it.
    var appName: String = ""

    var body: some View {
        Group {
            if let icon = AppIconProvider.shared.icon(for: bundleID, size: size) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                initialTile
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Colour keyed on the bundle id so one app keeps one colour everywhere,
    /// and across launches.
    private var initialTile: some View {
        let source = appName.isEmpty ? bundleID.components(separatedBy: ".").last ?? bundleID
                                     : appName
        let letter = source.first.map(String.init)?.uppercased() ?? "?"
        // NOT `hashValue`: Swift seeds string hashing per process, so the
        // colour would change on every launch. This sum is stable forever.
        let fingerprint = bundleID.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 3_600 }
        let hue = Double(fingerprint % 360) / 360
        return RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(Color(hue: hue, saturation: 0.55, brightness: 0.52))
            .overlay(
                Text(letter)
                    .font(Tokens.Typography.fitted(size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}
