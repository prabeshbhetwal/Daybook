import Combine
import Foundation

/// Everything an app category is apart from its identifier: display name,
/// symbol, colour and how Daybook treats apps filed under it for Focus Score,
/// daily goals/limits and screen-awake watching detection.
struct AppPurposeDefinition: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var symbolName: String
    var hue: WorkTypeHue
    /// Whether apps in this category count towards Focus Score and can carry
    /// a daily focus goal. Off, the category can carry a daily time limit.
    var isFocused: Bool
    /// Whether an app holding the screen awake without typing represents
    /// watching or attending (video, calls, reading) rather than a work tool.
    var canBeWatched: Bool

    static let nameLimit = 24

    var appPurpose: AppPurpose { AppPurpose(uncheckedRawValue: id) }

    /// The name as it will be kept: trimmed, one space between words.
    static func normalisedName(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// Why `name` (already normalised and non-empty) cannot be used for `id`
    /// among `existing`, or nil when valid.
    static func nameProblem(_ name: String, for id: String,
                            among existing: [AppPurposeDefinition]) -> String? {
        guard name.count <= nameLimit else { return "Keep the name to \(nameLimit) characters." }
        guard let taken = existing.first(where: {
            $0.id != id
                && LabelAudit.visible($0.name).caseInsensitiveCompare(LabelAudit.visible(name)) == .orderedSame
        }) else { return nil }
        return "Another app category is already called “\(taken.name)”."
    }
}

/// Process-wide catalogue resolving every `AppPurpose` (both Daybook's seven
/// built-in app categories and any custom categories the user created).
/// `PersistenceStore` is the sole writer, mirroring `WorkTypeCatalog`.
final class AppPurposeCatalog: ObservableObject {
    static let shared = AppPurposeCatalog()

    /// Bumps on every change so SwiftUI surfaces redraw immediately when an
    /// app category is created, renamed, re-coloured or deleted.
    @Published private(set) var version: UInt64 = 0

    private let lock = NSLock()
    private var resolved: [String: AppPurposeDefinition]
    private var order: [String]
    private var applied: UInt64 = 0

    var generation: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return applied
    }

    static let builtInDefinitions: [AppPurposeDefinition] = [
        AppPurposeDefinition(id: "coding", name: "Coding",
                             symbolName: "chevron.left.forwardslash.chevron.right",
                             hue: .blue, isFocused: true, canBeWatched: false),
        AppPurposeDefinition(id: "writingAI", name: "Writing & AI",
                             symbolName: "sparkles",
                             hue: .purple, isFocused: true, canBeWatched: false),
        AppPurposeDefinition(id: "design", name: "Design",
                             symbolName: "paintbrush.pointed.fill",
                             hue: .pink, isFocused: true, canBeWatched: false),
        AppPurposeDefinition(id: "communication", name: "Chat & email",
                             symbolName: "bubble.left.and.bubble.right.fill",
                             hue: .green, isFocused: false, canBeWatched: true),
        AppPurposeDefinition(id: "research", name: "Browsing & research",
                             symbolName: "magnifyingglass",
                             hue: .orange, isFocused: false, canBeWatched: true),
        AppPurposeDefinition(id: "media", name: "Entertainment",
                             symbolName: "play.rectangle.fill",
                             hue: .red, isFocused: false, canBeWatched: true),
        AppPurposeDefinition(id: "utility", name: "Everything else",
                             symbolName: "wrench.and.screwdriver.fill",
                             hue: .grey, isFocused: false, canBeWatched: false)
    ]

    private static let builtInByID: [String: AppPurposeDefinition] =
        Dictionary(uniqueKeysWithValues: builtInDefinitions.map { ($0.id, $0) })

    static func newCustomID() -> String {
        "custom.\(UUID().uuidString.lowercased())"
    }

    static func builtInDefinition(for id: String) -> AppPurposeDefinition? {
        builtInByID[id]
    }

    init() {
        resolved = Self.builtInByID
        order = Self.builtInDefinitions.map(\.id)
    }

    /// Merges stored customisations (edited built-ins + user-created app
    /// categories) over the built-in definitions. Built-ins stay in order,
    /// custom categories follow them, and "Everything else" (`utility`) is
    /// always kept last.
    func apply(customisations: [AppPurposeDefinition]) {
        var nextResolved = Self.builtInByID
        var customOrder: [String] = []
        var seenCustom = Set<String>()

        for item in customisations {
            let cleanName = AppPurposeDefinition.normalisedName(item.name)
            guard !item.id.isEmpty, !cleanName.isEmpty else { continue }
            if let base = Self.builtInByID[item.id] {
                // Built-ins keep their core focus/watch contract and utility stays grey.
                nextResolved[item.id] = AppPurposeDefinition(
                    id: base.id,
                    name: cleanName,
                    symbolName: item.symbolName.isEmpty ? base.symbolName : item.symbolName,
                    hue: base.id == "utility" ? .grey : item.hue,
                    isFocused: base.isFocused,
                    canBeWatched: base.canBeWatched
                )
            } else {
                guard seenCustom.insert(item.id).inserted else { continue }
                nextResolved[item.id] = AppPurposeDefinition(
                    id: item.id,
                    name: cleanName,
                    symbolName: item.symbolName.isEmpty ? WorkTypeSymbols.fallback : item.symbolName,
                    hue: item.hue == .grey ? .blue : item.hue,
                    isFocused: item.isFocused,
                    canBeWatched: item.canBeWatched
                )
                customOrder.append(item.id)
            }
        }

        let builtInNonTail = Self.builtInDefinitions.map(\.id).filter { $0 != "utility" }
        let nextOrder = builtInNonTail + customOrder + ["utility"]

        let changed: Bool
        lock.lock()
        if resolved != nextResolved || order != nextOrder {
            resolved = nextResolved
            order = nextOrder
            applied &+= 1
            changed = true
        } else {
            changed = false
        }
        lock.unlock()

        guard changed else { return }
        if Thread.isMainThread {
            version &+= 1
        } else {
            DispatchQueue.main.async { self.version &+= 1 }
        }
    }

    var allDefinitions: [AppPurposeDefinition] {
        lock.lock()
        let result = order.compactMap { resolved[$0] }
        lock.unlock()
        return result
    }

    var activePurposes: [AppPurpose] {
        lock.lock()
        let result = order.map { AppPurpose(uncheckedRawValue: $0) }
        lock.unlock()
        return result
    }

    func contains(rawValue: String) -> Bool {
        lock.lock()
        let exists = resolved[rawValue] != nil
        lock.unlock()
        return exists
    }

    func definition(for purpose: AppPurpose) -> AppPurposeDefinition {
        lock.lock()
        let found = resolved[purpose.rawValue]
        lock.unlock()
        if let found { return found }
        if let base = Self.builtInByID[purpose.rawValue] { return base }
        return AppPurposeDefinition(id: purpose.rawValue,
                                    name: "Everything else",
                                    symbolName: "wrench.and.screwdriver.fill",
                                    hue: .grey,
                                    isFocused: false,
                                    canBeWatched: false)
    }
}
