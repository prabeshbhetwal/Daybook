import Foundation

/// What a goal measures. A category or a kept activity label is something to
/// do; an app or a website is something to keep within. A target from a newer
/// version of the app that this one cannot read is kept as `.unknown`, so a
/// file moving between versions never loses a goal.
enum DailyGoalTarget: Codable, Hashable {
    case category(String)
    case activity(String)
    case app(String)
    case site(String)
    case unknown(kind: String, value: String)

    private enum CodingKeys: String, CodingKey { case kind, value }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let value = try container.decode(String.self, forKey: .value)
        switch kind {
        case "category": self = .category(value)
        case "activity": self = .activity(value)
        case "app": self = .app(value)
        case "site": self = .site(value)
        default: self = .unknown(kind: kind, value: value)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let (kind, value) = parts
        try container.encode(kind, forKey: .kind)
        try container.encode(value, forKey: .value)
    }

    private var parts: (String, String) {
        switch self {
        case .category(let value): return ("category", value)
        case .activity(let value): return ("activity", value)
        case .app(let value): return ("app", value)
        case .site(let value): return ("site", value)
        case .unknown(let kind, let value): return (kind, value)
        }
    }

    /// The one kind of goal this target can have: focus targets are aimed at,
    /// apps and sites are kept under. Nil for a target this version cannot read.
    var requiredKind: DailyGoalKind? {
        switch self {
        case .category: return .target
        // Unfocused work is kept within, never aimed at (spec: leisure never fills a focus goal).
        case .activity(let raw): return DailyGoalList.limitedPurpose(raw) == nil ? .target : .limit
        case .app, .site: return .limit
        case .unknown: return nil
        }
    }
}

enum DailyGoalKind: Codable, Hashable {
    /// "At least": counts focus filed under the target.
    case target
    /// "At most": counts all recorded use of the target.
    case limit
    /// A kind a newer version adds: kept and written back, never counted.
    case unknown(String)

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "target": self = .target
        case "limit": self = .limit
        default: self = .unknown(raw)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .target: try container.encode("target")
        case .limit: try container.encode("limit")
        case .unknown(let raw): try container.encode(raw)
        }
    }
}

struct DailyGoalItem: Codable, Hashable, Identifiable {
    let id: UUID
    var target: DailyGoalTarget
    var kind: DailyGoalKind
    var seconds: TimeInterval
    var isPaused: Bool

    init(id: UUID = UUID(), target: DailyGoalTarget, kind: DailyGoalKind,
         seconds: TimeInterval, isPaused: Bool = false) {
        self.id = id
        self.target = target
        self.kind = kind
        self.seconds = seconds
        self.isPaused = isPaused
    }
}

/// What one goal came to on one day, written with the day so a later edit or a
/// deleted goal never changes what the day showed.
struct DailyGoalResult: Codable, Hashable {
    let goalID: UUID
    let target: DailyGoalTarget
    let kind: DailyGoalKind
    let amount: TimeInterval
    let counted: TimeInterval
    let met: Bool
    /// Paused that day: neither met nor missed, so it neither breaks nor extends a run.
    var paused: Bool? = nil
    /// In use but not provable either way that day (an activity limit beside unread
    /// browser time): neither extends nor breaks a run, and the day is not perfect.
    var unjudged: Bool? = nil
    /// Focus taken back from a target since the day closed beyond what `counted` held, which stops at nothing.
    /// Focus given back pays this first, so undoing a change restores what was counted before it.
    var owed: TimeInterval? = nil
}

/// The rules for the list of goals, apart from where it is kept.
///
/// What is stored is never trimmed by these rules: a read then a write must
/// give back every goal that was there, including ones this version cannot use
/// (a newer target or kind, a ninth goal). The rules decide what is used and
/// what may be added.
enum DailyGoalList {
    static let maximum = 8

    /// The goals this version may use: a goal of the wrong kind for its
    /// target, a repeated id or a nonsensical amount is left out, a goal it
    /// cannot read is left out of use but not of storage, and at most
    /// `maximum` remain.
    static func usable(_ items: [DailyGoalItem]) -> [DailyGoalItem] {
        var seen = Set<UUID>()
        let kept = items.filter { item in
            guard seen.insert(item.id).inserted, item.seconds > 0, item.seconds <= 24 * 3_600,
                  let required = item.target.requiredKind else { return false }
            return item.kind == required
        }
        return Array(kept.prefix(maximum))
    }

    /// Whether the editor may add `item` to `items`: valid on its own and
    /// within the cap, counting the goals it cannot read.
    static func canAdd(_ item: DailyGoalItem, to items: [DailyGoalItem]) -> Bool {
        items.count < maximum && usable([item]) == [item]
            && !items.contains { $0.id == item.id || $0.target == item.target }
    }

    /// The goals that count today: usable and not paused.
    static func active(_ items: [DailyGoalItem]) -> [DailyGoalItem] {
        usable(items).filter { !$0.isPaused }
    }

    /// The day a key names, in the calendar the archive uses.
    static func date(forKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// A day's key in the results record, in the calendar the archive uses.
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The goals a category's own goal field held before the list was used,
    /// in catalogue order, as target goals. A category that already has a goal
    /// in `existing` is left to it, so running this twice, or after a restore
    /// from a backup that predates the list, never doubles a goal.
    static func migrated(from definitions: [WorkTypeDefinition],
                         into existing: [DailyGoalItem]) -> [DailyGoalItem] {
        var items = existing
        for definition in definitions {
            guard let seconds = definition.dailyGoal, seconds > 0,
                  definition.countsAsFocus,
                  !items.contains(where: { $0.target == .category(definition.id) }) else { continue }
            let item = DailyGoalItem(target: .category(definition.id), kind: .target, seconds: seconds)
            guard canAdd(item, to: items) else { break }
            items.append(item)
        }
        return items
    }

    /// Whether a category's own goal is still waiting to move: it has one, and
    /// the list holds no goal for it.
    static func hasUnmoved(_ definitions: [WorkTypeDefinition], in items: [DailyGoalItem]) -> Bool {
        definitions.contains { definition in
            (definition.dailyGoal ?? 0) > 0 && definition.countsAsFocus
                && !items.contains { $0.target == .category(definition.id) }
        }
    }

    /// Each active category target by category id, for the catalogue.
    static func categorySeconds(_ items: [DailyGoalItem]) -> [String: TimeInterval] {
        var seconds: [String: TimeInterval] = [:]
        for item in active(items) {
            if case .category(let id) = item.target, item.kind == .target, seconds[id] == nil {
                seconds[id] = item.seconds
            }
        }
        return seconds
    }

    /// Whether two goal targets represent the same focus concept — either
    /// identical targets, or a category goal and an activity target that map to
    /// the same focused `AppPurpose` (for example a custom "Coding" category
    /// and the `.activity("coding")` target).
    static func targetsOverlap(_ lhs: DailyGoalTarget, _ rhs: DailyGoalTarget) -> Bool {
        if lhs == rhs { return true }
        switch (lhs, rhs) {
        case (.category(let id), .activity(let raw)), (.activity(let raw), .category(let id)):
            guard let purpose = AppPurpose(rawValue: raw), purpose.isFocused else { return false }
            return AppPurpose.matching(workType: WorkType(rawValue: id)) == purpose
        default:
            return false
        }
    }

    /// Startable focus categories still available to add as goals in Settings:
    /// omits any category already in `items` or already covered by an activity
    /// target for its bridged `AppPurpose`.
    static func availableGoalCategories(for items: [DailyGoalItem],
                                        goalable: [WorkType] = WorkType.goalable) -> [WorkType] {
        goalable.filter { type in
            let target = DailyGoalTarget.category(type.rawValue)
            return !items.contains { targetsOverlap($0.target, target) }
        }
    }

    /// Focused `AppPurpose` targets still available to add as goals in Settings:
    /// omits any purpose already in `items`, covered by a matching category goal,
    /// OR already represented by a startable category in `goalable` (so "Coding"
    /// is never offered twice as both "Coding goal" and "Coding in any session").
    static func availableTargetPurposes(for items: [DailyGoalItem],
                                        goalable: [WorkType] = WorkType.goalable) -> [AppPurpose] {
        targetablePurposes.filter { purpose in
            guard purpose.matchingWorkType(in: goalable) == nil else { return false }
            let target = DailyGoalTarget.activity(purpose.rawValue)
            return !items.contains { targetsOverlap($0.target, target) }
        }
    }

    /// Where a focus target stands, in the minutes as they are printed, so
    /// "48m / 2h" (or "48m of 2h") and "1h 12m to go" always add up.
    struct TargetStatus: Equatable {
        let achieved: Int
        let goal: Int
        let isMet: Bool
        var remaining: Int { max(0, goal - achieved) }
        /// "1h 12m to go" while incomplete with printed minutes left; nil once met.
        var detail: String? {
            guard !isMet, goal > 0, remaining > 0 else { return nil }
            return "\(Self.text(remaining)) to go"
        }

        private static func text(_ minutes: Int) -> String {
            minutes == 0 ? "0m" : DurationText.precise(TimeInterval(minutes * 60))
        }
    }

    static func targetStatus(achieved: TimeInterval, goal: TimeInterval) -> TargetStatus {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        return TargetStatus(achieved: minutes(achieved),
                            goal: minutes(goal),
                            isMet: goal > 0 && achieved >= goal)
    }

    /// What a target's row says under its figure: what is left, or, while app use is not being recorded, why the
    /// figure does not move (a goal counts focus with app use recorded).
    static func targetDetail(achieved: TimeInterval, goal: TimeInterval, isRecording: Bool) -> String? {
        let status = targetStatus(achieved: achieved, goal: goal)
        return isRecording || status.isMet ? status.detail : "App recording is off"
    }

    /// Where an app or activity limit stands, in the minutes as they are printed,
    /// so "48m of 1h limit" and "12m remaining" always add up. A limit is never
    /// "met": it stays quiet well under the cap, offers a gentle heads-up from
    /// 80% used, and notes time past the limit once crossed.
    struct LimitStatus: Equatable {
        let used: Int
        let limit: Int
        var isOver: Bool { used > limit }
        /// True from 80% of the limit up to (and including) the cap, without crossing it.
        var isNearLimit: Bool { limit > 0 && !isOver && used * 5 >= limit * 4 }
        var remaining: Int { max(0, limit - used) }
        var excess: Int { max(0, used - limit) }
        /// "45m of 2h limit".
        var figure: String { "\(Self.text(used)) of \(Self.text(limit)) limit" }
        /// Quiet below 80%; "12m remaining" from 80% up to the cap; "Limit reached"
        /// at the cap; "15m past limit" once crossed.
        var detail: String? {
            if isOver { return "\(Self.text(excess)) past limit" }
            guard isNearLimit else { return nil }
            return remaining == 0 ? "Limit reached" : "\(Self.text(remaining)) remaining"
        }

        private static func text(_ minutes: Int) -> String {
            minutes == 0 ? "0m" : DurationText.precise(TimeInterval(minutes * 60))
        }
    }

    static func limitStatus(used: TimeInterval, limit: TimeInterval) -> LimitStatus {
        let minutes = { (DurationText.wholeSeconds($0) ?? 0) / 60 }
        return LimitStatus(used: minutes(used), limit: minutes(limit))
    }

    /// How an app is named when nothing better is known: the last part of its
    /// bundle id. One rule for the card and for Settings, so they never differ.
    static func fallbackAppName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}
