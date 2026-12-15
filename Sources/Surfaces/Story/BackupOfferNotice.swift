import SwiftUI

/// Shown once to every install: backups start off, so nothing uploads the
/// reader's history without an explicit choice. One click
/// turns on a daily backup to iCloud Drive; Not now leaves them off, and
/// either answer ends the offer. Settings › Privacy & Data has the full choice.
struct BackupOfferNotice: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        if settings.backupOfferPending {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Label {
                    Text("Daybook can back itself up every day, to iCloud Drive or a folder you choose.")
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "externaldrive.badge.icloud")
                        .foregroundStyle(StoryStyle.action)
                }
                HStack(spacing: Tokens.Space.s) {
                    Button("Back Up Every Day") { settings.answerBackupOffer(backUpDaily: true) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Backs up to iCloud Drive every day. Settings › Privacy & Data changes where and how often.")
                        .accessibilityHint("Backs up to iCloud Drive every day. Settings › Privacy & Data changes where and how often.")
                    Button("Not Now") { settings.answerBackupOffer(backUpDaily: false) }
                        .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                        .padding(.leading, Tokens.Space.s)
                        .help("Leaves backups off. Settings › Privacy & Data can turn them on later.")
                        .accessibilityHint("Leaves backups off. Settings › Privacy & Data can turn them on later.")
                }
            }
            .noteCard()
            .accessibilityElement(children: .contain)
        }
    }
}
