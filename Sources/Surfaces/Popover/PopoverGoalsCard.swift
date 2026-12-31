import SwiftUI

/// Today's goals in the menu-bar panel: category targets, activity targets,
/// app limits and activity limits, reading the exact same unified figures as
/// the Story rail so the two surfaces never disagree. Draws nothing when no
/// goal is set.
struct PopoverGoalsCard: View {
    @ObservedObject var store: SessionStore
    /// A renamed or re-iconed category redraws these rows on its own.
    @ObservedObject private var catalog = WorkTypeCatalog.shared
    @ObservedObject private var appPurposes = AppPurposeCatalog.shared
    var dense = false

    var body: some View {
        let _ = store.liveMinuteTick
        let rows = store.unifiedGoalRows(on: store.now())
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                SectionHeader(title: "Today’s goals", compact: true)
                ForEach(rows) {
                    PopoverGoalRow(row: $0, trackingEnabled: store.isTrackingEnabled,
                                   quietAfterFinishLine: store.isPastFinishLine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: dense ? Tokens.Space.m : Tokens.Space.l,
                  radius: Tokens.Radius.popoverCard)
        }
    }
}

private struct PopoverGoalRow: View {
    let row: UnifiedGoalRow
    let trackingEnabled: Bool
    var quietAfterFinishLine = false

    var body: some View {
        switch row.kind {
        case .categoryTarget, .activityTarget:
            targetRow
        case .appLimit(let bundleID):
            limitRow(bundleID: bundleID, symbol: nil, unjudged: false)
        case .activityLimit(_, let unjudged):
            limitRow(bundleID: nil, symbol: row.symbolName, unjudged: unjudged)
        }
    }

    private var targetRow: some View {
        let achieved = Tokens.duration(row.achieved)
        let target = Tokens.duration(row.goal)
        let detail: String? = quietAfterFinishLine
            ? (trackingEnabled || row.isMet ? nil : "App recording is off")
            : DailyGoalList.targetDetail(achieved: row.achieved, goal: row.goal, isRecording: trackingEnabled)
        let tint = row.hue.map(Tokens.Palette.hue) ?? StoryStyle.focus
        let targetHelp = "\(row.name) · \(achieved) / \(target)"
            + (row.isMet ? " · Goal met" : detail.map { " · \($0)" } ?? "")
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: row.symbolName ?? "target")
                    .font(Tokens.Typography.caption)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                    .frame(width: 16.zoomed)
                    .accessibilityHidden(true)
                Text(row.name)
                    .font(Tokens.Typography.compactRowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.s)
                if row.isMet {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.successInk)
                        .accessibilityHidden(true)
                }
                Text("\(achieved) / \(target)")
                    .font(Tokens.Typography.body.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(row.isMet ? AnyShapeStyle(StoryStyle.successInk)
                                               : AnyShapeStyle(StoryStyle.supportingInk))
            }
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.line)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(row.isMet ? StoryStyle.successInk : tint)
                            .frame(width: geometry.size.width * row.share)
                    }
            }
            .frame(height: 4.zoomed)
            if let detail {
                Text(detail)
                    .font(Tokens.Typography.meta.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .help(targetHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(
            in: "\(row.name): \(achieved) of a \(target) goal"
                + (row.isMet ? ". Goal met" : detail.map { ", \($0)" } ?? "")))
    }

    private func limitRow(bundleID: String?, symbol: String?, unjudged: Bool) -> some View {
        let status = DailyGoalList.limitStatus(used: row.achieved, limit: row.goal)
        let figure = trackingEnabled ? status.figure : "\(Tokens.duration(row.goal)) limit"
        let detail: String? = trackingEnabled
            ? (unjudged ? "Can't tell: browser time" : status.detail)
            : "App recording is off"
        let spoken = detail.map { "\(row.name): \(figure), \($0)" } ?? "\(row.name): \(figure)"
        let limitHelp = unjudged && trackingEnabled
            ? "\(row.name) · \(figure) · Turn on browser tab reading in Settings › Privacy & Data to track browser time."
            : detail.map { "\(row.name) · \(figure) · \($0)" } ?? "\(row.name) · \(figure)"
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.xs) {
                if let bundleID {
                    AppIcon(bundleID: bundleID, size: 14.zoomed, appName: row.name)
                        .frame(width: 16.zoomed)
                } else {
                    Image(systemName: symbol ?? "clock")
                        .font(Tokens.Typography.caption)
                        .foregroundStyle(StoryStyle.supportingInk)
                        .frame(width: 16.zoomed)
                        .accessibilityHidden(true)
                }
                Text(row.name)
                    .font(Tokens.Typography.compactRowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.s)
                Text(figure)
                    .font(Tokens.Typography.body.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(StoryStyle.supportingInk)
            }
            if trackingEnabled {
                GeometryReader { geometry in
                    Capsule().fill(StoryStyle.line)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(status.isOver ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                                .frame(width: geometry.size.width * row.share)
                        }
                }
                .frame(height: 4.zoomed)
                if let detail {
                    Text(detail)
                        .font(Tokens.Typography.meta.monospacedDigit())
                        .foregroundStyle(status.isOver && !unjudged ? StoryStyle.attentionInk : StoryStyle.supportingInk)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                Text("App recording is off")
                    .font(Tokens.Typography.meta)
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .help(limitHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DurationText.spoken(in: spoken))
    }
}
