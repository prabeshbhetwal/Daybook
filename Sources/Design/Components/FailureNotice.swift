import SwiftUI

/// The one look of something that did not save: a danger title over what
/// happened and what can be done. A lost answer or change is the message
/// people must not miss.
struct FailureNotice: ViewModifier {
    let title: String

    static let fillOpacity = 0.10
    static let borderOpacity = 0.28

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
        VStack(alignment: .leading, spacing: 6.zoomed) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(Tokens.Typography.label)
                .foregroundStyle(Tokens.Colour.danger)
            content
        }
        .padding(Tokens.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colour.danger.opacity(Self.fillOpacity), in: shape)
        .overlay(shape.strokeBorder(Tokens.Colour.danger.opacity(Self.borderOpacity), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension View {
    func failureNotice(_ title: String) -> some View {
        modifier(FailureNotice(title: title))
    }
}
