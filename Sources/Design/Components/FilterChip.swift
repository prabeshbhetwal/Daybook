import SwiftUI

/// A filter as a chip, cut like the bar's Away and Stop. Neutral while it
/// filters nothing; once something is picked it takes that pick's icon and
/// colour, and offers its own × so one filter clears without the other.
///
/// Built as `WorkTypePicker`'s quiet menu is: `.button` menu style over a
/// plain button, so the label draws as written. A borderless menu draws
/// AppKit's blue text instead, whatever the label asks for.
///
/// `items` fill the menu; with `inPopover` they fill a popover under the chip
/// instead, for choices a menu's one column cannot lay out. The popover's
/// content closes itself with `dismiss`.
struct FilterChip<Icon: View, Items: View>: View {
    let title: String
    let isActive: Bool
    /// The wash and outline once active.
    var tint: Color = StoryStyle.action
    /// Text and × once active; a contrast-checked ink where one exists.
    var ink: Color = StoryStyle.action
    /// "App filter": read before the selection.
    let filterName: String
    /// "Show all apps": the ×'s label and tooltip.
    let clearLabel: String
    let onClear: () -> Void
    /// Present `items` in a popover rather than a menu.
    var inPopover = false
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let items: () -> Items
    @StateObject private var popoverShown = BoolBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var height: CGFloat { 32.zoomed }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous) }

    private var isPopoverOpen: Bool { inPopover && popoverShown.value }

    private var label: some View {
        HStack(spacing: Tokens.Space.xs) {
            icon()
                .frame(width: 16.zoomed, height: 16.zoomed)
                .foregroundStyle(isActive || isPopoverOpen
                                 ? AnyShapeStyle(ink)
                                 : AnyShapeStyle(StoryStyle.supportingInk))
            Text(title)
                .font(Tokens.Typography.control)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180.zoomed, alignment: .leading)
                .foregroundStyle(isActive ? AnyShapeStyle(ink) : AnyShapeStyle(.primary))
            if !isActive {
                Image(systemName: "chevron.down")
                    .font(Tokens.Typography.caption)
                    .rotationEffect(.degrees(isPopoverOpen ? 180 : 0))
                    .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                               value: isPopoverOpen)
                    .foregroundStyle(isPopoverOpen
                                     ? AnyShapeStyle(ink)
                                     : AnyShapeStyle(StoryStyle.supportingInk))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, Tokens.Space.m)
        .padding(.trailing, isActive ? Tokens.Space.xs : Tokens.Space.m)
        .frame(height: Self.height)
        .contentShape(shape)
        .contentShape(.focusEffect, shape)
    }

    @ViewBuilder private var trigger: some View {
        if inPopover {
            Button { popoverShown.value.toggle() } label: { label }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
                .accessibilityValue(popoverShown.value ? "Expanded" : "Collapsed")
                .popover(isPresented: Binding(get: { popoverShown.value },
                                              set: { popoverShown.value = $0 }),
                         arrowEdge: .bottom) {
                    items()
                        .zoomRoot()
                        .onExitCommand { popoverShown.value = false }
                }
        } else {
            Menu { items() } label: {
                label.hoverHighlight(cornerRadius: Tokens.Radius.nested)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    var body: some View {
        let highlighted = isActive || isPopoverOpen
        HStack(spacing: 0) {
            trigger
                .fixedSize()
                .help(isActive ? "\(title) · Change \(filterName.lowercased())" : filterName)
                .accessibilityLabel("\(filterName), selected \(title)")
            if isActive {
                let clearShape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(ink)
                        .frame(width: AccessibilityMetrics.minimumTargetSize, height: Self.height)
                        .contentShape(clearShape)
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
                .transition(Tokens.Motion.transition(.opacity, reduceMotion: reduceMotion))
            }
        }
        .background(isActive
                    ? AnyShapeStyle(tint.opacity(0.12))
                    : isPopoverOpen
                        ? AnyShapeStyle(tint.opacity(0.08))
                        : AnyShapeStyle(Tokens.Colour.elevated),
                    in: shape)
        .overlay(shape.strokeBorder(highlighted ? tint.opacity(0.35) : Tokens.Colour.line))
        .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                   value: highlighted)
        .fixedSize()
    }
}
