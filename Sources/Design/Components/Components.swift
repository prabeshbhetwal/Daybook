import SwiftUI
import Charts

// Small views over plain values — no store dependency — so the gallery can drive
// them directly from fixtures.

/// A sentence-case section title with an optional contextual value. Uppercase
/// micro-labels remain reserved for charts and compact metric context.
struct SectionHeader: View {
    let title: String
    var trailing: String?
    /// In the menu bar panel the hero's title is the panel's title; a section
    /// beneath it is a step down, not a rival.
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s) {
            Text(title)
                .font(compact ? Tokens.Typography.rowTitle
                              : Tokens.Typography.heading)
            Spacer(minLength: Tokens.Space.s)
            if let trailing {
                Text(trailing)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .accessibilityElement(children: .combine)
        // Every panel title comes through here, so VoiceOver's headings rotor
        // can move between the sections of a page.
        .accessibilityAddTraits(.isHeader)
    }
}

struct StartButton: View {
    var title: String = "Start Focus"
    /// The caller decides how wide. It used to force `maxWidth: .infinity`,
    /// which was right in a 320pt panel and absurd in a 560pt one.
    var fills: Bool = true
    /// Beside other controls, the height they share.
    var height: CGFloat = AccessibilityMetrics.minimumTargetSize
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
        Button(action: action) {
            Label(title, systemImage: "play.fill")
                .font(Tokens.Typography.label)
                .lineLimit(1)
                .frame(maxWidth: fills ? .infinity : nil, minHeight: height)
                .padding(.horizontal, Tokens.Space.m)
                .background(Tokens.Colour.focus, in: shape)
                .foregroundStyle(Tokens.Colour.onFocus)
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }
}

struct IntentField: View {
    @Binding var text: String
    /// When `true`, draws the shared focus chrome and lets clicks anywhere on
    /// the padded box focus the text field. Defaults to `false` so callers
    /// managing their own chrome (such as `FocusHero`'s automatic naming bar)
    /// do not double-frame it.
    var framed = false
    let onSubmit: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        if framed {
            let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
            TextField("What are you working on?", text: $text)
                .textFieldStyle(.plain)
                .font(Tokens.Typography.rowTitle)
                .focused($fieldFocused)
                .onSubmit(onSubmit)
                .accessibilityLabel("Session intent")
                .padding(.horizontal, Tokens.Space.s)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .fieldFocusChrome(fieldFocused)
                .contentShape(shape)
                .onTapGesture { fieldFocused = true }
        } else {
            TextField("What are you working on?", text: $text)
                .textFieldStyle(.plain)
                .font(Tokens.Typography.rowTitle)
                .onSubmit(onSubmit)
                .accessibilityLabel("Session intent")
        }
    }
}

/// A pull-down, not a pop-up.
///
/// `Picker(.menu)` is a *pop-up*: AppKit positions the list so the selected row
/// sits over the button. Pick the third of four and it needs two rows above the
/// button — and this button lives a few points below the menu bar, so the list
/// ran off the top of the screen and appeared scrolled, with "Deep work" hidden
/// behind a chevron. A `Menu` always opens downward from its label, so the list
/// is whole whichever item is selected and wherever the panel sits.
struct WorkTypePicker: View {
    @Binding var selection: WorkType
    /// Beside action buttons it takes their height.
    var height: CGFloat = Tokens.Control.compactHeight
    @Environment(\.openCategoryEditor) private var openCategoryEditor
    /// Renames and new icons land here without a store in between.
    @ObservedObject private var catalog = WorkTypeCatalog.shared

    var body: some View {
        // Drawn in the app's own box everywhere. An AppKit bordered menu
        // keeps its title at its own size whatever the zoom, so at 160% the
        // toolbar's category read at about half the size of the field beside
        // it; and it drew greyed in a panel that was not the key window.
        quietBody
    }

    private var quietBody: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
        return Menu {
            menuItems
        } label: {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: selection.symbolName)
                    .font(Tokens.Typography.label)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(StoryStyle.workTypeInk(selection))
                    .accessibilityHidden(true)
                Text(selection.displayName)
                    .font(Tokens.Typography.control)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Tokens.Space.m)
            .frame(maxWidth: Tokens.Control.rowMenuLabelWidth)
            .frame(height: max(height, AccessibilityMetrics.minimumTargetSize))
            .background(Tokens.Colour.elevated, in: shape)
            .overlay(shape.strokeBorder(Tokens.Colour.line))
            .hoverHighlight(cornerRadius: Tokens.Radius.nested)
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Category: \(selection.displayName)")
        .accessibilityLabel("Category, \(selection.displayName)")
    }

    @ViewBuilder private var menuItems: some View {
        Group {
            // An inline picker, not a run of buttons: the menu then marks the
            // current category with a check, and every row keeps its symbol
            // — macOS draws a menu `Label` title-only unless told otherwise,
            // which left the list as bare words until one was chosen.
            Picker("Category", selection: $selection) {
                ForEach(WorkType.startable) { type in
                    Label(type.displayName, systemImage: type.symbolName)
                        .labelStyle(.titleAndIcon)
                        .tag(type)
                }
            }
            .pickerStyle(.inline)
            if let openCategoryEditor {
                Divider()
                Button { openCategoryEditor(.new) } label: {
                    Label("New Category…", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                Button { openCategoryEditor(.edit(selection)) } label: {
                    Label("Edit Categories…", systemImage: "slider.horizontal.3")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }
}

/// What a request to open the activity editor is for.
enum ActivityEditorRequest: Equatable {
    case new
    case edit
}

private struct OpenActivityEditorKey: EnvironmentKey {
    static let defaultValue: ((ActivityEditorRequest) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by each root that can show the floating activity editor; read by
    /// the activity menu so "Add activity…" appears only where it can act.
    var openActivityEditor: ((ActivityEditorRequest) -> Void)? {
        get { self[OpenActivityEditorKey.self] }
        set { self[OpenActivityEditorKey.self] = newValue }
    }
}

/// What a request to open the category editor is for: a blank form, or one
/// category's row already selected.
enum CategoryEditorRequest: Equatable {
    case new
    case edit(WorkType)
}

/// One ask to open the editor. The counter makes two identical asks two
/// events, so the editor reopens on a second "New Category…" after the first
/// form was closed.
struct CategoryEditorTicket: Equatable {
    let id: UInt64
    let request: CategoryEditorRequest
}

private struct CategoryEditorRequestKey: EnvironmentKey {
    static let defaultValue: CategoryEditorTicket? = nil
}

extension EnvironmentValues {
    /// Read by the Categories settings section; written by Settings from the
    /// window model whenever a picker asked for the editor.
    var categoryEditorRequest: CategoryEditorTicket? {
        get { self[CategoryEditorRequestKey.self] }
        set { self[CategoryEditorRequestKey.self] = newValue }
    }
}

/// Set by each root — the main window and the menu bar panel — to open the
/// floating category editor, and read by every category picker, so "Add
/// category…" appears wherever a category is chosen and nowhere it could not
/// be acted on.
private struct OpenCategoryEditorKey: EnvironmentKey {
    static let defaultValue: ((CategoryEditorRequest) -> Void)? = nil
}

extension EnvironmentValues {
    var openCategoryEditor: ((CategoryEditorRequest) -> Void)? {
        get { self[OpenCategoryEditorKey.self] }
        set { self[OpenCategoryEditorKey.self] = newValue }
    }
}

/// The close control of every panel, sheet and drill-in: an x on an elevated
/// 28-point disc. One drawing, so the three places that close something look
/// and press alike.
struct CloseButton: View {
    /// What VoiceOver says: "Close Settings".
    let label: String
    /// The tooltip, when "Close" alone would not say what closes. Defaults to
    /// `"Close (Esc)"` when Escape triggers this button.
    var help: String? = nil
    /// Whether Escape presses it. A sheet gives Escape away while an inline
    /// form is open.
    var escapes = true
    let action: () -> Void

    private var tooltip: String {
        help ?? (escapes ? "Close (Esc)" : "Close")
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Tokens.Typography.label)
                .frame(width: AccessibilityMetrics.minimumTargetSize,
                       height: AccessibilityMetrics.minimumTargetSize)
                .background(Tokens.Colour.elevated, in: Circle())
                .contentShape(Circle())
                .contentShape(.focusEffect, Circle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
        .keyboardShortcut(escapes ? .cancelAction : nil)
        .help(tooltip)
        .accessibilityLabel(label)
    }
}

/// The title band of a floating panel: title, one line of what it is for,
/// and the close control, drawn the way the app's sheets draw theirs. The
/// window's own buttons are hidden so there is one way to close.
struct PanelHeader: View {
    let title: String
    var subtitle: String?
    /// Whether Escape presses the close button. Set to `false` while an inline
    /// sub-control owns Escape.
    var escapes = true
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Tokens.Space.m) {
                VStack(alignment: .leading, spacing: 2.zoomed) {
                    Text(title)
                        .font(Tokens.Typography.heading)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Tokens.Space.m)
                CloseButton(label: "Close \(title)", escapes: escapes, action: onClose)
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.m)
            .background(Tokens.Colour.surface)
            Divider()
        }
    }
}

extension NSPanel {
    /// One way to close: the app's own control in the title band.
    func hideStandardButtons() {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(kind)?.isHidden = true
        }
    }
}

/// A category's symbol in its own colour on a tinted disc — the one way a
/// category is drawn as a mark, in continuation rows, the category list and
/// the editor's preview. Anywhere text sits beside it, `Label` with the
/// category's symbol is the inline form.
struct WorkTypeMark: View {
    let workType: WorkType
    var size: CGFloat = 30.zoomed
    var symbolOverride: String?
    var hueOverride: WorkTypeHue?

    private var tint: Color { Tokens.Palette.hue(hueOverride ?? workType.hue) }

    var body: some View {
        Image(systemName: symbolOverride ?? workType.symbolName)
            .font(Tokens.Typography.fitted(size * 0.45, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(StoryStyle.ink(hueOverride ?? workType.hue))
            .frame(width: size, height: size)
            .background(tint.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Observing wrapper for the menu bar label. A `Scene` body does not observe
/// an `ObservableObject`, so the label must be a `View` holding
/// `@ObservedObject` or it renders once, at launch, and never again. It holds
/// the label's own model, not the store: the store changes every second, the
/// label only when what it shows does.
struct MenuBarLabelView: View {
    @ObservedObject var model: MenuBarLabelModel

    var body: some View {
        MenuBarLabel(display: model.display)
            .accessibilityLabel(model.display.accessibilityLabel)
    }
}

/// The menu bar's ambient state: a goal ring always, elapsed while a session
/// runs, a pause mark when paused, a dot when a question is waiting. On a
/// break the cup and the time left take the ring's and the clock's place.
/// When Pomodoro is active it can replace the session clock, sit to its left
/// or right, or stay quiet in the background. For the last 5 minutes before a
/// meeting its countdown takes the place of any other time.
struct MenuBarLabel: View {
    let display: MenuBarDisplay

    var body: some View {
        if display.isOnBreak {
            HStack(spacing: 4) { // zoom: fixed, the menu bar is the system's
                // The `.breakTime` category's own symbol.
                Image(systemName: "cup.and.saucer.fill")
                if let breakText = display.meetingText ?? display.breakText {
                    Text(breakText)
                        .font(Tokens.Typography.menuBar)
                }
            }
        } else if display.meetingText == nil, display.pomodoroText != nil,
                  let composite = MenuBarGlyph.compositeImage(for: display) {
            // macOS `MenuBarExtra` flattens its label onto `NSStatusBarButton`
            // (at most one image and one plain title), so sibling views, inline
            // symbol marks, monospaced digits and per-segment dimming are
            // composited into a single template `NSImage`.
            Image(nsImage: composite)
        } else {
            HStack(spacing: 4) { // zoom: fixed, the menu bar is the system's
                leadingGlyph
                if let text = display.meetingText ?? display.time ?? display.pomodoroText {
                    let dimmed = display.meetingText == nil
                        && (display.time != nil ? display.isPaused : display.isPomodoroPaused)
                    Text(text)
                        .font(Tokens.Typography.menuBar)
                        .foregroundStyle(dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)) // ink: quiet, the system menu bar's own paused look
                }
            }
        }
    }

    @ViewBuilder private var leadingGlyph: some View {
        let ringProgress = display.pomodoroUsesDepletingRing ? display.pomodoroRingProgress : display.progress
        let ringPaused = display.pomodoroUsesDepletingRing ? display.isPomodoroPaused : display.isPaused
        let ringMet = display.pomodoroUsesDepletingRing ? false : display.isMet
        if let glyph = MenuBarGlyph.image(progress: ringProgress,
                                          paused: ringPaused,
                                          attention: display.needsAttention,
                                          isMet: ringMet,
                                          isPomodoroRing: display.pomodoroUsesDepletingRing,
                                          isPomodoroComplete: display.pomodoroUsesDepletingRing && display.isPomodoroOvertime) {
            Image(nsImage: glyph)
                .foregroundStyle(ringPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)) // ink: quiet, the system menu bar's own paused look
        } else {
            Image(systemName: display.needsAttention ? "exclamationmark.circle.fill" : "infinity")
                .foregroundStyle(ringPaused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)) // ink: quiet, the system menu bar's own paused look
        }
    }
}

/// An inline form open inside a sheet, and how to cancel it. A sheet's Close
/// holds Escape, and a key equivalent is matched before the focused field
/// sees the key, so without this Escape in a half-filled form closed the
/// whole sheet and threw the draft away. The sheet reads this and, while a
/// form is open, gives Escape to the form.
struct OpenInlineForm: Equatable {
    let name: String
    let cancel: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
}

struct OpenInlineFormKey: PreferenceKey {
    static var defaultValue: OpenInlineForm?
    static func reduce(value: inout OpenInlineForm?, nextValue: () -> OpenInlineForm?) {
        value = value ?? nextValue()
    }
}
