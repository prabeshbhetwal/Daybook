import Foundation

/// Daybook's words about privacy that are said in more than one place.
/// Settings and Ask build from these; the README and the privacy policy quote
/// them, and a self-check fails when a copy drifts.
enum PrivacyWords {
    struct Point: Equatable {
        let id: String
        let lead: String
        /// The whole sentence, as Settings, the README and the policy say it.
        let text: String
        /// The same thing named in a few words, for a sentence that lists them.
        let short: String
    }

    static let backups = Point(
        id: "backups",
        lead: "Backups and exports",
        text: "Backups you turn on or make with Back Up Now, and exports you save, go to iCloud Drive "
            + "or a folder you choose. A synced or network folder carries them further.",
        short: "backups and exports")

    static let personalSync = Point(
        id: "personal-sync",
        lead: "Personal sync",
        text: "Completed sessions are written to a folder you choose each time you confirm a send. "
            + "Notes go only if you include them.",
        short: "personal sync files you send")

    static let teamSummaries = Point(
        id: "team-summaries",
        lead: "Team summaries",
        text: "Your display name, daily totals and session counts are written to a shared folder each "
            + "time you confirm a send. Category names go only if you include them.",
        short: "team summaries you send")

    static let updateCheck = Point(
        id: "update-check",
        lead: "Update check",
        text: "Daybook asks GitHub for the latest version, sending its own version number, and "
            + "downloads updates from there. You can turn the check off.",
        short: "the update check")

    static let dictation = Point(
        id: "dictation",
        lead: "Dictation",
        text: "Uses Apple's speech recognition, which may send the audio to Apple when this Mac "
            + "cannot recognise your language itself.",
        short: "dictation that needs Apple's servers")

    /// Everything that can take something off this Mac in this build. All of it
    /// is optional.
    static var leaving: [Point] {
        #if MAS_BUILD
        return [backups, personalSync, teamSummaries, dictation]
        #else
        return [backups, personalSync, teamSummaries, updateCheck, dictation]
        #endif
    }

    static var leavingSubtitle: String {
        "\(spelled(leaving.count)) things, each optional"
    }

    /// One sentence naming all of them, for Ask.
    static var leavingSentence: String {
        let names = leaving.map(\.short)
        return "\(spelled(names.count)) optional things can leave this Mac: "
            + names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") + "."
    }

    private static func spelled(_ count: Int) -> String {
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven"]
        return words.indices.contains(count) ? words[count] : String(count)
    }

    /// The site signal does not tell a private window from any other.
    static let privateWindows = "Daybook does not tell private windows apart: in an app you tick, "
        + "a private window is read like any other."

    /// The one thing each optional permission beyond dictation is for. Nothing
    /// else in Daybook asks for either.
    static let accessibilityPermission = "The site signal, off by default, asks for Accessibility."
    static let inputMonitoringPermission = "Haptics on an MX Master 4 mouse, off by default, asks for "
        + "Input Monitoring."
}
