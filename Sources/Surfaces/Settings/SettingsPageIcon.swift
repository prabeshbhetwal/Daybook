import SwiftUI

/// S06 (*Precision Line*) monochrome duotone palette calibrated for Daybook's
/// Light (`#F6F5F3` / `#FFFFFF`), Dark (`#232325` / `#2C2C2E`), and pitch-black
/// OLED (`#000000`) surfaces. Zero chromatic tint in any mode.
enum SettingsIconPalette {
    static let idleInk = Color(lightHex: 0x5E6169, darkHex: 0x9A9EA8)
    static let activeInk = Color(lightHex: 0x1D1D1F, darkHex: 0xF5F5F7)

    static func stroke(isActive: Bool, oled: Bool = OLEDAppearanceModel.shared.isOLED) -> Color {
        if oled {
            return isActive ? Color(white: 0.94) : Color(white: 0.54)
        }
        return isActive ? activeInk : idleInk
    }

    static func duotoneFill(isActive: Bool, dark: Bool,
                            oled: Bool = OLEDAppearanceModel.shared.isOLED) -> Color {
        if oled {
            return Color.white.opacity(isActive ? 0.14 : 0.06)
        }
        let opacity: Double
        if isActive {
            opacity = dark ? 0.22 : 0.14
        } else {
            opacity = dark ? 0.13 : 0.10
        }
        return stroke(isActive: isActive, oled: false).opacity(opacity)
    }
}

/// Borderless dual-layer architectural vector icons (S06 Precision Line) for all
/// sixteen Settings pages, rendered on a 24×24 optical coordinate grid so every
/// curve stays razor-crisp across Light, Dark, and OLED modes and Interface Zoom.
struct SettingsPageVectorGlyph: View {
    @Environment(\.colorScheme) private var colorScheme
    let page: SettingsPage
    let dimension: CGFloat
    let isActive: Bool

    var body: some View {
        let isOLED = OLEDAppearanceModel.shared.isOLED
        let isDark = colorScheme == .dark || isOLED
        let strokeColor = SettingsIconPalette.stroke(isActive: isActive, oled: isOLED)
        let fillColor = SettingsIconPalette.duotoneFill(isActive: isActive, dark: isDark, oled: isOLED)
        let unitStroke: CGFloat = isActive ? 1.88 : 1.72

        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let scale = side / 24.0
            let ox = (canvasSize.width - side) / 2.0
            let oy = (canvasSize.height - side) / 2.0

            var drawing = context
            drawing.translateBy(x: ox, y: oy)
            drawing.scaleBy(x: scale, y: scale)

            let layers = Self.layers(for: page)
            if !layers.fill.isEmpty {
                drawing.fill(layers.fill, with: .color(fillColor))
            }
            if !layers.stroke.isEmpty {
                let unitStyle = StrokeStyle(lineWidth: unitStroke, lineCap: .round, lineJoin: .round)
                drawing.stroke(layers.stroke, with: .color(strokeColor), style: unitStyle)
            }
            if !layers.solid.isEmpty {
                drawing.fill(layers.solid, with: .color(strokeColor))
            }
        }
        .frame(width: dimension, height: dimension)
        .accessibilityHidden(true)
    }

    struct VectorLayers {
        var fill = Path()
        var stroke = Path()
        var solid = Path()
    }

    /// Exposed internally for automated verification of all 16 page glyphs.
    static func layers(for page: SettingsPage) -> VectorLayers {
        var out = VectorLayers()
        switch page {
        case .general:
            addCircle(&out.fill, 12, 12, 3.2)
            addLine(&out.stroke, 12, 3.2, 12, 5.3)
            addLine(&out.stroke, 12, 18.7, 12, 20.8)
            addLine(&out.stroke, 3.2, 12, 5.3, 12)
            addLine(&out.stroke, 18.7, 12, 20.8, 12)
            addLine(&out.stroke, 5.8, 5.8, 7.3, 7.3)
            addLine(&out.stroke, 16.7, 16.7, 18.2, 18.2)
            addLine(&out.stroke, 18.2, 5.8, 16.7, 7.3)
            addLine(&out.stroke, 7.3, 16.7, 5.8, 18.2)
            addCircle(&out.stroke, 12, 12, 5.3)
            addCircle(&out.solid, 12, 12, 1.8)

        case .appearance:
            // Right half optical aperture fill.
            out.fill.move(to: pt(12, 4.2))
            out.fill.addArc(center: pt(12, 12), radius: 7.8,
                            startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            out.fill.closeSubpath()
            addCircle(&out.stroke, 12, 12, 7.8)
            addLine(&out.stroke, 12, 4.2, 12, 19.8)
            out.stroke.move(to: pt(14.8, 8.6))
            out.stroke.addArc(center: pt(14.8, 12), radius: 3.4,
                              startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            addCircle(&out.solid, 8.6, 12, 1.4)

        case .story:
            addRoundedRect(&out.fill, 4.5, 4.5, 15, 15, 3)
            addRoundedRect(&out.stroke, 4.5, 4.5, 15, 15, 3)
            addLine(&out.stroke, 8.5, 7.6, 8.5, 16.4)
            addLine(&out.stroke, 11.6, 9.2, 16.3, 9.2)
            addLine(&out.stroke, 11.6, 12.2, 15.0, 12.2)
            addLine(&out.stroke, 11.6, 15.1, 15.7, 15.1)
            addCircle(&out.solid, 8.5, 9.2, 1.15)
            addCircle(&out.solid, 8.5, 14.5, 1.15)

        case .keyboard:
            out.fill.addRect(box(8.8, 8.8, 6.4, 6.4))
            // Optical macOS Command ⌘ path with four 270° corner loops.
            out.stroke.move(to: pt(8.8, 8.8))
            out.stroke.addLine(to: pt(8.8, 6.6))
            out.stroke.addArc(center: pt(6.6, 6.6), radius: 2.2,
                              startAngle: .degrees(0), endAngle: .degrees(90), clockwise: true)
            out.stroke.addLine(to: pt(17.4, 8.8))
            out.stroke.addArc(center: pt(17.4, 6.6), radius: 2.2,
                              startAngle: .degrees(90), endAngle: .degrees(180), clockwise: true)
            out.stroke.addLine(to: pt(15.2, 17.4))
            out.stroke.addArc(center: pt(17.4, 17.4), radius: 2.2,
                              startAngle: .degrees(180), endAngle: .degrees(270), clockwise: true)
            out.stroke.addLine(to: pt(6.6, 15.2))
            out.stroke.addArc(center: pt(6.6, 17.4), radius: 2.2,
                              startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: true)
            out.stroke.closeSubpath()

        case .haptics:
            addRoundedRect(&out.fill, 9.6, 7.5, 4.8, 9, 2.4)
            addRoundedRect(&out.stroke, 9.6, 7.5, 4.8, 9, 2.4)
            // Symmetric concentric tactile pulse waves left and right.
            out.stroke.move(to: pt(6.7, 8.4))
            out.stroke.addQuadCurve(to: pt(6.7, 15.6), control: pt(4.6, 12.0))
            out.stroke.move(to: pt(4.3, 6.2))
            out.stroke.addQuadCurve(to: pt(4.3, 17.8), control: pt(1.5, 12.0))
            out.stroke.move(to: pt(17.3, 8.4))
            out.stroke.addQuadCurve(to: pt(17.3, 15.6), control: pt(19.4, 12.0))
            out.stroke.move(to: pt(19.7, 6.2))
            out.stroke.addQuadCurve(to: pt(19.7, 17.8), control: pt(22.5, 12.0))

        case .sessions:
            addCircle(&out.fill, 12, 12, 4.6)
            out.stroke.addArc(center: pt(12, 12), radius: 7.7,
                              startAngle: .degrees(-90), endAngle: .degrees(206), clockwise: false)
            addLine(&out.stroke, 12, 4.3, 12, 7.4)
            addCircle(&out.solid, 12, 12, 2.3)

        case .categories:
            let tag = tagPath()
            out.fill.addPath(tag)
            out.stroke.addPath(tag)
            addCircle(&out.solid, 8.6, 8.6, 1.25)

        case .appCategories:
            addRoundedRect(&out.fill, 4.5, 4.5, 6.2, 6.2, 1.8)
            addRoundedRect(&out.fill, 13.3, 13.3, 6.2, 6.2, 1.8)
            addRoundedRect(&out.stroke, 4.5, 4.5, 6.2, 6.2, 1.8)
            addRoundedRect(&out.stroke, 4.5, 13.3, 6.2, 6.2, 1.8)
            addRoundedRect(&out.stroke, 13.3, 13.3, 6.2, 6.2, 1.8)
            var focal = Path()
            addRoundedRect(&focal, -2.4, -2.4, 4.8, 4.8, 1.2)
            let transform = CGAffineTransform(translationX: 16.5, y: 7.5)
                .rotated(by: .pi / 4.0)
            out.stroke.addPath(focal.applying(transform))

        case .automation:
            let bolt = boltPath()
            out.fill.addPath(bolt)
            out.stroke.addPath(bolt)

        case .away:
            let moon = crescentPath()
            out.fill.addPath(moon)
            out.stroke.addPath(moon)
            addCircle(&out.solid, 16.4, 6.6, 1.05)
            addCircle(&out.solid, 19.1, 9.4, 0.85)

        case .breaks:
            let cup = cupBodyPath()
            out.fill.addPath(cup)
            out.stroke.addPath(cup)
            out.stroke.move(to: pt(15.4, 11.8))
            out.stroke.addLine(to: pt(17.3, 11.8))
            out.stroke.addArc(center: pt(17.3, 13.9), radius: 2.1,
                              startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            out.stroke.addLine(to: pt(15.4, 16.0))
            // Two calm rising steam wisps.
            out.stroke.move(to: pt(8.5, 7.6))
            out.stroke.addCurve(to: pt(9.4, 5.0), control1: pt(8.5, 6.5), control2: pt(9.4, 6.1))
            out.stroke.move(to: pt(12.0, 7.6))
            out.stroke.addCurve(to: pt(12.9, 5.0), control1: pt(12.0, 6.5), control2: pt(12.9, 6.1))

        case .pomodoro:
            out.fill.move(to: pt(12, 13.1))
            out.fill.addLine(to: pt(12, 7.6))
            out.fill.addArc(center: pt(12, 13.1), radius: 5.5,
                            startAngle: .degrees(-90), endAngle: .degrees(-14), clockwise: false)
            out.fill.closeSubpath()
            addCircle(&out.stroke, 12, 13.1, 6.6)
            addLine(&out.stroke, 9.6, 3.8, 14.4, 3.8)
            addLine(&out.stroke, 12, 3.8, 12, 6.5)
            addLine(&out.stroke, 12, 13.1, 12, 9.3)
            addLine(&out.stroke, 12, 13.1, 14.9, 14.7)
            addCircle(&out.solid, 12, 13.1, 1.15)

        case .aiAgents:
            let bigStar = sparklePath(cx: 10.4, cy: 10.4, radius: 6.2)
            out.fill.addPath(bigStar)
            out.stroke.addPath(bigStar)
            out.solid.addPath(sparklePath(cx: 17.8, cy: 17.0, radius: 2.7))

        case .permissions:
            let handFill = privacyHandFillPath()
            out.fill.addPath(handFill)
            out.stroke.addPath(privacyHandStrokePath())

        case .privacy:
            let shield = shieldPath()
            out.fill.addPath(shield)
            out.stroke.addPath(shield)
            addCircle(&out.solid, 12, 11.1, 1.5)
            addLine(&out.stroke, 12, 12.4, 12, 14.7)

        case .about:
            addCircle(&out.fill, 12, 12, 7.7)
            addCircle(&out.stroke, 12, 12, 7.7)
            addLine(&out.stroke, 12, 11.3, 12, 15.7)
            addCircle(&out.solid, 12, 8.2, 1.15)
        }
        return out
    }

    // MARK: - 24×24 Path Primitives

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: w, height: h))
    }

    private static func addCircle(_ path: inout Path, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
        path.addEllipse(in: box(cx - r, cy - r, r * 2, r * 2))
    }

    private static func addLine(_ path: inout Path, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        path.move(to: pt(x1, y1))
        path.addLine(to: pt(x2, y2))
    }

    private static func addRoundedRect(_ path: inout Path,
                                       _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
        path.addRoundedRect(in: box(x, y, w, h), cornerSize: CGSize(width: r, height: r), style: .continuous)
    }

    private static func tagPath() -> Path {
        var p = Path()
        p.move(to: pt(4.8, 11.5))
        p.addLine(to: pt(4.8, 6.6))
        p.addQuadCurve(to: pt(6.6, 4.8), control: pt(4.8, 4.8))
        p.addLine(to: pt(11.5, 4.8))
        p.addLine(to: pt(18.6, 11.9))
        p.addQuadCurve(to: pt(18.6, 14.3), control: pt(19.8, 13.1))
        p.addLine(to: pt(14.3, 18.6))
        p.addQuadCurve(to: pt(11.9, 18.6), control: pt(13.1, 19.8))
        p.closeSubpath()
        return p
    }

    private static func boltPath() -> Path {
        var p = Path()
        p.move(to: pt(13.0, 3.8))
        p.addLine(to: pt(6.8, 12.6))
        p.addLine(to: pt(11.5, 12.6))
        p.addLine(to: pt(10.8, 20.2))
        p.addLine(to: pt(17.4, 11.4))
        p.addLine(to: pt(12.7, 11.4))
        p.closeSubpath()
        return p
    }

    private static func crescentPath() -> Path {
        var p = Path()
        // Outer arc from ~1 o'clock clockwise around to ~4 o'clock, then inner hollow arc back.
        let r: CGFloat = 6.9
        p.move(to: pt(10.4, 5.5))
        p.addArc(center: pt(12.0, 12.2), radius: r,
                 startAngle: .degrees(-104), endAngle: .degrees(24), clockwise: true)
        p.addQuadCurve(to: pt(10.4, 5.5), control: pt(10.2, 13.6))
        p.closeSubpath()
        return p
    }

    private static func cupBodyPath() -> Path {
        var p = Path()
        p.move(to: pt(5.2, 10.6))
        p.addLine(to: pt(15.4, 10.6))
        p.addLine(to: pt(15.4, 15.2))
        p.addArc(center: pt(11.0, 15.2), radius: 4.4,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: pt(9.6, 19.6))
        p.addArc(center: pt(9.6, 15.2), radius: 4.4,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.closeSubpath()
        return p
    }

    private static func sparklePath(cx: CGFloat, cy: CGFloat, radius: CGFloat) -> Path {
        let ctrl = radius * 0.24
        var p = Path()
        p.move(to: pt(cx, cy - radius))
        p.addQuadCurve(to: pt(cx + radius, cy), control: pt(cx + ctrl, cy - ctrl))
        p.addQuadCurve(to: pt(cx, cy + radius), control: pt(cx + ctrl, cy + ctrl))
        p.addQuadCurve(to: pt(cx - radius, cy), control: pt(cx - ctrl, cy + ctrl))
        p.addQuadCurve(to: pt(cx, cy - radius), control: pt(cx - ctrl, cy - ctrl))
        p.closeSubpath()
        return p
    }

    private static func privacyHandFillPath() -> Path {
        var p = Path()
        p.move(to: pt(7.6, 13.4))
        p.addLine(to: pt(7.6, 8.0))
        p.addArc(center: pt(8.75, 8.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(9.9, 6.0))
        p.addArc(center: pt(11.05, 6.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(12.2, 7.0))
        p.addArc(center: pt(13.35, 7.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(14.5, 9.2))
        p.addArc(center: pt(15.65, 9.2), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(16.8, 14.6))
        p.addCurve(to: pt(11.8, 19.8), control1: pt(16.8, 17.7), control2: pt(14.7, 19.8))
        p.addLine(to: pt(10.9, 19.8))
        p.addCurve(to: pt(5.8, 15.5), control1: pt(8.4, 19.8), control2: pt(6.5, 18.1))
        p.addLine(to: pt(5.1, 13.1))
        p.addQuadCurve(to: pt(7.1, 12.2), control: pt(5.6, 11.4))
        p.closeSubpath()
        return p
    }

    private static func privacyHandStrokePath() -> Path {
        var p = Path()
        // Index finger
        p.move(to: pt(7.6, 13.4))
        p.addLine(to: pt(7.6, 8.0))
        p.addArc(center: pt(8.75, 8.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(9.9, 11.2))
        // Middle finger
        p.move(to: pt(9.9, 11.2))
        p.addLine(to: pt(9.9, 6.0))
        p.addArc(center: pt(11.05, 6.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(12.2, 11.2))
        // Ring finger
        p.move(to: pt(12.2, 11.2))
        p.addLine(to: pt(12.2, 7.0))
        p.addArc(center: pt(13.35, 7.0), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(14.5, 11.8))
        // Pinky + outer palm + thumb contour
        p.move(to: pt(14.5, 11.8))
        p.addLine(to: pt(14.5, 9.2))
        p.addArc(center: pt(15.65, 9.2), radius: 1.15,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(16.8, 14.6))
        p.addCurve(to: pt(11.8, 19.8), control1: pt(16.8, 17.7), control2: pt(14.7, 19.8))
        p.addLine(to: pt(10.9, 19.8))
        p.addCurve(to: pt(5.8, 15.5), control1: pt(8.4, 19.8), control2: pt(6.5, 18.1))
        p.addLine(to: pt(5.1, 13.1))
        p.addQuadCurve(to: pt(7.1, 12.2), control: pt(5.6, 11.4))
        p.addLine(to: pt(7.6, 13.4))
        return p
    }

    private static func shieldPath() -> Path {
        var p = Path()
        p.move(to: pt(12.0, 3.8))
        p.addLine(to: pt(5.2, 6.5))
        p.addLine(to: pt(5.2, 11.6))
        p.addCurve(to: pt(12.0, 20.2), control1: pt(5.2, 15.8), control2: pt(8.1, 18.9))
        p.addCurve(to: pt(18.8, 11.6), control1: pt(15.9, 18.9), control2: pt(18.8, 15.8))
        p.addLine(to: pt(18.8, 6.5))
        p.closeSubpath()
        return p
    }
}
