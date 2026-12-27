import SwiftUI
import AppKit

final class ActivityEditorPanelModel: ObservableObject {
    @Published var request: ActivityEditorRequest = .new
    @Published var ticket: UInt64 = 0
}

/// A small floating window for the user's own list of activities: add one,
/// rename, change its category, reorder, remove. Opened from the activity
/// menu, the same way the category panel opens from the category picker.
@MainActor final class ActivityEditorPanel {
    static let shared = ActivityEditorPanel()

    private var panel: NSPanel?
    private var closeObserver: NSObjectProtocol?
    private let model = ActivityEditorPanelModel()
    /// The form, kept here rather than in the view so closing the panel shuts
    /// it at once, not whenever the released view's state happens to go: a
    /// changed form holds every update's relaunch.
    let editor = ActivityEditorState()
    /// The content at 100%. It opens at the zoom, held to its screen, and
    /// `.preferredContentSize` leaves the frame to us: resized on a zoom change.
    static let base = CGSize(width: 460, height: 420) // zoom: fixed, the 100% size
    static var width: CGFloat { base.width.zoomed }
    private var zoomFollower: ZoomFollower?

    var isVisible: Bool { panel?.isVisible ?? false }
    var title: String? { panel?.title }

    func show(_ request: ActivityEditorRequest, store: SessionStore) {
        store.openForms.track(editor)
        model.request = request
        model.ticket &+= 1
        let panel = self.panel ?? makePanel(store: store)
        panel.title = request == .new ? "Pin Activity" : "Pinned Activities"
        if !panel.isVisible { panel.openZoomed(base: Self.base) }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Every `show` starts the form afresh, so nothing in a closed panel is
    /// worth keeping: its window and SwiftUI tree, which would otherwise go on
    /// following the store, are let go and built again on the next `show`.
    func close() {
        guard let panel else { return }
        panel.orderOut(nil)
        release(panel)
    }

    private func release(_ closing: NSPanel) {
        guard panel === closing else { return }
        editor.close()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        zoomFollower = nil
        closing.contentView = nil
        panel = nil
    }

    private func makePanel(store: SessionStore) -> NSPanel {
        let content = ActivityEditorPanelView(store: store, model: model, editor: editor,
                                              onClose: { [weak self] in self?.close() })
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = [.preferredContentSize]
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.base),
                            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.contentView = hosting
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.titlebarAppearsTransparent = true
        // The body carries its own title band, the way the app's sheets do;
        // the window's title only names it in Mission Control.
        panel.titleVisibility = .hidden
        panel.hideStandardButtons()
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        self.panel = panel
        zoomFollower = ZoomFollower {
            guard let visible = panel.screen?.visibleFrame else { return }
            panel.resizeContent(zoomedFrom: Self.base, within: visible)
        }
        // A system close (⌘W) ends the panel the same way `close` does.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel else { return }
                    self.release(panel)
                }
            }
        return panel
    }
}

/// The panel's content, one surface: the pinned list, recent names to pin
/// with a click, and the form, always present. Click a pinned row to edit
/// it in the form; leave the form blank to pin something new.
struct ActivityEditorPanelView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var model: ActivityEditorPanelModel
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    @ObservedObject var editor: ActivityEditorState
    var onClose: () -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Pinned Activities",
                        subtitle: "They lead the activity list, in this order. Anything you type is kept "
                            + "as a recent name on its own; pin the ones you come back to.",
                        onClose: onClose)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.m) {
                    pinnedList
                    if !store.recentActivities.isEmpty, store.canPinActivity { recentPins }
                    form
                }
                .padding(Tokens.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: ActivityEditorPanel.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Tokens.Colour.ground)
        .background(OLEDWindowBackdrop(isOLED: OLEDAppearanceModel.shared.isOLED))
        .tint(Tokens.Colour.focus)
        .zoomRoot()
        .onAppear(perform: consume)
        .onChange(of: model.ticket) { consume() }
        .onChange(of: editor.name) { editor.message = nil }
        .onChange(of: editor.workType) { editor.message = nil }
        // Escape closes the panel from the name field too.
        .onExitCommand(perform: onClose)
    }

    private func consume() {
        let fresh = model.ticket != editor.consumedTicket
        editor.consumedTicket = model.ticket
        // The form is always there; a fresh ask clears it for a new pin, and
        // an empty form on appearance is set up the same way.
        if fresh || editor.editingID == nil { editor.beginNew() }
        // The field exists only after this pass, so the request waits for it.
        DispatchQueue.main.async { nameFocused = true }
    }

    // MARK: List

    @ViewBuilder private var pinnedList: some View {
        if store.savedActivities.isEmpty {
            Text("Nothing pinned yet.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
        } else {
            let items = store.savedActivities
            let rows = VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(item, index: index, total: items.count)
                    if index < items.count - 1 {
                        Divider().padding(.leading, 52.zoomed)
                    }
                }
            }
            Group {
                if items.count > 4 {
                    ScrollView { rows }
                        .frame(height: 210.zoomed)
                } else {
                    rows
                }
            }
            .background(Tokens.Colour.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(Tokens.Colour.line))
        }
    }

    private func row(_ item: SavedActivity, index: Int, total: Int) -> some View {
        let selected = editor.editingID == item.id
        let retired = !WorkType.startable.contains(item.workType)
        let isFirst = index == 0
        let isLast = index == total - 1
        return HStack(spacing: Tokens.Space.xs) {
            Button {
                editor.edit(item)
                DispatchQueue.main.async { nameFocused = true }
            } label: {
                HStack(spacing: Tokens.Space.m) {
                    WorkTypeMark(workType: item.workType, size: 28.zoomed)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name)
                            .font(Tokens.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(item.name)
                        Text(item.workType.displayName + (retired ? " · retired, starts as Deep work" : ""))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: Tokens.Space.xs)
                    Image(systemName: "pencil")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(selected ? AnyShapeStyle(Tokens.Colour.focus) : AnyShapeStyle(StoryStyle.supportingInk))
                        .accessibilityHidden(true)
                }
                .padding(.leading, Tokens.Space.m)
                .padding(.trailing, Tokens.Space.xs)
                .frame(minHeight: 44.zoomed)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: 0))
            .accessibilityLabel("\(item.name), \(item.workType.displayName)")
            .accessibilityHint("Edit this pinned activity")
            .accessibilityAddTraits(selected ? .isSelected : [])

            HStack(spacing: 2.zoomed) {
                inlineRowButton(symbol: "chevron.up",
                                label: "Move \(item.name) up",
                                help: isFirst ? "Already first in the list" : "Move \(item.name) up",
                                disabled: isFirst) {
                    store.moveSavedActivity(id: item.id, up: true)
                }
                inlineRowButton(symbol: "chevron.down",
                                label: "Move \(item.name) down",
                                help: isLast ? "Already last in the list" : "Move \(item.name) down",
                                disabled: isLast) {
                    store.moveSavedActivity(id: item.id, up: false)
                }
                inlineRowButton(symbol: "pin.slash",
                                label: "Unpin \(item.name)",
                                help: "Unpin \(item.name)",
                                disabled: false) {
                    let wasEditing = editor.editingID == item.id
                    store.removeSavedActivity(id: item.id)
                    if wasEditing { editor.beginNew() }
                }
            }
            .padding(.trailing, Tokens.Space.s)
        }
        .background(selected ? StoryStyle.well : Color.clear)
    }

    private func inlineRowButton(symbol: String, label: String, help: String,
                                 disabled: Bool, action: @escaping () -> Void) -> some View {
        ZStack {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .opacity(disabled ? 0.35 : 1)
                    .frame(width: AccessibilityMetrics.minimumTargetSize,
                           height: AccessibilityMetrics.minimumTargetSize)
                    .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
            .disabled(disabled)
            .accessibilityLabel(label)
        }
        .help(help)
    }

    // MARK: Recent

    private var recentPins: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("Recent · click to pin")
                .font(Tokens.Typography.caption)
                .foregroundStyle(StoryStyle.supportingInk)
            ChipFlow(spacing: Tokens.Space.xs) {
                ForEach(store.recentActivities.prefix(6)) { quick in
                    Button { _ = store.pinActivity(quick) } label: {
                        HStack(spacing: Tokens.Space.xs) {
                            WorkTypeMark(workType: quick.workType, size: 20.zoomed)
                            Text(quick.name)
                                .font(Tokens.Typography.body)
                                .lineLimit(1)
                        }
                        .padding(.leading, Tokens.Space.xs)
                        .padding(.trailing, Tokens.Space.m)
                        .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                        .background(Tokens.Colour.elevated, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.capsule))
                    .help("Pin \(quick.name) · \(quick.workType.displayName)")
                    .accessibilityLabel("Pin \(quick.name)")
                }
            }
        }
    }

    // MARK: Form

    private var form: some View {
        let existing = store.savedActivities.firstIndex { $0.id == editor.editingID }
        let isNew = existing == nil
        return VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.m) {
                WorkTypeMark(workType: editor.workType, size: 44.zoomed)
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    HStack(spacing: Tokens.Space.s) {
                        Text(isNew ? "Pin an activity" : "Editing a pinned activity")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                        if !isNew {
                            Button("New") {
                                editor.beginNew()
                                DispatchQueue.main.async { nameFocused = true }
                            }
                                .buttonStyle(StoryLinkStyle())
                                .padding(.leading, Tokens.Space.s)
                                .help("Clear the form to pin a new activity")
                                .accessibilityLabel("Clear the form to pin a new activity")
                        }
                    }
                    TextField("Activity name", text: $editor.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260.zoomed)
                        .focused($nameFocused)
                        .onSubmit(save)
                        .accessibilityLabel("Activity name")
                }
            }
            HStack(spacing: Tokens.Space.s) {
                Text("Category")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                WorkTypePicker(selection: $editor.workType)
            }
            if let message = editor.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
            }
            HStack(spacing: Tokens.Space.s) {
                ZStack {
                    Button(isNew ? "Pin" : "Save", action: save)
                        .buttonStyle(.zoomedBorderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isNew && !store.canPinActivity)
                }
                .help(isNew && !store.canPinActivity ? "Eight is the limit. Unpin one to pin another." : "")
                Spacer(minLength: Tokens.Space.s)
                if let index = existing, let id = editor.editingID {
                    let isFirst = index == 0
                    let isLast = index == store.savedActivities.count - 1
                    ZStack {
                        Button("Move Up") { store.moveSavedActivity(id: id, up: true) }
                            .disabled(isFirst)
                    }
                    .help(isFirst ? "Already first in the list" : "Move up in the pinned list")
                    ZStack {
                        Button("Move Down") { store.moveSavedActivity(id: id, up: false) }
                            .disabled(isLast)
                    }
                    .help(isLast ? "Already last in the list" : "Move down in the pinned list")
                    Button("Unpin", role: .destructive) {
                        store.removeSavedActivity(id: id)
                        editor.beginNew()
                    }
                    .help("Remove from Pinned Activities")
                }
            }
        }
        .padding(Tokens.Space.m)
        .background(Tokens.Colour.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
            .strokeBorder(Tokens.Colour.line))
    }

    private func save() {
        guard let id = editor.editingID else { return }
        let name = SavedActivities.normalisedName(editor.name)
        guard !name.isEmpty else { editor.message = "Give the activity a name."; return }
        if store.saveActivity(SavedActivity(id: id, name: name, workType: editor.workType)) {
            editor.beginNew()
        } else if !store.canPinActivity && !store.savedActivities.contains(where: { $0.id == id }) {
            editor.message = "Eight is the limit. Unpin one to pin another."
        } else {
            editor.message = "“\(name)” is already pinned."
        }
    }
}
