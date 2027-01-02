import SwiftUI

/// End break and +5 min, in the break card and in the window's row. Both run
/// the store's own actions; Resume, Start and Stop end a break there too.
struct FocusBreakButtons: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    var fillsWidth = false

    var body: some View {
        let _ = shortcuts
        if fillsWidth {
            EqualWidthRow(spacing: Tokens.Space.s) {
                buttons
            }
        } else {
            HStack(spacing: Tokens.Space.s) {
                buttons
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        FocusActionButton(title: "End Break", symbol: "stop.fill", prominent: true,
                          fillsWidth: fillsWidth) { store.endBreak() }
            .help(shortcuts.tooltip(
                store.isIdle ? "Ends the break" : "Ends the break and goes back to your session",
                for: .takeBreak))
        FocusActionButton(title: BreakChoice.extend.title, symbol: nil,
                          spoken: BreakChoice.extend.spoken, fillsWidth: fillsWidth) {
            store.extendBreak()
        }
        .help("Adds \(Int(BreakLength.extra / 60)) minutes to the break")
    }
}

/// Take a break: a click starts the length the rhythm in force suggests (five
/// minutes under Steady), and the arrow beside it offers 5, 10, 15 and 30, and
/// while a reminder waits, its Later and Skip. The Session menu's item is the
/// default only.
struct FocusTakeBreakMenu: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var shortcuts = AppShortcutCatalog.shared
    /// The cup alone, for the window's bar.
    var compact = false

    static func takeBreakDescription(length: TimeInterval) -> String {
        let minutes = Int((length / 60).rounded())
        return "Starts \(BreakChoice.startPhrase(minutes: minutes)) break"
    }

    var body: some View {
        let _ = shortcuts
        let description = Self.takeBreakDescription(length: store.takeBreakLength)
        HStack(spacing: Tokens.Space.xs) {
            FocusActionButton(title: "Take a Break", symbol: "cup.and.saucer", iconOnly: compact,
                              edged: !compact) {
                store.startBreak()
            }
            .help(shortcuts.tooltip(description, for: .takeBreak))
            .accessibilityHint(description)
            Menu {
                FocusBreakOptions(store: store)
            } label: {
                Image(systemName: "chevron.down")
                    .font(Tokens.Typography.label)
                    .padding(.horizontal, Tokens.Space.xs)
                    .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
                           minHeight: AccessibilityMetrics.minimumTargetSize)
                    .background(Tokens.Colour.elevated,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                        .strokeBorder(compact ? Color.clear : StoryStyle.line, lineWidth: 1))
                    .foregroundStyle(.primary)
                    .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(PressableStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.pendingBreakPrompt == nil ? "Choose break length" : "Choose break length, or put this break off")
            .accessibilityLabel("Break options")
        }
    }
}

/// The cup and the narrow bar's More menu offer the same lengths and reminder actions.
struct FocusBreakOptions: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        let planned = store.takeBreakLength
        ForEach(BreakChoice.options, id: \.length) { option in
            Button {
                store.startBreak(length: option.length)
            } label: {
                if abs(option.length - planned) < 1 {
                    Label(option.title, systemImage: "checkmark")
                } else {
                    Text(option.title)
                }
            }
            .disabled(!store.breakLengthFits(option.length))
            .accessibilityLabel(option.spoken)
        }
        if let note = store.breakMeetingNote {
            Divider()
            Button(note) {}
                .disabled(true)
        }
        if let prompt = store.pendingBreakPrompt {
            Divider()
            if BreakHUDCopy.offers(.later, for: prompt) {
                Button(BreakHUDCopy.laterTitle(for: prompt.tier)) { store.laterBreak(prompt) }
            }
            if BreakHUDCopy.offers(.skip, for: prompt) {
                Button("Skip") { store.skipBreak(prompt) }
            }
        }
    }
}

/// What the break is, under its time: the label the person typed, and where
/// the session paused beneath it will go back to.
private func breakSubtitle(_ store: SessionStore) -> String {
    if let label = store.activeBreak?.label { return label }
    return store.isIdle ? "No session running" : "Then back to \(store.activeIntent)"
}

private extension View {
    /// The countdown, spoken to the minute. The text itself changes each
    /// second in the last minute; this value does not, and the trait tells
    /// VoiceOver it moves on its own, so nothing is announced as it ticks.
    func breakCountdownAccessibility(_ remaining: TimeInterval) -> some View {
        accessibilityLabel("Break timer")
            .accessibilityValue(BreakCountdown.spoken(remaining: remaining))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The break, stacked: the popover and a page. The card the popover leads
/// with while a break runs.
struct FocusBreakBody: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel
    let compact: Bool

    init(store: SessionStore, compact: Bool) {
        self.store = store
        self.clock = store.clock
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: compact ? .leading : .center,
               spacing: compact ? Tokens.Space.s : Tokens.Space.m) {
            Label(FocusSurfaceMode.onBreak.primaryPrompt, systemImage: "cup.and.saucer.fill")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
            Text(BreakCountdown.cardText(remaining: clock.breakRemaining))
                .font(Tokens.Typography.display.monospacedDigit())
                .breakCountdownAccessibility(clock.breakRemaining)
            Text(breakSubtitle(store))
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
                .help(breakSubtitle(store))
            FocusBreakButtons(store: store, fillsWidth: compact)
        }
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
    }
}

/// The break in the window's chrome row, where the clock and the session's
/// controls stand: the time left, what it is, and the two buttons.
struct FocusBreakRowLead: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var clock: SessionClockModel

    init(store: SessionStore) {
        self.store = store
        self.clock = store.clock
    }

    var body: some View {
        HStack(spacing: Tokens.Space.m) {
            Image(systemName: "cup.and.saucer.fill")
                .font(Tokens.Typography.rowTitle)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            Text(BreakCountdown.cardText(remaining: clock.breakRemaining))
                .font(Tokens.Typography.clock.monospacedDigit())
                .fixedSize()
                .breakCountdownAccessibility(clock.breakRemaining)
            VStack(alignment: .leading, spacing: 1) {
                Text(FocusSurfaceMode.onBreak.primaryPrompt)
                    .font(Tokens.Typography.rowTitle)
                    .lineLimit(1)
                Text(breakSubtitle(store))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .lineLimit(1)
                    .help(breakSubtitle(store))
            }
            .layoutPriority(1)
            FocusBreakButtons(store: store)
                .fixedSize()
        }
    }
}
