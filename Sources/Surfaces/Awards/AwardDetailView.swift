import AppKit
import SwiftUI

struct AwardDetailView: View {
    let award: Award
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colourScheme
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        VStack(spacing: Tokens.Space.l) {
            AwardInscription(award: award)
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                if let earning = award.earning {
                    if let first = earning.firstDay, first != earning.day {
                        evidence("First and final qualifying days", value: "\(date(first)) to \(date(earning.day))")
                    }
                    if let session = earning.session {
                        evidence(award.id == "longest-stretch" ? "Session" : "Session on the day",
                                 value: session.name, duration: session.seconds)
                    }
                    if let amount = earning.amount, award.id == "goal-run" || award.id == "credited-day" {
                        evidence("Goal credit that day", value: DurationText.compact(amount))
                    }
                }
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

    private func date(_ date: Date) -> String {
        DateFormats.dayMonthYear(date, in: award.earning?.timeZoneID.flatMap(TimeZone.init(identifier:)))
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

    var body: some View {
        VStack(spacing: Tokens.Space.s) {
            AwardMedal(design: MedalDesign(award: award), earned: award.isEarned, size: 142.zoomed,
                       progress: award.isEarned ? nil : award.progress)
            Text(award.title)
                .font(Tokens.Typography.title)
                .accessibilityAddTraits(.isHeader)
            if let earning = award.earning {
                let date = DateFormats.dayMonthYear(earning.day, in: earning.timeZoneID.flatMap(TimeZone.init(identifier:)))
                Text(award.id == "longest-stretch" ? date : "Earned \(date)")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            } else {
                Text(durations: award.detail)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .multilineTextAlignment(.center)
    }
}
