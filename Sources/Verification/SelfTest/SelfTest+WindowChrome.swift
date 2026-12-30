import Foundation
import SwiftUI
import Combine
import AppKit

extension SelfTest {
    /// Check the production pointer, click catcher and controls. System fonts
    /// and field metrics change the intrinsic height of the quick prompt.
    static func testAwaySnapshotsRetainProductionPromptChrome() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for scenario in [SnapshotScenario.awayQuick, .awayQuickFailure, .awayFull, .awayFullFailure] {
                problems += awayPromptProblems(scenario)
            }
            problems += InterfaceZoomChecks.withZoom(160) { awayPromptProblems(.awayQuickFailure) }
            return problems
        }
    }

    @MainActor private static func awayPromptProblems(_ scenario: SnapshotScenario) -> [String] {
        let view = Snapshotter.view(for: SnapshotRender(scenario: scenario, appearance: .light, presentation: .compact))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let bitmap = snapshotBitmap(renderer.nsImage) else { return ["\(scenario) did not render"] }
        let size = CGSize(width: CGFloat(bitmap.pixelsWide), height: CGFloat(bitmap.pixelsHigh))
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1)
        let layout = SessionControlLayout(view, size: size)
        let frames = layout.frames
        let name = "\(scenario.rawValue) \(size)"
        let quick = scenario == .awayQuick || scenario == .awayQuickFailure
        let failure = scenario == .awayQuickFailure || scenario == .awayFullFailure
        var problems: [String] = []
        if quick {
            let pointer = snapshotOpaqueColumns(bitmap, row: Int(5.zoomed))
            expect(size.width == 300.zoomed && pointer > 0 && pointer <= Int(20.zoomed)
                   && snapshotOpaqueColumns(bitmap, row: Int(12.zoomed)) > Int(240.zoomed),
                   "\(name) lost the pointer or the card under it, pointer width \(pointer)", &problems)
        } else {
            expect(size == CGSize(width: 760.zoomed, height: 620.zoomed),
                   "\(name) lost the full-prompt host", &problems)
            expect((0.10...0.30).contains(snapshotAlpha(bitmap, x: 4, y: 4)),
                   "\(name) lost the dimmed outside click-catcher", &problems)
        }

        func hasInk(_ rect: CGRect) -> Bool {
            snapshotContrast(bitmap, x: Int(rect.minX)..<Int(rect.maxX),
                             y: Int(rect.minY)..<Int(rect.maxY)) > 0.12
        }
        let floor = AccessibilityMetrics.minimumTargetSize
        let titles = ["It Was a Break", "I Was Working", "I Was Away", "Start Fresh"]
        let buttons = titles.compactMap { frames[.answer($0)] }
        guard buttons.count == 4, layout.answers.count == 4,
              let later = frames[.later], let editor = frames[.reason] else {
            return problems + ["\(name) missing controls, got \(frames), \(layout.answers.count) native answers"]
        }
        let grid = buttons.reduce(CGRect.null) { $0.union($1) }
        expect(buttons[0].maxX <= buttons[1].minX && buttons[2].maxX <= buttons[3].minX
               && max(buttons[0].maxY, buttons[1].maxY) <= min(buttons[2].minY, buttons[3].minY),
               "\(name) overlapping or reordered answers \(buttons)", &problems)
        // The full prompt focuses the first hosted answer. AppKit's Tab
        // sequence is exercised separately in CompactControlsChecks.
        if !quick {
            expect(layout.answers.first?.label.hasPrefix(titles[0]) == true,
                   "\(name) would not focus the recommended answer first, got \(layout.answers)", &problems)
        }
        for (index, title) in titles.enumerated() {
            guard let target = layout.answers.first(where: { $0.label.hasPrefix(title) }) else {
                problems.append("\(name) lost the native label for \(title), got \(layout.answers)")
                continue
            }
            let card = buttons[index]
            expect(target.focusable && bounds.contains(target.frame)
                   && target.frame.height >= floor && target.frame.width >= floor
                   && target.frame.insetBy(dx: -1, dy: -1).contains(card),
                   "\(name) expected a focusable \(title) over \(card), got \(target)", &problems)
            guard let caption = frames[.caption(title)], card.contains(caption), hasInk(caption) else {
                problems.append("\(name) missing visible consequence for \(title) in \(card)")
                continue
            }
        }
        expect(layout.hasEditor && bounds.contains(editor) && editor.minY >= grid.maxY && editor.height >= floor,
               "\(name) break editor \(editor) missing or clipped below \(grid)", &problems)
        expect(bounds.contains(later) && later.height >= floor && hasInk(later)
               && (quick ? later.maxY <= grid.minY : later.minY >= editor.maxY),
               "\(name) Later \(later) lost its own visible target", &problems)
        if quick {
            expect(size.height - editor.maxY <= Tokens.Space.l,
                   "\(name) must end just after the reason field \(editor)", &problems)
        }
        if failure {
            guard let retry = frames[.retry], bounds.contains(retry), retry.height >= floor,
                  retry.maxY <= grid.minY, hasInk(retry) else {
                return problems + ["\(name) needs a visible Retry above its answers, got \(frames)"]
            }
        }
        return problems
    }

    @MainActor static func snapshotBitmap(_ image: NSImage?) -> NSBitmapImageRep? {
        guard let image, let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }

    @MainActor static func snapshotAlpha(
        _ bitmap: NSBitmapImageRep,
        x: Int,
        y: Int
    ) -> Double {
        guard x >= 0, x < bitmap.pixelsWide, y >= 0, y < bitmap.pixelsHigh,
              let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
            return 0
        }
        return Double(colour.alphaComponent)
    }

    @MainActor static func snapshotOpaqueColumns(
        _ bitmap: NSBitmapImageRep,
        row: Int
    ) -> Int {
        (0..<bitmap.pixelsWide).reduce(into: 0) { count, column in
            if snapshotAlpha(bitmap, x: column, y: row) > 0.05 { count += 1 }
        }
    }

    @MainActor static func snapshotContrast(
        _ bitmap: NSBitmapImageRep,
        x: Range<Int>,
        y: Range<Int>
    ) -> Double {
        var low = 1.0
        var high = 0.0
        for row in y where row >= 0 && row < bitmap.pixelsHigh {
            for column in x where column >= 0 && column < bitmap.pixelsWide {
                guard let colour = bitmap.colorAt(x: column, y: row)?
                    .usingColorSpace(.sRGB) else { continue }
                let luminance = 0.2126 * Double(colour.redComponent)
                    + 0.7152 * Double(colour.greenComponent)
                    + 0.0722 * Double(colour.blueComponent)
                low = min(low, luminance)
                high = max(high, luminance)
            }
        }
        return high - low
    }

    @MainActor static func snapshotHasTitleStatusBand(_ image: NSImage?) -> Bool {
        guard let image, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide >= 720, bitmap.pixelsHigh >= 120 else { return false }

        func contrast(x: Range<Int>, y: Range<Int>) -> Double {
            var low = 1.0
            var high = 0.0
            for row in stride(from: y.lowerBound, to: y.upperBound, by: 2) {
                for column in stride(from: x.lowerBound, to: x.upperBound, by: 2) {
                    guard let colour = bitmap.colorAt(x: column, y: row)?
                        .usingColorSpace(.sRGB) else { continue }
                    let luminance = 0.2126 * Double(colour.redComponent)
                        + 0.7152 * Double(colour.greenComponent)
                        + 0.0722 * Double(colour.blueComponent)
                    low = min(low, luminance)
                    high = max(high, luminance)
                }
            }
            return high - low
        }

        // NSBitmapImageRep's row zero is the rendered top. These disjoint
        // regions cover the left title/app mark and right live-status text;
        // the tab rail is centred lower down and cannot satisfy either probe.
        let bandHeight = min(60, bitmap.pixelsHigh)
        let sideWidth = min(360, bitmap.pixelsWide / 2)
        // The story's chrome leads with its date control, centred; whatever
        // stands left of the status region must carry the title evidence.
        let titleContrast = contrast(x: 10..<(bitmap.pixelsWide - sideWidth), y: 0..<bandHeight)
        let statusContrast = contrast(
            x: (bitmap.pixelsWide - sideWidth)..<(bitmap.pixelsWide - 10),
            y: 0..<bandHeight)
        return titleContrast > 0.2 && statusContrast > 0.08
    }

    @MainActor static func snapshotHasAppMarkAndTabs(_ image: NSImage?) -> Bool {
        guard let image, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide == 980, bitmap.pixelsHigh >= 680 else { return false }

        func contrast(x: Range<Int>, y: Range<Int>) -> Double {
            var low = 1.0
            var high = 0.0
            for row in stride(from: y.lowerBound, to: y.upperBound, by: 2) {
                for column in stride(from: x.lowerBound, to: x.upperBound, by: 2) {
                    guard let colour = bitmap.colorAt(x: column, y: row)?
                        .usingColorSpace(.sRGB) else { continue }
                    let luminance = 0.2126 * Double(colour.redComponent)
                        + 0.7152 * Double(colour.greenComponent)
                        + 0.0722 * Double(colour.blueComponent)
                    low = min(low, luminance)
                    high = max(high, luminance)
                }
            }
            return high - low
        }

        // The story's chrome is its date control, centred in the 60pt band at
        // the production minimum, with History and the session control to its
        // right; the story has no scope row to the left any more.
        return contrast(x: 300..<700, y: 0..<60) > 0.08
            && contrast(x: 700..<970, y: 0..<60) > 0.08
    }

    /// The visual foundation keeps Compact practical rather than cramped and
    /// resolves semantic signals independently of the current system appearance.
    static func testWarmPrecisionDesignTokensAndDensity() -> [String] {
        var problems: [String] = []
        expect(InterfaceDensity.compact.layout.rowHeight >= 28,
               "compact targets remain practical", &problems)
        expect(InterfaceDensity.compact.layout.rowHeight < InterfaceDensity.comfortable.layout.rowHeight,
               "compact density is observably denser", &problems)
        // One accent: the focus token and the link ink are the same blue.
        for dark in [false, true] {
            expect(Tokens.Colour.resolved(.focus, dark: dark).hex == (dark ? 0x75B5FF : 0x0068D1),
                   "the \(dark ? "dark" : "light") focus token is the app's one accent", &problems)
        }
        expect(Tokens.Colour.resolved(.attention, dark: true).hex == 0xFF9F0A,
               "dark attention token remains semantic amber", &problems)
        let lightOnFocus = Tokens.Colour.resolved(.onFocus, dark: false).hex
        let darkOnFocus = Tokens.Colour.resolved(.onFocus, dark: true).hex
        expect(lightOnFocus == 0xFFFFFF && darkOnFocus == 0x0F1115,
               "on-focus foreground is white on the light accent, near-black on the dark", &problems)
        let pairs: [(UInt32, UInt32, String)] = [(lightOnFocus, 0x0068D1, "light"), (darkOnFocus, 0x75B5FF, "dark")]
        for (ink, fill, name) in pairs {
            let contrast = contrastRatio(ink, fill)
            expect(contrast >= 4.5, "on-focus foreground has at least 4.5:1 contrast on the \(name) accent; got "
                   + String(format: "%.2f:1", contrast), &problems)
        }
        return problems
    }

    /// Deep links and commands share one navigation model. A wrong branch here
    /// would leave what is showing and the requested day disagreeing.
    static func testMainWindowRoutesAndCommands() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let navigation = MainWindowModel()
            let calendar = Calendar.current
            let yesterday = base.addingTimeInterval(-24 * 3_600)

            navigation.open(tab: .review)
            expect(navigation.workspace == .history && navigation.sheet == nil,
                   "review route shows History", &problems)
            navigation.openToday(date: yesterday)
            expect(navigation.workspace == .story && navigation.requestedDate == yesterday,
                   "day links route into the day's story", &problems)
            navigation.openSettings()
            expect(navigation.sheet == .settings,
                   "command-comma routes to Settings", &problems)

            // Selecting a day in Review is inspection, not navigation: only the
            // explicit action may move the user to another tab.
            let reviewNavigation = MainWindowModel(opening: .review)
            reviewNavigation.openHistory(day: yesterday)
            expect(reviewNavigation.workspace == .history,
                   "selecting a Review day keeps History showing", &problems)
            expect(calendar.isDate(reviewNavigation.reviewSelectedDate ?? base,
                                   inSameDayAs: yesterday),
                   "Review stores the literal selected local day", &problems)
            expect(reviewNavigation.requestedDate == nil,
                   "Review selection does not change Today scope", &problems)
            reviewNavigation.foldDeepestHistory()
            expect(reviewNavigation.reviewSelectedDate == nil,
                   "closing the Review detail clears its selected day", &problems)
            return problems
        }
    }

    /// The unified chrome is a pure layout contract: contextual title/status
    /// share the tab row, native traffic lights have reserved space, and the
    /// rail does not rely on AppKit's conspicuous focus outline.
    static func testUnifiedWindowChrome() -> [String] {
        var problems: [String] = []
        let context = MainWindowChrome.context(
            tab: .today,
            state: .running,
            threadElapsed: 21 * 60,
            todayTotal: 2 * 3_600
        )

        expect(context.title == "Today", "chrome exposes the selected tab title", &problems)
        expect(context.subtitle == "Daybook",
               "chrome keeps the app name beside the tabs", &problems)
        expect(context.status == "Focus active · 21m",
               "chrome keeps the literal live status beside the tabs", &problems)
        expect(MainWindowChrome.trafficLightClearance >= 68,
               "chrome reserves room for native traffic lights", &problems)
        return problems
    }
}
