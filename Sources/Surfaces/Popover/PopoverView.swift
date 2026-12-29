import SwiftUI
import AppKit

/// A compact Focus entry point: shared operational hero, no Today/Review/
/// Insights dashboard, then at most three continuations and explicit routes.
struct PopoverView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: SettingsModel
    @FocusState private var intentFocused: Bool
    @StateObject private var tips = TipCenter()
    /// Measured height of the single overflow body. A `ScrollView` reports no
    /// intrinsic height, and this panel is sized to its content, so without
    /// measuring it collapsed to nothing.
    @StateObject private var contentHeight = HeightBox()
    var onOpenApplication: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onOpenPomodoroSettings: (() -> Void)? = nil
    /// Nil when nothing can route to Settings — the snapshot harness — so the
    /// pickers do not offer a door that opens on nothing.
    var onOpenCategoryEditor: ((CategoryEditorRequest) -> Void)? = nil
    var onOpenActivityEditor: ((ActivityEditorRequest) -> Void)? = nil

    /// Overridden by the snapshot harness so its output does not depend on the
    /// display the build machine happens to have attached.
    var metricsOverride: PopoverMetrics?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var metrics: PopoverMetrics {
        metricsOverride
            ?? PopoverMetrics.fitting(NSScreen.main?.visibleFrame.size
                                      ?? CGSize(width: 1_440, height: 900)) // zoom: fixed, a screen's size
    }

    /// `ScrollView` has no intrinsic content under `ImageRenderer`, so the
    /// snapshot harness renders the panel unscrolled. Same views either way.
    var scrolls: Bool = true

    var body: some View {
        let metrics = self.metrics
        return VStack(alignment: .leading,
                      spacing: settings.interfaceDensity == .compact
                        ? max(Tokens.Space.xs, metrics.stackSpacing - 4.zoomed)
                        : metrics.stackSpacing) {
            operationalContent(cap: bodyCap(metrics))
            PopoverFooter(onOpenApplication: onOpenApplication,
                          onOpenSettings: onOpenSettings)
        }
        .padding(settings.interfaceDensity == .compact
                 ? max(Tokens.Space.m, metrics.outerPadding - 4.zoomed)
                 : metrics.outerPadding)
        .frame(width: metrics.width)
        .background(Tokens.Colour.ground)
        .background {
            if !OLEDAppearanceModel.shared.isOLED {
                Rectangle().fill(.regularMaterial)
            }
        }
        .background(OLEDWindowBackdrop(isOLED: OLEDAppearanceModel.shared.isOLED))
        .environment(\.focusInterfaceDensity, settings.interfaceDensity)
        .zoomRoot()
        .environment(\.focusShowsTimelineLabels, settings.showsTimelineLabels)
        .environment(\.openCategoryEditor, onOpenCategoryEditor)
        .environment(\.openActivityEditor, onOpenActivityEditor)
        .tint(OLEDAppearanceModel.shared.isOLED ? StoryStyle.action : nil)
        .tipLayer(tips)
        .onAppear {
            store.refresh()
            DispatchQueue.main.async { intentFocused = store.isIdle }
        }
    }

    private func bodyCap(_ metrics: PopoverMetrics) -> CGFloat {
        let padding = settings.interfaceDensity == .compact
            ? max(Tokens.Space.m, metrics.outerPadding - 4.zoomed) : metrics.outerPadding
        return max(1, metrics.maxHeight - (padding * 2) - 52.zoomed - metrics.stackSpacing)
    }

    @ViewBuilder private func operationalContent(cap: CGFloat) -> some View {
        let content = VStack(alignment: .leading, spacing: metrics.stackSpacing) {
            HeroCard(store: store, intentFocused: $intentFocused,
                     dense: metrics.dense)
            if store.focusSurfaceComposition.mode == .idle, let card = store.beforeMeetingCard {
                let featured = store.focusNextStep
                let visibleRows = store.focusSurfaceComposition.showsContinuationSection
                    ? FocusContinuationSource.rows(
                        threads: store.continuableThreads,
                        quickStarts: store.quickStarts,
                        limit: 3,
                        featured: featured,
                        parked: store.isIdle && !store.automationWaits ? store.parkedWork : []
                    )
                    : []
                BeforeMeetingCardView(
                    store: store,
                    card: card,
                    compact: true,
                    dense: metrics.dense,
                    showsSuggestionRow: BeforeMeetingPresentation.showsSuggestionRow(
                        card: card, featured: featured,
                        parked: store.parkedWorkInView(on: .popover), visibleRows: visibleRows
                    )
                )
            }
            if store.focusSurfaceComposition.mode != .awaitingDecision || store.isPomodoroActive {
                PopoverPomodoroSection(store: store,
                                       dense: metrics.dense,
                                       onOpenSettings: onOpenPomodoroSettings ?? onOpenSettings)
            }
            if store.hasAgentActivitySurfaceContent {
                AgentAttentionCard(store: store, dense: metrics.dense)
            }
            if let choice = store.pendingActivityChoice {
                ActivityQuietChoiceView(store: store, choice: choice)
            }
            if let error = store.activityAutomationError {
                HStack(alignment: .top, spacing: Tokens.Space.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(Tokens.Colour.danger)
                        .accessibilityHidden(true)
                    Text(error)
                        .font(Tokens.Typography.body)
                        .foregroundStyle(Tokens.Colour.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Tokens.Space.xs)
                    IconButton(systemImage: "xmark", help: "Dismiss", label: "Dismiss error") {
                        store.dismissActivityAutomationError()
                    }
                }
                .padding(Tokens.Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colour.danger.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.well, style: .continuous)
                    .strokeBorder(Tokens.Colour.danger.opacity(0.24), lineWidth: 1))
            }
            MorningIntentionCard(store: store, compact: true)
            PopoverGoalsCard(store: store, dense: metrics.dense)
            if store.focusSurfaceComposition.showsContinuationSection {
                ContinueTodaySection(store: store, limit: 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: metrics.dense ? Tokens.Space.m : Tokens.Space.l,
                          radius: Tokens.Radius.popoverCard)
            }
            PopoverBreakRow(store: store)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Tokens.Motion.animation(Tokens.Motion.swap, reduceMotion: reduceMotion),
                   value: store.isIdle)

        if scrolls {
            ScrollView {
                content
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self,
                                               value: proxy.size.height)
                    })
            }
            .frame(height: min(max(contentHeight.value, 1), cap))
            .onPreferenceChange(ContentHeightKey.self) { contentHeight.value = $0 }
        } else {
            content
        }
    }

}
