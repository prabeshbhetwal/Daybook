import SwiftUI

/// An opened card's fallback app list, grouped by category: a bar split by
/// category, one summary line, then each category with its apps. App category
/// overrides live in Settings; right-clicking any app jumps there cleanly.
struct StoryAppGroups: View {
    let groups: [AppPurposeGroup]
    let store: SessionStore
    var onManageAppCategory: ((String) -> Void)? = nil

    /// Apps shown under each heading; the rest are counted by the card's
    /// "N more apps · See Full Report".
    static let appsPerGroup = 2

    static func hiddenCount(_ groups: [AppPurposeGroup]) -> Int {
        groups.reduce(0) { $0 + max(0, $1.apps.count - appsPerGroup) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6.zoomed) {
            if groups.count > 1 { AppPurposeBar(groups: groups) }
            if let summary = AppPurposeGroups.summary(groups) {
                Text(summary)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    heading(group)
                    ForEach(group.apps.prefix(Self.appsPerGroup)) { app in
                        StoryAppRow(app: app)
                            .hoverHighlight(cornerRadius: Tokens.Radius.mark)
                            .contextMenu {
                                if let onManageAppCategory {
                                    Button("Change Category in Settings…") {
                                        onManageAppCategory(app.appName)
                                    }
                                }
                            }
                            .accessibilityActions {
                                if let onManageAppCategory {
                                    Button("Change Category in Settings…") {
                                        onManageAppCategory(app.appName)
                                    }
                                }
                            }
                    }
                }
                .padding(.top, Tokens.Space.xs)
            }
        }
    }

    private func heading(_ group: AppPurposeGroup) -> some View {
        HStack(spacing: Tokens.Space.s) {
            Image(systemName: group.purpose.symbolName)
                .font(Tokens.Typography.caption)
                .foregroundStyle(Tokens.Colour.onFocus)
                .frame(width: 20.zoomed, height: 20.zoomed)
                .background(Tokens.Palette.purpose(group.purpose),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.mark))
                .accessibilityHidden(true)
            Text(group.purpose.displayName).font(Tokens.Typography.label)
            Spacer(minLength: Tokens.Space.xs)
            Text(durations: Tokens.preciseDuration(group.total))
                .font(Tokens.Typography.body)
                .monospacedDigit()
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.purpose.displayName), \(Tokens.spent(group.total))")
        .accessibilityAddTraits(.isHeader)
    }
}

/// The stretch split by category, each segment in its category's colour.
/// VoiceOver hears the figures; the bar itself is one element.
struct AppPurposeBar: View {
    let groups: [AppPurposeGroup]

    var body: some View {
        let total = max(1, groups.reduce(0) { $0 + $1.total })
        GeometryReader { geometry in
            let gaps = 2.zoomed * CGFloat(groups.count - 1)
            HStack(spacing: 2.zoomed) {
                ForEach(groups) { group in
                    Rectangle()
                        .fill(Tokens.Palette.purpose(group.purpose))
                        .frame(width: max(2.zoomed, (geometry.size.width - gaps) * group.total / total))
                        .help("\(group.purpose.displayName) · \(Tokens.preciseDuration(group.total))")
                }
            }
        }
        .frame(height: 8.zoomed)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(groups.map { "\($0.purpose.displayName) \(Tokens.spent($0.total))" }
            .joined(separator: ", "))
    }
}
