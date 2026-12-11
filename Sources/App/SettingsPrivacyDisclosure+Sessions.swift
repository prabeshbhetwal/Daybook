import Foundation

/// What a session records of how it began, and the files that remember how the person files things: the
/// README's Privacy section says the same, and each sentence is true of the code (`SessionRecord`,
/// `CategoryCorrections`, `CorrectionsStore`, `LeisureStore`, `DataBackup`).
extension SettingsPrivacyDisclosure {
    var sessionOriginItem: Item {
        Item(
            id: "session-origin",
            lead: "Session origin",
            text: "Each session also records how it began (started by you, by an Activity Rule or by Daybook), "
                + "where its category came from (you, a rule, a choice you made before or Daybook's own default) "
                + "and whether Daybook chose its name.")
    }

    var learningAndAutomaticItems: [Item] {
        [
            Item(
                id: "category-learning",
                lead: "Category learning",
                text: "When you file a finished session under another category, Daybook keeps a small file, "
                    + "corrections.json, with only a pattern fingerprint of that kind of session (its share of "
                    + "time by activity and the two apps with the most time), category names, counts and dates. "
                    + "It is used only to suggest a category, including for the second half of a session that "
                    + "Daybook splits itself. A choice you have not made again for 90 days stops being suggested "
                    + "and is dropped from the file. Backups include the sessions and this file."),
            Item(
                id: "splits-and-merges",
                lead: "Splits and merges",
                text: "Splitting a session or merging it back never changes the time you worked; a part Daybook "
                    + "cannot place is filed as Unsorted, which does not count toward your goals."),
            Item(
                id: "outside-watching",
                lead: "Outside watching",
                text: "With automatic sessions on, watching or listening for 10 minutes or more outside a session "
                    + "is kept in leisure.json (the app and the times only) and shown on the timeline; it never "
                    + "counts as focus or as a break, and backups include it."),
            Item(
                id: "pomodoro-history",
                lead: "Pomodoro rounds",
                text: "Completed and early-stopped Pomodoro rounds are stored locally in pomodoro-log.json "
                    + "(timestamps, preset and active duration only) to summarise Story and History; backups include it.")
        ]
    }

    var sessionOriginDetail: String {
        " " + ([sessionOriginItem] + learningAndAutomaticItems).map(\.text).joined(separator: " ")
    }
}
