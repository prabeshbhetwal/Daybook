import AppKit
import SwiftUI

struct AwardDetailView: View {
    let award: Award
    var now = Date()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colourScheme
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        VStack(spacing: Tokens.Space.l) {
            AwardInscription(award: award, story: award.isEarned ? award.earningLine(asOf: now) : nil,
                             showsDate: award.earningEvidenceLine != nil && !award.wasEarned(on: now))
            if award.isEarned {
                if let session = award.earning?.session, let name = session.name {
                    evidence("Session on the day", value: name, duration: session.seconds)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .railCard()
                }
            } else {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    if !award.target.isEmpty {
                        evidence("Target", value: award.target)
                    }
                    Text(award.method)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .railCard()
            }
            if copyFailed {
                Text("The medal image couldn’t be copied.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            HStack(spacing: Tokens.Space.s) {
                if award.isEarned && award.id != "longest-stretch" && award.earning != nil {
                    Button(copied ? "Copied" : "Copy Medal Image", action: copy)
                        .buttonStyle(.zoomedBordered)
                        .help("Copies the medal with its title and date")
                }
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .buttonStyle(.zoomedBordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Tokens.Space.xl)
        .frame(width: 430.zoomed)
        .background(Tokens.Colour.ground)
        .zoomRoot()
    }

    private func evidence(_ title: String, value: String, duration: TimeInterval? = nil) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text(title)
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
            if let duration {
                Text(value)
                    .font(Tokens.Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(durations: "\(DurationText.compact(duration)) of logged focus")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                Text(durations: value)
                    .font(Tokens.Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @MainActor private func copy() {
        let renderer = ImageRenderer(content: AwardInscription(award: award)
            .padding(Tokens.Space.xl)
            .frame(width: 320.zoomed)
            .background(Tokens.Colour.ground)
            .environment(\.colorScheme, colourScheme))
        renderer.scale = 2
        if let image = renderer.cgImage,
           let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setData(data, forType: .png)
        } else {
            copied = false
        }
        copyFailed = !copied
        Announcement.post(copied ? "Medal image copied." : "The medal image couldn’t be copied.")
    }
}

private struct AwardInscription: View {
    let award: Award
    var story: String? = nil
    var showsDate = true

    var body: some View {
        VStack(spacing: Tokens.Space.s) {
            AwardMedal(design: MedalDesign(award: award), earned: award.isEarned, size: 142.zoomed,
                       progress: award.isEarned ? nil : award.progress)
            Text(award.title)
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            if let story, !story.isEmpty {
                Text(durations: story)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let earning = award.earning, showsDate {
                let date = DateFormats.dayMonthYear(earning.day, in: earning.timeZoneID.flatMap(TimeZone.init(identifier:)))
                Text(award.id == "longest-stretch" ? date : "Earned \(date)")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else if !award.isEarned {
                Text(durations: award.detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .multilineTextAlignment(.center)
    }
}
