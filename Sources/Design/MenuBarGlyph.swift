import SwiftUI
import AppKit

/// The status item's ring: the day's goal progress, drawn as a 16pt template
/// image so it takes the menu bar's own tint. Rasterised on demand when the
/// label's `MenuBarDisplay` changes — there is no timer here — and kept, so a
/// state already drawn is never drawn twice. The menu bar is the system's, so
/// every length here is fixed and ignores the interface zoom.
enum MenuBarGlyph {

    private struct Ring: View {
        let progress: Double
        let paused: Bool
        let attention: Bool
        let isMet: Bool
        let isPomodoroRing: Bool
        let isPomodoroComplete: Bool

        var body: some View {
            ZStack {
                Circle().stroke(Color.black.opacity(0.28), lineWidth: 2.2) // zoom: fixed
                Circle()
                    .trim(from: 0, to: min(1, max(0, progress)))
                    .stroke(Color.black, style: StrokeStyle(lineWidth: 2.2, lineCap: .round)) // zoom: fixed
                    .rotationEffect(.degrees(-90))
                if isPomodoroRing {
                    // Small 12-o'clock crown tick distinguishes the depleting
                    // Pomodoro timer ring from the daily-goal progress ring.
                    Capsule()
                        .fill(Color.black)
                        .frame(width: 2.4, height: 1.6) // zoom: fixed
                        .offset(y: -8.2) // zoom: fixed
                }
                if isPomodoroComplete || isMet {
                    Image(systemName: "checkmark")
                        .font(Tokens.Typography.fitted(7, weight: .heavy)) // zoom: fixed
                        .foregroundStyle(.black)
                } else if paused {
                    Image(systemName: "pause.fill")
                        .font(Tokens.Typography.fitted(6.5, weight: .heavy)) // zoom: fixed
                        .foregroundStyle(.black)
                } else if isPomodoroRing {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 3, height: 3) // zoom: fixed
                }
                if attention {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 5, height: 5) // zoom: fixed
                        .offset(x: 5.5, y: -5.5) // zoom: fixed
                }
            }
            .frame(width: 16, height: 16) // zoom: fixed
            .padding(1)
        }
    }

    private struct Key: Hashable {
        let progress: Double
        let paused: Bool
        let attention: Bool
        let isMet: Bool
        let isPomodoroRing: Bool
        let isPomodoroComplete: Bool
    }

    /// Rendered rings by exact input. The status item hands the same image
    /// back while nothing it shows has changed, so AppKit has nothing to
    /// redraw; a handful of entries covers every state a day passes through.
    @MainActor private static var cache: [Key: NSImage] = [:]
    private static let cacheLimit = 64

    @MainActor
    static func image(progress: Double, paused: Bool, attention: Bool,
                      isMet: Bool,
                      isPomodoroRing: Bool = false,
                      isPomodoroComplete: Bool = false) -> NSImage? {
        let key = Key(progress: progress, paused: paused, attention: attention, isMet: isMet,
                      isPomodoroRing: isPomodoroRing, isPomodoroComplete: isPomodoroComplete)
        if let cached = cache[key] { return cached }
        guard let image = render(progress: progress, paused: paused,
                                 attention: attention, isMet: isMet,
                                 isPomodoroRing: isPomodoroRing,
                                 isPomodoroComplete: isPomodoroComplete) else { return nil }
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }

    @MainActor
    private static func render(progress: Double, paused: Bool, attention: Bool,
                               isMet: Bool,
                               isPomodoroRing: Bool,
                               isPomodoroComplete: Bool) -> NSImage? {
        let renderer = ImageRenderer(content: Ring(progress: progress, paused: paused,
                                                   attention: attention, isMet: isMet,
                                                   isPomodoroRing: isPomodoroRing,
                                                   isPomodoroComplete: isPomodoroComplete))
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.size = NSSize(width: 16, height: 16) // zoom: fixed
        image.isTemplate = true
        return image
    }

    // MARK: - Composite Pomodoro status-item image

    private struct CompositeKey: Hashable {
        let ringProgress: Double
        let ringPaused: Bool
        let attention: Bool
        let ringMet: Bool
        let isPomodoroRing: Bool
        let isPomodoroComplete: Bool
        let placement: PomodoroMenuBarMode
        let pomodoroText: String
        let sessionText: String?
        let showsTimerMark: Bool
        let isPomodoroPaused: Bool
        let isSessionPaused: Bool
        let accessibilityLabel: String
    }

    private enum CompositePiece {
        case text(NSAttributedString)
        case timer(NSImage, alpha: CGFloat)
        case gap(CGFloat)
    }

    /// Bounded cache for composite Pomodoro status-item images. At 1 Hz each
    /// second produces a distinct countdown string, so the cap keeps memory
    /// small while still hitting cache across repeated view evaluations.
    @MainActor private static var compositeCache: [CompositeKey: NSImage] = [:]
    private static let compositeCacheLimit = 32

    @MainActor private static let timerSymbolImage: NSImage? = {
        guard let symbol = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)?
            .withSymbolConfiguration(Tokens.Typography.menuBarTimerSymbol) else { return nil }
        symbol.isTemplate = false
        return symbol
    }()

    /// Renders the complete Pomodoro menu-bar label (leading ring, optional
    /// timer mark, countdown, separator dot and session time) into a single
    /// `@2x` template `NSImage`.
    ///
    /// macOS `MenuBarExtra` flattens its label onto `NSStatusBarButton`, which
    /// keeps at most one `Image` and one plain `title`, silently dropping extra
    /// sibling views, `Text(Image(...))` attachments, `.monospacedDigit()`, and
    /// per-segment `.secondary` dimming. A single template `NSImage` preserves
    /// all of them crisply in both Light and Dark menu bars.
    @MainActor
    static func compositeImage(for display: MenuBarDisplay) -> NSImage? {
        guard !display.isOnBreak,
              let pomodoroText = display.pomodoroText,
              display.pomodoroPlacement != .sessionOnly else { return nil }
        let ringProgress = display.pomodoroUsesDepletingRing ? display.pomodoroRingProgress : display.progress
        let ringPaused = display.pomodoroUsesDepletingRing ? display.isPomodoroPaused : display.isPaused
        let ringMet = display.pomodoroUsesDepletingRing ? false : display.isMet
        let key = CompositeKey(
            ringProgress: ringProgress,
            ringPaused: ringPaused,
            attention: display.needsAttention,
            ringMet: ringMet,
            isPomodoroRing: display.pomodoroUsesDepletingRing,
            isPomodoroComplete: display.pomodoroUsesDepletingRing && display.isPomodoroOvertime,
            placement: display.pomodoroPlacement,
            pomodoroText: pomodoroText,
            sessionText: display.time,
            showsTimerMark: display.pomodoroShowsTimerMark,
            isPomodoroPaused: display.isPomodoroPaused,
            isSessionPaused: display.isPaused,
            accessibilityLabel: display.accessibilityLabel
        )
        if let cached = compositeCache[key] { return cached }
        guard let image = renderComposite(key) else { return nil }
        if compositeCache.count >= compositeCacheLimit {
            compositeCache.removeAll(keepingCapacity: true)
        }
        compositeCache[key] = image
        return image
    }

    @MainActor
    private static func fallbackLeadingSymbol(attention: Bool) -> NSImage? {
        let name = attention ? "exclamationmark.circle.fill" : "infinity"
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(Tokens.Typography.menuBarTimerSymbol) else { return nil }
        symbol.isTemplate = false
        return symbol
    }

    @MainActor
    private static func renderComposite(_ key: CompositeKey) -> NSImage? {
        let leadingImage = image(progress: key.ringProgress,
                                 paused: key.ringPaused,
                                 attention: key.attention,
                                 isMet: key.ringMet,
                                 isPomodoroRing: key.isPomodoroRing,
                                 isPomodoroComplete: key.isPomodoroComplete)
            ?? fallbackLeadingSymbol(attention: key.attention)
        guard let leadingImage else { return nil }

        let font = Tokens.Typography.menuBarNSFont
        let primaryAlpha: CGFloat = 1.0
        let pausedAlpha: CGFloat = 0.48
        let separatorAlpha: CGFloat = 0.45

        func attributed(_ string: String, alpha: CGFloat) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [
                .font: font,
                .foregroundColor: NSColor.black.withAlphaComponent(alpha)
            ])
        }

        let pomoAttr = attributed(key.pomodoroText,
                                  alpha: key.isPomodoroPaused ? pausedAlpha : primaryAlpha)
        let sessionAttr = key.sessionText.map {
            attributed($0, alpha: key.isSessionPaused ? pausedAlpha : primaryAlpha)
        }
        let dotAttr = attributed("·", alpha: separatorAlpha)

        let canvasHeight: CGFloat = 18
        let ringExtent: CGFloat = 16
        let gapAfterRing: CGFloat = 4
        let timerGap: CGFloat = 2.5
        let dotPadding: CGFloat = 4
        let scale: CGFloat = 2

        var pieces: [CompositePiece] = []
        func appendPomodoro() {
            if key.showsTimerMark, let symbol = timerSymbolImage {
                pieces.append(.timer(symbol, alpha: key.isPomodoroPaused ? pausedAlpha : primaryAlpha))
                pieces.append(.gap(timerGap))
            }
            pieces.append(.text(pomoAttr))
        }
        func appendSession() {
            guard let sessionAttr else { return }
            pieces.append(.text(sessionAttr))
        }
        func appendDot() {
            pieces.append(.gap(dotPadding))
            pieces.append(.text(dotAttr))
            pieces.append(.gap(dotPadding))
        }

        switch key.placement {
        case .pomodoroOnly:
            appendPomodoro()
        case .pomodoroLeftSessionRight:
            appendPomodoro()
            if sessionAttr != nil { appendDot() }
            appendSession()
        case .sessionLeftPomodoroRight:
            if sessionAttr != nil {
                appendSession()
                appendDot()
            }
            appendPomodoro()
        case .sessionOnly:
            return nil
        }

        var totalWidth = ringExtent
        if !pieces.isEmpty {
            totalWidth += gapAfterRing
            for piece in pieces {
                switch piece {
                case .text(let s): totalWidth += s.size().width
                case .timer(let img, _): totalWidth += img.size.width
                case .gap(let g): totalWidth += g
                }
            }
        }

        let pointSize = NSSize(width: ceil(totalWidth), height: canvasHeight)
        let pixelsWide = Int(pointSize.width * scale)
        let pixelsHigh = Int(pointSize.height * scale)
        guard pixelsWide > 0, pixelsHigh > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pixelsWide,
                  pixelsHigh: pixelsHigh,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ) else { return nil }
        rep.size = pointSize

        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context

        let drawContent = {
            let ringAlpha = key.ringPaused ? pausedAlpha : primaryAlpha
            let ringRect = CGRect(x: 0, y: (canvasHeight - ringExtent) / 2,
                                  width: ringExtent, height: ringExtent)
            if let cg = leadingImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let cgContext = context.cgContext
                cgContext.saveGState()
                cgContext.setAlpha(ringAlpha)
                cgContext.draw(cg, in: ringRect)
                cgContext.restoreGState()
            } else {
                leadingImage.draw(in: ringRect, from: .zero, operation: .sourceOver, fraction: ringAlpha)
            }

            // Native `NSStatusBarButton` places 13pt text 1pt above the 22pt
            // button's geometric midline; the +1pt nudge aligns the composite
            // text baseline pixel-for-pixel with native status items.
            let lineHeight = font.ascender - font.descender
            let textY = (canvasHeight - lineHeight) / 2 + 1.0
            var cursorX = ringExtent + gapAfterRing
            for piece in pieces {
                switch piece {
                case .text(let s):
                    s.draw(at: NSPoint(x: cursorX, y: textY))
                    cursorX += s.size().width
                case .timer(let img, let alpha):
                    let symbolY = (canvasHeight - img.size.height) / 2 + 0.5
                    img.draw(in: NSRect(x: cursorX, y: symbolY,
                                        width: img.size.width, height: img.size.height),
                             from: .zero, operation: .sourceOver, fraction: alpha)
                    cursorX += img.size.width
                case .gap(let g):
                    cursorX += g
                }
            }
        }

        if let aqua = NSAppearance(named: .aqua) {
            aqua.performAsCurrentDrawingAppearance(drawContent)
        } else {
            drawContent()
        }

        let composite = NSImage(size: pointSize)
        composite.addRepresentation(rep)
        composite.isTemplate = true
        composite.accessibilityDescription = key.accessibilityLabel
        return composite
    }
}
