import Foundation

/// The tiles the rail can show, in their shipped order. Identity is stable and
/// stored, so a saved arrangement survives a release that adds or removes a
/// tile: unknown names are dropped and missing ones are appended.
enum StoryTileKind: String, CaseIterable, Codable {
    case focus, pomodoro, mac, apps, rhythm, streak

    var title: String {
        switch self {
        case .focus: return "Today’s goals"
        case .pomodoro: return "Pomodoro"
        case .mac: return "On this Mac"
        case .apps: return "Top apps"
        case .rhythm: return "Time of day"
        case .streak: return "Focus streak"
        }
    }

    /// The mark beside the name while the cards are being arranged.
    var symbolName: String {
        switch self {
        case .focus: return "target"
        case .pomodoro: return "timer"
        case .mac: return "laptopcomputer"
        case .apps: return "square.grid.2x2"
        case .rhythm: return "clock"
        case .streak: return "flame"
        }
    }

    /// The place a card picked up at `start` would take if it were let go
    /// `offset` further down a list whose places are `stride` apart. A card
    /// changes places once it covers more than half of its neighbour.
    static func landing(from start: Int, offset: Double, stride: Double, count: Int) -> Int {
        guard count > 0, stride > 0, offset.isFinite else { return start }
        let reach = Double(count)
        let moved = Int(min(reach, max(-reach, offset / stride)).rounded())
        return min(count - 1, max(0, start + moved))
    }

    /// Repairs a stored order into a complete, duplicate-free one. A stored
    /// order is a preference, not a schema, so it is never trusted verbatim.
    static func order(from raw: String) -> [StoryTileKind] {
        var seen: Set<StoryTileKind> = []
        var order: [StoryTileKind] = []
        for name in raw.split(separator: ",") {
            guard let kind = StoryTileKind(rawValue: String(name)),
                  seen.insert(kind).inserted else { continue }
            order.append(kind)
        }
        for kind in StoryTileKind.allCases where !seen.contains(kind) {
            order.append(kind)
        }
        return order
    }

    static func raw(from order: [StoryTileKind]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }

    /// Gives `kind` place `index` among the `visible` cards. Cards that are
    /// hidden just now keep their own places in `order`: the reader could not
    /// see them, so a move must not carry them along, and putting the visible
    /// cards back must give the first order back exactly.
    static func placing(_ kind: StoryTileKind, at index: Int,
                        among visible: [StoryTileKind],
                        in order: [StoryTileKind]) -> [StoryTileKind] {
        let shown = order.filter(visible.contains)
        guard shown.contains(kind) else { return order }
        var arranged = shown.filter { $0 != kind }
        arranged.insert(kind, at: min(arranged.count, max(0, index)))
        var next = arranged.makeIterator()
        return order.map { shown.contains($0) ? next.next() ?? $0 : $0 }
    }
}
