import AppKit
import SwiftUI

/// What a goal's menu can do: set its amount, pause it, or take it away.
private enum GoalChoice: Hashable {
    case amount(TimeInterval)
    case pause, resume, remove
}

/// What the Add Goal menu can add. `none` is the resting label.
private enum AddChoice: Hashable {
    case none
    case category(String)
    case activityTarget(String)
    case activityLimit(String)
    case appLimit
}

/// The goals beside the day's goal: a category to aim for, an app to keep
/// under. Each goal is one row with one menu, so the page keeps its single
/// column of controls; Today's goals shows how each is going.
extension SettingsGroups {
    var dailyGoalsPanel: some View {
        SurfacePanel(title: "Category and app goals", layout: layout) {
            let items = model.dailyGoalItems
            ForEach(items) { item in
                goalRow(item)
                rowDivider
            }
            addGoalRow(items)
        }
    }

    private func goalRow(_ item: DailyGoalItem) -> some View {
        let kind: String
        switch (item.target, item.kind) {
        case (.activity, .target): kind = "Activity goal, in any session"
        case (.activity, _): kind = "Activity limit"
        case (_, .limit): kind = "App limit"
        default: kind = "Category goal"
        }
        return preferenceRow(goalName(item), detail: item.isPaused ? "\(kind), paused" : kind) {
            RowMenu("Amount for \(goalName(item))",
                    selection: Binding(get: { GoalChoice.amount(item.seconds) },
                                       set: { applyGoalChoice($0, to: item) }),
                    items: goalAmounts(including: item.seconds).map { .option(.amount($0), Tokens.duration($0)) }
                        + [.divider,
                           .option(item.isPaused ? .resume : .pause, item.isPaused ? "Resume" : "Pause"),
                           .option(.remove, "Remove goal")])
        }
    }

    private func applyGoalChoice(_ choice: GoalChoice, to item: DailyGoalItem) {
        switch choice {
        case .amount(let seconds): model.setGoalSeconds(item.id, seconds)
        case .pause: model.setGoalPaused(item.id, true)
        case .resume: model.setGoalPaused(item.id, false)
        case .remove: model.removeGoal(item.id)
        }
    }

    private func addGoalRow(_ items: [DailyGoalItem]) -> some View {
        let free = DailyGoalList.availableGoalCategories(for: items)
        let freeActivities = DailyGoalList.limitablePurposes.filter { purpose in
            !items.contains { $0.target == .activity(purpose.rawValue) }
        }
        let freeTargets = DailyGoalList.availableTargetPurposes(for: items)
        let full = items.count >= DailyGoalList.maximum
        // Built in typed pieces: one long `+` chain of mixed `.option` literals times out the compiler.
        var menu: [RowMenuItem<AddChoice>] = [.option(.none, full ? "Full" : "Choose")]
        if !full {
            var groups: [[RowMenuItem<AddChoice>]] = []
            if !free.isEmpty {
                groups.append(free.map { .option(.category($0.rawValue), "\($0.displayName) goal") })
            }
            if !freeTargets.isEmpty {
                groups.append(freeTargets.map { .option(.activityTarget($0.rawValue), "\($0.displayName) goal") })
            }
            if !freeActivities.isEmpty {
                groups.append(freeActivities.map { .option(.activityLimit($0.rawValue), "\($0.displayName) limit") })
            }
            groups.append([.option(.appLimit, "App limit")])
            for (index, group) in groups.enumerated() {
                if index > 0 { menu.append(.divider) }
                menu += group
            }
        }
        return preferenceRow("Add Goal", detail: full ? "You can keep up to \(DailyGoalList.maximum) goals." : nil) {
            RowMenu("Add Goal",
                    selection: Binding(get: { AddChoice.none }, set: { choice in
                        switch choice {
                        case .none: break
                        case .category(let id):
                            model.addGoal(DailyGoalItem(target: .category(id), kind: .target, seconds: 2 * 3_600))
                        case .activityTarget(let raw):
                            model.addGoal(DailyGoalItem(target: .activity(raw), kind: .target, seconds: 2 * 3_600))
                        case .activityLimit(let raw):
                            model.addGoal(DailyGoalItem(target: .activity(raw), kind: .limit, seconds: 2 * 3_600))
                        case .appLimit: choosingGoalApp = true
                        }
                    }),
                    items: menu)
                .disabled(full)
        }
        .help(full ? "You can keep up to \(DailyGoalList.maximum) goals. Remove one to add another." : "")
        .popover(isPresented: $choosingGoalApp, arrowEdge: .bottom) {
            let limited = Set(items.compactMap { item -> String? in
                if case .app(let id) = item.target {
                    return ActivityRule.normalisedBundleID(id) ?? id.lowercased()
                }
                return nil
            })
            GoalAppChooserPopover(
                catalog: model.installedAppCatalog,
                recentApps: recentAppCategoryApps,
                limitedBundleIDs: limited,
                onChoose: { bundleID in
                    model.addGoal(DailyGoalItem(target: .app(bundleID), kind: .limit, seconds: 3_600))
                    choosingGoalApp = false
                })
        }
    }

    private func goalName(_ item: DailyGoalItem) -> String {
        switch item.target {
        case .category(let id): return WorkType(rawValue: id).displayName
        case .app(let id): return Self.goalAppName(id)
        case .site(let value): return DailyGoalList.siteGoalName(value)
        case .activity(let value): return AppPurpose(rawValue: value)?.displayName ?? value
        case .unknown(_, let value): return value
        }
    }

    /// The presets, plus the stored amount if it is not one of them.
    private func goalAmounts(including current: TimeInterval) -> [TimeInterval] {
        let presets = WorkTypeDefinition.goalOptions
        return presets.contains(current) ? presets : (presets + [current]).sorted()
    }

    fileprivate static func goalAppName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return DailyGoalList.fallbackAppName(bundleID)
    }

    fileprivate static func openApps() -> [InstalledApplication] {
        let own = Bundle.main.bundleIdentifier?.lowercased()
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> InstalledApplication? in
                guard let rawID = app.bundleIdentifier else { return nil }
                let id = ActivityRule.normalisedBundleID(rawID) ?? rawID.lowercased()
                guard id != own, seen.insert(id).inserted else { return nil }
                return InstalledApplication(bundleID: id,
                                            name: app.localizedName ?? goalAppName(id),
                                            url: app.bundleURL)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Searchable popover for picking any running, recently used, or installed Mac
/// app to add a daily limit for — no need to launch the app first.
private struct GoalAppChooserPopover: View {
    @ObservedObject var catalog: InstalledAppCatalog
    let recentApps: [InstalledApplication]
    let limitedBundleIDs: Set<String>
    let onChoose: (String) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var allCandidates: [InstalledApplication] {
        let own = Bundle.main.bundleIdentifier?.lowercased()
        let running = SettingsGroups.openApps()
        let runningIDs = Set(running.map(\.bundleID))
        var recentRank: [String: Int] = [:]
        for (index, app) in recentApps.enumerated() where recentRank[app.bundleID] == nil {
            recentRank[app.bundleID] = index
        }
        let merged = InstalledAppCatalog.deduplicated(running + recentApps + catalog.applications)
            .filter { $0.bundleID != own && !limitedBundleIDs.contains($0.bundleID) }
        return merged.sorted { lhs, rhs in
            let lRun = runningIDs.contains(lhs.bundleID)
            let rRun = runningIDs.contains(rhs.bundleID)
            if lRun != rRun { return lRun }
            let lRecent = recentRank[lhs.bundleID] ?? Int.max
            let rRecent = recentRank[rhs.bundleID] ?? Int.max
            if lRecent != rRecent { return lRecent < rRecent }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private var filtered: [InstalledApplication] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return allCandidates }
        return allCandidates.filter {
            $0.name.localizedCaseInsensitiveContains(needle)
                || $0.bundleID.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text("Limit an app")
                .font(Tokens.Typography.label)
                .foregroundStyle(StoryStyle.supportingInk)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: Tokens.Space.xs) {
                TextField("Search apps", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onExitCommand {
                        if !query.isEmpty { query = "" }
                    }
                    .accessibilityLabel("Search apps to limit")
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
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2.zoomed) {
                    if filtered.isEmpty {
                        VStack(spacing: Tokens.Space.s) {
                            Text(query.isEmpty
                                 ? (catalog.isLoading ? "Looking for installed apps…" : "No other apps available to limit.")
                                 : "No matching apps.")
                                .font(Tokens.Typography.body)
                                .foregroundStyle(StoryStyle.supportingInk)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !query.isEmpty {
                                Button("Clear Search") { query = "" }
                                    .buttonStyle(StoryLinkStyle())
                            }
                        }
                        .padding(.vertical, Tokens.Space.s)
                    } else {
                        ForEach(filtered) { app in
                            Button {
                                onChoose(app.bundleID)
                            } label: {
                                HStack(spacing: Tokens.Space.s) {
                                    AppIcon(bundleID: app.bundleID, size: 20.zoomed, appName: app.name)
                                    Text(app.name)
                                        .font(Tokens.Typography.body)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, Tokens.Space.s)
                                .frame(minHeight: AccessibilityMetrics.minimumTargetSize)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(StoryPressStyle(hovers: true, cornerRadius: Tokens.Radius.control))
                            .accessibilityLabel("Limit \(app.name)")
                        }
                    }
                }
            }
        }
        .padding(Tokens.Space.m)
        .frame(width: 280.zoomed, height: 320.zoomed)
        .zoomRoot()
        .onAppear {
            catalog.refresh()
            DispatchQueue.main.async { searchFocused = true }
        }
    }
}
