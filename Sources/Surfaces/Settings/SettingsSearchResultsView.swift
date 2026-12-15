import SwiftUI

/// Hybrid Smart Search results surface combining:
/// 1. Ranked instant-jump hits (click or Return jumps to that page and pulse-highlights the panel)
/// 2. Live inline matching Settings panels directly below so switches can be toggled on the spot.
struct SettingsSearchResultsView: View {
    @ObservedObject var model: SettingsModel
    let query: String
    let hits: [SettingsSearchHit]
    let selectedHitIndex: Int
    let onJump: (SettingsSearchHit) -> Void
    let onClear: () -> Void

    private var topHits: [SettingsSearchHit] {
        Array(hits.prefix(6))
    }

    private var matchingSections: [SettingsSection] {
        var seen = Set<SettingsSection>()
        var result: [SettingsSection] = []
        for hit in hits where seen.insert(hit.entry.section).inserted {
            result.append(hit.entry.section)
        }
        return Array(result.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.l) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.m) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text("Search results")
                        .font(Tokens.Typography.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(hits.count == 1
                         ? "1 matching setting for “\(query)”"
                         : "\(hits.count) matching settings for “\(query)”")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: Tokens.Space.s)
                Button("Clear Search", action: onClear)
                    .buttonStyle(.bordered)
            }

            Divider()

            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("Top matches")
                    .font(Tokens.Typography.settingsHeading)
                    .padding(.horizontal, Tokens.Space.xs)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(topHits.enumerated()), id: \.element.id) { index, hit in
                        if index > 0 { Divider() }
                        jumpRow(hit, isSelected: index == selectedHitIndex)
                    }
                }
                .padding(.vertical, Tokens.Space.xs)
                .background(StoryStyle.well,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.panel, style: .continuous)
                        .strokeBorder(Tokens.Colour.line, lineWidth: 1)
                )
            }

            if !matchingSections.isEmpty {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    Text("Live settings")
                        .font(Tokens.Typography.settingsHeading)
                        .padding(.horizontal, Tokens.Space.xs)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(matchingSections) { section in
                        VStack(alignment: .leading, spacing: Tokens.Space.s) {
                            let page = SettingsPage(section: section)
                            HStack(spacing: Tokens.Space.xs) {
                                SettingsPageIconTile(page: page, size: .mini)
                                Text(page.title)
                                    .font(Tokens.Typography.groupLabel)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                Spacer(minLength: Tokens.Space.s)
                                Button("Open \(page.title)") {
                                    if let first = hits.first(where: { $0.entry.section == section }) {
                                        onJump(first)
                                    }
                                }
                                .buttonStyle(StoryLinkStyle())
                            }
                            .padding(.horizontal, Tokens.Space.xs)

                            SettingsGroups(model: model, section: section)
                        }
                    }
                }
            }
        }
    }

    private func jumpRow(_ hit: SettingsSearchHit, isSelected: Bool) -> some View {
        Button { onJump(hit) } label: {
            HStack(spacing: Tokens.Space.s) {
                SettingsPageIconTile(page: hit.entry.page, size: .result, isActive: isSelected)
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(hit.entry.title)
                        .font(Tokens.Typography.settingsRow)
                    Text(hit.entry.subtitle)
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s)
                Text(hit.entry.page.title)
                    .font(Tokens.Typography.pill)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.horizontal, Tokens.Space.s)
                    .padding(.vertical, 3.zoomed)
                    .background(Tokens.Colour.surface, in: Capsule())
                Image(systemName: "chevron.right")
                    .font(Tokens.Typography.micro)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Tokens.Space.m)
            .padding(.vertical, Tokens.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Tokens.Colour.focus.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(hit.entry.title), in \(hit.entry.page.title)")
        .accessibilityHint("Opens \(hit.entry.page.title) and highlights \(hit.entry.panelTitle)")
    }
}
