import SwiftUI

/// The system bordered button with its title in the control role, so the words
/// grow with the interface zoom as a pop-up's do. A bordered button left to
/// itself draws its title at the system's own size whatever the zoom.
struct ZoomedBorderedButtonStyle: PrimitiveButtonStyle {
    var prominent = false

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if prominent {
            button(configuration).buttonStyle(.borderedProminent)
        } else {
            button(configuration).buttonStyle(.bordered)
        }
    }

    @MainActor private func button(_ configuration: Configuration) -> some View {
        Button(role: configuration.role, action: { configuration.trigger() }) {
            configuration.label.font(Tokens.Typography.control)
        }
    }
}

extension PrimitiveButtonStyle where Self == ZoomedBorderedButtonStyle {
    static var zoomedBordered: ZoomedBorderedButtonStyle { ZoomedBorderedButtonStyle() }
    static var zoomedBorderedProminent: ZoomedBorderedButtonStyle { ZoomedBorderedButtonStyle(prominent: true) }
}
