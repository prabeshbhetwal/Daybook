import SwiftUI

/// The two History selectors use Daybook's zoomed labels and button targets.
struct HistorySegmentedPicker<Option: Hashable>: View {
    let label: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @FocusState private var focused: Option?

    var body: some View {
        HStack(spacing: 2.zoomed) {
            ForEach(options, id: \.self) { option in
                let active = selection == option
                let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
                Button { selection = option } label: {
                    Text(title(option))
                        .font(Tokens.Typography.label)
                        .foregroundStyle(active ? Color.primary : StoryStyle.supportingInk)
                        .fixedSize()
                        .padding(.horizontal, Tokens.Space.m)
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                        .background(active ? Tokens.Colour.surface : Color.clear, in: shape)
                        .overlay { if active { shape.strokeBorder(StoryStyle.line) } }
                        .contentShape(shape)
                }
                .buttonStyle(StoryPressStyle(hovers: true))
                .focused($focused, equals: option)
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
        }
        .padding(3.zoomed)
        .background(Tokens.Colour.elevated, in: RoundedRectangle(cornerRadius: Tokens.Radius.well))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .onMoveCommand { direction in
            guard let focused, let index = options.firstIndex(of: focused) else { return }
            let next: Int
            switch direction {
            case .left: next = index - 1
            case .right: next = index + 1
            default: return
            }
            guard options.indices.contains(next) else { return }
            self.focused = options[next]
            selection = options[next]
        }
    }
}
