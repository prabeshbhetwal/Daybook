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
                        subtitle: "They lead the activity menu, in this order. Anything you type is kept "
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
            VStack(spacing: 0) {
                ForEach(Array(store.savedActivities.enumerated()), id: \.element.id) { index, item in
                    row(item)
                    if index < store.savedActivities.count - 1 {
                        Divider().padding(.leading, 52.zoomed)
                    }
                }
            }
            .background(Tokens.Colour.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous)
                .strokeBorder(Tokens.Colour.line))
        }
    }

    private func row(_ item: SavedActivity) -> some View {
        let selected = editor.editingID == item.id
        let retired = !WorkType.startable.contains(item.workType)
        return Button { editor.edit(item) } label: {
            HStack(spacing: Tokens.Space.m) {
                WorkTypeMark(workType: item.workType, size: 28.zoomed)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(Tokens.Typography.rowTitle)
                    Text(item.workType.displayName + (retired ? " · retired, starts as Deep work" : ""))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
                Spacer(minLength: Tokens.Space.s)
                Image(systemName: "pencil")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(selected ? AnyShapeStyle(Tokens.Colour.focus) : AnyShapeStyle(StoryStyle.supportingInk))
            }
            .padding(.horizontal, Tokens.Space.m)
            .frame(minHeight: 44.zoomed)
            .background(selected ? StoryStyle.well : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: 0))
        .accessibilityLabel("\(item.name), \(item.workType.displayName)")
        .accessibilityHint("Edit this pinned activity")
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: 14.zoomed))
                    .help("Pin \(quick.name)")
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
                            Button("New") { editor.beginNew() }
                                .buttonStyle(StoryLinkStyle())
                                .padding(.leading, Tokens.Space.s)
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
                Button(isNew ? "Pin" : "Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isNew && !store.canPinActivity)
                    .help(isNew && !store.canPinActivity ? "Eight is the limit. Unpin one to pin another." : "")
                Spacer(minLength: Tokens.Space.s)
                if let index = existing, let id = editor.editingID {
                    Button("Move Up") { store.moveSavedActivity(id: id, up: true) }
                        .disabled(index == 0)
                    Button("Move Down") { store.moveSavedActivity(id: id, up: false) }
                        .disabled(index == store.savedActivities.count - 1)
                    Button("Unpin", role: .destructive) {
                        store.removeSavedActivity(id: id)
                        editor.beginNew()
                    }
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
