import Foundation

/// How an app's category is presented: an example line for the picker,
/// model wording, and where the category came from. `PurposeMap.purpose` stays
/// the one place that decides it.
extension AppPurpose {
    /// The words the on-device model reads. Kept apart from `displayName`
    /// so renaming what people see never changes what the model is asked;
    /// "Everything else" would tell it nothing.
    var modelName: String {
        switch self {
        case .coding: return "Coding"
        case .writingAI: return "Writing & AI"
        case .design: return "Design"
        case .communication: return "Communication"
        case .research: return "Research"
        case .media: return "Media"
        case .utility: return "Utility"
        default: return displayName
        }
    }

    /// The name inside a sentence: "Mostly entertainment", "mostly other apps".
    var inSentence: String {
        if self == .utility { return "other apps" }
        return displayName.prefix(1).lowercased() + displayName.dropFirst()
    }

    /// Shown under each choice in the picker, so the words need no glossary.
    var examples: String {
        switch self {
        case .coding: return "Xcode, VS Code, Terminal"
        case .writingAI: return "Claude, ChatGPT, Notes"
        case .design: return "Figma, Sketch, Photoshop"
        case .communication: return "WhatsApp, Slack, Mail"
        case .research: return "Safari, Chrome, Dia"
        case .media: return "Netflix, Spotify, games"
        case .utility: return "Finder, System Settings"
        default: return isFocused ? "Your focus category" : "Your app category"
        }
    }

    /// Normalised names that identify this purpose when bridging between an
    /// `AppPurpose` and a user's `WorkType` category (used by unified goal
    /// credit, deduplicated goal pickers, and automatic session starts).
    var canonicalCategoryNames: [String] {
        switch self {
        case .coding: return ["coding", "code"]
        case .writingAI: return ["writing & ai", "writing and ai", "writing"]
        case .design: return ["design"]
        case .communication: return ["chat & email", "chat and email", "communication", "chat"]
        case .research: return ["browsing & research", "browsing and research", "research", "browsing"]
        case .media: return ["entertainment", "media"]
        case .utility: return ["everything else", "utility"]
        default: return [Self.foldedCategoryKey(displayName)]
        }
    }

    /// Normalises a category name for canonical purpose matching: case- and
    /// diacritic-folded with collapsed single spaces.
    private static func foldedCategoryKey(_ text: String) -> String {
        SearchWords.fold(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The `AppPurpose` named by `categoryName`, if it spells one of a
    /// purpose's canonical names; nil for broader or unrelated names (such as
    /// "Deep work", "Meetings", "Admin" or "Client work").
    static func matching(categoryName name: String) -> AppPurpose? {
        let key = foldedCategoryKey(name)
        guard !key.isEmpty else { return nil }
        for purpose in allCases {
            if foldedCategoryKey(purpose.displayName) == key
                || foldedCategoryKey(purpose.modelName) == key
                || foldedCategoryKey(purpose.rawValue) == key
                || purpose.canonicalCategoryNames.contains(key) {
                return purpose
            }
        }
        return nil
    }

    /// The `AppPurpose` bridged by `workType`, either by raw identifier or by
    /// canonical display name, or by the link a renamed category keeps.
    static func matching(workType: WorkType) -> AppPurpose? {
        if let direct = AppPurpose(rawValue: workType.rawValue) { return direct }
        guard !workType.isBreak, workType != .unsorted else { return nil }
        let definition = workType.definition
        return matching(categoryName: definition.name) ?? definition.linkedPurpose.flatMap(AppPurpose.init(rawValue:))
    }

    /// The first category in `types` that corresponds to this purpose,
    /// preferring an exact display-name or raw-value match over an alias.
    func matchingWorkType(in types: [WorkType] = WorkType.startable) -> WorkType? {
        let exact = Self.foldedCategoryKey(displayName)
        let model = Self.foldedCategoryKey(modelName)
        if let preferred = types.first(where: { type in
            type.rawValue == rawValue
                || Self.foldedCategoryKey(type.displayName) == exact
                || Self.foldedCategoryKey(type.displayName) == model
        }) {
            return preferred
        }
        return types.first { Self.matching(workType: $0) == self }
    }
}

/// Where an app's category came from, in the words Settings shows.
enum PurposeSource: Equatable {
    case yours, builtIn, behaviour, fromApp, unknown

    var label: String {
        switch self {
        case .yours: return "Your choice"
        case .builtIn: return "Built in"
        case .behaviour: return "Follows what you do in it"
        case .fromApp: return "From the app"
        case .unknown: return "Not known yet"
        }
    }
}

extension PurposeMap {
    /// Bundle identifiers are case-insensitive on macOS, and the installed-app
    /// catalog lowercases them while recorded use keeps the app's own case.
    /// Rules and overrides therefore match either way.
    private static let rulesByLowercase: [String: PurposeRule] =
        Dictionary(rules.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })

    static func rule(for bundleID: String) -> PurposeRule? {
        if let known = rules[bundleID] ?? rulesByLowercase[bundleID.lowercased()] { return known }
        return opensWebLinks(bundleID) ? .ambiguous(active: .research, passive: .media) : nil
    }

    /// Normalise older or restored preferences once, before computing totals.
    /// A current, lowercased choice wins even when it is an explicit clear.
    static func canonicalOverrides(_ values: [String: String]) -> [String: String] {
        guard values.keys.contains(where: { $0 != $0.lowercased() }) else { return values }
        var result: [String: String] = [:]
        for key in values.keys.sorted() {
            let id = key.lowercased()
            if result[id] == nil || key == id { result[id] = values[key] }
        }
        return result
    }

    static func override(for bundleID: String, in overrides: [String: String]) -> AppPurpose? {
        guard !overrides.isEmpty else { return nil }
        let key = bundleID.lowercased()
        if let raw = overrides[key] { return AppPurpose(rawValue: raw) }
        // Imports can reach the picker before being saved. Match the same
        // spelling that canonicalOverrides keeps for older, mixed-case keys.
        let legacy = overrides.keys.lazy.filter { $0.utf8.count == key.utf8.count && $0.lowercased() == key }.min()
        return legacy.flatMap { overrides[$0] }.flatMap(AppPurpose.init(rawValue:))
    }

    /// The overrides with one app's choice set, or cleared with nil. Stored
    /// lowercased, with any other spelling of the same app removed, so one
    /// app never holds two choices. A cleared choice stays as an empty value,
    /// which no lookup reads as a category: it marks the app as once chosen,
    /// so a summary kept under that choice is known to be stale.
    static func settingOverride(_ purpose: AppPurpose?, for bundleID: String,
                                in overrides: [String: String]) -> [String: String] {
        let key = bundleID.lowercased()
        var next = overrides.filter { $0.key.lowercased() != key }
        next[key] = purpose?.rawValue ?? ""
        return next
    }

    /// The category an app's row shows. A browser shows what it counts as
    /// while it is being used, the same figure goals read for active use.
    static func shownPurpose(for bundleID: String, overrides: [String: String]) -> AppPurpose {
        purpose(for: bundleID, activity: .active, overrides: overrides)
    }

    /// Mirrors the precedence of `purpose(for:activity:overrides:)`.
    static func source(for bundleID: String, overrides: [String: String]) -> PurposeSource {
        if override(for: bundleID, in: overrides) != nil { return .yours }
        switch rule(for: bundleID) {
        case .fixed: return .builtIn
        case .ambiguous: return .behaviour
        case nil: return categoryFallback(declaredCategory(bundleID)) == nil ? .unknown : .fromApp
        }
    }
}

/// One category's share of a stretch: its apps, largest first.
struct AppPurposeGroup: Identifiable, Equatable {
    let purpose: AppPurpose
    let apps: [AppRank]
    var total: TimeInterval { apps.reduce(0) { $0 + $1.total } }
    var id: String { purpose.rawValue }
}

/// The session card's apps, grouped by category.
enum AppPurposeGroups {
    static let maximumGroups = 4

    /// Groups largest first, with "Everything else" always last. Past
    /// `maximumGroups`, the smallest groups fold into "Everything else", so
    /// that name never appears twice.
    static func groups(_ apps: [AppRank], purpose: (String) -> AppPurpose) -> [AppPurposeGroup] {
        var byPurpose: [AppPurpose: [AppRank]] = [:]
        for app in apps { byPurpose[purpose(app.bundleID), default: []].append(app) }
        var named = byPurpose.filter { $0.key != .utility }
            .map { AppPurposeGroup(purpose: $0.key, apps: sortedApps($0.value)) }
            .sorted(by: larger)
        var rest = byPurpose[.utility] ?? []
        let room = maximumGroups - 1
        if named.count > maximumGroups || (named.count == maximumGroups && !rest.isEmpty) {
            rest += named[room...].flatMap(\.apps)
            named = Array(named[..<room])
        }
        return rest.isEmpty ? named : named + [AppPurposeGroup(purpose: .utility, apps: sortedApps(rest))]
    }

    /// One line above the groups, or nil when nothing useful can be said.
    static func summary(_ groups: [AppPurposeGroup]) -> String? {
        let total = groups.reduce(0) { $0 + $1.total }
        let ranked = groups.sorted(by: larger)
        guard total > 0, let top = ranked.first, top.purpose != .utility else { return nil }
        if ranked.count == 1 { return "All \(top.purpose.displayName)" }
        if top.total / total > 0.5 { return "Mostly \(top.purpose.displayName)" }
        let second = ranked[1]
        if second.purpose != .utility, (top.total + second.total) / total > 0.8 {
            return "\(top.purpose.displayName) and \(second.purpose.displayName)"
        }
        return "A mix of \(ranked.count) kinds of work"
    }

    private static func sortedApps(_ apps: [AppRank]) -> [AppRank] {
        apps.sorted { $0.total != $1.total ? $0.total > $1.total : $0.bundleID < $1.bundleID }
    }

    /// Larger total first; ties in the catalogue's order so the result is stable.
    private static func larger(_ a: AppPurposeGroup, _ b: AppPurposeGroup) -> Bool {
        if a.total != b.total { return a.total > b.total }
        let order = AppPurpose.allCases
        let left = order.firstIndex(of: a.purpose) ?? Int.max
        let right = order.firstIndex(of: b.purpose) ?? Int.max
        if left != right { return left < right }
        return a.purpose.rawValue < b.purpose.rawValue
    }
}
