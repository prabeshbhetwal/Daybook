import SwiftUI

/// Scalar diagnostics align a short value with their title; a narrative status
/// needs the row's full reading width instead of a compressed trailing column.
enum SettingsReadOnlyRowLayout: Equatable {
    case trailingValue
    case statusBlock

    var usesTrailingValue: Bool { self == .trailingValue }
}

/// The row shapes every Settings group is built from. A row carries a detail
/// line only when its title and control leave something unsaid.
extension SettingsGroups {
    func preferenceRow<Accessory: View>(
        _ title: String,
        detail: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        PreferenceRow(title: title, detail: detail,
                      minHeight: rowMinHeight(hasDetail: detail != nil),
                      accessory: accessory)
    }

    @ViewBuilder
    func readOnlyRow(_ title: String, value: String, detail: String? = nil,
                     valueLayout: SettingsReadOnlyRowLayout = .trailingValue) -> some View {
        switch valueLayout {
        case .trailingValue:
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                    Text(title)
                        .font(Tokens.Typography.settingsRow)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Spacer(minLength: Tokens.Space.m)
                    Text(value)
                        .font(Tokens.Typography.control)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                if let detail { detailText(detail) }
            }
            .frame(minHeight: rowMinHeight(hasDetail: detail != nil))
            .accessibilityElement(children: .combine)
            .accessibilityLabel([title, value, detail].compactMap { $0 }.joined(separator: ", "))

        case .statusBlock:
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(title)
                    .font(Tokens.Typography.settingsRow)
                    .foregroundStyle(StoryStyle.supportingInk)
                Text(value)
                    .font(Tokens.Typography.control)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if let detail { detailText(detail) }
            }
            .frame(minHeight: layout.rowHeight)
            .accessibilityElement(children: .combine)
            .accessibilityLabel([title, value, detail].compactMap { $0 }.joined(separator: ", "))
        }
    }

    /// A switch on the trailing edge, where every other row keeps its
    /// control, as System Settings does. Check boxes on the left and pop-ups on
    /// the right sent the eye down two edges. The title and description are
    /// not part of the switch's target: reading them must not flip it.
    func toggleRow(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> some View {
        preferenceRow(title, detail: detail) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Tokens.Colour.focus)
                .controlSize(Tokens.Zoom.controlSize(.mini))
                .accessibilityHint(detail ?? "")
        }
    }

    /// A system state this app cannot change for you, with the button that
    /// opens the place where you can.
    func systemSettingsRow(_ text: String, button: String,
                           action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
            explanation(text)
            Spacer(minLength: Tokens.Space.s)
            Button(button, action: action)
                .buttonStyle(.zoomedBordered)
                .fixedSize()
        }
    }

    @ViewBuilder var rowDivider: some View {
        if OLEDAppearanceModel.shared.isOLED {
            Rectangle()
                .fill(StoryStyle.line)
                .frame(height: 1)
        } else {
            Divider()
        }
    }

    func explanation(_ text: String) -> some View {
        detailText(text)
    }

    /// A row is sized for a title and one detail line; without the detail
    /// that height left a lone title floating in empty space.
    private func rowMinHeight(hasDetail: Bool) -> CGFloat {
        hasDetail ? layout.rowHeight : layout.rowHeight - Tokens.Space.l
    }

    private func detailText(_ text: String) -> some View {
        SettingsDetailText(text: text)
    }
}

/// A row's explanation, which steps back with a row that is switched off.
struct SettingsDetailText: View {
    let text: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(text)
            .font(Tokens.Typography.body)
            .foregroundStyle(isEnabled ? StoryStyle.supportingInk : Color.secondary) // ink: quiet, a switched-off setting
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A title and its explanation on the left, the control on the trailing edge.
/// A view of its own, so `.disabled` on the row reaches the words as well as
/// the control: a setting that cannot change does not look as if it can.
struct PreferenceRow<Accessory: View>: View {
    let title: String
    var detail: String?
    var minHeight: CGFloat?
    let accessory: Accessory
    @Environment(\.isEnabled) private var isEnabled

    init(title: String, detail: String? = nil, minHeight: CGFloat? = nil,
         @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.detail = detail
        self.minHeight = minHeight
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.m) {
            VStack(alignment: .leading, spacing: 3.zoomed) {
                Text(title)
                    .font(Tokens.Typography.settingsRow)
                    .foregroundStyle(isEnabled ? Color.primary : StoryStyle.supportingInk)
                if let detail { SettingsDetailText(text: detail) }
            }
            Spacer(minLength: Tokens.Space.m)
            // Every control at its own width against the trailing edge, the
            // way System Settings lines them up. A pop-up draws at its widest
            // item whatever frame it is given, so a wider frame centred it and
            // each row's control stood at a different place.
            accessory
                .fixedSize()
        }
        .frame(minHeight: minHeight)
    }
}
