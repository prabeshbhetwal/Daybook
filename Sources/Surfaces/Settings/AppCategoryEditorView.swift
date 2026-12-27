import AppKit
import SwiftUI

/// Draft form state for creating or editing an app category (`AppPurposeDefinition`).
/// Held by `SettingsDrafts` so switching Settings pages or searching never drops an
/// in-progress draft.
final class AppCategoryEditorState: ObservableObject, FormDraft {
    @Published var selectedID: String?
    @Published var name = ""
    @Published var symbolName = WorkTypeSymbols.fallback
    @Published var hue: WorkTypeHue = .blue
    @Published var isFocused = false
    @Published var canBeWatched = false
    @Published var assignedBundleIDs: Set<String> = []
    @Published var typedSymbol = ""
    @Published var validationMessage: String?
    @Published var iconMode: CategoryEditorState.IconMode = .symbol
    @Published var glyphText = ""
    @Published var glyphStyle: WorkTypeSymbols.GlyphStyle = .circle
    @Published var appSearch = ""
    @Published private(set) var focusRequest = 0

    var consumedFocusRequest = 0

    /// The category and its apps as the form opened on them. Only what the
    /// person changed from these is written, so a save never takes back an
    /// app moved or a field changed somewhere else in the meantime.
    private var opened: AppPurposeDefinition?
    private var openedBundleIDs: Set<String> = []

    /// The apps to file here: what is filed here now, with the person's
    /// additions and removals.
    func bundleIDsForSaving(current: Set<String>) -> Set<String> {
        current.union(assignedBundleIDs.subtracting(openedBundleIDs))
            .subtracting(openedBundleIDs.subtracting(assignedBundleIDs))
    }

    var isOpen: Bool { selectedID != nil }

    var isBuiltIn: Bool {
        selectedID.map { AppPurposeCatalog.builtInDefinition(for: $0) != nil } ?? false
    }

    var isUtility: Bool { selectedID == AppPurpose.utility.rawValue }

    func requestFocus() { focusRequest += 1 }

    func edit(_ definition: AppPurposeDefinition, assigned: Set<String>) {
        selectedID = definition.id
        name = definition.name
        symbolName = definition.symbolName
        hue = definition.hue
        isFocused = definition.isFocused
        canBeWatched = definition.canBeWatched
        assignedBundleIDs = assigned
        opened = definition
        openedBundleIDs = assigned
        appSearch = ""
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
        selectedID = AppPurposeCatalog.newCustomID()
        name = ""
        symbolName = WorkTypeSymbols.fallback
        hue = Self.nextHue()
        isFocused = true
        canBeWatched = false
        assignedBundleIDs = []
        opened = nil
        openedBundleIDs = []
        appSearch = ""
        typedSymbol = ""
        iconMode = .symbol
        glyphText = ""
        glyphStyle = .circle
        validationMessage = nil
    }

    func close() {
        selectedID = nil
        validationMessage = nil
        appSearch = ""
    }

    func pickSymbol(_ symbol: String) {
        symbolName = symbol
        typedSymbol = ""
        validationMessage = nil
    }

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

    func definitionForSaving(existing: [AppPurposeDefinition]) -> AppPurposeDefinition? {
        guard let id = selectedID else { return nil }
        let cleanName = AppPurposeDefinition.normalisedName(name)
        guard !cleanName.isEmpty else {
            validationMessage = "Give the app category a name."
            return nil
        }
        if let problem = AppPurposeDefinition.nameProblem(cleanName, for: id, among: existing) {
            validationMessage = problem
            return nil
        }
        guard CategoryEditorState.symbolExists(symbolName) else {
            validationMessage = "Choose an icon."
            return nil
        }
        validationMessage = nil
        let now = existing.first { $0.id == id }
        let was = opened.flatMap { $0.id == id ? $0 : nil }
        // What was typed, or what the category says now when it was not.
        func changed<Value: Equatable>(_ typed: Value, _ field: KeyPath<AppPurposeDefinition, Value>) -> Value {
            guard let was, let now, typed == was[keyPath: field] else { return typed }
            return now[keyPath: field]
        }
        let hue = changed(self.hue, \.hue)
        if let base = AppPurposeCatalog.builtInDefinition(for: id) {
            return AppPurposeDefinition(
                id: base.id,
                name: changed(cleanName, \.name),
                symbolName: changed(symbolName, \.symbolName),
                hue: base.id == AppPurpose.utility.rawValue ? .grey : hue,
                isFocused: base.isFocused,
                canBeWatched: base.canBeWatched
            )
        }
        return AppPurposeDefinition(
            id: id,
            name: changed(cleanName, \.name),
            symbolName: changed(symbolName, \.symbolName),
            hue: hue == .grey ? .blue : hue,
            isFocused: changed(isFocused, \.isFocused),
            canBeWatched: changed(canBeWatched, \.canBeWatched)
        )
    }

    static func nextHue(active: [AppPurposeDefinition] = AppPurposeCatalog.shared.allDefinitions) -> WorkTypeHue {
        let worn = Set(active.map(\.hue))
        return WorkTypeHue.selectable.first { !worn.contains($0) } ?? WorkTypeHue.selectable[0]
    }
}

/// Inline form for creating or editing an app category: name, colour, icon,
/// Focus Score / watching behaviour (for custom categories), and direct app
/// assignment so users can file apps into a dedicated category in one place.
struct AppCategoryEditorForm: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var editor: AppCategoryEditorState
    @ObservedObject private var catalog = AppPurposeCatalog.shared
    let availableApps: [InstalledApplication]
    var onFinished: () -> Void

    @StateObject private var confirmingReset = BoolBox()
    @StateObject private var confirmingDelete = BoolBox()
    @State private var showsCustomIconField = false
    @FocusState private var nameFocused: Bool

    private var selectedDefinition: AppPurposeDefinition? {
        editor.selectedID.flatMap { id in catalog.allDefinitions.first { $0.id == id } }
    }

    private var isNew: Bool { selectedDefinition == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            headerRow
            if !editor.isUtility {
                colourRow
            }
            iconSection
            if !editor.isBuiltIn {
                behaviourSection
            }
            if !editor.isUtility {
                appsSection
            }
            if let message = editor.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(Tokens.Typography.body)
                    .foregroundStyle(Tokens.Colour.danger)
                    .accessibilityLabel("App category error: \(message)")
            }
            actionRow
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App category editor")
        .onExitCommand(perform: onFinished)
        .preference(key: OpenInlineFormKey.self,
                    value: OpenInlineForm(name: "app-category", cancel: onFinished))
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

    /// White reaches 3:1 only on darker hues; lighter hues take near-black
    /// (matching `SettingsPage.glyphColour`).
    private static func previewGlyphColour(for hue: WorkTypeHue) -> Color {
        [.grey, .orange, .green, .teal, .pink, .yellow].contains(hue) ? Color(white: 0.06) : .white
    }

    private var headerRow: some View {
        let previewHue: WorkTypeHue = editor.isUtility ? .grey : editor.hue
        return HStack(spacing: Tokens.Space.m) {
            Image(systemName: editor.symbolName)
                .font(Tokens.Typography.heading)
                .foregroundStyle(OLEDAppearanceModel.shared.isOLED
                    ? Tokens.Colour.onFocus
                    : Self.previewGlyphColour(for: previewHue))
                .frame(width: 44.zoomed, height: 44.zoomed)
                .background(Tokens.Palette.hue(previewHue),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                Text(isNew ? "New app category" : (editor.isBuiltIn ? "Built-in app category" : "Your app category"))
                    .font(Tokens.Typography.body)
                    .foregroundStyle(StoryStyle.supportingInk)
                TextField("App category name", text: $editor.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280.zoomed)
                    .onChange(of: editor.name) { _, value in
                        editor.validationMessage = nil
                        if value.count > AppPurposeDefinition.nameLimit {
                            editor.name = String(value.prefix(AppPurposeDefinition.nameLimit))
                        }
                    }
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityLabel("App category name")
            }
        }
    }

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
                            .frame(width: AccessibilityMetrics.minimumTargetSize,
                                   height: AccessibilityMetrics.minimumTargetSize)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colour")
    }

    private var iconSection: some View {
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
        .help("Choose an Icon by Name")
        .accessibilityLabel("Browse icons")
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
                    if !editor.glyphText.isEmpty { editor.acceptGlyph() }
                }
            }
        }
    }

    private func iconCell(_ symbol: String, selected: Bool, label: String,
                          action: @escaping () -> Void) -> some View {
        let symbolFont = WorkTypeSymbols.glyphText(of: symbol) == nil ? Tokens.Typography.heading : Tokens.Typography.headline
        let previewHue: WorkTypeHue = editor.isUtility ? .grey : editor.hue
        return Button(action: action) {
            Image(systemName: symbol)
                .font(symbolFont)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(selected ? Tokens.Palette.hue(previewHue) : Color.primary.opacity(0.75))
                .frame(width: 34.zoomed, height: 34.zoomed)
                .background(selected ? Tokens.Palette.hue(previewHue).opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                    .strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2.zoomed))
                .contentShape(Rectangle())
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var behaviourSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Toggle("Counts towards Focus Score", isOn: $editor.isFocused)
                .toggleStyle(.switch)
                .controlSize(Tokens.Zoom.controlSize(.mini))
            Text("On: counts towards Focus Score and can have a daily goal. Off: can have a daily limit.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Counts as watching when screen stays awake", isOn: $editor.canBeWatched)
                .toggleStyle(.switch)
                .controlSize(Tokens.Zoom.controlSize(.mini))
            Text("On for video, calls or reading tools that keep the Mac awake while you watch.")
                .font(Tokens.Typography.body)
                .foregroundStyle(StoryStyle.supportingInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var appsSection: some View {
        let assignedApps = availableApps.filter {
            editor.assignedBundleIDs.contains(normalised($0.bundleID))
        }
        let needle = editor.appSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let unassignedApps = availableApps.filter {
            !editor.assignedBundleIDs.contains(normalised($0.bundleID))
        }
        let candidateApps: [InstalledApplication] = {
            if needle.isEmpty {
                return Array(unassignedApps.prefix(8))
            }
            return unassignedApps.filter {
                $0.name.localizedCaseInsensitiveContains(needle)
                    || $0.bundleID.localizedCaseInsensitiveContains(needle)
            }
        }()

        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Text("Apps in this category")
                    .font(Tokens.Typography.label)
                    .foregroundStyle(StoryStyle.supportingInk)
                if !assignedApps.isEmpty {
                    Text("\(assignedApps.count)")
                        .font(Tokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            }

            if !assignedApps.isEmpty {
                ChipFlow(spacing: Tokens.Space.xs) {
                    ForEach(assignedApps) { app in
                        Button {
                            editor.assignedBundleIDs.remove(normalised(app.bundleID))
                        } label: {
                            HStack(spacing: Tokens.Space.xs) {
                                AppIcon(bundleID: app.bundleID, size: 16.zoomed, appName: app.name)
                                Text(app.name)
                                    .font(Tokens.Typography.body)
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(Tokens.Typography.caption)
                                    .foregroundStyle(StoryStyle.supportingInk)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, Tokens.Space.s)
                            .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                            .background(Tokens.Colour.focus.opacity(0.12), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(StoryPressStyle(hovers: true,
                                                     cornerRadius: AccessibilityMetrics.minimumTargetSize / 2))
                        .help("Remove \(app.name) from this category")
                        .accessibilityLabel("Remove \(app.name) from this category")
                    }
                }
            }

            HStack(spacing: Tokens.Space.xs) {
                TextField("Search apps to add…", text: $editor.appSearch)
                    .textFieldStyle(.roundedBorder)
                    .onExitCommand {
                        if !editor.appSearch.isEmpty { editor.appSearch = "" }
                    }
                    .accessibilityLabel("Search apps to add")
                if !editor.appSearch.isEmpty {
                    Button { editor.appSearch = "" } label: {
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
            }

            if !candidateApps.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2.zoomed) {
                        ForEach(candidateApps) { app in
                            Button {
                                editor.assignedBundleIDs.insert(normalised(app.bundleID))
                            } label: {
                                HStack(spacing: Tokens.Space.s) {
                                    AppIcon(bundleID: app.bundleID, size: 18.zoomed, appName: app.name)
                                    Text(app.name)
                                        .font(Tokens.Typography.body)
                                        .lineLimit(1)
                                    Spacer(minLength: Tokens.Space.s)
                                    Image(systemName: "plus.circle")
                                        .font(Tokens.Typography.caption)
                                        .foregroundStyle(Tokens.Colour.focus)
                                        .accessibilityHidden(true)
                                }
                                .padding(.horizontal, Tokens.Space.s)
                                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                            .accessibilityLabel("Add \(app.name) to this category")
                        }
                    }
                }
                .frame(maxHeight: 140.zoomed)
                .background(Tokens.Colour.surface.opacity(0.6),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                    .strokeBorder(Tokens.Colour.line, lineWidth: 1))
                if needle.isEmpty && unassignedApps.count > candidateApps.count {
                    Text("Showing \(candidateApps.count) of \(unassignedApps.count) apps. Search above to find more.")
                        .font(Tokens.Typography.meta)
                        .foregroundStyle(StoryStyle.supportingInk)
                }
            } else if !needle.isEmpty {
                HStack(spacing: Tokens.Space.s) {
                    Text("No matching apps found.")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                    Button("Clear Search") { editor.appSearch = "" }
                        .buttonStyle(StoryLinkStyle())
                }
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: Tokens.Space.s) {
            Button(isNew ? "Add App Category" : "Save", action: save)
                .buttonStyle(.zoomedBorderedProminent)
            Button("Cancel", action: onFinished)
                .buttonStyle(.zoomedBordered)
            Spacer(minLength: Tokens.Space.s)
            if let definition = selectedDefinition {
                if editor.isBuiltIn,
                   model.appPurposeDefinitions.contains(where: { $0.id == definition.id }) {
                    Button("Reset to Default") { confirmingReset.value = true }
                        .buttonStyle(.zoomedBordered)
                        .confirmationDialog("Reset “\(definition.name)” to default?",
                                            isPresented: $confirmingReset.value,
                                            titleVisibility: .visible) {
                            Button("Reset", role: .destructive) {
                                model.resetAppPurpose(id: definition.id)
                                let restored = catalog.definition(for: definition.appPurpose)
                                editor.edit(restored, assigned: model.assignedBundleIDs(for: restored.appPurpose))
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Its name, icon and colour return to the originals. Apps you assigned to it stay here.")
                        }
                } else if !editor.isBuiltIn {
                    let count = model.assignedBundleIDs(for: definition.appPurpose).count
                    Button("Delete", role: .destructive) { confirmingDelete.value = true }
                        .buttonStyle(.zoomedBordered)
                        .confirmationDialog("Delete “\(definition.name)”?",
                                            isPresented: $confirmingDelete.value,
                                            titleVisibility: .visible) {
                            Button("Delete", role: .destructive) {
                                model.deleteAppPurpose(id: definition.id)
                                onFinished()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(count > 0
                                 ? "\(count) assigned \(count == 1 ? "app" : "apps") will return to Daybook's default choice."
                                 : "Removes this app category and any daily goal or limit set for it.")
                        }
                }
            }
        }
    }

    private func takeFocusIfAsked() {
        guard editor.focusRequest != editor.consumedFocusRequest else { return }
        editor.consumedFocusRequest = editor.focusRequest
        DispatchQueue.main.async { nameFocused = true }
    }

    private func save() {
        guard let definition = editor.definitionForSaving(existing: catalog.allDefinitions) else { return }
        let apps = editor.bundleIDsForSaving(current: model.assignedBundleIDs(for: definition.appPurpose))
        model.saveAppPurpose(definition, assignedBundleIDs: editor.isUtility ? nil : apps)
        onFinished()
    }

    private func normalised(_ bundleID: String) -> String {
        ActivityRule.normalisedBundleID(bundleID) ?? bundleID.lowercased()
    }
}
