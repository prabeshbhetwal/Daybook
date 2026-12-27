import SwiftUI

/// The mark that tells one part of a split bar from another when Differentiate
/// Without Colour is on. The bar segment and its legend key take the same one:
/// the first part is left solid, the next four are striped.
struct PartPattern: Shape {
    let kind: Int
    /// The gap between stripes.
    let step: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard kind % 5 != 0, step > 0 else { return path }
        switch kind % 5 {
        case 1:
            for x in stride(from: rect.minX + step / 2, to: rect.maxX, by: step) {
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
        case 2, 3:
            let rising = kind % 5 == 2
            for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: step) {
                path.move(to: CGPoint(x: x, y: rising ? rect.maxY : rect.minY))
                path.addLine(to: CGPoint(x: x + rect.height, y: rising ? rect.minY : rect.maxY))
            }
        default:
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
        return path
    }
}

private struct PartPatternModifier: ViewModifier {
    let kind: Int
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func body(content: Content) -> some View {
        content.overlay {
            if differentiate {
                PartPattern(kind: kind, step: 4.zoomed)
                    .stroke(StoryStyle.card, lineWidth: 1.5.zoomed)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Marks the `kind`th part of a split bar, or its legend key. Clip to the
    /// part's own shape after it.
    func partPattern(_ kind: Int) -> some View {
        modifier(PartPatternModifier(kind: kind))
    }
}
