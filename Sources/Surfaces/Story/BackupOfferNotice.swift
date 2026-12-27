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
            .railCard()
            .accessibilityElement(children: .contain)
        }
    }
}

/// Shown once, after the first session: Open at login is off until asked for,
/// and the tour that offers it can be skipped. Either answer ends the offer.
struct LoginOfferNotice: View {
    @ObservedObject var settings: SettingsModel
    let hasSession: Bool

    var body: some View {
        if hasSession && settings.loginOfferPending {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Label {
                    Text("Daybook can open when you log in, so it is there after a restart. "
                         + "Nothing is recorded while it is closed.")
                        .font(Tokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "power")
                        .foregroundStyle(StoryStyle.action)
                }
                if let message = settings.loginItemError {
                    Text("The login item couldn't be changed. \(message.endingInFullStop) "
                         + "Settings › General has the switch.")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Tokens.Space.s) {
                    Button("Open at Login") { settings.answerLoginOffer(open: true) }
                        .buttonStyle(StoryActionStyle(tint: StoryStyle.action))
                        .help("Settings › General turns this off again.")
                        .accessibilityHint("Settings › General turns this off again.")
                    Button("Not Now") { settings.answerLoginOffer(open: false) }
                        .buttonStyle(StoryLinkStyle(tint: StoryStyle.supportingInk))
                        .padding(.leading, Tokens.Space.s)
                        .help("Leaves it off. Settings › General can turn it on later.")
                        .accessibilityHint("Leaves it off. Settings › General can turn it on later.")
                }
            }
            .railCard()
            .accessibilityElement(children: .contain)
        }
    }
}
