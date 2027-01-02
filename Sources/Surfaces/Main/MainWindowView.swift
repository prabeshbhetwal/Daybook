import SwiftUI

/// The application window is the story: one chrome row that says what you are
/// looking at and what is running. Story, History and Insights are persistent
/// reading workspaces in the content region; session controls expand below the
/// chrome, while Awards and Settings remain attached panels.
struct MainWindowView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: SettingsModel
    @ObservedObject var navigation: MainWindowModel
    /// The welcome. Inert unless it has been begun, which is why every surface
    /// that builds this window can leave it at its default.
    @ObservedObject var firstRun = FirstRunCoach()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    var reviewScrolls = true
    var insightsScrolls = true
    var settingsScrolls = true
    /// Offscreen bitmap captures cannot include a native child window. They
    /// retain the real scrollable content but compose its sheet in this viewport.
    var presentsNativeSheets = true
    @StateObject private var windowSize = SizeBox()
    /// The visible size of the window's screen once the window is known, which
    /// caps the minimum below; zero until then, when the main screen stands in.
    @StateObject private var screenVisible = SizeBox()
    /// Window-scoped hover/info tip coordination so popovers stay isolated per window.
    @StateObject private var tipCenter = TipCenter()
    /// The content minimum at 100%, scaled by the zoom and held to the screen.
    static let minimumBase = CGSize(width: 980, height: 680) // zoom: fixed, the 100% size

    /// The content minimum at 100% with the side panel on show or not: the
    /// panel's width is added, so Story and History keep the room they had.
    static func contentBase(askPanelOpen: Bool) -> CGSize {
        askPanelOpen
            ? CGSize(width: minimumBase.width + AskLayout.panelBaseWidth, height: minimumBase.height)
            : minimumBase
    }

    /// Ask's side panel is on show when it is open, is still the saved choice
    /// (a sheet closed some other way than Settings can leave it open after the
    /// choice became the sheet) and Ask has been started.
    private var askPanelShown: Bool {
        navigation.askPanelOpen && settings.askPlacement == .panel && navigation.askModel != nil
    }

    private var minimum: CGSize {
        ZoomWindowFit.minimum(base: Self.contentBase(askPanelOpen: askPanelShown),
                              screenVisible: screenVisible.value)
    }

    /// Whether this window's screen can hold the side panel at the current
    /// zoom. The model is told, so Ask opens as a sheet where it cannot.
    private var panelHasRoom: Bool {
        AskLayout.panelHasRoom(scale: ZoomModel.shared.scale,
                               visible: ZoomWindowFit.visible(screenVisible: screenVisible.value))
    }

    var body: some View {
      GeometryReader { geometry in
        VStack(spacing: 0) {
            StoryChromeBar(store: store, navigation: navigation,
                           showsAsk: AskChromeButton.isShown(switchOn: settings.showsAskButton))
                .accessibilitySortPriority(3)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                // Above the strip, so the strip slides out from beneath it.
                .zIndex(1)
            Divider()
                .zIndex(1)
            if underlineShown {
                SessionUnderline(store: store, asksAwayQuestion: !storyAsksAwayQuestion)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    // A question comes straight after the chrome, not after
                    // the whole day's story.
                    .accessibilitySortPriority(2)
                    .transition(Tokens.Motion.transition(Tokens.Motion.slideDown,
                                                         reduceMotion: reduceMotion))
            }
            ReadingWithAskPanel(askModel: askPanelShown ? navigation.askModel : nil, navigation: navigation) {
                readingWorkspace
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        .tipLayer(tipCenter)
        // The failure card in the underline mounts with the failure, so the
        // announcement sits here, on the window, which is already there.
        .announcesChanges(to: store.focusOperationFailureAnnouncement)
        // The open report is modal: what is dimmed behind it can be neither
        // tabbed into nor read, so the keyboard and VoiceOver stay inside it.
        .disabled(navigation.reportSession != nil || navigation.whatsNew != nil)
        .accessibilityHidden(navigation.reportSession != nil || navigation.whatsNew != nil)
        .overlayPreferenceValue(CoachAnchorKey.self) { anchors in
            GeometryReader { coachSpace in
                WelcomeCoachOverlay(coach: firstRun, anchors: anchors, proxy: coachSpace)
            }
            // The welcome speaks to whoever is reading, so it is read first.
            .accessibilitySortPriority(4)
        }
        .overlay {
            // Anchor to the finite window, never a long day's document height.
            if !presentsNativeSheets, let presented = navigation.sheet {
                ZStack {
                    Color.black.opacity(0.14)
                    sheetContent(presented, within: geometry.size)
                }
            }
        }
        .overlay {
            // The report is always drawn here, never as a native sheet: it
            // must close on Escape and on a click outside, which a sheet
            // does not do.
            if let session = navigation.reportSession {
                SessionReportOverlay(store: store, session: session, windowSize: geometry.size,
                                     onClose: { navigation.closeReport() })
                    .zIndex(2)
            }
        }
        // Everything above, so What's New is the one thing in focus.
        .blur(radius: navigation.whatsNew == nil ? 0 : 10.zoomed)
        .overlay {
            if let whatsNew = navigation.whatsNew {
                WhatsNewOverlay(whatsNew: whatsNew, windowSize: geometry.size,
                                onClose: navigation.closeWhatsNew)
                    .zIndex(3)
            }
        }
        .clipped()
        // The native sheet is presented outside this reader; it sizes itself
        // to the window it will cover from the size noted here.
        .onAppear { windowSize.value = geometry.size }
        .onChange(of: geometry.size) { _, newSize in windowSize.value = newSize }
      }
        // The title bar is hidden, so the chrome row sits in the traffic
        // lights' own band. Left inside the safe area it started below the
        // 28pt title bar, a gap of empty canvas above every control.
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: minimum.width, minHeight: minimum.height)
        .background(ZoomWindowFit(base: Self.contentBase(askPanelOpen: askPanelShown)) { screenVisible.value = $0 })
        .background(OLEDWindowBackdrop(isOLED: OLEDAppearanceModel.shared.isOLED))
        .background(StoryStyle.canvas)
        // The title bar is hidden, but the window's name is still what the
        // Window menu, Mission Control and the Dock menu list it by.
        .navigationTitle(windowTitle.title)
        .navigationSubtitle(windowTitle.subtitle)
        .environment(\.focusInterfaceDensity, settings.interfaceDensity)
        .zoomRoot()
        .environment(\.focusShowsTimelineLabels, settings.showsTimelineLabels)
        .environment(\.focusExpandsEntryDetails, settings.expandsEntryDetails)
        .environment(\.confirmationPolicy, settings.confirmationPolicy)
        .environment(\.openSessionReport) { session in navigation.openReport(for: session) }
        .environment(\.openSettingsSection) { section in navigation.openSettings(section: section) }
        .environment(\.openAppCategories) { query in navigation.openAppCategories(search: query) }
        .environment(\.openActivityEditor, openActivityEditor)
        .environment(\.openCategoryEditor, openCategoryEditor)
        .environment(\.haptics) { moment in settings.playHaptic(moment) }
        .environment(\.tipCenter, tipCenter)
        .tint(StoryStyle.action)
        .animation(Tokens.Motion.animation(Tokens.Motion.reveal,
                                           reduceMotion: reduceMotion),
                   value: underlineShown)
        .onAppear {
            navigation.connect(to: store)
            firstRun.observe(coachSignals)
        }
        .onChange(of: coachSignals) { _, signals in firstRun.observe(signals) }
        // Only the real window knows its screen; an offscreen capture shows
        // the panel it was asked to show on any machine.
        .onChange(of: panelHasRoom, initial: true) { _, room in
            if presentsNativeSheets { navigation.updateAskPanelRoom(room) }
        }
        // Settings has a window of its own; only Awards and Ask attach here.
        .onChange(of: navigation.sheet, initial: true) { _, sheet in
            if presentsNativeSheets && sheet == .settings { SettingsWindow.open(openWindow) }
        }
        .onChange(of: navigation.settingsOpenRequest) { _, _ in
            if presentsNativeSheets && navigation.sheet == .settings { SettingsWindow.open(openWindow) }
        }
        .sheet(item: Binding(get: { presentsNativeSheets ? Self.nativeSheet(navigation.sheet) : nil },
                             set: { if $0 == nil { navigation.closeSheet() } })) { presented in
            nativeSheetChrome(sheetContent(presented, within: windowSize.value == .zero ? nil : windowSize.value))
        }
        .accessibilityElement(children: .contain)
    }

    private var underlineShown: Bool {
        SessionUnderline.hasContent(store, asksAwayQuestion: !storyAsksAwayQuestion)
    }

    /// Each question has one place: the story's own card where it is on
    /// screen, and the line under the bar everywhere else.
    private var storyAsksAwayQuestion: Bool {
        navigation.workspace == .story && store.storyAsksAwayQuestion(on: store.selectedDay)
    }

    private var windowTitle: MainWindowChrome.WindowTitle {
        MainWindowChrome.windowTitle(workspace: navigation.workspace, storyDay: store.selectedDay,
                                     historyDay: navigation.reviewSelectedDate, now: store.now())
    }

    /// What the window attaches as a sheet: Awards and Ask. Settings has a
    /// window of its own (`SettingsWindow`), so it is never one.
    static func nativeSheet(_ sheet: StorySheetKind?) -> StorySheetKind? {
        sheet == .settings ? nil : sheet
    }

    private func openActivityEditor(_ request: ActivityEditorRequest) {
        ActivityEditorPanel.shared.show(request, store: store)
    }

    /// A category added from any menu becomes the one the next session uses.
    private func openCategoryEditor(_ request: CategoryEditorRequest) {
        CategoryEditorPanel.shared.show(request, model: settings) { definition, wasNew in
            if wasNew { store.workType = definition.workType }
        }
    }

    /// What the welcome's steps are waiting on, gathered from the same state
    /// every other surface reads. Nothing here is staged for the welcome.
    private var coachSignals: FirstRunSignals {
        FirstRunSignals(
            activityFieldEngaged: navigation.activityFieldEngaged,
            sessionRunning: store.state.isRunning,
            otherAppRecorded: store.hasRecordedAppsForSelectedDay)
    }

    private var readingWorkspace: some View {
        Group {
            switch navigation.workspace {
            case .story:
            StoryCanvas(store: store, navigation: navigation, settings: settings,
                        scrolls: reviewScrolls)
            case .history:
                HistoryPages(store: store, navigation: navigation, settings: settings,
                             timelineScrolls: insightsScrolls)
            }
        }
        .transition(Tokens.Motion.transition(Tokens.Motion.unfold, reduceMotion: reduceMotion))
    }

    /// Chrome and environment shared by every native sheet attached to the
    /// main window (Awards and Ask). A native sheet hosts its own `NSWindow`
    /// and SwiftUI tree, so it needs `OLEDWindowBackdrop`, `.tint`, zoom and
    /// panel routes attached directly.
    func nativeSheetChrome<Content: View>(_ content: Content) -> some View {
        content
            .background(OLEDWindowBackdrop(isOLED: OLEDAppearanceModel.shared.isOLED))
            .environment(\.focusInterfaceDensity, settings.interfaceDensity)
            .zoomRoot()
            .environment(\.focusShowsTimelineLabels, settings.showsTimelineLabels)
            // A native sheet is its own view tree: the panels the window
            // opens must be reachable from it too, or a category menu in
            // Settings loses its Add and Edit items.
            .environment(\.openAppCategories) { query in navigation.openAppCategories(search: query) }
            .environment(\.openCategoryEditor, openCategoryEditor)
            .environment(\.openActivityEditor, openActivityEditor)
            .environment(\.confirmationPolicy, settings.confirmationPolicy)
            .environment(\.haptics) { moment in settings.playHaptic(moment) }
            .environment(\.tipCenter, tipCenter)
            .tint(StoryStyle.action)
    }

    /// Attached panels over the story.
    private func sheetContent(_ presented: StorySheetKind, within window: CGSize?) -> some View {
        let size = SettingsLayout.sheetSize(for: presented, within: window)
        return sheetBody(presented)
            .frame(width: size.width, height: size.height)
    }

    private func sheetBody(_ presented: StorySheetKind) -> some View {
        StorySheet(title: presented.title, onClose: { navigation.closeSheet() }, accessory: {
            if presented == .ask, let ask = navigation.askModel { AskNewChatButton(model: ask) }
        }) {
                switch presented {
                case .settings:
                    SettingsView(model: settings, navigation: navigation,
                                 scrolls: settingsScrolls)
                case .awards:
                    AwardsView(store: store, scrolls: insightsScrolls)
                case .dailyReview:
                    DailyReviewView(store: store, navigation: navigation, date: navigation.dayReviewDate,
                                    onFinish: navigation.closeSheet, onLeave: navigation.closeSheet)
                case .patterns:
                    WorkPatternsView(store: store, settings: settings)
                case .ask:
                    if let ask = navigation.askModel { AskSheet(model: ask, navigation: navigation) }
                }
        }
    }
}

/// The story canvas: the column and its rail.
struct StoryCanvas: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var navigation: MainWindowModel
    @ObservedObject var settings: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.focusInterfaceDensity) private var density
    var scrolls = true

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Group {
                if scrolls {
                    ScrollViewReader { proxy in
                        ScrollView { column { proxy.scrollTo($0, anchor: .center) } }
                            .onChange(of: store.awayQuestionRevealRequest) {
                                if let id = store.storyAwayCardID(on: store.selectedDay) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                    }
                } else {
                    column().frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(StoryStyle.canvas)
            Divider()
            Group {
                if scrolls {
                    ScrollView { StoryRail(store: store, navigation: navigation,
                                       settings: settings) }
                } else {
                    StoryRail(store: store, navigation: navigation, settings: settings)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(width: StoryLayout.railWidth)
            .background(StoryStyle.rail)
            .coachAnchor(.rail)
            .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                       value: readingKey)
        }
        // History claims and releases its own visibility as it appears and
        // goes; the window saying "not visible" here un-claimed it whenever
        // the window appeared already on History, and the page went stale.
        .onAppear {
            navigation.connect(to: store)
            store.setDashboardVisible(true)
        }
        .onDisappear {
            store.setDashboardVisible(false)
        }
    }

    private func column(scrollToEntry: ((String) -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xl) {
            DayStoryColumn(store: store, nameSuggester: navigation.nameSuggester, settings: settings,
                           onReview: navigation.openDayReview,
                           scrollToEntry: scrollToEntry)
            // A new day is a new reading, so it is a new view: stepping
            // forward nudges it in from the trailing edge, back from the
            // leading, and a jump settles in place.
            .id(readingKey)
            .transition(Tokens.Motion.transition(readingTransition, reduceMotion: reduceMotion))
        }
        .padding(StoryStyle.columnInsets(for: density))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                   value: readingKey)
    }

    private var readingKey: String { store.dayLabel }

    private var readingTransition: AnyTransition { Tokens.Motion.step(direction: store.dayStep) }

}

/// A sheet that arrives from under the chrome, over a scrim. Escape and the
/// close control both dismiss it; nothing behind it is unloaded.
struct StorySheet<Content: View, Accessory: View>: View {
    let title: String
    let onClose: () -> Void
    /// Beside the close control, for the one sheet that has a control of its
    /// own in its header (Ask's New chat).
    let accessory: Accessory
    let content: Content
    /// A rule or category form open inside the sheet. While there is one,
    /// Escape cancels it instead of closing the sheet over its draft.
    @StateObject private var openForm = OpenInlineFormBox()

    init(title: String, onClose: @escaping () -> Void,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.onClose = onClose
        self.accessory = accessory()
        self.content = content()
    }

    private var closeButton: some View {
        CloseButton(label: "Close \(title)",
                    help: openForm.value == nil ? "Close \(title) (Esc)" : "Close \(title)",
                    escapes: openForm.value == nil, action: onClose)
            // Behind Close rather than beside it: a stack spaces
            // even an empty view, and Close moved while a form was open.
            .background {
                if let form = openForm.value {
                    // Escape's owner while a form is open; clicking
                    // Close still closes the sheet.
                    Button("Cancel \(form.name)", action: form.cancel)
                        .keyboardShortcut(.cancelAction)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
    }

    var body: some View {
        VStack(spacing: 0) {
                HStack {
                    Text(title)
                        .font(Tokens.Typography.heading)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Tokens.Space.m)
                    HStack(spacing: Tokens.Space.s) {
                        accessory
                        closeButton
                    }
                }
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.vertical, Tokens.Space.m)
                .background(Tokens.Colour.surface)
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Tokens.Colour.ground)
        .onPreferenceChange(OpenInlineFormKey.self) { openForm.value = $0 }
        .onExitCommand {
            if let form = openForm.value { form.cancel() } else { onClose() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isModal)
    }
}

extension StorySheet where Accessory == EmptyView {
    /// A sheet whose header holds only its title and Close: Settings, Awards
    /// and the session report.
    init(title: String, onClose: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, onClose: onClose, accessory: { EmptyView() }, content: content)
    }
}

/// The open inline form a sheet has heard about, if any.
final class OpenInlineFormBox: ObservableObject {
    @Published var value: OpenInlineForm?
}

/// A size shared with something outside the view's geometry reader: the
/// window's, for a sheet, or its screen's, for the window's minimum.
final class SizeBox: ObservableObject {
    @Published var value: CGSize = .zero
}
