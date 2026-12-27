import SwiftUI

private struct HighlightedSettingsPanelKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Panel title briefly pulse-highlighted after jumping from Settings Search.
    var highlightedSettingsPanel: String? {
        get { self[HighlightedSettingsPanelKey.self] }
        set { self[HighlightedSettingsPanelKey.self] = newValue }
    }
}

struct SurfacePanel<Content: View>: View {
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.panelHelp) private var help
    @Environment(\.highlightedSettingsPanel) private var highlightedPanel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String?
    let footnote: String?
    let layoutOverride: InterfaceDensity.Layout?
    let showsHeader: Bool
    @ViewBuilder let content: Content

    init(
        title: String? = nil,
        footnote: String? = nil,
        layout: InterfaceDensity.Layout? = nil,
        showsHeader: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footnote = footnote
        self.layoutOverride = layout
        self.showsHeader = showsHeader
        self.content = content()
    }

    private var layout: InterfaceDensity.Layout {
        layoutOverride ?? density.layout
    }

    private var isHighlighted: Bool {
        guard let title, let highlightedPanel else { return false }
        return title == highlightedPanel
    }

    var body: some View {
        let panel = VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            if let title, showsHeader {
                // Tessera / macOS System Settings style: title and info mark sit
                // cleanly above the grouped form card so rows stay calm inside.
                HStack(alignment: .center, spacing: Tokens.Space.s) {
                    Text(title)
                        .font(Tokens.Typography.settingsHeading)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Tokens.Space.s)
                    if let entries = help[title] {
                        InfoMark(title: title, entries: entries).heldInTitleLine()
                    }
                }
                .padding(.horizontal, Tokens.Space.xs)
                .padding(.bottom, 2.zoomed)
            }
            VStack(alignment: .leading, spacing: layout.sectionSpacing) {
                content
            }
            .padding(layout.insetPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StoryStyle.well,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.panel,
                                             style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
                    .strokeBorder(isHighlighted ? Tokens.Colour.focus : Tokens.Colour.line,
                                  lineWidth: isHighlighted ? 2.zoomed : 1)
            )
            .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                       value: isHighlighted)
            if let footnote {
                Text(footnote)
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Tokens.Space.xs)
                    .padding(.top, 2.zoomed)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transformPreference(PanelHelpEvidenceKey.self) { drawn in
            if let title, showsHeader { drawn[title] = help[title] != nil }
        }

        if let title {
            panel.id(title)
        } else {
            panel
        }
    }
}

struct EmptyState: View {
    let message: String
    let detail: String?
    let icon: String

    init(_ message: String, detail: String? = nil, icon: String = "tray") {
        self.message = message
        self.detail = detail
        self.icon = icon
    }

    var body: some View {
        VStack(spacing: Tokens.Space.s) {
            Image(systemName: icon)
                .font(Tokens.Typography.headline)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            Text(message)
                .font(Tokens.Typography.rowTitle)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Tokens.Space.l)
        .frame(maxWidth: .infinity, minHeight: 96.zoomed)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }
}

struct IntegrityNotice: View {
    let message: String
    /// Worth knowing, with nothing to put right: no warning mark or tint.
    let isInformation: Bool

    init(_ message: String, isInformation: Bool = false) {
        self.message = message
        self.isInformation = isInformation
    }

    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s) {
            Image(systemName: isInformation ? "info.circle" : "exclamationmark.triangle.fill")
                .font(Tokens.Typography.label)
                .foregroundStyle(isInformation ? StoryStyle.supportingInk : StoryStyle.attentionInk)
            Text(message)
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isInformation ? StoryStyle.well : Tokens.Colour.attention.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested,
                                         style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(isInformation ? Tokens.Colour.line : Tokens.Colour.attention.opacity(0.22),
                              lineWidth: 1)
        )
        // One element with one label; without `.ignore` the label sat over
        // the warning glyph and the message, read again beneath it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isInformation ? message : "Integrity notice: \(message)")
    }
}


/// Draws its content only when `value` changes. The store publishes every
/// second while anything is live, and a menu redrawn while it is open loses
/// the item under the pointer: the highlight blinks off each second. A menu
/// is wrapped in one of these, keyed by everything it shows, so it redraws
/// only when that does. Nothing inside may observe the store itself. Both
/// interface zoom and OLED screen mode count as content: the menu's sizes,
/// fonts and colours were read in the parent's body at one setting, and Dark
/// and OLED share `.darkAqua`, so a change of zoom or OLED draws it again.
struct RedrawsOn<Value: Equatable, Content: View>: View, Equatable {
    let value: Value
    let content: Content
    /// The zoom `content` was built at, read where this is made: in the
    /// parent's body, so a change of zoom reaches it.
    let zoom: Int
    /// Whether OLED monochrome was active when `content` was built, read in
    /// the parent's body so Dark ↔ OLED transitions reach it.
    let isOLED: Bool

    init(value: Value, content: Content) {
        self.value = value
        self.content = content
        zoom = ZoomModel.shared.percent
        isOLED = OLEDAppearanceModel.shared.isOLED
    }

    var body: some View { content }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.zoom == rhs.zoom && lhs.isOLED == rhs.isOLED
    }
}

extension View {
    /// See `RedrawsOn`.
    func redrawn<Value: Equatable>(on value: Value) -> some View {
        RedrawsOn(value: value, content: self).equatable()
    }
}
