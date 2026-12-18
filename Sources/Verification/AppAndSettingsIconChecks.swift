import AppKit
import Foundation
import SwiftUI

/// Verification suite for Daybook's B01 Light/Dark app icon (OS appearance
/// tracking + compiled Assets.car bundle), monochrome S06 Precision Line
/// Settings icons in Light/Dark/OLED, and pitch-black OLED screen mode.
enum AppAndSettingsIconChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("App icon appearance resolves OS Light and Dark modes with or without an in-app override",
         osAppearanceResolution),
        ("Built bundle ships distinct Light and Dark B01 app icons alongside Assets.car",
         bundledLightAndDarkAppIcons),
        ("All sixteen monochrome S06 Settings icons and DaybookAppIconView adapt cleanly across Light, Dark, and OLED modes",
         settingsIconsLightAndDarkRendering),
        ("Settings sidebar preserves its four categories and Focus subcategories cleanly across Light, Dark, and OLED modes",
         settingsSidebarCategoryHierarchy),
        ("OLED screen mode persists, is searchable, and renders strictly pitch-black and white only",
         oledScreenModeIsStrictlyPitchBlackAndWhite),
        ("OLED category icon badges render dark high-contrast glyphs across all four surfaces",
         oledCategoryIconBadgesKeepHighContrast),
        ("Category colour pickers keep distinct chromatic swatches and readable checkmarks in OLED",
         oledColourPickersPreserveDistinctSwatchesAndCheckmarks),
        ("RedrawsOn invalidates wrapped controls across Dark and OLED transitions",
         redrawnOnInvalidatesAcrossDarkAndOLED),
        ("OLED Mac-activity bar rises monotonically from macInUse through macLocked and macAsleep to macOff",
         oledMacActivityScaleRisesMonotonically),
        ("Popover, native sheets, and floating panels adopt OLED window backdrop without square popover border artifacts",
         oledChromeBackdropOnPopoverSheetsAndPanels),
        ("macOS 26+ skips runtime NSApp.applicationIconImage overwrite for Liquid Glass Assets.car while macOS 14-15 still syncs",
         macOS26PreservesNativeLiquidGlassAppIcon),
    ]

    private static func osAppearanceResolution() -> [String] {
        var problems: [String] = []
        expect(AppIconAppearance.resolve(osInterfaceStyle: nil,
                                         effectiveAppearanceName: .aqua,
                                         hasAppOverride: false) == .light,
               "System Light resolves to .light", &problems)
        expect(AppIconAppearance.resolve(osInterfaceStyle: nil,
                                         effectiveAppearanceName: .darkAqua,
                                         hasAppOverride: false) == .dark,
               "System Dark (effectiveAppearance = .darkAqua) resolves to .dark", &problems)
        expect(AppIconAppearance.resolve(osInterfaceStyle: "Dark",
                                         effectiveAppearanceName: .aqua,
                                         hasAppOverride: true) == .dark,
               "In-app Light override on Dark OS keeps OS app icon .dark", &problems)
        expect(AppIconAppearance.resolve(osInterfaceStyle: nil,
                                         effectiveAppearanceName: .darkAqua,
                                         hasAppOverride: true) == .light,
               "In-app Dark override on Light OS keeps OS app icon .light", &problems)
        return problems
    }

    private static func bundledLightAndDarkAppIcons() -> [String] {
        var problems: [String] = []
        let bundle = Bundle.main
        if bundle.bundleURL.pathExtension == "app" {
            expect(bundle.url(forResource: "AppIcon", withExtension: "icns") != nil,
                   "App bundle includes AppIcon.icns fallback", &problems)
            expect(bundle.url(forResource: "Assets", withExtension: "car") != nil,
                   "App bundle includes compiled appearance-aware Assets.car", &problems)
        }
        let lightApp = DaybookAppIcon.applicationImage(for: .light, bundle: bundle)
        let darkApp = DaybookAppIcon.applicationImage(for: .dark, bundle: bundle)
        let lightTile = DaybookAppIcon.tileImage(for: .light, bundle: bundle)
        let darkTile = DaybookAppIcon.tileImage(for: .dark, bundle: bundle)

        expect(lightApp != nil && darkApp != nil,
               "Bundled Light and Dark application icons load cleanly", &problems)
        expect(lightTile != nil && darkTile != nil,
               "Bundled Light and Dark Settings tile icons load cleanly", &problems)
        if let lData = lightApp?.tiffRepresentation, let dData = darkApp?.tiffRepresentation {
            expect(lData != dData, "Light and Dark application icon images must differ", &problems)
        }
        if let lData = lightTile?.tiffRepresentation, let dData = darkTile?.tiffRepresentation {
            expect(lData != dData, "Light and Dark Settings tile icon images must differ", &problems)
        }
        return problems
    }

    private static func settingsIconsLightAndDarkRendering() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            for page in SettingsPage.allCases {
                let layers = SettingsPageVectorGlyph.layers(for: page)
                expect(!layers.stroke.isEmpty && !layers.fill.isEmpty,
                       "S06 glyph for \(page.title) must draw both stroke and duotone fill layers", &problems)
                let bounds = layers.stroke.boundingRect.union(layers.fill.boundingRect)
                expect(bounds.minX >= 0 && bounds.minY >= 0 && bounds.maxX <= 24.5 && bounds.maxY <= 24.5,
                       "S06 glyph for \(page.title) escapes 24x24 optical grid: \(bounds)", &problems)
            }

            let idleSample = HStack(spacing: Tokens.Space.xs) {
                ForEach(SettingsPage.allCases) { page in
                    SettingsPageIconTile(page: page, size: .sidebar, isActive: false)
                }
            }
            .padding(Tokens.Space.s)
            .background(StoryStyle.rail)

            let activeSample = HStack(spacing: Tokens.Space.xs) {
                ForEach(SettingsPage.allCases) { page in
                    SettingsPageIconTile(page: page, size: .sidebar, isActive: true)
                }
            }
            .padding(Tokens.Space.s)
            .background(StoryStyle.rail)

            let lightIdle = Snapshotter.stillPNG(of: idleSample.environment(\.colorScheme, .light),
                                                 appearance: .light, name: "s06-light-idle")
            let darkIdle = Snapshotter.stillPNG(of: idleSample.environment(\.colorScheme, .dark),
                                                appearance: .dark, name: "s06-dark-idle")
            let lightActive = Snapshotter.stillPNG(of: activeSample.environment(\.colorScheme, .light),
                                                   appearance: .light, name: "s06-light-active")
            let darkActive = Snapshotter.stillPNG(of: activeSample.environment(\.colorScheme, .dark),
                                                  appearance: .dark, name: "s06-dark-active")

            expect(lightIdle != nil && darkIdle != nil && lightActive != nil && darkActive != nil,
                   "S06 Settings icons render cleanly in Light and Dark appearances", &problems)
            if let li = lightIdle, let di = darkIdle, let la = lightActive, let da = darkActive {
                expect(li != di, "S06 Settings icons adapt pixels between Light and Dark modes", &problems)
                expect(li != la, "Active S06 Settings icons illuminate in Light mode", &problems)
                expect(di != da, "Active S06 Settings icons illuminate in Dark mode", &problems)
            }

            let appIconSample = DaybookAppIconView(dimension: 44.zoomed, cornerRadius: 10.zoomed)
                .padding(Tokens.Space.s)
                .background(StoryStyle.card)
            let lightIconPNG = Snapshotter.stillPNG(of: appIconSample.environment(\.colorScheme, .light),
                                                    appearance: .light, name: "appicon-light")
            let darkIconPNG = Snapshotter.stillPNG(of: appIconSample.environment(\.colorScheme, .dark),
                                                   appearance: .dark, name: "appicon-dark")
            expect(lightIconPNG != nil && darkIconPNG != nil,
                   "DaybookAppIconView renders in Light and Dark Settings appearances", &problems)
            if let l = lightIconPNG, let d = darkIconPNG {
                expect(l != d, "DaybookAppIconView switches between Light and Dark B01 tiles", &problems)
            }

            // Verify S06 active & idle glyphs are strictly monochrome (zero chromatic tint).
            for (label, dark, oled) in [("Light", false, false), ("Dark", true, false), ("OLED", true, true)] {
                OLEDAppearanceModel.withOLED(oled) {
                    let glyph = SettingsPageIconTile(page: .appearance, size: .hero, isActive: true)
                        .padding(4.zoomed)
                        .background(StoryStyle.rail)
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let renderer = ImageRenderer(content: glyph)
                    renderer.scale = 1
                    if let cg = renderer.cgImage {
                        let rep = NSBitmapImageRep(cgImage: cg)
                        var maxChroma = 0
                        for y in 0..<rep.pixelsHigh {
                            for x in 0..<rep.pixelsWide {
                                var px = [Int](repeating: 0, count: 4)
                                rep.getPixel(&px, atX: x, y: y)
                                let chroma = max(abs(px[0] - px[1]), abs(px[1] - px[2]), abs(px[0] - px[2]))
                                maxChroma = max(maxChroma, chroma)
                            }
                        }
                        expect(maxChroma <= 6,
                               "S06 \(label) active glyph leaked colour saturation (maxChroma=\(maxChroma))",
                               &problems)
                    } else {
                        problems.append("S06 \(label) active glyph failed to render")
                    }
                }
            }

            return problems
        }
    }

    private static func settingsSidebarCategoryHierarchy() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(SettingsSidebarGroup.allCases.map(\.title) == ["App", "Focus", "Intelligence", "Daybook"],
                   "Top-level sidebar categories must remain App, Focus, Intelligence, Daybook", &problems)
            let subgroupPages = SettingsSidebarGroup.allCases.flatMap { $0.subgroups.flatMap(\.pages) }
            expect(subgroupPages == SettingsPage.allCases,
                   "Sidebar category subgroups must partition every SettingsPage once in order", &problems)
            expect(SettingsSidebarGroup.focus.subgroups.map(\.title) == ["Tracking", "Rhythm"],
                   "Focus category splits into Tracking and Rhythm subcategories", &problems)
            expect(SettingsSidebarGroup.focus.subgroups[0].pages == [.sessions, .categories, .appCategories, .automation],
                   "Focus › Tracking owns Sessions & Goals, Session Categories, App Categories, Automation", &problems)
            expect(SettingsSidebarGroup.focus.subgroups[1].pages == [.away, .breaks, .pomodoro],
                   "Focus › Rhythm owns Away, Breaks, Pomodoro", &problems)

            for (label, dark, oled) in [("Light", false, false), ("Dark", true, false), ("OLED", true, true)] {
                OLEDAppearanceModel.withOLED(oled) {
                    var selected: SettingsPage = .appearance
                    let sidebar = SettingsSidebarList(
                        pages: SettingsPage.allCases,
                        appVersion: "1.12.0",
                        selected: Binding(get: { selected }, set: { selected = $0 })
                    )
                    .frame(width: SettingsLayout.sidebarWidth, height: 640)
                    .background(StoryStyle.rail)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    let host = NSHostingView(rootView: sidebar)
                    let size = host.fittingSize
                    expect(size.width > 0 && size.height > 0,
                           "Categorised SettingsSidebarList failed layout in \(label) mode: \(size)", &problems)

                    let railCases: [(String, [SettingsPage], [SettingsPage: Int])] = [
                        ("all pages", SettingsPage.allCases, [:]),
                        ("search matches", [.appearance, .pomodoro], [.appearance: 2, .pomodoro: 1]),
                    ]
                    for (modeLabel, railPages, counts) in railCases {
                        let rail = SettingsSidebarList(
                            pages: railPages,
                            matchCounts: counts,
                            appVersion: "1.12.0",
                            collapsed: true,
                            selected: Binding(get: { selected }, set: { selected = $0 })
                        )
                        .frame(width: SettingsLayout.sidebarRailWidth, height: 640)
                        .background(StoryStyle.rail)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        let railSize = NSHostingView(rootView: rail).fittingSize
                        expect(railSize.width > 0 && railSize.height > 0,
                               "Collapsed SettingsSidebarList (\(modeLabel)) failed layout in \(label) mode: \(railSize)",
                               &problems)
                    }
                }
            }
            return problems
        }
    }

    private static func oledScreenModeIsStrictlyPitchBlackAndWhite() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let suite = "fc-selftest-oled-mode-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let store = PersistenceStore(defaults: defaults)
            store.removeAll()
            let settings = SettingsModel(store: store, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            settings.appearancePreference = .oled
            let reloaded = SettingsModel(store: PersistenceStore(defaults: defaults), isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            expect(reloaded.appearancePreference == .oled,
                   "OLED appearance preference must persist across reload", &problems)
            expect(AskDaybookGuide.appearanceLabel(reloaded.appearancePreference.rawValue) == "OLED",
                   "AskDaybookGuide reports OLED label cleanly", &problems)
            expect(SettingsSearchEngine.search("oled").first?.entry.page == .appearance
                   && SettingsSearchEngine.search("pitch black").first?.entry.page == .appearance,
                   "Settings search finds Appearance for oled and pitch black queries", &problems)

            reloaded.restoreDefaults(for: SettingsPage.appearance.sections)
            expect(reloaded.appearancePreference == .system,
                   "Restore Defaults resets OLED back to System", &problems)

            @MainActor func renderedHex(_ color: Color, over base: Color = .black) -> UInt32 {
                let renderer = ImageRenderer(content: color
                    .frame(width: 4, height: 4)
                    .background(base)
                    .environment(\.colorScheme, .dark))
                renderer.scale = 1
                guard let cg = renderer.cgImage else { return 0xFF00FF }
                return SupportingInkChecks.hex(NSBitmapImageRep(cgImage: cg), 1, 1)
            }

            OLEDAppearanceModel.withOLED(true) {
                expect(Tokens.Colour.resolved(.ground, dark: true).hex == 0x000000
                       && Tokens.Colour.resolved(.surface, dark: true).hex == 0x000000
                       && Tokens.Colour.resolved(.onFocus, dark: true).hex == 0x000000,
                       "OLED ground, surface and onFocus must be true 0x000000 pitch black", &problems)

                // Accents stay strictly achromatic platinum (no colour tint, no blinding glare).
                for token in [Tokens.Colour.Name.focus, .progress, .attention, .danger] {
                    let hex = Tokens.Colour.resolved(token, dark: true).hex
                    let r = Int((hex >> 16) & 0xFF)
                    let g = Int((hex >> 8) & 0xFF)
                    let b = Int(hex & 0xFF)
                    expect(r == g && g == b && r >= 0xC0,
                           "OLED \(token) must be achromatic light platinum, got 0x\(String(hex, radix: 16))",
                           &problems)
                }

                // Window foundation surfaces stay true 0x000000 OLED pixel-off black.
                for (name, surface) in [("canvas", StoryStyle.canvas), ("rail", StoryStyle.rail),
                                        ("successWash", StoryStyle.successWash)] {
                    let hex = renderedHex(surface)
                    expect(hex == 0x000000,
                           "OLED \(name) rendered as 0x\(String(hex, radix: 16)) instead of 0x000000 pitch black",
                           &problems)
                }

                // Elevated obsidian surfaces (card, well) stay strictly achromatic deep black (<= 0x10),
                // providing calm panel separation without falling back to grey or wireframe borders.
                for (name, surface) in [("card", StoryStyle.card), ("well", StoryStyle.well)] {
                    let hex = renderedHex(surface)
                    let r = Int((hex >> 16) & 0xFF)
                    let g = Int((hex >> 8) & 0xFF)
                    let b = Int(hex & 0xFF)
                    expect(r == g && g == b && r > 0 && r <= 0x10,
                           "OLED \(name) must be deep obsidian black (0x01–0x10), got 0x\(String(hex, radix: 16))",
                           &problems)
                }

                // Hairlines stay refined and quiet (never loud wireframe outlines).
                for (name, line) in [("Tokens.Colour.line", Tokens.Colour.line), ("StoryStyle.line", StoryStyle.line)] {
                    let hex = renderedHex(line)
                    let r = Int((hex >> 16) & 0xFF)
                    let g = Int((hex >> 8) & 0xFF)
                    let b = Int(hex & 0xFF)
                    expect(r == g && g == b && r > 0 && r <= 0x20,
                           "OLED \(name) must remain a quiet hairline (<= 0x20), got 0x\(String(hex, radix: 16))",
                           &problems)
                }

                // Supporting ink stays legible (>= 4.5:1) across OLED canvas, card, and panel surfaces.
                let supportHex = renderedHex(StoryStyle.supportingInk)
                for (name, surfaceHex) in [("canvas", UInt32(0x000000)),
                                           ("card", renderedHex(StoryStyle.card)),
                                           ("well", renderedHex(StoryStyle.well))] {
                    let contrast = SelfTest.contrastRatio(supportHex, surfaceHex)
                    expect(contrast >= 4.5,
                           "OLED supportingInk contrast on \(name) fell below 4.5:1: \(String(format: "%.2f", contrast)):1",
                           &problems)
                }

                for hue in WorkTypeHue.allCases {
                    for (kind, swatch) in [("palette", Tokens.Palette.hue(hue)), ("ink", StoryStyle.ink(hue))] {
                        let hex = renderedHex(swatch)
                        let r = Int((hex >> 16) & 0xFF)
                        let g = Int((hex >> 8) & 0xFF)
                        let b = Int(hex & 0xFF)
                        expect(r == g && g == b && r > 0,
                               "OLED \(kind) for \(hue.rawValue) must be pure achromatic monochrome, got 0x\(String(hex, radix: 16))",
                               &problems)
                    }
                }

                // All four Appearance cards (System, Light, Dark, OLED) lay out cleanly across zooms.
                settings.appearancePreference = .oled
                for percent in [90, 100, 140] {
                    InterfaceZoomChecks.withZoom(percent) {
                        let view = SettingsGroups(model: settings, section: .appearance)
                            .frame(width: SettingsLayout.detailMeasure)
                        let host = NSHostingView(rootView: view)
                        let size = host.fittingSize
                        expect(size.width <= SettingsLayout.detailMeasure + 1 && size.height > 200,
                               "OLED Appearance page with 4 cards failed layout at \(percent)% zoom: \(size)",
                               &problems)
                    }
                }
            }

            return problems
        }
    }

    // MARK: - OLED Regressions & macOS 26+ Liquid Glass Icon Compatibility

    /// Converts any `CGImage` (8-bit, 16-bit, or extended float32) into an
    /// explicit 8-bit sRGB RGBA buffer so channel reads are always `0...255`
    /// and never trap on raw floating-point pixel bits.
    private static func srgbPixels(from cg: CGImage) -> (width: Int, height: Int, bytes: [UInt8])? {
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(data: &bytes,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow,
                                  space: space,
                                  bitmapInfo: bitmapInfo.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, bytes)
    }

    private static func srgbPixels(fromPNG data: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return srgbPixels(from: cg)
    }

    @MainActor private static func srgbHex(_ color: Color, dark: Bool, over base: Color) -> UInt32 {
        let renderer = ImageRenderer(content: color
            .frame(width: 4, height: 4)
            .background(base)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 1
        guard let cg = renderer.cgImage,
              let pixels = srgbPixels(from: cg),
              pixels.width > 1, pixels.height > 1 else { return 0xFF00FF }
        let offset = (1 * pixels.width + 1) * 4
        return UInt32(pixels.bytes[offset]) << 16
            | UInt32(pixels.bytes[offset + 1]) << 8
            | UInt32(pixels.bytes[offset + 2])
    }

    private static func oledCategoryIconBadgesKeepHighContrast() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // Token-level verification: onFocus must deliver >= 4.5:1 over every hue in OLED and Dark.
            OLEDAppearanceModel.withOLED(true) {
                let inkHex = srgbHex(Tokens.Colour.onFocus, dark: true, over: .black)
                for hue in WorkTypeHue.allCases {
                    let fillHex = srgbHex(Tokens.Palette.hue(hue), dark: true, over: .black)
                    let ratio = SelfTest.contrastRatio(inkHex, fillHex)
                    expect(ratio >= 4.5,
                           "OLED Tokens.Colour.onFocus on hue.\(hue.rawValue) fell below 4.5:1: \(String(format: "%.2f", ratio)):1",
                           &problems)
                }
            }
            OLEDAppearanceModel.withOLED(false) {
                let darkInkHex = srgbHex(Tokens.Colour.onFocus, dark: true, over: .black)
                for hue in WorkTypeHue.allCases {
                    let fillHex = srgbHex(Tokens.Palette.hue(hue), dark: true, over: .black)
                    let ratio = SelfTest.contrastRatio(darkInkHex, fillHex)
                    expect(ratio >= 4.5,
                           "Dark Tokens.Colour.onFocus on hue.\(hue.rawValue) fell below 4.5:1: \(String(format: "%.2f", ratio)):1",
                           &problems)
                }
            }

            // Render all 4 affected views in OLED mode via real AppKit offscreen snapshots and
            // verify dark glyph pixels appear inside the bright #E0E0E0 badge square
            // (old `.foregroundStyle(.white)` left zero dark pixels inside the badge).
            let suite = "fc-selftest-oled-badges-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.base)
            let store = SessionStore(engine: SelfTest.makeEngine(clock), schedulesTicker: false, now: { clock.value })
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            let blockStart = clock.value
            let blockEnd = clock.value.addingTimeInterval(1_800)
            let xcodeApp = SessionChronologyTree.AppSummary(
                bundleID: "com.apple.dt.Xcode",
                appName: "Xcode",
                purpose: .coding,
                seconds: 1_800,
                windows: [DateInterval(start: blockStart, end: blockEnd)],
                visitCount: 1,
                firstStart: blockStart
            )
            let codingBlock = SessionChronologyTree.CategoryBlock(
                id: "block-coding",
                purpose: .coding,
                start: blockStart,
                end: blockEnd,
                activeSeconds: 1_800,
                apps: [xcodeApp],
                quickHops: [],
                briefSwitchApps: [],
                isBriefCheck: false,
                isPeerBlock: false
            )
            let tree = SessionChronologyTree(
                categories: [.init(purpose: .coding, seconds: 1_800)],
                breakSeconds: 0,
                breakCount: 0,
                nodes: [.block(codingBlock)],
                chapterEntries: [],
                rawBlockCount: 1
            )
            let groups = [AppPurposeGroup(
                purpose: .coding,
                apps: [AppRank(bundleID: "com.apple.dt.Xcode", appName: "Xcode",
                               total: 1_800, share: 1.0, longest: 1_800)]
            )]
            let editor = AppCategoryEditorState()
            editor.edit(AppPurposeCatalog.shared.definition(for: .coding), assigned: [])

            /// Finds every solid `#E0E0E0` square category badge connected component
            /// (`>= 14×14` px, near-square aspect ratio, >= 33% solid fill) inside the
            /// cropped region and verifies its interior contains dark glyph pixels
            /// (`luma <= 0x55`). Unlike a proximity scan, this cannot be fooled by
            /// anti-aliased edges of hollow letters such as 'o' or 'e'.
            func hasDarkGlyphInsideBrightBadge(_ pixels: (width: Int, height: Int, bytes: [UInt8]),
                                               maxXFraction: Double,
                                               maxYFraction: Double) -> Bool {
                let width = max(1, min(pixels.width, Int(Double(pixels.width) * maxXFraction)))
                let height = max(1, min(pixels.height, Int(Double(pixels.height) * maxYFraction)))
                guard width > 14, height > 14 else { return false }

                var luma = [Int](repeating: 0, count: width * height)
                var isBadgeFill = [Bool](repeating: false, count: width * height)
                for y in 0..<height {
                    let rowBase = y * pixels.width * 4
                    let outBase = y * width
                    for x in 0..<width {
                        let off = rowBase + x * 4
                        let r = Int(pixels.bytes[off])
                        let g = Int(pixels.bytes[off + 1])
                        let b = Int(pixels.bytes[off + 2])
                        let chroma = max(abs(r - g), abs(g - b), abs(r - b))
                        let avg = (r + g + b) / 3
                        luma[outBase + x] = avg
                        // Color(white: 0.88) renders at sRGB ~224, distinct from dark-mode
                        // `.primary` text (~216-218) and `.white` (~255).
                        isBadgeFill[outBase + x] = chroma <= 6 && avg >= 221 && avg <= 230
                    }
                }

                var visited = [Bool](repeating: false, count: width * height)
                var queue: [Int] = []
                queue.reserveCapacity(1024)

                for startY in 0..<height {
                    for startX in 0..<width {
                        let startIdx = startY * width + startX
                        guard isBadgeFill[startIdx], !visited[startIdx] else { continue }
                        visited[startIdx] = true
                        queue.removeAll(keepingCapacity: true)
                        queue.append(startIdx)
                        var head = 0
                        var minX = startX, maxX = startX
                        var minY = startY, maxY = startY
                        var area = 0

                        while head < queue.count {
                            let idx = queue[head]
                            head += 1
                            area += 1
                            let x = idx % width
                            let y = idx / width
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            if y > maxY { maxY = y }

                            if x > 0 {
                                let n = idx - 1
                                if isBadgeFill[n] && !visited[n] { visited[n] = true; queue.append(n) }
                            }
                            if x + 1 < width {
                                let n = idx + 1
                                if isBadgeFill[n] && !visited[n] { visited[n] = true; queue.append(n) }
                            }
                            if y > 0 {
                                let n = idx - width
                                if isBadgeFill[n] && !visited[n] { visited[n] = true; queue.append(n) }
                            }
                            if y + 1 < height {
                                let n = idx + width
                                if isBadgeFill[n] && !visited[n] { visited[n] = true; queue.append(n) }
                            }
                        }

                        let bw = maxX - minX + 1
                        let bh = maxY - minY + 1
                        guard bw >= 14, bh >= 14,
                              min(bw, bh) * 3 >= max(bw, bh) * 2,
                              area * 2 >= bw * bh else { continue }

                        // Sample strictly inside the central 50% of the badge square so
                        // rounded-corner background cutouts outside the shape are never counted.
                        let insetX = max(3, bw / 4)
                        let insetY = max(3, bh / 4)
                        guard minX + insetX <= maxX - insetX, minY + insetY <= maxY - insetY else { continue }
                        var darkGlyphPixels = 0
                        for y in (minY + insetY)...(maxY - insetY) {
                            let row = y * width
                            for x in (minX + insetX)...(maxX - insetX) where luma[row + x] <= 0x55 {
                                darkGlyphPixels += 1
                            }
                        }
                        if darkGlyphPixels >= 6 { return true }
                    }
                }
                return false
            }

            OLEDAppearanceModel.withOLED(true) {
                let views: [(String, AnyView, Double, Double)] = [
                    ("SessionSpineTreeView",
                     AnyView(SessionSpineTreeView(
                         tree: tree, store: store, timeColumn: 52, railColumn: 16,
                         showsTimes: true, isHistory: false, continuesOuterSpine: false,
                         state: SessionTreeState()
                     )
                     .frame(width: 420)
                     .background(StoryStyle.canvas)
                     .environment(\.colorScheme, .dark)),
                     0.60, 1.0),
                    ("StoryAppGroups",
                     AnyView(StoryAppGroups(groups: groups, store: store)
                         .frame(width: 380)
                         .padding(8)
                         .background(StoryStyle.card)
                         .environment(\.colorScheme, .dark)),
                     0.40, 1.0),
                    ("AppPurposePicker",
                     AnyView(AppPurposePicker(appName: "Xcode", current: .coding,
                                              isYours: false, isBrowser: false, onChoose: { _ in })
                         .background(Tokens.Colour.ground)
                         .environment(\.colorScheme, .dark)),
                     0.30, 1.0),
                    ("AppCategoryEditorForm",
                     AnyView(AppCategoryEditorForm(model: settings, editor: editor,
                                                   availableApps: [], onFinished: {})
                         .frame(width: 480)
                         .padding(8)
                         .background(StoryStyle.well)
                         .environment(\.colorScheme, .dark)),
                     0.30, 0.25),
                ]

                for (name, view, maxXFrac, maxYFrac) in views {
                    if let png = Snapshotter.stillPNG(of: view, appearance: .dark, name: "oled-badge-\(name)"),
                       let pixels = srgbPixels(fromPNG: png) {
                        expect(hasDarkGlyphInsideBrightBadge(pixels, maxXFraction: maxXFrac, maxYFraction: maxYFrac),
                               "\(name) did not render dark high-contrast icon pixels inside its bright OLED category badge",
                               &problems)
                    } else {
                        problems.append("\(name) failed to render in OLED mode")
                    }
                }
            }

            return problems
        }
    }

    private static func oledColourPickersPreserveDistinctSwatchesAndCheckmarks() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            OLEDAppearanceModel.withOLED(true) {
                var swatchHexes: Set<UInt32> = []
                for hue in WorkTypeHue.selectable {
                    let hex = srgbHex(Tokens.Palette.swatchHue(hue), dark: true, over: .black)
                    swatchHexes.insert(hex)
                    let r = Int((hex >> 16) & 0xFF)
                    let g = Int((hex >> 8) & 0xFF)
                    let b = Int(hex & 0xFF)
                    let chroma = max(abs(r - g), abs(g - b), abs(r - b))
                    expect(chroma >= 30,
                           "Tokens.Palette.swatchHue(\(hue.rawValue)) lost chroma in OLED: 0x\(String(hex, radix: 16))",
                           &problems)
                }
                expect(swatchHexes.count == WorkTypeHue.selectable.count,
                       "All \(WorkTypeHue.selectable.count) selectable colour swatches must stay distinct in OLED, got \(swatchHexes.count)",
                       &problems)
            }

            // Selection checkmark ink must achieve >= 3:1 contrast on every hue across Light, Dark, and OLED.
            for (label, dark, oled) in [("Light", false, false), ("Dark", true, false), ("OLED", true, true)] {
                OLEDAppearanceModel.withOLED(oled) {
                    for hue in WorkTypeHue.allCases {
                        let fill = srgbHex(Tokens.Palette.swatchHue(hue), dark: dark, over: dark ? .black : .white)
                        let ink = srgbHex(Tokens.Palette.onSwatch(hue), dark: dark, over: dark ? .black : .white)
                        let ratio = SelfTest.contrastRatio(ink, fill)
                        expect(ratio >= 3.0,
                               "onSwatch(\(hue.rawValue)) contrast fell below 3:1 in \(label): \(String(format: "%.2f", ratio)):1",
                               &problems)
                    }
                }
            }

            // Render both real editors in OLED via real AppKit offscreen snapshots and
            // confirm they show multiple distinct chromatic swatch colours.
            let suite = "fc-selftest-oled-pickers-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })

            let sessionEditor = CategoryEditorState()
            sessionEditor.edit(WorkTypeCatalog.shared.definition(for: .deepWork))

            let appEditor = AppCategoryEditorState()
            appEditor.edit(AppPurposeCatalog.shared.definition(for: .coding), assigned: [])

            func distinctChromaticBuckets(_ pixels: (width: Int, height: Int, bytes: [UInt8])) -> Int {
                var buckets: Set<Int> = []
                for y in stride(from: 0, to: pixels.height, by: 2) {
                    let rowBase = y * pixels.width * 4
                    for x in stride(from: 0, to: pixels.width, by: 2) {
                        let off = rowBase + x * 4
                        let r = Double(pixels.bytes[off]) / 255.0
                        let g = Double(pixels.bytes[off + 1]) / 255.0
                        let b = Double(pixels.bytes[off + 2]) / 255.0
                        let hi = max(r, g, b)
                        let lo = min(r, g, b)
                        let delta = hi - lo
                        guard delta >= 0.18 else { continue }
                        var hue: Double = 0
                        if hi == r {
                            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                        } else if hi == g {
                            hue = (b - r) / delta + 2
                        } else {
                            hue = (r - g) / delta + 4
                        }
                        if hue < 0 { hue += 6 }
                        buckets.insert(Int((hue * 60.0) / 30.0) % 12)
                    }
                }
                return buckets.count
            }

            OLEDAppearanceModel.withOLED(true) {
                let categoryForm = CategoryEditorForm(model: settings, editor: sessionEditor, onFinished: {})
                    .frame(width: 480)
                    .padding(8)
                    .background(StoryStyle.well)
                    .environment(\.colorScheme, .dark)
                let appForm = AppCategoryEditorForm(model: settings, editor: appEditor,
                                                    availableApps: [], onFinished: {})
                    .frame(width: 480)
                    .padding(8)
                    .background(StoryStyle.well)
                    .environment(\.colorScheme, .dark)

                for (name, view) in [("CategoryEditorForm", AnyView(categoryForm)),
                                     ("AppCategoryEditorForm", AnyView(appForm))] {
                    if let png = Snapshotter.stillPNG(of: view, appearance: .dark, name: "oled-picker-\(name)"),
                       let pixels = srgbPixels(fromPNG: png) {
                        let buckets = distinctChromaticBuckets(pixels)
                        expect(buckets >= 6,
                               "\(name) colour picker collapsed swatches in OLED (only \(buckets) distinct hue buckets)",
                               &problems)
                    } else {
                        problems.append("\(name) failed to render colour swatches in OLED")
                    }
                }
            }

            return problems
        }
    }

    private static func redrawnOnInvalidatesAcrossDarkAndOLED() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            InterfaceZoomChecks.withZoom(100) {
                let dark1 = OLEDAppearanceModel.withOLED(false) {
                    RedrawsOn(value: "same", content: EmptyView())
                }
                let dark2 = OLEDAppearanceModel.withOLED(false) {
                    RedrawsOn(value: "same", content: EmptyView())
                }
                let oled1 = OLEDAppearanceModel.withOLED(true) {
                    RedrawsOn(value: "same", content: EmptyView())
                }
                let oled2 = OLEDAppearanceModel.withOLED(true) {
                    RedrawsOn(value: "same", content: EmptyView())
                }

                expect(dark1 == dark2, "Same value and zoom in Dark should stay equal", &problems)
                expect(oled1 == oled2, "Same value and zoom in OLED should stay equal", &problems)
                expect(dark1 != oled1,
                       "RedrawsOn must become unequal when transitioning between Dark and OLED at the same value and zoom",
                       &problems)

                // Verify a wrapped active FilterChip rebuilds with distinct Dark vs OLED colours.
                func chipWrapper(oled: Bool) -> RedrawsOn<String, FilterChip<Image, EmptyView>> {
                    OLEDAppearanceModel.withOLED(oled) {
                        RedrawsOn(
                            value: "deepWork",
                            content: FilterChip(
                                title: "Deep work",
                                isActive: true,
                                tint: Tokens.Palette.workType(.deepWork),
                                ink: StoryStyle.workTypeInk(.deepWork),
                                filterName: "Category filter",
                                clearLabel: "Show all categories",
                                onClear: {},
                                icon: { Image(systemName: "laptopcomputer") },
                                items: { EmptyView() }
                            )
                        )
                    }
                }

                let darkChip = chipWrapper(oled: false)
                let oledChip = chipWrapper(oled: true)
                expect(darkChip != oledChip,
                       "History filter chip wrapped in RedrawsOn must invalidate on Dark <-> OLED transition",
                       &problems)
            }
            return problems
        }
    }

    private static func oledMacActivityScaleRisesMonotonically() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            OLEDAppearanceModel.withOLED(true) {
                let steps: [(String, Color)] = [
                    ("card", StoryStyle.card),
                    ("macInUse", StoryStyle.macInUse),
                    ("macLocked", StoryStyle.macLocked),
                    ("macAsleep", StoryStyle.macAsleep),
                    ("macOff", StoryStyle.macOff),
                ]
                var rendered: [(String, UInt32, Int)] = []
                for (name, color) in steps {
                    let hex = srgbHex(color, dark: true, over: StoryStyle.card)
                    let r = Int((hex >> 16) & 0xFF)
                    let g = Int((hex >> 8) & 0xFF)
                    let b = Int(hex & 0xFF)
                    expect(r == g && g == b,
                           "OLED \(name) must stay strictly achromatic, got 0x\(String(hex, radix: 16))",
                           &problems)
                    rendered.append((name, hex, r))
                }

                for index in 1..<rendered.count {
                    let prev = rendered[index - 1]
                    let curr = rendered[index]
                    expect(curr.2 > prev.2,
                           "OLED Mac-activity scale inverted or flat: \(prev.0)=0x\(String(prev.1, radix: 16)) -> \(curr.0)=0x\(String(curr.1, radix: 16))",
                           &problems)
                    let minContrast: Double = index == 1 ? 1.25 : 1.5
                    let ratio = SelfTest.contrastRatio(curr.1, prev.1)
                    expect(ratio >= minContrast,
                           "OLED Mac-activity step \(prev.0) -> \(curr.0) separation too low: \(String(format: "%.2f", ratio)):1",
                           &problems)
                }
            }

            return problems
        }
    }

    private static func oledChromeBackdropOnPopoverSheetsAndPanels() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []

            // 1. OLEDWindowBackdrop switches window backgroundColor to pitch black in OLED
            // and restores the window's original backgroundColor when OLED turns off.
            for (label, initialColor) in [("standard window", NSColor.windowBackgroundColor),
                                          ("transparent panel", NSColor.clear)] {
                let window = NSPanel(contentRect: NSRect(x: -4_000, y: -4_000, width: 200, height: 140),
                                     styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.backgroundColor = initialColor
                let host = NSHostingView(rootView: Color.clear.background(OLEDWindowBackdrop(isOLED: true)))
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                expect(window.backgroundColor == .black,
                       "OLEDWindowBackdrop did not set pitch-black background on \(label)", &problems)

                host.rootView = Color.clear.background(OLEDWindowBackdrop(isOLED: false))
                host.layoutSubtreeIfNeeded()
                expect(window.backgroundColor == initialColor,
                       "OLEDWindowBackdrop did not restore original background on \(label)", &problems)
                window.contentView = nil
            }

            // 2. Popover, native sheet chrome, and all 3 floating panels install OLEDWindowBackdrop.
            let suite = "fc-selftest-oled-chrome-\(UUID().uuidString)"
            guard let defaults = MemoryDefaults.suite(named: suite) else { return ["no isolated defaults"] }
            defer { MemoryDefaults.remove(named: suite) }

            let clock = TestClock(SelfTest.base)
            let store = SessionStore(engine: SelfTest.makeEngine(clock), schedulesTicker: false, now: { clock.value })
            let persistence = PersistenceStore(defaults: defaults)
            persistence.removeAll()
            let settings = SettingsModel(store: persistence, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let navigation = MainWindowModel()

            func assertHostedOLEDWindowBlack(_ name: String, view: AnyView) {
                let panel = NSPanel(contentRect: NSRect(x: -4_000, y: -4_000, width: 420, height: 420),
                                    styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.backgroundColor = .windowBackgroundColor
                let host = NSHostingView(rootView: view)
                panel.contentView = host
                host.layoutSubtreeIfNeeded()
                expect(panel.backgroundColor == .black,
                       "\(name) did not apply pitch-black OLEDWindowBackdrop to its hosting NSWindow",
                       &problems)
                panel.contentView = nil
            }

            OLEDAppearanceModel.withOLED(true) {
                let popover = PopoverView(store: store, settings: settings, scrolls: false)
                let mainWindow = MainWindowView(store: store, settings: settings, navigation: navigation)
                let activityPanel = ActivityEditorPanelView(
                    store: store, model: ActivityEditorPanelModel(), editor: ActivityEditorState(), onClose: {})
                let categoryPanel = CategoryEditorPanelView(
                    model: settings, panelModel: CategoryEditorPanelModel(), editor: CategoryEditorState(),
                    onClose: {}, onSaved: { _, _ in })

                assertHostedOLEDWindowBlack("PopoverView", view: AnyView(popover))
                assertHostedOLEDWindowBlack("MainWindowView.nativeSheetChrome",
                                            view: AnyView(mainWindow.nativeSheetChrome(Text("Sheet"))))
                assertHostedOLEDWindowBlack("ActivityEditorPanelView", view: AnyView(activityPanel))
                assertHostedOLEDWindowBlack("CategoryEditorPanelView", view: AnyView(categoryPanel))
                #if !MAS_BUILD
                let updatePanel = UpdateCountdownView(
                    version: "1.12.0", state: UpdateCountdownState(), onInstall: {}, onLater: {})
                assertHostedOLEDWindowBlack("UpdateCountdownView", view: AnyView(updatePanel))
                #endif

                // 3. PopoverView in OLED must not draw a sharp 0-radius border line around its outer corners.
                if let png = Snapshotter.stillPNG(of: popover.environment(\.colorScheme, .dark),
                                                  appearance: .dark, name: "oled-popover-corners"),
                   let pixels = srgbPixels(fromPNG: png) {
                    let corners = [
                        (0, 0),
                        (pixels.width - 1, 0),
                        (0, pixels.height - 1),
                        (pixels.width - 1, pixels.height - 1),
                    ]
                    for (x, y) in corners {
                        let off = (y * pixels.width + x) * 4
                        let hex = UInt32(pixels.bytes[off]) << 16
                            | UInt32(pixels.bytes[off + 1]) << 8
                            | UInt32(pixels.bytes[off + 2])
                        expect(hex == 0x000000,
                               "PopoverView OLED outer corner (\(x),\(y)) rendered as 0x\(String(hex, radix: 16)) instead of pure 0x000000 (sharp stroke artifact)",
                               &problems)
                    }
                } else {
                    problems.append("PopoverView failed to render in OLED mode")
                }
            }

            return problems
        }
    }

    private static func macOS26PreservesNativeLiquidGlassAppIcon() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            expect(DaybookAppIcon.shouldSyncApplicationIcon(osMajorVersion: 14),
                   "macOS 14 must keep runtime application icon syncing", &problems)
            expect(DaybookAppIcon.shouldSyncApplicationIcon(osMajorVersion: 15),
                   "macOS 15 must keep runtime application icon syncing", &problems)
            expect(!DaybookAppIcon.shouldSyncApplicationIcon(osMajorVersion: 26),
                   "macOS 26 must skip runtime application icon overwrite for Liquid Glass Assets.car", &problems)
            expect(!DaybookAppIcon.shouldSyncApplicationIcon(osMajorVersion: 27),
                   "macOS 27 must skip runtime application icon overwrite for Liquid Glass Assets.car", &problems)

            if #available(macOS 26, *) {
                expect(DaybookAppIcon.usesNativeAssetCatalogIcon,
                       "usesNativeAssetCatalogIcon must be true on macOS 26+", &problems)
            } else {
                expect(!DaybookAppIcon.usesNativeAssetCatalogIcon,
                       "usesNativeAssetCatalogIcon must be false on macOS 14–15", &problems)
            }

            let app = NSApplication.shared
            defer { app.applicationIconImage = nil }

            let sentinelSize = NSSize(width: 37, height: 37)
            let sentinel = NSImage(size: sentinelSize)
            app.applicationIconImage = sentinel
            _ = DaybookAppIcon.syncApplicationIcon(for: app, usesNativeCatalog: true)
            expect(app.applicationIconImage?.size == sentinelSize,
                   "syncApplicationIcon must not overwrite NSApp.applicationIconImage when using native Assets.car (macOS 26+)",
                   &problems)

            if #available(macOS 26, *) {
                app.applicationIconImage = sentinel
                _ = DaybookAppIcon.syncApplicationIcon(for: app)
                expect(app.applicationIconImage?.size == sentinelSize,
                       "Default syncApplicationIcon on macOS 26+ must leave NSApp.applicationIconImage untouched",
                       &problems)
            }

            // Legacy macOS 14–15 path must still apply the bundled Light/Dark icon image.
            app.applicationIconImage = sentinel
            _ = DaybookAppIcon.syncApplicationIcon(for: app, usesNativeCatalog: false)
            expect(app.applicationIconImage?.size != sentinelSize,
                   "macOS 14–15 fallback syncApplicationIcon must still update NSApp.applicationIconImage",
                   &problems)

            return problems
        }
    }
}
