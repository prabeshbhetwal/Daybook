import SwiftUI
import AppKit
import UniformTypeIdentifiers

final class ActivityRuleEditorState: ObservableObject, FormDraft {
    @Published var selectedID: UUID?
    @Published var name = ""
    @Published var workType: WorkType = .deepWork
    @Published var bundleIDs = Set<String>()
    @Published var enabled = true
    @Published var dwell: TimeInterval = ActivityRule.defaultStartAfter
    @Published var customDwell = ""
    @Published var validationMessage: String?
    @Published var appQuery = ""
    /// Metadata for apps chosen via `NSOpenPanel` outside the standard catalog,
    /// so their real display name and icon stay visible in chips and rule cards.
    @Published var addedApps: [String: InstalledApplication] = [:]
    /// True while the form describes a rule that is not saved yet.
    @Published var isNew = false
    /// The rule a Delete is waiting on the reader to confirm.
    @Published var pendingDeletion: ActivityRule?
    /// Bumped when the reader opens the form, so it scrolls into view and its
    /// name field takes the cursor. The form opening itself on arrival does
    /// not ask: nobody chose it.
    @Published private(set) var focusRequest = 0
    /// The last request acted on. Not published: consuming it must not redraw.
    var consumedFocusRequest = 0

    func requestFocus() { focusRequest += 1 }

    var isOpen: Bool { selectedID != nil }

    func edit(_ rule: ActivityRule) {
        selectedID = rule.id; name = rule.name; workType = rule.workType
        bundleIDs = rule.bundleIDs; enabled = rule.isEnabled
        dwell = ActivityRule.startAfterPresets.contains(rule.startAfter) ? rule.startAfter : -1
        customDwell = dwell == -1 ? String(Int(rule.startAfter)) : ""
        validationMessage = nil
        isNew = false
    }

    func beginNew() {
        selectedID = UUID(); name = ""; workType = .deepWork; bundleIDs = []
        enabled = true; dwell = ActivityRule.defaultStartAfter; customDwell = ""
        validationMessage = nil
        isNew = true
    }

    /// A copy of a rule, ready to be renamed and saved as its own.
    func duplicate(_ rule: ActivityRule) {
        edit(rule)
        selectedID = UUID()
        name = rule.name + " copy"
        isNew = true
    }

    func close() {
        selectedID = nil
        isNew = false
        validationMessage = nil
    }

    func ruleForSaving() -> ActivityRule? {
        let seconds: TimeInterval
        if dwell == -1 {
            switch ActivityRule.validateCustomStartAfter(customDwell) {
            case .success(let value): seconds = value
            case .failure(let error): validationMessage = error.localizedDescription; return nil
            }
        } else { seconds = dwell }
        let cleanName = ActivityRule.normalisedName(name)
        guard !cleanName.isEmpty else { validationMessage = "Enter an activity name."; return nil }
        guard !bundleIDs.isEmpty else { validationMessage = "Choose at least one app."; return nil }
        validationMessage = nil
        return ActivityRule(id: selectedID ?? UUID(), name: cleanName,
            workType: workType, bundleIDs: bundleIDs, isEnabled: enabled, startAfter: seconds)
    }
}

/// Every rule as a card: which apps, what it starts, when. The card's switch
/// turns the rule on and off in place; opening it edits it in the well below.
struct ActivityRulesView: View {
    @ObservedObject var model: SettingsModel
    /// Held by `SettingsDrafts`, not by this page: Settings rebuilds the page
    /// on every page switch or search, and a draft kept here went with it.
    @ObservedObject private var editor: ActivityRuleEditorState
    @Environment(\.focusInterfaceDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scrollSettingsToID) private var scrollSettingsToID

    private static let editorID = "activity-rule-editor"

    init(model: SettingsModel) {
        self.model = model
        _editor = ObservedObject(wrappedValue: SettingsDrafts.of(model).rule)
    }

    var body: some View {
        content
            .onChange(of: editor.focusRequest) {
                // The form opens below the list, often out of sight.
                scrollSettingsToID?(Self.editorID)
            }
        .confirmationDialog("Delete “\(editor.pendingDeletion?.name ?? "")”?",
                            isPresented: Binding(get: { editor.pendingDeletion != nil },
                                                 set: { if !$0 { editor.pendingDeletion = nil } }),
                            titleVisibility: .visible,
                            presenting: editor.pendingDeletion) { rule in
            Button("Delete Rule", role: .destructive) {
                model.removeActivityRule(id: rule.id)
                if editor.selectedID == rule.id { editor.close() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It stops starting sessions. Sessions it already started are kept.")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            SurfacePanel(title: "Rules", layout: density.layout) {
                Text("A rule starts a session by itself once you have been in one of its apps "
                     + "for its wait, files the session under its category and names it after "
                     + "the rule. An app in two rules asks which one, instead of guessing.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                if model.activityRules.isEmpty {
                    EmptyState("No rules yet",
                               detail: "Name an activity and pick the apps that belong to it.",
                               icon: "app.badge.checkmark")
                } else {
                    ForEach(model.activityRules) { rule in
                        ActivityRuleCard(rule: rule,
                                         apps: model.installedAppCatalog.applications,
                                         extraApps: editor.addedApps,
                                         isEditing: editor.selectedID == rule.id && !editor.isNew,
                                         onToggle: { enabled in
                                             var changed = rule
                                             changed.isEnabled = enabled
                                             model.saveActivityRule(changed)
                                         },
                                         onEdit: { open { editor.edit(rule) } },
                                         onDuplicate: { open { editor.duplicate(rule) } },
                                         onDelete: { editor.pendingDeletion = rule })
                    }
                }
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        open { editor.beginNew() }
                    } label: {
                        Label("New Rule", systemImage: "plus")
                    }
                    .buttonStyle(.zoomedBordered)
                    .accessibilityLabel("New Rule")
                }
            }
            if editor.selectedID != nil {
                SurfacePanel(title: editor.isNew ? "New rule" : "Edit rule", layout: density.layout) {
                    ActivityRuleForm(model: model, editor: editor)
                }
                .id(Self.editorID)
                .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
            }
        }
        // The form opens only when a rule is chosen or New rule is pressed.
        // Opening the first rule on arrival put an editor under the list that
        // nobody had asked for.
        .onAppear { model.installedAppCatalog.refresh() }
    }

    private func open(_ change: () -> Void) {
        withAnimation(Tokens.Motion.animation(Tokens.Motion.reveal, reduceMotion: reduceMotion)) { change() }
        editor.requestFocus()
    }
}

/// One rule: its apps' icons, its name and category, its wait, its switch.
struct ActivityRuleCard: View {
    let rule: ActivityRule
    let apps: [InstalledApplication]
    var extraApps: [String: InstalledApplication] = [:]
    let isEditing: Bool
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    private var ruleApps: [InstalledApplication] {
        rule.bundleIDs.sorted().map { id in
            extraApps[id]
                ?? apps.first { $0.bundleID == id }
                ?? InstalledApplication(bundleID: id, name: DailyGoalList.fallbackAppName(id), url: nil, isInstalled: false)
        }
    }

    var body: some View {
        HStack(spacing: Tokens.Space.m) {
            Button(action: onEdit) {
                HStack(spacing: Tokens.Space.m) {
                    iconStrip
                    VStack(alignment: .leading, spacing: 3.zoomed) {
                        HStack(spacing: Tokens.Space.s) {
                            Text(rule.name)
                                .font(Tokens.Typography.rowTitle)
                                .lineLimit(1)
                                .help(rule.name)
                            WorkTypeChip(workType: rule.workType)
                            // Said in words, so an off rule is not told only
                            // by its faded icons.
                            if !rule.isEnabled {
                                Text("Off")
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .fixedSize()
                            }
                        }
                        Text(detail)
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Tokens.Space.s)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.nested))
            .accessibilityLabel([rule.name, rule.workType.displayName, detail, rule.isEnabled ? nil : "off"]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Edit this rule")
            .accessibilityAddTraits(isEditing ? .isSelected : [])
            // The switch speaks its own state; a label that also said "on"
            // was read as "rule on, off".
            Toggle("", isOn: Binding(get: { rule.isEnabled }, set: onToggle))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(Tokens.Zoom.controlSize(.mini))
                .accessibilityLabel("\(rule.name) rule")
            Menu {
                RowContextMenu(items: ActivityRuleMenu.items(), perform: perform)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(Tokens.Typography.control)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(width: AccessibilityMetrics.minimumTargetSize,
                           height: AccessibilityMetrics.minimumTargetSize)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More Actions")
            .accessibilityLabel("More actions for \(rule.name)")
        }
        .padding(.vertical, Tokens.Space.s)
        .padding(.horizontal, Tokens.Space.s)
        .background(isEditing ? Tokens.Colour.focus.opacity(0.10) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
        // The same items as the ellipsis menu beside the switch.
        .contextMenu { RowContextMenu(items: ActivityRuleMenu.items(), perform: perform) }
    }

    private func perform(_ item: ActivityRuleMenu.Item) {
        switch item {
        case .edit: onEdit()
        case .duplicate: onDuplicate()
        case .delete: onDelete()
        }
    }

    /// Up to four icons, overlapping like a stack of cards.
    private var iconStrip: some View {
        HStack(spacing: -6.zoomed) {
            ForEach(Array(ruleApps.prefix(4).enumerated()), id: \.element.id) { index, app in
                Group {
                    if let url = app.url {
                        Image(nsImage: AppIconProvider.shared.icon(forFile: url.path, size: 26.zoomed))
                            .resizable()
                    } else {
                        Image(systemName: "app.dashed")
                            .resizable()
                            .foregroundStyle(StoryStyle.supportingInk)
                            .padding(Tokens.Space.xs)
                    }
                }
                .frame(width: 26.zoomed, height: 26.zoomed)
                .background(StoryStyle.card, in: RoundedRectangle(cornerRadius: 6.zoomed, style: .continuous))
                .zIndex(Double(4 - index))
            }
            if ruleApps.count > 4 {
                Text("+\(ruleApps.count - 4)")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .padding(.leading, 10.zoomed)
            }
        }
        // As wide as a full stack of four, so every rule's name starts at one
        // edge however many apps it has.
        .frame(minWidth: 26.zoomed * 4 - 6.zoomed * 3, alignment: .leading)
        // Only the pictures fade for an off rule: the words beside them stay
        // readable, and "Off" says it.
        .opacity(rule.isEnabled ? 1 : 0.5)
        .accessibilityHidden(true)
    }

    private var detail: String {
        let names = ruleApps.prefix(3).map(\.name).joined(separator: ", ")
        let more = ruleApps.count > 3 ? " +\(ruleApps.count - 3)" : ""
        return [names + more, "starts after \(Tokens.preciseDuration(rule.startAfter))"]
            .joined(separator: " · ")
    }
}

/// The form for one rule: what to call it, where to file it, how long to
/// wait, and which apps belong to it, with the apps running right now one
/// click away.
struct ActivityRuleForm: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var editor: ActivityRuleEditorState
    @FocusState private var nameFocused: Bool
    @FocusState private var customDwellFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.m) {
                TextField("Activity name", text: Binding(get: { editor.name }, set: { typed in
                    editor.name = typed
                    // Typed only, never on opening a rule: a name that spells
                    // a category files the rule there unless picked otherwise.
                    if let named = SessionNaming.category(named: typed) { editor.workType = named }
                }))
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityLabel("Activity name")
                // The same category menu as the session strip, with Add and
                // Edit category, so a rule can file work under a category
                // made on the spot.
                // The app's own box, as the session strip draws it, not the
                // platform's bezel: the same menu, Add and Edit category included.
                // It says "Category" and the chosen one itself.
                WorkTypePicker(selection: $editor.workType)
            }
            if let named = SessionNaming.contradicts(name: editor.name, workType: editor.workType) {
                Label("\(named.displayName) is also a category. Sessions from this rule will count towards "
                      + "\(editor.workType.displayName), not \(named.displayName).",
                      systemImage: "exclamationmark.triangle")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                HStack(spacing: Tokens.Space.m) {
                    Text("Start after")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Picker("Start after", selection: $editor.dwell) {
                        ForEach(ActivityRule.startAfterPresets, id: \.self) {
                            Text(Tokens.preciseDuration($0)).tag($0)
                        }
                        Text("Custom…").tag(-1.0)
                    }
                    .labelsHidden()
                    .fixedSize()
                    if editor.dwell == -1 {
                        HStack(spacing: Tokens.Space.xs) {
                            TextField("30 to 1800", text: $editor.customDwell)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 96.zoomed)
                                .focused($customDwellFocused)
                                .onSubmit(save)
                                .accessibilityLabel("Start after, whole seconds")
                            Text("seconds")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                        }
                    }
                    Spacer(minLength: Tokens.Space.l)
                    // An existing rule's switch is its card's, the one place
                    // it can be turned on and off.
                    if editor.isNew {
                        Toggle(isOn: $editor.enabled) {
                            Text("Use this rule")
                                .font(Tokens.Typography.control)
                                .fixedSize()
                        }
                        .toggleStyle(.switch)
                        .controlSize(Tokens.Zoom.controlSize(.mini))
                        .fixedSize()
                    }
                }
                Text("How long you must be in one of its apps before the session begins.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            chosenApps
            runningNow
            InstalledAppPicker(catalog: model.installedAppCatalog,
                               query: $editor.appQuery,
                               selection: $editor.bundleIDs,
                               onAddCustomApp: { app in
                                   editor.addedApps[app.bundleID] = app
                                   editor.validationMessage = nil
                               },
                               onInvalidApp: { message in
                                   editor.validationMessage = message
                               })
            if let message = editor.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.body).foregroundStyle(Tokens.Colour.danger)
                    .accessibilityLabel("Rule error: \(message)")
            }
            // Return and Escape belong to the rule only while the reader is
            // in it. The form opens by itself on arrival, and as the Settings
            // sheet's own shortcuts it would have saved on a stray Return,
            // while its Escape lost to the sheet's Close and shut Settings.
            // Return in a field saves; Escape inside the form cancels it.
            HStack(spacing: Tokens.Space.m) {
                Button(editor.isNew ? "Add Rule" : "Save Rule", action: save)
                    .buttonStyle(.zoomedBorderedProminent)
                Button("Cancel") { editor.close() }
                    .buttonStyle(.zoomedBordered)
                Spacer(minLength: 0)
                if !editor.isNew, let id = editor.selectedID,
                   let rule = model.activityRules.first(where: { $0.id == id }) {
                    Button("Delete Rule", role: .destructive) { editor.pendingDeletion = rule }
                        .buttonStyle(.zoomedBordered)
                }
            }
        }
        .onExitCommand { editor.close() }
        .preference(key: OpenInlineFormKey.self,
                    value: OpenInlineForm(name: "rule", cancel: { editor.close() }))
        .announcesChanges(to: editor.validationMessage)
        .onAppear(perform: takeFocusIfAsked)
        .onChange(of: editor.focusRequest) { takeFocusIfAsked() }
        .onChange(of: editor.dwell) { _, next in
            editor.validationMessage = nil
            if next == -1 {
                DispatchQueue.main.async { customDwellFocused = true }
            }
        }
        .onChange(of: editor.name) { _, _ in editor.validationMessage = nil }
        .onChange(of: editor.bundleIDs) { _, _ in editor.validationMessage = nil }
        .onChange(of: editor.customDwell) { _, _ in editor.validationMessage = nil }
    }

    private func save() {
        // Saving is finishing: the card above now shows the rule.
        if var rule = editor.ruleForSaving() {
            // The card's switch may have turned an existing rule on or off
            // since the form opened; saving must not undo it.
            if !editor.isNew, let current = model.activityRules.first(where: { $0.id == rule.id }) {
                rule.isEnabled = current.isEnabled
            }
            model.saveActivityRule(rule)
            editor.close()
        }
    }

    private func takeFocusIfAsked() {
        guard editor.focusRequest != editor.consumedFocusRequest else { return }
        editor.consumedFocusRequest = editor.focusRequest
        // The field must be installed before it can take focus.
        DispatchQueue.main.async { nameFocused = true }
    }

    /// The apps in the rule, as chips that remove on click.
    @ViewBuilder private var chosenApps: some View {
        if !editor.bundleIDs.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("In this activity")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                ChipFlow(spacing: Tokens.Space.xs) {
                    ForEach(editor.bundleIDs.sorted(), id: \.self) { id in
                        let app = editor.addedApps[id]
                            ?? model.installedAppCatalog.applications.first { $0.bundleID == id }
                        let appName = app?.name ?? DailyGoalList.fallbackAppName(id)
                        Button {
                            editor.bundleIDs.remove(id)
                        } label: {
                            HStack(spacing: Tokens.Space.xs) {
                                if let url = app?.url {
                                    Image(nsImage: AppIconProvider.shared.icon(forFile: url.path, size: 14.zoomed))
                                        .resizable().frame(width: 14.zoomed, height: 14.zoomed)
                                        .accessibilityHidden(true)
                                }
                                Text(appName).lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .accessibilityHidden(true)
                            }
                            .font(Tokens.Typography.body)
                            .padding(.horizontal, Tokens.Space.s)
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                            .background(Tokens.Colour.focus.opacity(0.12), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true,
                                                     cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                        .help("Remove \(appName) from this activity")
                        .accessibilityLabel("Remove \(appName) from this activity")
                    }
                }
            }
        }
    }

    /// Apps open on the Mac right now that are not in the rule yet: the ones
    /// a person usually means, one click to add.
    @ViewBuilder private var runningNow: some View {
        let running = Self.runningApplications().filter { !editor.bundleIDs.contains($0.bundleID) }
        if !running.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text("Running now")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                ChipFlow(spacing: Tokens.Space.xs) {
                    ForEach(running) { app in
                        Button {
                            editor.bundleIDs.insert(app.bundleID)
                        } label: {
                            HStack(spacing: Tokens.Space.xs) {
                                if let url = app.url {
                                    Image(nsImage: AppIconProvider.shared.icon(forFile: url.path, size: 14.zoomed))
                                        .resizable().frame(width: 14.zoomed, height: 14.zoomed)
                                        .accessibilityHidden(true)
                                }
                                Text(app.name).lineLimit(1)
                                Image(systemName: "plus")
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .accessibilityHidden(true)
                            }
                            .font(Tokens.Typography.body)
                            .padding(.horizontal, Tokens.Space.s)
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                            .background(Tokens.Colour.elevated, in: Capsule())
                            .overlay(Capsule().strokeBorder(Tokens.Colour.line))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true,
                                                     cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                        .help("Add \(app.name) to this activity")
                        .accessibilityLabel("Add \(app.name) to this activity")
                    }
                }
            }
        }
    }

    /// Ordinary apps with a window, not this one and not the system's own.
    static func runningApplications() -> [InstalledApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app -> InstalledApplication? in
                guard let id = app.bundleIdentifier, let name = app.localizedName else { return nil }
                return InstalledApplication(bundleID: id, name: name, url: app.bundleURL)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Counts the picker rows that actually rendered. Production ignores the
/// preference; verification reads it to prove a row exists for each published
/// application, rather than only that a scroll region appeared.
struct InstalledAppRowCountKey: PreferenceKey {
    static let defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
}

struct InstalledAppPicker: View {
    @ObservedObject var catalog: InstalledAppCatalog
    @Binding var query: String
    @Binding var selection: Set<String>
    var onAddCustomApp: ((InstalledApplication) -> Void)? = nil
    var onInvalidApp: ((String) -> Void)? = nil

    private var filtered: [InstalledApplication] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return catalog.applications }
        return catalog.applications.filter {
            $0.name.localizedCaseInsensitiveContains(value)
                || $0.bundleID.localizedCaseInsensitiveContains(value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("All apps")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                // The list below carries this name for VoiceOver.
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.xs) {
                TextField("Search apps", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onExitCommand {
                        if !query.isEmpty { query = "" }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                            .frame(width: AccessibilityMetrics.minimumTargetSize,
                                   height: AccessibilityMetrics.minimumTargetSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(StoryPressStyle(hovers: true,
                                                 cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                    .help("Clear app search")
                    .accessibilityLabel("Clear app search")
                }
                IconButton(systemImage: "arrow.clockwise", help: "Refresh Installed Apps",
                           label: "Refresh installed apps") { catalog.refresh() }
            }
            ScrollView {
                if filtered.isEmpty && !query.isEmpty {
                    VStack(spacing: Tokens.Space.s) {
                        EmptyState("No matching apps",
                                   detail: "Try part of the app's name, or use Add App.",
                                   icon: "magnifyingglass")
                        Button("Clear Search") { query = "" }
                            .buttonStyle(.zoomedBordered)
                    }
                    .padding(.vertical, Tokens.Space.s)
                }
                LazyVStack(alignment: .leading, spacing: 2.zoomed) {
                    ForEach(filtered) { application in
                        let isOn = selection.contains(application.bundleID)
                        Button {
                            if isOn { selection.remove(application.bundleID) }
                            else { selection.insert(application.bundleID) }
                        } label: {
                            HStack(spacing: Tokens.Space.s) {
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(Tokens.Typography.control)
                                    .foregroundStyle(isOn ? AnyShapeStyle(Tokens.Colour.focus)
                                                          : AnyShapeStyle(StoryStyle.supportingInk))
                                    .frame(width: 18.zoomed)
                                if let url = application.url {
                                    Image(nsImage: AppIconProvider.shared.icon(forFile: url.path, size: 22.zoomed))
                                        .resizable().frame(width: 22.zoomed, height: 22.zoomed)
                                        .accessibilityHidden(true)
                                } else {
                                    Image(systemName: "app.dashed")
                                        .foregroundStyle(StoryStyle.supportingInk)
                                        .frame(width: 22.zoomed, height: 22.zoomed)
                                }
                                Text(application.displayName)
                                    .font(Tokens.Typography.control)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Tokens.Space.s)
                            .frame(minHeight: 34.zoomed)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                        .accessibilityLabel(application.displayName)
                        .accessibilityValue(isOn ? "in this activity" : "not in this activity")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .preference(key: InstalledAppRowCountKey.self, value: 1)
                    }
                }
            }
            .frame(minHeight: 120.zoomed, maxHeight: 220.zoomed)
            .padding(.vertical, Tokens.Space.xs)
            .background(StoryStyle.well.opacity(0.5),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.nested, style: .continuous))
            .accessibilityLabel("All apps")
            HStack {
                Button("Add App…", action: addApplication)
                    .buttonStyle(.zoomedBordered)
                if catalog.isLoading { ProgressView().controlSize(Tokens.Zoom.controlSize(.small)) }
            }
        }
    }

    private func addApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let application = InstalledAppCatalog.application(at: url) else {
            onInvalidApp?("That file isn't a macOS app Daybook can identify.")
            return
        }
        onAddCustomApp?(application)
        selection.insert(application.bundleID)
    }
}
