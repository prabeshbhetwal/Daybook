import SwiftUI

/// Under the category goals: sessions and rules whose name spells a category
/// they are not filed under. One Move files them under it, with Undo.
/// Keep as Is stops the offer until a new session or rule joins.
struct NameCategoryNotice: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: SettingsModel
    @State private var moved: NameCategoryTidyUndo?

    private var offered: NameCategoryTidy? {
        store.nameCategoryTidies(rules: settings.activityRules, on: store.now())
            .first { $0.signature != store.engine.store.nameCategoryKept }
    }

    var body: some View {
        if let moved = moved?.standing(in: store.corrections) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
                Text(moved.sentence)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Undo") { undo(moved) }
                    .buttonStyle(StoryLinkStyle())
                Button("Done") { self.moved = nil }
                    .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
            }
            .accessibilityElement(children: .contain)
        } else if let tidy = offered {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Label {
                    Text(tidy.sentence)
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(Tokens.Palette.workType(tidy.target))
                }
                ChipFlow(spacing: Tokens.Space.s) {
                    Button("Move to \(tidy.target.displayName)") { move(tidy) }
                        .buttonStyle(StoryActionStyle(tint: Tokens.Palette.workType(tidy.target)))
                        .help("Move to \(tidy.target.displayName). Undo puts them back.")
                        .accessibilityHint("Files them under \(tidy.target.displayName). Undo puts them back.")
                    Button("Keep as Is") { store.engine.store.nameCategoryKept = tidy.signature; store.refresh() }
                        .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                        .help("Leave these sessions and rules as they are")
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func move(_ tidy: NameCategoryTidy) {
        let changes = store.fileSessionsUnderTheirNamedCategory(tidy, settings: settings)
        moved = changes.isEmpty ? nil : changes
    }

    private func undo(_ undo: NameCategoryTidyUndo) {
        var remaining = undo
        let saved = store.undoNameCategoryTidy(&remaining, settings: settings)
        moved = remaining.isEmpty ? nil : remaining
        if saved { Announcement.post("Moved items put back") }
    }
}
