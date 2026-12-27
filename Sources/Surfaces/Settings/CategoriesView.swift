import SwiftUI
import AppKit

/// The form behind one category: what it is called, how it is drawn, what
/// colour it wears. Built-ins keep their meaning and can only change their
/// look; a category the user made can also say whether watching counts, and
/// can be retired and brought back.
final class CategoryEditorState: ObservableObject, FormDraft {
    @Published var selectedID: String?
    @Published var name = ""
    @Published var symbolName = WorkTypeSymbols.fallback
    @Published var hue: WorkTypeHue = .blue
    @Published var countsWhileWatching = false
    @Published var countsTowardFocus = true
    @Published var dailyGoal: TimeInterval = 0
    @Published var remindsBreaks = true
    @Published var typedSymbol = ""
    @Published var validationMessage: String?
    /// Which half of the icon section is in use: a symbol, or a letter or
    /// number drawn in a shape. Both end as an SF Symbol name.
    @Published var iconMode: IconMode = .symbol
    @Published var glyphText = ""
    @Published var glyphStyle: WorkTypeSymbols.GlyphStyle = .circle

    enum IconMode: String, CaseIterable {
        case symbol, glyph

        var displayName: String { self == .symbol ? "Symbol" : "Letter or number" }
    }
    /// The last editor request acted on, so a ticket is consumed once. Not
    /// published: consuming it must not redraw the form.
    var consumedRequestID: UInt64 = 0
    /// Bumped when the reader opens the form, so it comes into view with the
    /// cursor in its name field.
    @Published private(set) var focusRequest = 0
    /// The last focus request acted on; not published, for the same reason.
    var consumedFocusRequest = 0

    func requestFocus() { focusRequest += 1 }

    /// The category as the form opened on it. A field still showing that is
    /// not the person's change, and must not be written over a newer one: a
    /// goal set from Today while this form was open, say.
    private var opened: WorkTypeDefinition?

    var isBuiltIn: Bool { selectedID.map { WorkType(rawValue: $0).isBuiltIn } ?? false }

    var isOpen: Bool { selectedID != nil }

    func hasUnsavedChanges(against current: WorkTypeDefinition) -> Bool {
        let definition = opened.flatMap { $0.id == current.id ? $0 : nil } ?? current
        return name != definition.name
            || symbolName != definition.symbolName
            || hue != definition.hue
            || countsWhileWatching != definition.countsWhileWatching
            || countsTowardFocus != definition.countsTowardFocus
            || dailyGoal != (definition.dailyGoal ?? 0)
            || remindsBreaks != definition.remindsBreaks
    }

    func edit(_ definition: WorkTypeDefinition) {
        selectedID = definition.isHidden ? nil : definition.id   // a hidden category keeps the form shut
        name = definition.name
        symbolName = definition.symbolName
        hue = definition.hue
        countsWhileWatching = definition.countsWhileWatching
        countsTowardFocus = definition.countsTowardFocus
        dailyGoal = definition.dailyGoal ?? 0
        remindsBreaks = definition.remindsBreaks
        opened = definition
        if let glyph = WorkTypeSymbols.glyphText(of: definition.symbolName) {
            iconMode = .glyph
            glyphText = glyph.text
            glyphStyle = glyph.style
            typedSymbol = ""
        } else {
            iconMode = .symbol
            glyphText = ""
            typedSymbol = WorkTypeSymbols.curated.contains(definition.symbolName) ? "" : definition.symbolName
        }
        validationMessage = nil
    }

    func beginNew() {
        selectedID = WorkTypeCatalog.newCustomID()
        opened = nil
        name = ""
        symbolName = WorkTypeSymbols.fallback
        hue = CategoryEditorState.nextHue()
        countsWhileWatching = false
        countsTowardFocus = true
        dailyGoal = 0
        remindsBreaks = true
        typedSymbol = ""
        iconMode = .symbol
        glyphText = ""
        glyphStyle = .circle
        validationMessage = nil
    }

    /// Takes the letter or number as the icon the moment it is valid; says
    /// what is accepted when it is not.
    func acceptGlyph() {
        let trimmed = glyphText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let symbol = WorkTypeSymbols.glyph(for: trimmed, style: glyphStyle) {
            symbolName = symbol
            glyphText = trimmed.uppercased()
            validationMessage = nil
        } else {
            validationMessage = "Use one letter, or a number from 0 to \(WorkTypeSymbols.glyphNumberLimit)."
        }
    }

    func pickSymbol(_ symbol: String) {
        symbolName = symbol
        typedSymbol = ""
        validationMessage = nil
    }

    func close() {
        selectedID = nil
        validationMessage = nil
    }

    /// Whether macOS has a symbol by this name. The grid only offers names
    /// that do, but a typed name is anyone's guess.
    static func symbolExists(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil
    }

    /// Takes a typed symbol name the moment it resolves, and says so when it
    /// does not, so the preview is never a guess.
    func acceptTypedSymbol() {
        let trimmed = typedSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if CategoryEditorState.symbolExists(trimmed) {
            symbolName = trimmed
            validationMessage = nil
        } else {
            validationMessage = "No system icon has that name."
        }
    }

    /// The category as it will be kept, or nil with the reason shown.
    func definitionForSaving(existing: [WorkTypeDefinition]) -> WorkTypeDefinition? {
        guard let id = selectedID, !WorkType(rawValue: id).definition.isHidden else { return nil }
        let cleanName = WorkTypeDefinition.normalisedName(name)
        guard !cleanName.isEmpty else {
            validationMessage = "Give the category a name."
            return nil
        }
        if let problem = WorkTypeDefinition.nameProblem(cleanName, for: id, among: existing) {
            validationMessage = problem
            return nil
        }
        guard CategoryEditorState.symbolExists(symbolName) else {
            validationMessage = "Choose an icon."
            return nil
        }
        validationMessage = nil
        let base = WorkTypeCatalog.builtInDefinitions.first { $0.id == id }
        let isRest = id == WorkType.breakTime.rawValue
        let now = existing.first { $0.id == id }
        let was = opened.flatMap { $0.id == id ? $0 : nil }
        // What was typed, or what the category says now when it was not.
        func changed<Value: Equatable>(_ typed: Value, _ field: KeyPath<WorkTypeDefinition, Value>) -> Value {
            guard let was, let now, typed == was[keyPath: field] else { return typed }
            return now[keyPath: field]
        }
        // The goal list holds goals, so its figure is the one that is now.
        let goalUntouched = was.map { dailyGoal == ($0.dailyGoal ?? 0) } ?? false
        let goal = goalUntouched ? (WorkType(rawValue: id).dailyGoal ?? 0) : dailyGoal
        return WorkTypeDefinition(
            id: id, name: changed(cleanName, \.name), symbolName: changed(symbolName, \.symbolName),
            hue: base?.hue == .grey ? .grey : changed(hue, \.hue),
            countsWhileWatching: base?.countsWhileWatching ?? changed(countsWhileWatching, \.countsWhileWatching),
            isRetired: now?.isRetired ?? false,
            dailyGoal: isRest || goal <= 0 ? nil : goal,
            remindsBreaks: isRest ? true : changed(remindsBreaks, \.remindsBreaks),
            countsTowardFocus: changed(countsTowardFocus, \.countsTowardFocus))
    }

    /// A colour no active category is wearing, so a new one is told apart at
    /// a glance; the first selectable hue when they are all taken.
    static func nextHue(active: [WorkTypeDefinition] = WorkTypeCatalog.shared.allDefinitions) -> WorkTypeHue {
        let worn = Set(active.filter { !$0.isRetired }.map(\.hue))
        return WorkTypeHue.selectable.first { !worn.contains($0) } ?? WorkTypeHue.selectable[0]
    }
}

/// The Categories settings section: every category the app knows, and the
/// form for the one being edited. "Add category…" in any picker lands here
/// with the form already open.
struct CategoriesView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    /// Held by `SettingsDrafts`, not by this page: Settings rebuilds the page
    /// on every page switch or search, and a draft kept here went with it.
    @ObservedObject private var editor: CategoryEditorState
    @Environment(\.categoryEditorRequest) private var request
    @Environment(\.scrollSettingsToID) private var scrollSettingsToID
    @State private var pendingRetirement: WorkTypeDefinition?

    private static let editorID = "category-editor"

    init(model: SettingsModel) {
        self.model = model
        _editor = ObservedObject(wrappedValue: SettingsDrafts.of(model).category)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("What a session is filed under. Rename or re-icon any of them; "
                     + "add your own for work these do not describe.")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.m)
                Button("New Session Category") {
                    editor.beginNew()
                    editor.requestFocus()
                }
                .buttonStyle(.zoomedBordered)
            }
            VStack(spacing: 2.zoomed) {
                ForEach(catalog.allDefinitions) { definition in
                    row(definition)
                }
            }
            if editor.selectedID != nil { editorForm.id(Self.editorID) }
        }
        .onChange(of: editor.focusRequest) {
            // The form opens under the whole list, out of sight.
            scrollSettingsToID?(Self.editorID)
        }
        .onAppear(perform: consumeRequest)
        .onChange(of: request) { consumeRequest() }
        .confirmationDialog("Retire “\(pendingRetirement?.name ?? "")”?",
                            isPresented: Binding(get: { pendingRetirement != nil },
                                                 set: { if !$0 { pendingRetirement = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingRetirement) { definition in
            Button("Retire", role: .destructive) {
                model.setCategoryRetired(id: definition.id, true)
                if editor.selectedID == definition.id { editor.close() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Stops offering this category for new sessions. Sessions already filed under it keep it, and you can restore it here anytime.")
        }
    }

    private func consumeRequest() {
        guard let request, request.id != editor.consumedRequestID else { return }
        editor.consumedRequestID = request.id
        switch request.request {
        case .new:
            editor.beginNew()
        case .edit(let type):
            editor.edit(catalog.definition(for: type))
        }
        editor.requestFocus()
    }

    private func row(_ definition: WorkTypeDefinition) -> some View {
        let type = definition.workType
        let isSelected = editor.selectedID == definition.id
        let isEdited = model.isEditedBuiltIn(definition.id)
        let menuItems = CategoryRowMenu.items(
            isRetired: definition.isRetired,
            isBreak: type == .breakTime,
            isLastStartable: WorkType.startable.filter { $0 != type }.isEmpty)
        return HStack(spacing: Tokens.Space.xs) {
            Button {
                if isSelected {
                    if editor.hasUnsavedChanges(against: definition) {
                        editor.requestFocus()
                    } else {
                        editor.close()
                    }
                } else {
                    editor.edit(definition)
                    editor.requestFocus()
                }
            } label: {
                HStack(spacing: Tokens.Space.m) {
                    WorkTypeMark(workType: type, size: 28.zoomed)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(definition.name)
                            .font(Tokens.Typography.rowTitle.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(definition.isRetired ? AnyShapeStyle(StoryStyle.supportingInk)
                                                                  : AnyShapeStyle(.primary))
                        Text(rowDetail(definition, edited: isEdited))
                            .font(Tokens.Typography.body)
                            .foregroundStyle(StoryStyle.supportingInk)
                    }
                    Spacer(minLength: Tokens.Space.s)
                    Image(systemName: "chevron.right")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Tokens.Space.s)
                .frame(minHeight: 40.zoomed)
                .contentShape(Rectangle())
            }
            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.well))
            .accessibilityLabel("\(definition.name), \(rowDetail(definition, edited: isEdited))")
            .accessibilityHint("Edit this category")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Menu {
                RowContextMenu(items: menuItems) { item in
                    perform(item, on: definition)
                }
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
            .accessibilityLabel("More actions for \(definition.name)")
        }
        .padding(.trailing, Tokens.Space.xs)
        .background(isSelected ? Tokens.Colour.focus.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
        .contextMenu {
            RowContextMenu(items: menuItems) { item in
                perform(item, on: definition)
            }
        }
    }

    /// What the editor's own buttons do, without opening the editor first.
    /// An editor already open on this category follows the change, as it does
    /// when its own button is pressed.
    private func perform(_ item: CategoryRowMenu.Item, on definition: WorkTypeDefinition) {
        switch item {
        case .edit:
            editor.edit(definition)
            editor.requestFocus()
        case .restore:
            model.setCategoryRetired(id: definition.id, false)
            if editor.selectedID == definition.id { editor.edit(catalog.definition(for: definition.workType)) }
        case .retire:
            pendingRetirement = definition
        }
    }

    private func rowDetail(_ definition: WorkTypeDefinition, edited: Bool) -> String {
        if definition.isRetired { return "Retired · kept for old sessions" }
        var parts = [definition.workType.isBuiltIn ? "Built in" : "Yours"]
        if edited { parts.append("edited") }
        if let goal = definition.dailyGoal { parts.append("\(Tokens.duration(goal)) a day") }
        if definition.countsWhileWatching { parts.append("counts while watching") }
        if !definition.remindsBreaks, definition.workType != .breakTime { parts.append("no break reminders") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Form

    private var editorForm: some View {
        CategoryEditorForm(model: model, editor: editor, onFinished: { editor.close() })
            .padding(Tokens.Space.m)
            .background(StoryStyle.well, in: RoundedRectangle(cornerRadius: Tokens.Radius.nested))
    }
}

/// The form for one category: preview and name, colour, icon, what watching
/// means, and the actions that fit the category's kind. Shared by the
/// Settings section and the floating panel the pickers open, so the two never
/// drift apart.
struct CategoryEditorForm: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var editor: CategoryEditorState
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    /// Called when the form is done with — saved, cancelled, or retired.
    var onFinished: () -> Void
    /// Called after a save with the kept definition and whether it was new,
    /// so a picker that opened the form can select what was just made.
    var onSaved: ((WorkTypeDefinition, Bool) -> Void)?
    /// True only when hosted in the standalone floating `CategoryEditorPanel`;
    /// inline Settings forms omit `.defaultAction` so Return isn't stolen from
    /// Settings Search or secondary inputs.
    var usesDefaultAction = false
    @StateObject private var confirmingReset = BoolBox()
    @StateObject private var confirmingRetire = BoolBox()
    @State private var showsCustomIconField = false
    @FocusState private var nameFocused: Bool

    private var selectedDefinition: WorkTypeDefinition? {
        editor.selectedID.flatMap { id in catalog.allDefinitions.first { $0.id == id } }
    }

    private var isNew: Bool { selectedDefinition == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.m) {
                WorkTypeMark(workType: WorkType(rawValue: editor.selectedID ?? ""), size: 44.zoomed,
                             symbolOverride: editor.symbolName,
                             hueOverride: editor.selectedID == WorkType.breakTime.rawValue ? .grey : editor.hue)
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(isNew ? "New session category" : (editor.isBuiltIn ? "Built-in session category" : "Your session category"))
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                    TextField("Category name", text: $editor.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280.zoomed)
                        .onChange(of: editor.name) { _, value in
                            editor.validationMessage = nil
                            if value.count > WorkTypeDefinition.nameLimit {
                                editor.name = String(value.prefix(WorkTypeDefinition.nameLimit))
                            }
                        }
                        .focused($nameFocused)
                        .onSubmit(save)
                        .accessibilityLabel("Category name")
                }
            }
            if editor.selectedID != WorkType.breakTime.rawValue {
                colourRow
            }
            iconGrid
            if editor.selectedID != WorkType.breakTime.rawValue {
                behaviourRows
            }
            if !editor.isBuiltIn {
                PreferenceRow(title: "Counts while watching",
                              detail: "On for things attended rather than done, such as a call or a lecture. "
                                  + "When off, watching without typing pauses the clock.") {
                    Toggle("Counts while watching", isOn: $editor.countsWhileWatching)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(Tokens.Zoom.controlSize(.mini))
                }
            }
            if let message = editor.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .accessibilityLabel("Category error: \(message)")
            }
            HStack(spacing: Tokens.Space.s) {
                if usesDefaultAction {
                    Button(isNew ? "Add Session Category" : "Save", action: save)
                        .buttonStyle(.zoomedBorderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(isNew ? "Add Session Category" : "Save", action: save)
                        .buttonStyle(.zoomedBorderedProminent)
                }
                // No Escape shortcut here: the sheet's or panel's own Close
                // holds it, and two made which one won a guess. Escape inside
                // the form cancels it through `onExitCommand` below.
                Button("Cancel", action: onFinished)
                    .buttonStyle(.zoomedBordered)
                Spacer(minLength: Tokens.Space.s)
                if let definition = selectedDefinition {
                    if !definition.isRetired, model.isEditedBuiltIn(definition.id) {
                        Button("Reset to Default") { confirmingReset.value = true }
                            .buttonStyle(.zoomedBordered)
                            .confirmationDialog("Reset “\(definition.name)” to default?",
                                                isPresented: $confirmingReset.value,
                                                titleVisibility: .visible) {
                                Button("Reset", role: .destructive) {
                                    model.resetCategory(id: definition.id)
                                    editor.edit(catalog.definition(for: definition.workType))
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Its name, icon and colour return to the originals. Its daily goal "
                                     + "is removed, and break reminders go back to the default.")
                            }
                    }
                    if definition.isRetired {
                        Button("Restore") {
                            model.setCategoryRetired(id: definition.id, false)
                            editor.edit(catalog.definition(for: definition.workType))
                        }
                        .buttonStyle(.zoomedBordered)
                    } else if definition.workType != .breakTime {
                        // Built in or your own: any category but Break can go.
                        // The last one that can start a session stays.
                        let lastStartable = WorkType.startable.filter { $0 != definition.workType }.isEmpty
                        Group {
                            Button("Retire", role: .destructive) {
                                confirmingRetire.value = true
                            }
                            .buttonStyle(.zoomedBordered)
                            .disabled(lastStartable)
                            .confirmationDialog("Retire “\(definition.name)”?",
                                                isPresented: $confirmingRetire.value,
                                                titleVisibility: .visible) {
                                Button("Retire", role: .destructive) {
                                    model.setCategoryRetired(id: definition.id, true)
                                    onFinished()
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Stops offering this category for new sessions. Sessions already filed under it keep it, and you can restore it here anytime.")
                            }
                        }
                        .help(lastStartable
                              ? "The last category that can start a session stays."
                              : "Stops offering this category. Sessions already filed under it keep it.")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Category editor")
        .onExitCommand(perform: onFinished)
        .preference(key: OpenInlineFormKey.self,
                    value: OpenInlineForm(name: "category", cancel: onFinished))
        .announcesChanges(to: editor.validationMessage)
        .onAppear {
            showsCustomIconField = !editor.typedSymbol.isEmpty
            takeFocusIfAsked()
        }
        .onChange(of: editor.focusRequest) { takeFocusIfAsked() }
        .onChange(of: editor.selectedID) {
            showsCustomIconField = !editor.typedSymbol.isEmpty
        }
    }

    private func takeFocusIfAsked() {
        guard editor.focusRequest != editor.consumedFocusRequest else { return }
        editor.consumedFocusRequest = editor.focusRequest
        // The field must be installed before it can take focus.
        DispatchQueue.main.async { nameFocused = true }
    }

    private func save() {
        let wasNew = isNew
        guard let definition = editor.definitionForSaving(existing: model.namedCategories) else { return }
        guard model.saveCategory(definition) else {
            editor.validationMessage = "You can keep up to \(DailyGoalList.maximum) goals. "
                + "Remove one to set a goal here."
            return
        }
        onSaved?(definition, wasNew)
        onFinished()
    }

    /// The save path without a click, for verification.
    func commitForTesting() { save() }

    private var colourRow: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("Colour")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityHidden(true)
            HStack(spacing: Tokens.Space.s) {
                ForEach(WorkTypeHue.selectable, id: \.self) { hue in
                    let isSelected = editor.hue == hue
                    Button { editor.hue = hue } label: {
                        Circle()
                            .fill(Tokens.Palette.swatchHue(hue))
                            .frame(width: 22.zoomed, height: 22.zoomed)
                            .overlay {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(Tokens.Typography.micro)
                                        .foregroundStyle(Tokens.Palette.onSwatch(hue))
                                        .accessibilityHidden(true)
                                }
                            }
                            .overlay(
                                Circle().strokeBorder(Color.primary.opacity(isSelected ? 0.9 : 0),
                                                      lineWidth: 2.zoomed)
                                    .padding(-3.zoomed))
                            .frame(width: AccessibilityMetrics.minimumTargetSize, height: AccessibilityMetrics.minimumTargetSize)
                            .contentShape(Circle())
                    }
                    .buttonStyle(StoryPressStyle(hovers: true,
                                                 cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                    .help(hue.displayName)
                    .accessibilityLabel(hue.displayName)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        // The caption names the group, so a swatch is heard as a colour.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colour")
    }

    private var iconGrid: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Text("Icon")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .accessibilityHidden(true)
                Picker("Icon kind", selection: $editor.iconMode) {
                    ForEach(CategoryEditorState.IconMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Icon kind")
                Spacer(minLength: 0)
                if editor.iconMode == .symbol { browseMenu }
            }
            if editor.iconMode == .symbol {
                symbolGrid
                DisclosureGroup(isExpanded: $showsCustomIconField) {
                    let canUseSymbol = !editor.typedSymbol.trimmingCharacters(in: .whitespaces).isEmpty
                    HStack(spacing: Tokens.Space.s) {
                        TextField("System icon name, such as “cpu.fill”", text: $editor.typedSymbol)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 320.zoomed)
                            .onSubmit { editor.acceptTypedSymbol() }
                            .onExitCommand {
                                if !editor.typedSymbol.isEmpty {
                                    editor.typedSymbol = ""
                                } else {
                                    showsCustomIconField = false
                                }
                            }
                            .accessibilityLabel("System icon name")
                        Group {
                            Button("Use") { editor.acceptTypedSymbol() }
                                .buttonStyle(.zoomedBordered)
                                .disabled(!canUseSymbol)
                                .accessibilityLabel("Use system icon")
                        }
                        .help(canUseSymbol ? "Apply this system icon" : "Type a macOS system icon name first")
                    }
                    .padding(.top, Tokens.Space.xs)
                } label: {
                    Text("Custom system icon")
                        .font(Tokens.Typography.body)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            } else {
                glyphPane
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }

    /// Every curated symbol, grouped, as a pull-down: for finding by name
    /// what the grid shows only as a picture.
    private var browseMenu: some View {
        Menu {
            ForEach(WorkTypeSymbols.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.symbols, id: \.self) { symbol in
                        Button { editor.pickSymbol(symbol) } label: {
                            Label(WorkTypeSymbols.title(for: symbol), systemImage: symbol)
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
        } label: {
            Label("Browse", systemImage: "square.grid.2x2")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .buttonStyle(.zoomedBordered)
        .fixedSize()
        .help("Choose a Symbol by Name")
        .accessibilityLabel("Browse symbols")
    }

    private var symbolGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 34.zoomed, maximum: 40.zoomed), spacing: Tokens.Space.xs)],
                  spacing: Tokens.Space.xs) {
            ForEach(WorkTypeSymbols.curated, id: \.self) { symbol in
                iconCell(symbol, selected: editor.symbolName == symbol,
                         label: WorkTypeSymbols.title(for: symbol)) {
                    editor.pickSymbol(symbol)
                }
            }
        }
    }

    /// A letter or number in a circle or square: "B" for Browsing, "1" for
    /// the first thing of the day, however the user thinks of it.
    private var glyphPane: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34.zoomed, maximum: 40.zoomed), spacing: Tokens.Space.xs)],
                      spacing: Tokens.Space.xs) {
                ForEach(WorkTypeSymbols.glyphChoices, id: \.self) { text in
                    let symbol = WorkTypeSymbols.glyph(for: text, style: editor.glyphStyle) ?? WorkTypeSymbols.fallback
                    iconCell(symbol, selected: editor.symbolName == symbol, label: text) {
                        editor.glyphText = text
                        editor.acceptGlyph()
                    }
                }
            }
            HStack(spacing: Tokens.Space.s) {
                let canUseGlyph = !editor.glyphText.trimmingCharacters(in: .whitespaces).isEmpty
                TextField("Letter, or a number up to \(WorkTypeSymbols.glyphNumberLimit)", text: $editor.glyphText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220.zoomed)
                    .onSubmit { editor.acceptGlyph() }
                    .onExitCommand {
                        if !editor.glyphText.isEmpty { editor.glyphText = "" }
                    }
                    .accessibilityLabel("Letter or number")
                Group {
                    Button("Use") { editor.acceptGlyph() }
                        .buttonStyle(.zoomedBordered)
                        .disabled(!canUseGlyph)
                        .accessibilityLabel("Use letter or number")
                }
                .help(canUseGlyph ? "Use this letter or number as the icon" : "Type a letter or number first")
                Spacer(minLength: Tokens.Space.s)
                Picker("Shape", selection: $editor.glyphStyle) {
                    ForEach(WorkTypeSymbols.GlyphStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Shape")
                .onChange(of: editor.glyphStyle) {
                    // The shape changed under a chosen letter: re-cut it.
                    if !editor.glyphText.isEmpty { editor.acceptGlyph() }
                }
            }
        }
    }

    private func iconCell(_ symbol: String, selected: Bool, label: String,
                          action: @escaping () -> Void) -> some View {
        // A letter cut out of a filled shape reads smaller than a pictogram
        // of the same point size; give it a little more.
        let symbolFont = WorkTypeSymbols.glyphText(of: symbol) == nil ? Tokens.Typography.heading : Tokens.Typography.headline
        return Button(action: action) {
            Image(systemName: symbol)
                .font(symbolFont)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(selected ? Tokens.Palette.hue(editor.hue) : Color.primary.opacity(0.75))
                .frame(width: 34.zoomed, height: 34.zoomed)
                .background(selected ? Tokens.Palette.hue(editor.hue).opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                // The colour swatches' ring, so the chosen icon is not told by
                // tint alone.
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                    .strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2.zoomed))
                .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
