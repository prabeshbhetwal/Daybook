import SwiftUI

/// The target rows under the ring: a category goal or an activity goal. Both
/// count what the ring counts, so a row never outruns it.
extension StoryRail {
    /// Activity goals for the day shown, each against its focus in any session.
    /// Omits any purpose already represented by a category goal so Today's goals
    /// never shows the same focus concept twice.
    var activityTargets: [(id: UUID, purpose: AppPurpose, goal: TimeInterval, achieved: TimeInterval)] {
        let targetDay = day ?? store.selectedDay
        let covered = Set(store.categoryGoals(on: targetDay).compactMap { AppPurpose.matching(workType: $0.type) })
        return store.activityTargets(on: targetDay).filter { !covered.contains($0.purpose) }
    }

    /// One quiet line: mark, name, figure, a thin bar, and remaining time while
    /// today's target is still in progress.
    func goalTargetRow(symbol: String, tint: Color, name: String, goal: TimeInterval,
                       achieved: TimeInterval, help: String) -> some View {
        let share = goal > 0 ? min(1, achieved / goal) : 0
        let detail: String?
        if isShowingToday {
            if store.isAfterFinishLine {
                detail = store.isTrackingEnabled || share >= 1 ? nil : "App recording is off"
            } else {
                detail = DailyGoalList.targetDetail(achieved: achieved, goal: goal, isRecording: store.isTrackingEnabled)
            }
        } else {
            detail = nil
        }
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.xs) {
                Image(systemName: symbol)
                    .font(Tokens.Typography.caption)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                    .frame(width: 14.zoomed)
                Text(name)
                    .font(Tokens.Typography.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Tokens.Space.s)
                Text(durations: share >= 1 ? "\(Tokens.duration(goal)) ✓"
                     : "\(Tokens.duration(achieved)) of \(Tokens.duration(goal))")
                    .font(Tokens.Typography.body.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(share >= 1 ? AnyShapeStyle(StoryStyle.successInk)
                                                : AnyShapeStyle(StoryStyle.supportingInk))
            }
            GeometryReader { geometry in
                Capsule().fill(StoryStyle.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: geometry.size.width * share)
                    }
            }
            .frame(height: 3.zoomed)
            if let detail {
                Text(durations: detail)
                    .font(Tokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(StoryStyle.supportingInk)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DurationText.spoken(
            in: "\(name): \(Tokens.duration(achieved)) of a \(Tokens.duration(goal)) goal"
                + (share >= 1 ? ". Goal met" : detail.map { ", \($0)" } ?? "")))
        .help(help)
        .accessibilityHint(help)
    }

    func activityTargetRow(_ item: (id: UUID, purpose: AppPurpose, goal: TimeInterval, achieved: TimeInterval)) -> some View {
        goalTargetRow(symbol: item.purpose.symbolName, tint: Tokens.Palette.purpose(item.purpose),
                      name: item.purpose.displayName, goal: item.goal, achieved: item.achieved,
                      help: "Counts \(item.purpose.displayName.lowercased()) in any focus session, following your app categories in Settings.")
    }
}
