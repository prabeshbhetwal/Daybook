import SwiftUI

/// Reference-specific measures for the Story shell. Operational surfaces keep
/// their established controls; Story has one warm canvas and a quiet rail.
enum StoryStyle {
    static var canvas: Color {
        OLEDAppearanceModel.shared.isOLED ? .black : Color(lightHex: 0xFBFAF8, darkHex: 0x1D1D1F)
    }
    static var rail: Color {
        OLEDAppearanceModel.shared.isOLED ? .black : Color(lightHex: 0xF6F5F3, darkHex: 0x232325)
    }
    static var card: Color {
        OLEDAppearanceModel.shared.isOLED
            ? Color(nsColor: NSColor(hex: 0x060606))
            : Color(lightHex: 0xFFFFFF, darkHex: 0x2C2C2E)
    }
    static var well: Color {
        OLEDAppearanceModel.shared.isOLED
            ? Color(nsColor: NSColor(hex: 0x0B0B0B))
            : Color(lightHex: 0xF0EFED, darkHex: 0x343437)
    }
    /// Focus figures and states share the one action ink: an indigo beside
    /// the blue read as a second accent.
    static var focus: Color { action }
    /// Links and text actions. The light value is a shade under Apple's
    /// #0071E3, which fell to 4.1:1 on the well and the rail.
    static var action: Color { Tokens.Colour.focus }
    /// Supporting text that has to be read, and the symbols beside it: a role
    /// under a label, a footer, a placeholder, a state not reached yet.
    /// `.secondary` is 3.8:1 on the light surfaces, under the 4.5:1 text
    /// needs; this is the primary ink at 75%, 5.3:1 or better in the rendered
    /// pixels of caption and body text on every surface and wash, in both
    /// appearances (SupportingInkChecks).
    static var supportingInk: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.56) : Color.primary.opacity(0.75)
    }
    static var successInk: Color {
        OLEDAppearanceModel.shared.isOLED ? Color(white: 0.90) : Color(lightHex: 0x087C3B, darkHex: 0x73D79A)
    }
    /// Warning text and glyphs. System orange stays for tints and borders;
    /// as text it was 2:1 in light mode. This is Apple's high-contrast orange.
    static var attentionInk: Color {
        OLEDAppearanceModel.shared.isOLED ? Color(white: 0.84) : Color(lightHex: 0xC93400, darkHex: 0xFF9F0A)
    }
    static var successWash: Color {
        OLEDAppearanceModel.shared.isOLED ? .black : Color(lightHex: 0xEFF8EF, darkHex: 0x25352B)
    }
    /// The Mac's states inside a hole in the day. Each step further from the
    /// desk is more ink: darker in light appearance, lighter in dark and OLED.
    static var macLocked: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.32) : Color(lightHex: 0x9C9CA5, darkHex: 0x636369)
    }
    static var macAsleep: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.54) : Color(lightHex: 0x6C6C75, darkHex: 0x98989F)
    }
    static var macOff: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.80) : Color(lightHex: 0x3A3A3C, darkHex: 0xD1D1D6)
    }
    /// The stripes of time no event explains.
    static var macHatch: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.24) : Color(lightHex: 0xC4C4CC, darkHex: 0x5A5A5E)
    }
    /// The Mac in use, on the day's Mac bar: the step nearest the desk, so
    /// the least ink, yet still a track against the card in dark and OLED.
    static var macInUse: Color {
        OLEDAppearanceModel.shared.isOLED ? Color.white.opacity(0.14) : Color(lightHex: 0xFFFFFF, darkHex: 0x434347)
    }
    static var line: Color { Color(nsColor: nsLine(oled: OLEDAppearanceModel.shared.isOLED)) }

    static func nsLine(oled: Bool) -> NSColor {
        let strong = NSColor.white.withAlphaComponent(0.50)
        if oled {
            let everyday = NSColor.white.withAlphaComponent(0.065)
            return .paired(light: everyday, dark: everyday, strongLight: strong, strongDark: strong)
        }
        return .paired(light: NSColor.black.withAlphaComponent(0.07),
                       dark: NSColor.white.withAlphaComponent(0.09),
                       strongLight: NSColor.black.withAlphaComponent(0.45),
                       strongDark: strong)
    }
    static var columnInsets: EdgeInsets {
        EdgeInsets(top: 26.zoomed, leading: 30.zoomed, bottom: 34.zoomed, trailing: 30.zoomed)
    }
    static var railInsets: EdgeInsets {
        EdgeInsets(top: 22.zoomed, leading: 14.zoomed, bottom: 30.zoomed, trailing: 14.zoomed)
    }
    static var entryInsets: EdgeInsets {
        EdgeInsets(top: 13.zoomed, leading: 15.zoomed, bottom: 13.zoomed, trailing: 15.zoomed)
    }
    static var tileInsets: EdgeInsets {
        EdgeInsets(top: 15.zoomed, leading: 16.zoomed, bottom: 15.zoomed, trailing: 16.zoomed)
    }
    static var entryRadius: CGFloat { 13.zoomed }
    static var tileRadius: CGFloat { 14.zoomed }
    static var headlineMeasure: CGFloat { 560.zoomed }

    /// Text-weight colour for a category: darker than its swatch in light
    /// mode, lighter in dark, so a name set in it still reads on the canvas.
    static func workTypeInk(_ type: WorkType) -> Color { ink(type.hue) }

    static func ink(_ hue: WorkTypeHue) -> Color {
        if OLEDAppearanceModel.shared.isOLED {
            return hue == .grey ? supportingInk : Color(white: 0.90)
        }
        switch hue {
        case .indigo: return focus
        // Light: 4.6:1 or better on white and the canvas, and on the orange
        // wash the badge (14%) and the active filter chip (12%) lay over
        // them. The previous 0xA35F00 measured 4.47 and 4.38 there, under
        // the 4.5 that text needs.
        case .orange: return Color(lightHex: 0x9B5A00, darkHex: 0xFFC575)
        case .teal: return Color(lightHex: 0x126C7C, darkHex: 0x73D1E2)
        case .pink: return Color(lightHex: 0xB12650, darkHex: 0xFF91AD)
        case .blue: return Color(lightHex: 0x0059B3, darkHex: 0x7DB8FF)
        case .purple: return Color(lightHex: 0x7A2FB5, darkHex: 0xD69BFF)
        case .green: return Color(lightHex: 0x1E7A3A, darkHex: 0x7EDC9A)
        case .yellow: return Color(lightHex: 0x8A6D00, darkHex: 0xFFE070)
        case .red: return Color(lightHex: 0xB3261E, darkHex: 0xFF8A80)
        case .brown: return Color(lightHex: 0x6B5236, darkHex: 0xD3B48F)
        case .grey: return supportingInk
        }
    }

    static func columnInsets(for density: InterfaceDensity) -> EdgeInsets {
        density == .compact
            ? EdgeInsets(top: 20.zoomed, leading: 24.zoomed, bottom: 26.zoomed, trailing: 24.zoomed)
            : columnInsets
    }

    /// The gap between the rail's cards.
    static func railSpacing(for density: InterfaceDensity) -> CGFloat {
        density == .compact ? 8.zoomed : 12.zoomed
    }

    static func railInsets(for density: InterfaceDensity) -> EdgeInsets {
        density == .compact
            ? EdgeInsets(top: 16.zoomed, leading: 12.zoomed, bottom: 24.zoomed, trailing: 12.zoomed)
            : railInsets
    }

    static func entryInsets(for density: InterfaceDensity) -> EdgeInsets {
        density == .compact
            ? EdgeInsets(top: 10.zoomed, leading: 12.zoomed, bottom: 10.zoomed, trailing: 12.zoomed)
            : entryInsets
    }

    static func tileInsets(for density: InterfaceDensity) -> EdgeInsets {
        density == .compact
            ? EdgeInsets(top: 12.zoomed, leading: 14.zoomed, bottom: 12.zoomed, trailing: 14.zoomed)
            : tileInsets
    }
}

/// A text action in the app's own voice: semibold metadata in the action
/// colour, a hover tint, a press that dims. Every in-app link wears this —
/// the chrome's History and Insights, "Show all visits", "Undo", "Retry" —
/// where before half of them were AppKit's borderless text button and half
/// were this, two vocabularies for one kind of thing.
struct StoryLinkStyle: ButtonStyle {
    var tint: Color = StoryStyle.action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Tokens.Typography.label)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(enabled ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary)) // ink: quiet, a disabled control
            .padding(.horizontal, Tokens.Space.s)
            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
            .contentShape(Rectangle())
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
            .hoverHighlight(cornerRadius: Tokens.Radius.control)
            // The padding widens the target and the hover tint, not the
            // layout: the text sits on the edge it is placed at, so a link
            // lines up with the text and cards around it. A link beside
            // another control keeps its gap with the caller's own spacing.
            .padding(.horizontal, -Tokens.Space.s)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(Tokens.Motion.animation(configuration.isPressed ? Tokens.Motion.press
                                                                       : Tokens.Motion.release,
                                               reduceMotion: reduceMotion),
                       value: configuration.isPressed)
    }
}

/// A restrained press treatment, retaining the native Button's keyboard and
/// accessibility behaviour. It never adds motion when Reduce Motion is enabled:
/// the press dims but does not shrink.
struct StoryPressStyle: ButtonStyle {
    /// Rows and text actions that should also tint under the pointer.
    var hovers = false
    var cornerRadius: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let radius = cornerRadius ?? Tokens.Radius.control
        Group {
            if hovers {
                configuration.label.hoverHighlight(cornerRadius: radius)
            } else {
                configuration.label
            }
        }
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: radius, style: .continuous))
        .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.45)
        .scaleEffect(enabled && configuration.isPressed && !reduceMotion ? 0.985 : 1)
        .animation(Tokens.Motion.animation(configuration.isPressed ? Tokens.Motion.press
                                                                   : Tokens.Motion.release,
                                           reduceMotion: reduceMotion),
                   value: configuration.isPressed)
    }
}
