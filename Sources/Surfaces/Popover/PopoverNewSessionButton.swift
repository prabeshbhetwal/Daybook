import SwiftUI

/// The plus in the Switch to header. It opens the same chooser the idle hero
/// shows (activity, category, Start Focus) and starts through the store's own
/// `start()`, so a new session from here behaves exactly like one from the hero.
struct PopoverNewSessionButton: View {
    @ObservedObject var store: SessionStore
    @State private var isPresented = false
    @State private var draftIntent = ""
    @State private var draftWorkType: WorkType = .deepWork
    @FocusState private var nameFocused: Bool

    var body: some View {
        Button {
            draftIntent = ""
            draftWorkType = store.workType
            isPresented = true
        } label: {
            Image(systemName: "plus")
                .font(Tokens.Typography.label)
                .frame(minWidth: AccessibilityMetrics.minimumTargetSize,
                       minHeight: AccessibilityMetrics.minimumTargetSize)
                .background(isPresented ? StoryStyle.well : Color.clear,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous))
                .accessibilityHidden(true)
        }
        .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
        .foregroundStyle(isPresented
                         ? AnyShapeStyle(StoryStyle.action)
                         : AnyShapeStyle(StoryStyle.supportingInk))
        .help("Start a new session")
        .accessibilityLabel("New session")
        .accessibilityValue(isPresented ? "Expanded" : "Collapsed")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text("New session")
                    .font(Tokens.Typography.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                ActivityChooser(store: store,
                                intentFocused: $nameFocused,
                                compact: true,
                                inlinePicker: true,
                                intentOverride: $draftIntent,
                                workTypeOverride: $draftWorkType) { start() }
                HStack(spacing: Tokens.Space.s) {
                    WorkTypePicker(selection: $draftWorkType)
                    StartButton(title: "Start Focus", fills: true,
                                height: Tokens.Control.compactHeight) { start() }
                        .help("Ends the current session and starts this one")
                }
            }
            .padding(Tokens.Space.l)
            .frame(width: 300.zoomed)
            .zoomRoot()
            .onAppear {
                draftIntent = ""
                draftWorkType = store.workType
                DispatchQueue.main.async { nameFocused = true }
            }
            .onExitCommand { isPresented = false }
        }
    }

    private func start() {
        guard store.start(intent: draftIntent, workType: draftWorkType) else { return }
        draftIntent = ""
        isPresented = false
    }
}
