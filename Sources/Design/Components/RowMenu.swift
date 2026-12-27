import SwiftUI

/// A Settings pop-up that sizes naturally to the chosen value up to
/// `Tokens.Control.rowMenuLabelWidth`, with a trailing chevron pinned to the
/// right edge like a native macOS System Settings pop-up.
///
/// A menu `Picker` cannot be given a capped width on macOS 27 (it draws at its
/// widest item and centres itself), so a bordered menu button sizes to its
/// label while an inline picker inside still marks the current choice.
///
/// Before macOS 27 a menu button ignores the label's frame, so there the same
/// label sits on a bordered button and the choices open as a native menu over
/// the control (`RowMenuAnchor`).
struct RowMenu<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let items: [RowMenuItem<Value>]
    @State private var anchor = RowMenuAnchor()
    @Environment(\.isEnabled) private var isEnabled

    /// The closed menu shows the chosen item's own text and symbol, so the two
    /// cannot disagree.
    init(_ title: String, selection: Binding<Value>, items: [RowMenuItem<Value>]) {
        self.title = title
        _selection = selection
        self.items = items
    }

    /// A plain list of choices, each named by `label`.
    init(_ title: String, selection: Binding<Value>, options: [Value],
         label: @escaping (Value) -> String) {
        self.init(title, selection: selection, items: options.map { .option($0, label($0)) })
    }

    private var chosen: (text: String, systemImage: String?) {
        for case let .option(value, text, systemImage) in items where value == selection {
            return (text, systemImage)
        }
        return ("", nil)
    }

    var body: some View {
        Group {
            if #available(macOS 27, *) {
                menu
            } else {
                Button { anchor.popUp(items, selected: selection) { selection = $0 } } label: { label }
                    .buttonStyle(.bordered)
                    .background(RowMenuAnchorView(anchor: anchor))
            }
        }
        .fixedSize()
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .contentShape(Rectangle())
        .help(chosen.text.isEmpty ? title : "\(title): \(chosen.text)")
        .accessibilityLabel(title)
        .accessibilityValue(chosen.text)
        .accessibilityHint("Opens a menu of choices")
    }

    private var menu: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(items.indices, id: \.self) { index in
                    switch items[index] {
                    case let .option(value, text, systemImage?):
                        Label(text, systemImage: systemImage).labelStyle(.titleAndIcon).tag(value)
                    case let .option(value, text, nil):
                        Text(text).tag(value)
                    case .divider:
                        Divider()
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .menuIndicator(.hidden)
    }

    private var label: some View {
        HStack(spacing: 0) {
            if let systemImage = chosen.systemImage {
                Image(systemName: systemImage)
                    .padding(.trailing, Tokens.Space.xs)
                    .accessibilityHidden(true)
            }
            Text(chosen.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Tokens.Space.s)
            Image(systemName: "chevron.up.chevron.down")
                .font(Tokens.Typography.micro)
                .foregroundStyle(isEnabled ? StoryStyle.supportingInk : Color.secondary) // ink: quiet, a switched-off setting
                .accessibilityHidden(true)
        }
        // Size naturally to the chosen item like native macOS System Settings
        // pop-ups, capped at `rowMenuLabelWidth` so long items never push rows out.
        .font(Tokens.Typography.control)
        .padding(.horizontal, 2.zoomed)
        .frame(minWidth: 48.zoomed, maxWidth: Tokens.Control.rowMenuLabelWidth, alignment: .leading)
    }
}

/// One line of a `RowMenu`: a choice with its text and optional symbol, or a
/// separator between groups of choices.
enum RowMenuItem<Value: Hashable> {
    case option(Value, String, systemImage: String? = nil)
    case divider
}
