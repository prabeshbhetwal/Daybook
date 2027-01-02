import SwiftUI

/// An editable activity with a suggestion popover. Every pinned and recent
/// activity carries its own inline pin button so users can pin or unpin in one
/// click without opening a separate modal form. Selecting a row only fills the
/// draft; Start remains the single action that begins work.
///
/// The control owns its own box. It used to be a bare `HStack` that each caller
/// padded and framed, which made the visible field 32pt tall while only the
/// 16pt text view accepted a click — the padding looked like part of the target
/// and did nothing. Drawing the box here keeps the thing you see and the thing
/// you can hit the same shape.
struct ActivityChooser: View {
    @ObservedObject var store: SessionStore
    var intentFocused: FocusState<Bool>.Binding
    var compact = false
    /// The field's height where a row sets one; nil takes the form's own.
    var height: CGFloat? = nil
    /// When already presented inside a transient popover (such as the menu bar's
    /// New session popover or idle HeroCard), expand the chooser inline instead
    /// of stacking a second transient popover on top.
    var inlinePicker = false
    /// Set to `false` when already nested inside an ancestor `ScrollView`
    /// (such as `PopoverView`) so the popover keeps a single overflow region.
    var allowsInnerScroll = true
    /// Optional draft bindings so callers starting a new session while another
    /// runs never mutate live `store.intent` or `store.workType`.
    var intentOverride: Binding<String>? = nil
    var workTypeOverride: Binding<WorkType>? = nil
    /// Optional external open state for callers or verification harnesses.
    var pickerOpenOverride: Binding<Bool>? = nil
    let onSubmit: () -> Void
    @Environment(\.openActivityEditor) private var openActivityEditor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var pickerOpen = BoolBox()
    @StateObject private var nav = ActivityPickerNavState()

    private var intentBinding: Binding<String> { intentOverride ?? $store.intent }
    private var workTypeBinding: Binding<WorkType> { workTypeOverride ?? $store.workType }
    private var pickerOpenBinding: Binding<Bool> { pickerOpenOverride ?? $pickerOpen.value }
    private var isPickerOpen: Bool { pickerOpenBinding.wrappedValue }
    private var currentIntent: String { intentBinding.wrappedValue }
    private var currentWorkType: WorkType { workTypeBinding.wrappedValue }

    private var entries: [ActivityEntry] {
        store.savedActivities.map(ActivityEntry.pinned)
            + store.recentActivities.map(ActivityEntry.recent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            fieldBox
            if inlinePicker, isPickerOpen {
                InlineActivityPickerCard(reduceMotion: reduceMotion) {
                    pickerList(compactList: true)
                }
            }
        }
        .onExitCommand(perform: (inlinePicker && isPickerOpen) ? { closePicker(refocus: true) } : nil)
        .onChange(of: isPickerOpen) { _, open in
            if !open {
                nav.highlightedIndex = nil
                nav.lastUnpinned = nil
            }
        }
        .onChange(of: currentIntent) { _, _ in
            nav.highlightedIndex = nil
        }
        .onChange(of: entries.count) { _, count in
            if let index = nav.highlightedIndex, index >= count {
                nav.highlightedIndex = count > 0 ? count - 1 : nil
            }
        }
    }

    private var fieldBox: some View {
        HStack(spacing: Tokens.Space.xs) {
            // Only the text-field area owns tap-to-focus so the clear and
            // chooser buttons stay completely outside the tap gesture.
            HStack(spacing: 0) {
                TextField(compact ? "Choose or type an activity" : "Choose an activity or type your own",
                          text: intentBinding)
                    .textFieldStyle(.plain)
                    .font(compact ? Tokens.Typography.control : Tokens.Typography.rowTitle)
                    .focused(intentFocused)
                    .onSubmit {
                        if !selectHighlighted() {
                            closePicker(refocus: false)
                            onSubmit()
                        }
                    }
                    .accessibilityLabel("Activity name")
                    .accessibilityHint("Write your own activity, or press Down Arrow to choose or pin one.")
            }
            .padding(.leading, Tokens.Space.m)
            .frame(maxWidth: .infinity, minHeight: fieldHeight, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { intentFocused.wrappedValue = true }

            if !currentIntent.isEmpty {
                Button {
                    intentBinding.wrappedValue = ""
                    intentFocused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: AccessibilityMetrics.minimumTargetSize,
                               height: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(Circle())
                }
                .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
                .help("Clear activity name")
                .accessibilityLabel("Clear activity name")
            }

            pickerButton
                .padding(.trailing, Tokens.Space.xs)
        }
        .frame(minHeight: fieldHeight)
        .fieldFocusChrome(intentFocused.wrappedValue)
        .onKeyPress(.downArrow) { stepHighlight(by: 1) }
        .onKeyPress(.upArrow) { stepHighlight(by: -1) }
    }

    @ViewBuilder private var pickerButton: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        let open = isPickerOpen
        let button = Button { pickerOpenBinding.wrappedValue.toggle() } label: {
            Image(systemName: "chevron.down")
                .font(Tokens.Typography.label)
                .rotationEffect(.degrees(open ? 180 : 0))
                .foregroundStyle(open
                                 ? AnyShapeStyle(StoryStyle.action)
                                 : AnyShapeStyle(StoryStyle.supportingInk))
                .frame(width: AccessibilityMetrics.minimumTargetSize,
                       height: AccessibilityMetrics.minimumTargetSize)
                .background(open ? StoryStyle.well : Color.clear, in: shape)
                .animation(Tokens.Motion.animation(Tokens.Motion.selection, reduceMotion: reduceMotion),
                           value: open)
                .contentShape(shape)
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .accessibilityLabel("Choose an activity")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .help("Choose or pin an activity. This does not start a session.")

        if inlinePicker {
            button
        } else {
            button.popover(isPresented: pickerOpenBinding, arrowEdge: .bottom) {
                pickerList(compactList: false)
                    .frame(width: compact ? 280.zoomed : Tokens.formMeasure)
                    .zoomRoot()
                    .onExitCommand { closePicker(refocus: true) }
            }
        }
    }

    private func pickerList(compactList: Bool) -> some View {
        ActivityPickerList(
            store: store,
            nav: nav,
            currentIntent: currentIntent,
            currentWorkType: currentWorkType,
            compact: compactList,
            allowsInnerScroll: allowsInnerScroll,
            openActivityEditor: openActivityEditor,
            onSelectPinned: { selectPinned($0) },
            onSelectRecent: { select(name: $0.name, type: $0.workType) },
            onDismiss: { closePicker(refocus: false) }
        )
        .onKeyPress(.downArrow) { stepHighlight(by: 1) }
        .onKeyPress(.upArrow) { stepHighlight(by: -1) }
        .onKeyPress(.return) { selectHighlighted() ? .handled : .ignored }
    }

    private var fieldHeight: CGFloat { height ?? (compact ? Tokens.Control.compactHeight : 38.zoomed) }

    private func stepHighlight(by delta: Int) -> KeyPress.Result {
        let list = entries
        if !isPickerOpen {
            guard delta > 0 else { return .ignored }
            pickerOpenBinding.wrappedValue = true
            nav.highlightedIndex = list.isEmpty ? nil : 0
            announceHighlight(in: list)
            return .handled
        }
        guard !list.isEmpty else { return .ignored }
        if let current = nav.highlightedIndex {
            nav.highlightedIndex = (current + delta + list.count) % list.count
        } else {
            nav.highlightedIndex = delta > 0 ? 0 : list.count - 1
        }
        announceHighlight(in: list)
        return .handled
    }

    /// The keyboard stays in the field while the arrows move down the list,
    /// so the row they reach has to be said.
    private func announceHighlight(in list: [ActivityEntry]) {
        guard let index = nav.highlightedIndex, list.indices.contains(index) else { return }
        let name: String
        let workType: WorkType
        var isPinned = false
        switch list[index] {
        case .pinned(let item):
            name = item.name
            workType = item.workType
            isPinned = true
        case .recent(let item):
            name = item.name
            workType = item.workType
        }
        Announcement.post(Self.spokenHighlight(name: name, category: workType.displayName,
                                               isPinned: isPinned, position: index + 1,
                                               count: list.count))
    }

    /// `Refactor, Deep work, pinned, 2 of 12`.
    static func spokenHighlight(name: String, category: String, isPinned: Bool,
                                position: Int, count: Int) -> String {
        "\(name), \(category), \(isPinned ? "pinned, " : "")\(position) of \(count)"
    }

    @discardableResult
    private func selectHighlighted() -> Bool {
        let list = entries
        guard isPickerOpen,
              let index = nav.highlightedIndex,
              list.indices.contains(index) else { return false }
        switch list[index] {
        case .pinned(let item):
            selectPinned(item)
        case .recent(let item):
            select(name: item.name, type: item.workType)
        }
        return true
    }

    private func closePicker(refocus: Bool) {
        pickerOpenBinding.wrappedValue = false
        nav.highlightedIndex = nil
        nav.lastUnpinned = nil
        if refocus {
            DispatchQueue.main.async { intentFocused.wrappedValue = true }
        }
    }

    private func selectPinned(_ item: SavedActivity) {
        if intentOverride != nil || workTypeOverride != nil {
            intentBinding.wrappedValue = item.name
            workTypeBinding.wrappedValue = item.startableWorkType
        } else {
            store.chooseActivity(item)
        }
        closePicker(refocus: true)
    }

    private func select(name: String, type: WorkType) {
        intentBinding.wrappedValue = name
        workTypeBinding.wrappedValue = type
        closePicker(refocus: true)
    }
}

/// Hosts the inline suggestion list under the activity field.
///
/// The inline chooser sits inside containers whose height resizes synchronously
/// without a SwiftUI layout animation (`NSPopover` in `PopoverNewSessionButton`
/// and the menu-bar panel's `HeroCard`). Animating the enclosing `VStack` made
/// SwiftUI spring `fieldBox` from the shifted vertical centre (±Δh/2), detaching
/// it from the chevron button, and left the retiring list bleeding beneath the
/// controls below on collapse. Keeping the stack's layout unanimated locks
/// `fieldBox` in place on expand and collapse while the card itself settles in
/// from its top edge on appear.
private struct InlineActivityPickerCard<Content: View>: View {
    let reduceMotion: Bool
    @Environment(\.rendersStill) private var rendersStill
    @ViewBuilder let content: Content
    @State private var appeared = false

    private var isSettled: Bool { reduceMotion || rendersStill || appeared }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
        content
            .background(Tokens.Colour.surface, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Tokens.Colour.line))
            .opacity(isSettled ? 1 : 0)
            .scaleEffect(isSettled ? 1 : 0.98, anchor: .top)
            .onAppear {
                if reduceMotion || rendersStill {
                    appeared = true
                } else {
                    withAnimation(Tokens.Motion.reveal) {
                        appeared = true
                    }
                }
            }
    }
}

private enum ActivityEntry {
    case pinned(SavedActivity)
    case recent(QuickStart)
}

private final class ActivityPickerNavState: ObservableObject {
    @Published var highlightedIndex: Int?
    @Published var lastUnpinned: SavedActivity?
}

/// The activity suggestion list with inline pin/unpin controls on every row.
/// Clicking an activity fills the field and closes the chooser; clicking its
/// pin icon toggles pinned status in place without closing the chooser.
private struct ActivityPickerList: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var nav: ActivityPickerNavState
    /// Live-updates category names and icons if edited while the list is open.
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    let currentIntent: String
    let currentWorkType: WorkType
    let compact: Bool
    let allowsInnerScroll: Bool
    let openActivityEditor: ((ActivityEditorRequest) -> Void)?
    let onSelectPinned: (SavedActivity) -> Void
    let onSelectRecent: (QuickStart) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let _ = catalog.allDefinitions.count
        let pinned = store.savedActivities
        let recent = store.recentActivities
        let trimmedIntent = SavedActivities.normalisedName(currentIntent)
        let selectedKey = trimmedIntent.isEmpty ? nil : SavedActivities.key(trimmedIntent)
        let draft = currentWorkType.isBreak
            ? nil
            : SavedActivities.pinnableDraft(currentIntent, saved: pinned, recent: recent)
        let showsLimitNotice = !store.canPinActivity && (!recent.isEmpty || !trimmedIntent.isEmpty)
        let showsEditPinned = !pinned.isEmpty && openActivityEditor != nil
        let hasListContent = !pinned.isEmpty || !recent.isEmpty
        let hasFooter = draft != nil || nav.lastUnpinned != nil || showsLimitNotice || showsEditPinned
        let listRowCount = pinned.count + recent.count
        let scrollLimit = compact ? 6 : 9

        let listBody = VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            if !pinned.isEmpty {
                sectionHeader("Pinned", trailing: !store.canPinActivity
                              ? "\(pinned.count)/\(SavedActivities.limit)" : nil)
                VStack(spacing: 2.zoomed) {
                    ForEach(Array(pinned.enumerated()), id: \.element.id) { index, item in
                        let retiredFallback = WorkType.startable.contains(item.workType)
                            ? nil : item.startableWorkType.displayName
                        ActivityPickerRow(
                            name: item.name,
                            workType: item.workType,
                            retiredFallbackName: retiredFallback,
                            isPinned: true,
                            canPin: true,
                            isSelected: selectedKey == SavedActivities.key(item.name),
                            isHighlighted: nav.highlightedIndex == index,
                            onSelect: { onSelectPinned(item) },
                            onTogglePin: {
                                store.removeSavedActivity(id: item.id)
                                nav.lastUnpinned = item
                                Announcement.post("Unpinned \(item.name)")
                            }
                        )
                    }
                }
            }

            if !pinned.isEmpty && !recent.isEmpty {
                Divider()
                    .padding(.vertical, 2.zoomed)
            }

            if !recent.isEmpty {
                sectionHeader("Recent")
                VStack(spacing: 2.zoomed) {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { offset, item in
                        let index = pinned.count + offset
                        ActivityPickerRow(
                            name: item.name,
                            workType: item.workType,
                            retiredFallbackName: nil,
                            isPinned: false,
                            canPin: store.canPinActivity,
                            isSelected: selectedKey == SavedActivities.key(item.name),
                            isHighlighted: nav.highlightedIndex == index,
                            onSelect: { onSelectRecent(item) },
                            onTogglePin: {
                                if store.pinActivity(item) {
                                    if let unpinned = nav.lastUnpinned,
                                       SavedActivities.key(unpinned.name) == SavedActivities.key(item.name) {
                                        nav.lastUnpinned = nil
                                    }
                                    Announcement.post("Pinned \(item.name)")
                                }
                            }
                        )
                    }
                }
            }

            if !hasListContent && draft == nil && nav.lastUnpinned == nil {
                Text("Activities you start appear here. Click the pin icon beside any activity to keep it at the top.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Tokens.Space.s)
                    .padding(.vertical, Tokens.Space.xs)
            }
        }
        // Keep section insertion/removal unanimated here: the list lives inside
        // self-sizing `NSPopover` and menu-bar containers whose bounds snap
        // synchronously when the Pinned header and divider appear or disappear,
        // so animating the stack's vertical layout shifts rows by ±Δh/2.
        // Individual pin glyphs still swap in place via `symbolSwap()`.

        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            if allowsInnerScroll && listRowCount > scrollLimit {
                ScrollViewReader { proxy in
                    ScrollView { listBody }
                        .frame(height: compact ? 230.zoomed : 320.zoomed)
                        // Down past the last row in view would otherwise move a
                        // highlight nobody can see.
                        .onChange(of: nav.highlightedIndex) { _, index in
                            guard let index else { return }
                            if index < pinned.count {
                                proxy.scrollTo(pinned[index].id)
                            } else if index - pinned.count < recent.count {
                                proxy.scrollTo(recent[index - pinned.count].id)
                            }
                        }
                }
            } else {
                listBody
            }

            if hasFooter {
                if hasListContent {
                    Divider()
                        .padding(.vertical, 2.zoomed)
                }

                if let draft {
                    Button {
                        if store.saveActivity(SavedActivity(name: draft, workType: currentWorkType)) {
                            if let unpinned = nav.lastUnpinned,
                               SavedActivities.key(unpinned.name) == SavedActivities.key(draft) {
                                nav.lastUnpinned = nil
                            }
                            Announcement.post("Pinned \(draft)")
                        }
                    } label: {
                        HStack(spacing: Tokens.Space.s) {
                            Image(systemName: "pin")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.action)
                                .frame(width: 18.zoomed, alignment: .center)
                                .accessibilityHidden(true)
                            Text("Pin “\(draft)”")
                                .font(Tokens.Typography.control)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: Tokens.Space.xs)
                            Text(currentWorkType.displayName)
                                .font(Tokens.Typography.meta)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, Tokens.Space.s)
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                    }
                    .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                    .help("Pin “\(draft)” under \(currentWorkType.displayName)")
                    .accessibilityLabel("Pin \(draft), \(currentWorkType.displayName)")
                }

                if let unpinned = nav.lastUnpinned {
                    HStack(spacing: Tokens.Space.s) {
                        Text("Unpinned “\(unpinned.name)”")
                            .font(Tokens.Typography.meta)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        ZStack {
                            Button("Undo") {
                                if store.saveActivity(unpinned) {
                                    nav.lastUnpinned = nil
                                    Announcement.post("Pinned \(unpinned.name)")
                                }
                            }
                            .buttonStyle(StoryLinkStyle())
                            .disabled(!store.canPinActivity)
                            .accessibilityLabel("Undo unpin \(unpinned.name)")
                        }
                        .help(store.canPinActivity
                              ? "Restore “\(unpinned.name)” to Pinned"
                              : "Up to \(SavedActivities.limit) pinned activities. Unpin one to restore.")
                    }
                    .padding(.horizontal, Tokens.Space.s)
                }

                if showsLimitNotice {
                    Text("Unpin an activity to pin another (\(SavedActivities.limit) max).")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Tokens.Space.s)
                        .padding(.top, 2.zoomed)
                }

                if showsEditPinned, let openActivityEditor {
                    if draft != nil || nav.lastUnpinned != nil || showsLimitNotice {
                        Divider()
                            .padding(.vertical, 2.zoomed)
                    }
                    Button {
                        onDismiss()
                        openActivityEditor(.edit)
                    } label: {
                        HStack(spacing: Tokens.Space.s) {
                            Image(systemName: "slider.horizontal.3")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .frame(width: 18.zoomed, alignment: .center)
                                .accessibilityHidden(true)
                            Text("Edit Pinned…")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Tokens.Space.s)
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                    }
                    .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                    .help("Reorder, rename, or change the category of pinned activities.")
                    .accessibilityLabel("Edit pinned activities")
                }
            }
        }
        .padding(Tokens.Space.s)
    }

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack(spacing: Tokens.Space.xs) {
            Text(title)
                .font(Tokens.Typography.groupLabel)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(Tokens.Typography.meta.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
            }
        }
        .padding(.horizontal, Tokens.Space.s)
        .padding(.top, 2.zoomed)
    }
}

private struct ActivityPickerRow: View {
    let name: String
    let workType: WorkType
    let retiredFallbackName: String?
    let isPinned: Bool
    let canPin: Bool
    let isSelected: Bool
    let isHighlighted: Bool
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    private var rowHelp: String {
        if let retiredFallbackName {
            return "\(name) · \(workType.displayName) (retired; starts as \(retiredFallbackName))"
        }
        return "\(name) · \(workType.displayName)"
    }

    private var spokenLabel: String {
        if let retiredFallbackName {
            return "\(name), \(workType.displayName), retired, starts as \(retiredFallbackName)"
        }
        return "\(name), \(workType.displayName)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        HStack(spacing: Tokens.Space.xs) {
            Button(action: onSelect) {
                HStack(spacing: Tokens.Space.s) {
                    Image(systemName: workType.symbolName)
                        .font(Tokens.Typography.control)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(StoryStyle.workTypeInk(workType))
                        .frame(width: 18.zoomed, alignment: .center)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(Tokens.Typography.control)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let retiredFallbackName {
                            Text("Category retired · uses \(retiredFallbackName)")
                                .font(Tokens.Typography.meta)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(Tokens.Typography.caption)
                            .foregroundStyle(StoryStyle.action)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, Tokens.Space.s)
                .padding(.trailing, Tokens.Space.xs)
                .padding(.vertical, retiredFallbackName == nil ? 0 : 2.zoomed)
                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(isHighlighted ? Tokens.Colour.focus.opacity(0.12) : Color.clear, in: shape)
                .overlay(shape.strokeBorder(isHighlighted ? Tokens.Colour.focus : Color.clear,
                                            lineWidth: 2.zoomed))
                .contentShape(shape)
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
            .help(rowHelp)
            .accessibilityLabel(spokenLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint("Fills the activity field without starting a session.")
            .background(RevealWhenHighlighted(highlighted: isHighlighted))

            ActivityPinButton(name: name, isPinned: isPinned, canPin: canPin, action: onTogglePin)
        }
    }
}

/// Scrolls whichever scroll view holds the row, the list's own or the menu
/// panel's around it, so the row the arrow keys reach is on screen.
struct RevealWhenHighlighted: NSViewRepresentable {
    let highlighted: Bool

    final class Coordinator { var wasHighlighted = false }
    final class RowView: NSView { var isHighlighted = false }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> RowView { RowView() }

    func updateNSView(_ view: RowView, context: Context) {
        view.isHighlighted = highlighted
        let newly = highlighted && !context.coordinator.wasHighlighted
        context.coordinator.wasHighlighted = highlighted
        guard newly else { return }
        // After this layout pass, when the row has its place.
        DispatchQueue.main.async { view.scrollToVisible(view.bounds) }
    }
}

private struct ActivityPinButton: View {
    let name: String
    let isPinned: Bool
    let canPin: Bool
    let action: () -> Void
    @StateObject private var hovered = BoolBox()

    private var enabled: Bool { isPinned || canPin }

    private var iconStyle: AnyShapeStyle {
        if isPinned { return AnyShapeStyle(StoryStyle.action) }
        if !enabled { return AnyShapeStyle(.secondary) } // ink: quiet, disabled at pin limit
        return hovered.value ? AnyShapeStyle(StoryStyle.action) : AnyShapeStyle(StoryStyle.supportingInk)
    }

    private var helpText: String {
        if isPinned { return "Unpin \(name)" }
        if !canPin { return "Up to \(SavedActivities.limit) pinned activities. Unpin one to pin another." }
        return "Pin \(name)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
        // Non-disabled wrapper keeps macOS `.help` tooltips active when the
        // inner button is disabled at the 8-pin limit.
        ZStack {
            Button(action: action) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(Tokens.Typography.body)
                    .symbolSwap()
                    .foregroundStyle(iconStyle)
                    .frame(width: AccessibilityMetrics.minimumTargetSize,
                           height: AccessibilityMetrics.minimumTargetSize)
                    .contentShape(shape)
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
            .disabled(!enabled)
            .accessibilityLabel(isPinned ? "Unpin \(name)" : "Pin \(name)")
            .accessibilityHint(isPinned ? "Removes this activity from Pinned."
                                        : "Keeps this activity at the top of the activity list.")
        }
        .contentShape(shape)
        .onHover { hovered.value = enabled && $0 }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { hovered.value = false }
        }
        .onDisappear { hovered.value = false }
        .help(helpText)
    }
}
