import SwiftUI

/// One kind of work in an open card's editor. The current kind is marked by a
/// tick and an edge as well as its tint, in the darker ink that reads on it,
/// and stays at full strength: `.disabled` drew the answer already chosen as
/// the faintest one in the row. Pressing it does nothing.
struct SessionCategoryChip: View {
    let type: WorkType
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        Button {
            if !isCurrent { choose() }
        } label: {
            Label(type.displayName, systemImage: isCurrent ? "checkmark" : type.symbolName)
                .font(Tokens.Typography.caption)
                .padding(.horizontal, Tokens.Space.s)
                .padding(.vertical, Tokens.Space.xs)
                .background(isCurrent ? Tokens.Palette.workType(type).opacity(0.18) : Tokens.Colour.elevated,
                            in: Capsule())
                .overlay {
                    if isCurrent {
                        Capsule().strokeBorder(Tokens.Palette.workType(type).opacity(0.45), lineWidth: 1)
                    }
                }
                .foregroundStyle(isCurrent ? AnyShapeStyle(StoryStyle.workTypeInk(type))
                                           : AnyShapeStyle(StoryStyle.supportingInk))
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
        .help(isCurrent ? "Current category: \(type.displayName)" : "Record this as \(type.displayName)")
        .accessibilityLabel(isCurrent ? type.displayName : "Record this as \(type.displayName)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
