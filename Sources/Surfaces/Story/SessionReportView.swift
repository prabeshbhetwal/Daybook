import SwiftUI
import AppKit

/// Set by the main window so an entry card can ask for the full report of a
/// session. Nil where there is no window to draw it in.
private struct OpenSessionReportKey: EnvironmentKey {
    static let defaultValue: ((DaySession) -> Void)? = nil
}

extension EnvironmentValues {
    var openSessionReport: ((DaySession) -> Void)? {
        get { self[OpenSessionReportKey.self] }
        set { self[OpenSessionReportKey.self] = newValue }
    }
}

/// The report as a card over the story: dimmed canvas behind, Escape or a
/// click outside to leave. Drawn in the window rather than as a sheet so it
/// can be dismissed the way a reader expects and animates with the rest.
struct SessionReportOverlay: View {
    @ObservedObject var store: SessionStore
    let session: DaySession
    let windowSize: CGSize
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var escape = EscapeKeyMonitor()
    @StateObject private var tips = TipCenter()
    @StateObject private var hasOpenForm = BoolBox()

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .transition(.opacity)
                .accessibilityHidden(true)
            SessionReportCard(store: store, session: session, onClose: onClose)
                .frame(width: max(0, min(760.zoomed, windowSize.width - 64.zoomed)),
                       height: max(0, min(760.zoomed, windowSize.height - 64.zoomed)))
                .transition(Tokens.Motion.transition(
                    .opacity.combined(with: .scale(scale: 0.96, anchor: .center)),
                    reduceMotion: reduceMotion))
        }
        .tipLayer(tips)
        .background(SessionReportWindowProbe { escape.hostWindow = $0 })
        .onPreferenceChange(OpenInlineFormKey.self) { hasOpenForm.value = ($0 != nil) }
        .onAppear {
            let formBox = hasOpenForm
            escape.install(hasOpenForm: { [weak formBox] in formBox?.value == true },
                           action: onClose)
            // The card draws over the story without moving VoiceOver's
            // cursor, so say that it arrived.
            Announcement.post("\(session.workType.sessionTitle(named: session.name)) report")
        }
        .onDisappear { escape.remove() }
    }
}

/// Captures the NSWindow hosting `SessionReportOverlay` so Escape stays scoped
/// to that window rather than intercepting Escape in Settings or other windows.
private struct SessionReportWindowProbe: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onWindow = onWindow
        onWindow(view.window)
    }
}

/// Escape closes the report whichever non-editing control has focus in its own
/// window. `onExitCommand` only fires for the focused view, and a report often
/// has nothing focused — but Escape must never steal keystrokes from another
/// window, an active text field / field editor, an inline form, or a child sheet/popover.
final class EscapeKeyMonitor: ObservableObject {
    private var monitor: Any?
    weak var hostWindow: NSWindow?

    func install(hasOpenForm: @escaping () -> Bool = { false },
                 action: @escaping () -> Void) {
        remove()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  !hasOpenForm(),
                  Self.shouldHandleEscape(
                      keyCode: event.keyCode,
                      modifierFlags: event.modifierFlags,
                      eventWindow: event.window,
                      hostWindow: self.hostWindow,
                      hasModalWindow: NSApp?.modalWindow != nil) else {
                return event
            }
            action()
            return nil
        }
    }

    static func shouldHandleEscape(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        eventWindow: NSWindow?,
        hostWindow: NSWindow?,
        hostIsKeyWindow: Bool? = nil,
        firstResponder: NSResponder? = nil,
        hasAttachedSheet: Bool? = nil,
        hasVisibleKeyableChildWindow: Bool? = nil,
        hasModalWindow: Bool = false
    ) -> Bool {
        guard keyCode == 53 else { return false }
        guard modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        guard !hasModalWindow else { return false }
        guard let hostWindow, let eventWindow, eventWindow === hostWindow else { return false }
        guard hostIsKeyWindow ?? hostWindow.isKeyWindow else { return false }
        if hasAttachedSheet ?? (hostWindow.attachedSheet != nil) { return false }
        let childOpen = hasVisibleKeyableChildWindow
            ?? (hostWindow.childWindows ?? []).contains(where: { $0.isVisible && $0.canBecomeKey })
        if childOpen { return false }
        let responder = firstResponder ?? hostWindow.firstResponder
        if let textView = responder as? NSTextView,
           textView.isEditable || textView.isFieldEditor || textView.hasMarkedText() {
            return false
        }
        if responder is NSTextField {
            return false
        }
        return true
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { remove() }
}

/// The full account of a session: clean top summary, stretches with notes,
/// and every app in the session by default. The raw visit-by-visit timeline
/// stays tucked behind a disclosure control of its own.
struct SessionReportView: View {
    let report: SessionReport
    /// The Recorded activity rows and their column widths, worked out once
    /// with the report rather than with each draw of it.
    let activityList: ReportActivityList
    /// Where each app's category is read for quiet badges; absent in a snapshot.
    var purposeStore: SessionStore?
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.openAppCategories) private var openAppCategories
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var showsTimeline = BoolBox()

    private var session: DaySession { report.session }
    private var tint: Color { Tokens.Palette.workType(session.workType) }

    /// Progressive-disclosure button copy for the raw visit-by-visit log.
    static func timelineToggleLabel(entryCount: Int, isExpanded: Bool) -> String {
        let noun = entryCount == 1 ? "entry" : "entries"
        return isExpanded
            ? "Hide visit-by-visit timeline"
            : "Visit-by-visit timeline · \(DurationText.hoursText(entryCount)) \(noun)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xl) {
            header
            if !report.stretches.isEmpty { stretches }
            if !report.apps.isEmpty { apps }
            if report.detail.activity.hasRecordedActivity, !activityList.rows.isEmpty { activity }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Sections

    /// The figures stand 16 points from what is above and below them; the
    /// lines under them are 4 apart.
    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                WorkTypeMark(workType: session.workType, size: 44.zoomed)
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(report.title)
                        .font(Tokens.Typography.title)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: Tokens.Space.s) {
                        // An unnamed session is titled by its category already.
                        if !session.name.isEmpty {
                            Text(session.workType.displayName)
                                .font(Tokens.Typography.caption)
                                .padding(.horizontal, 7.zoomed).padding(.vertical, 2.zoomed)
                                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: Tokens.Radius.swatch))
                                .foregroundStyle(StoryStyle.workTypeInk(session.workType))
                        }
                        Text(report.whenText)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(report.whenSpoken)
                    }
                }
                Spacer(minLength: Tokens.Space.m)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Tokens.Space.xl) {
                    metricsRow
                }
                ChipFlow(spacing: Tokens.Space.l) {
                    metricsRow
                }
            }
            .padding(.vertical, Tokens.Space.m)
            if let origin = report.origin { OriginMark(text: origin, stacked: true) }
            if let pomodoroSummary = report.detail.pomodoroSummary {
                Label(pomodoroSummary, systemImage: "timer")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if let text = report.detail.text {
                Text(text)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let line = report.contradiction {
                Text(line)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = report.detail.reportNote {
                Text(note)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let power = report.power {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Label(power.headline, systemImage: power.symbolName)
                        .font(Tokens.Typography.body)
                    if let detail = power.detail {
                        Text(detail)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Power during this session. \(power.spokenSummary)")
            }
        }
    }

    @ViewBuilder private var metricsRow: some View {
        figure(Tokens.preciseDuration(session.worked), Self.workedLabel(session.workType))
        figure(Tokens.preciseDuration(report.detail.activity.coverage), "recorded app use")
        figure("\(session.stretches)", session.stretches == 1 ? "stretch" : "stretches")
        figure("\(report.apps.count)", report.apps.count == 1 ? "app" : "apps")
        figure("\(report.visitCount)", report.visitCount == 1 ? "app visit" : "app visits")
    }

    /// A category set not to count adds nothing to the day's focus, so its
    /// report must not call the same time focused.
    static func workedLabel(_ type: WorkType) -> String {
        type.countsAsFocus ? "focused" : "session time, not counted as focus"
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(durations: value)
                .font(Tokens.Typography.heading.monospacedDigit())
            Text(label)
                .font(Tokens.Typography.meta)
                .foregroundStyle(StoryStyle.supportingInk)
        }
        .accessibilityElement(children: .combine)
    }

    private var stretches: some View {
        let openNoteID = purposeStore.flatMap { store in
            report.stretches.first { store.expandedNoteEditorIDs.contains($0.id) }?.id
        }
        return section("Stretches") {
            ForEach(Array(report.stretches.enumerated()), id: \.element.id) { index, stretch in
                let liveNote = purposeStore?.sessionMetadata(for: stretch.id)?.note ?? stretch.note
                let editingNote = purposeStore?.expandedNoteEditorIDs.contains(stretch.id) == true
                VStack(alignment: .leading, spacing: 3.zoomed) {
                    HStack(spacing: Tokens.Space.s) {
                        Text("\(index + 1)")
                            .font(Tokens.Typography.caption)
                            .frame(width: 20.zoomed, height: 20.zoomed)
                            .background(tint.opacity(0.14), in: Circle())
                            .foregroundStyle(StoryStyle.workTypeInk(session.workType))
                        Text(report.stretchWhen(stretch))
                            .font(Tokens.Typography.body)
                        Spacer(minLength: Tokens.Space.s)
                        if let store = purposeStore, !editingNote {
                            Button(liveNote == nil ? "Add Note" : "Edit") {
                                store.beginNoteEditing(for: stretch.id)
                            }
                            .buttonStyle(StoryLinkStyle())
                            .help(liveNote == nil ? "Add a note to stretch \(index + 1)" : "Edit note for stretch \(index + 1)")
                            .accessibilityLabel(liveNote == nil ? "Add note for stretch \(index + 1)" : "Edit note for stretch \(index + 1)")
                        }
                        Text(durations: Tokens.preciseDuration(stretch.worked))
                            .font(Tokens.Typography.body.monospacedDigit())
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    if let note = liveNote, !editingNote {
                        Text(note)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .padding(.leading, 28.zoomed)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if let store = purposeStore, editingNote {
                        SessionNoteEditor(store: store, recordID: stretch.id)
                            .padding(.leading, 28.zoomed)
                            .padding(.top, Tokens.Space.xs)
                    }
                }
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .accessibilityElement(children: purposeStore == nil ? .ignore : .contain)
                .accessibilityLabel("Stretch \(index + 1), \(report.stretchWhen(stretch, joiner: "to")), "
                                    + Tokens.spent(stretch.worked)
                                    + (liveNote.map { ". Note: \($0)" } ?? ""))
            }
        }
        .preference(key: OpenInlineFormKey.self, value: openNoteID.flatMap { id in
            purposeStore.map { store in
                OpenInlineForm(name: "Session note") {
                    _ = store.cancelNoteEditing(for: id)
                }
            }
        })
    }

    private var apps: some View {
        section("Every app in this session") {
            ForEach(Array(report.apps.enumerated()), id: \.element.id) { _, app in
                reportAppRow(app, purpose: purposeStore?.appPurpose(app.bundleID))
                    .contextMenu {
                        if let openAppCategories {
                            Button("Change Category in Settings…") {
                                openAppCategories(app.appName)
                            }
                        }
                    }
                    .accessibilityActions {
                        if let openAppCategories {
                            Button("Change Category in Settings…") {
                                openAppCategories(app.appName)
                            }
                        }
                    }
            }
            if let openAppCategories {
                Button("Manage App Categories in Settings…") {
                    openAppCategories(nil)
                }
                .buttonStyle(StoryLinkStyle())
                .padding(.top, Tokens.Space.xs)
                .help("Open Settings to assign categories for your apps")
                .accessibilityHint("Opens Settings to assign categories for your apps")
            }
        }
    }

    /// Full-width app bar with the quiet category badge inline beside the app
    /// name so every row's duration and progress bar share one right edge.
    private func reportAppRow(_ app: AppRank, purpose: AppPurpose?) -> some View {
        let spoken = purpose.map {
            "\(app.appName), \($0.displayName), \(Tokens.spent(app.total)), \(DurationText.percent(app.share, spoken: true))"
        } ?? "\(app.appName), \(Tokens.spent(app.total)), \(DurationText.percent(app.share, spoken: true))"
        let timing = [purpose?.displayName, Tokens.preciseDuration(app.total),
                      DurationText.percent(app.share)].compactMap { $0 }.joined(separator: " · ")
        let hint = openAppCategories == nil ? "" : "\nRight-click to change category in Settings"
        return VStack(spacing: Tokens.Space.xs) {
            HStack(spacing: 6.zoomed) {
                AppIcon(bundleID: app.bundleID, size: 14.zoomed, appName: app.appName)
                Text(app.appName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let purpose {
                    quietCategoryBadge(purpose)
                }
                Spacer(minLength: Tokens.Space.xs)
                Text(durations: Tokens.preciseDuration(app.total))
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            .font(Tokens.Typography.body)
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Tokens.Palette.appUse)
                            .frame(width: geometry.size.width * min(1, max(0, app.share)))
                    }
            }
            .frame(height: 3.zoomed)
        }
        .padding(.vertical, 3.zoomed)
        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
        .contentShape(Rectangle())
        .hoverHighlight(cornerRadius: Tokens.Radius.mark)
        .timingTip(app.appName, timing + hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Quiet, read-only category indicator beside an app row. Category edits
    /// live in Settings rather than inline dropdowns on every row.
    private func quietCategoryBadge(_ purpose: AppPurpose) -> some View {
        HStack(spacing: 4.zoomed) {
            Image(systemName: purpose.symbolName)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.ink(purpose.hue))
                .accessibilityHidden(true)
            Text(purpose.displayName)
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.zoomed)
        .padding(.vertical, 2.zoomed)
        .background(Tokens.Palette.purpose(purpose).opacity(0.08), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Category: \(purpose.displayName)")
    }

    private var activity: some View {
        let entryCount = activityList.rows.count
        return VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Button {
                withAnimation(Tokens.Motion.animation(
                    showsTimeline.value ? Tokens.Motion.dismiss : Tokens.Motion.reveal,
                    reduceMotion: reduceMotion)) {
                    showsTimeline.value.toggle()
                }
            } label: {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .rotationEffect(.degrees(showsTimeline.value ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(Self.timelineToggleLabel(entryCount: entryCount, isExpanded: showsTimeline.value))
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Tokens.Space.xs)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
            .accessibilityValue(showsTimeline.value ? "Expanded" : "Collapsed")
            .accessibilityHint(showsTimeline.value
                               ? "Hides the visit-by-visit timeline"
                               : "Shows every recorded app visit and gap in this session")

            if showsTimeline.value {
                // Latest first: the reader opens the raw log to inspect exact switches.
                // Lazy: a session of hundreds of visits builds the rows in view.
                // The report scrolls in its card, so nothing pins.
                LazyVStack(spacing: 0) {
                    ForEach(Array(activityList.rows.enumerated()), id: \.element.id) { index, model in
                        ReportActivityRow(model: model, widths: activityList.widths).equatable()
                        if index < activityList.rows.count - 1 { Divider() }
                    }
                }
                .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            // DESIGN.md: section headers are headings.
            Text(title)
                .font(Tokens.Typography.heading)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}
