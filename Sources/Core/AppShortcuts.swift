import Combine
import Foundation

/// Logical groups shown on Settings › Keyboard.
enum AppShortcutGroup: String, CaseIterable, Identifiable {
    case session
    case pomodoro
    case navigation
    case view

    var id: String { rawValue }

    var title: String {
        switch self {
        case .session: return "Session"
        case .pomodoro: return "Pomodoro"
        case .navigation: return "Navigation"
        case .view: return "View"
        }
    }

    var actions: [AppShortcutAction] {
        AppShortcutAction.allCases.filter { $0.group == self }
    }
}

/// Every customisable in-app keyboard command in Daybook.
/// Titles follow AP Title Case so menus, tooltips and Settings stay aligned.
enum AppShortcutAction: String, Codable, CaseIterable, Identifiable {
    // Session
    case startFocus
    case pauseOrResume
    case stepAway
    case takeBreak
    case laterBreak
    case skipBreak
    case stopSession

    // Pomodoro
    case togglePomodoro
    case pausePomodoro

    // Navigation
    case showStory
    case showHistory
    case findInHistory
    case goToDate
    case askDaybook
    case previousDay
    case nextDay
    case showAwards
    case showSessionControls
    case openSettings

    // View
    case zoomIn
    case zoomOut
    case actualSize

    var id: String { rawValue }

    var group: AppShortcutGroup {
        switch self {
        case .startFocus, .pauseOrResume, .stepAway, .takeBreak, .laterBreak, .skipBreak, .stopSession:
            return .session
        case .togglePomodoro, .pausePomodoro:
            return .pomodoro
        case .showStory, .showHistory, .findInHistory, .goToDate, .askDaybook,
             .previousDay, .nextDay, .showAwards, .showSessionControls, .openSettings:
            return .navigation
        case .zoomIn, .zoomOut, .actualSize:
            return .view
        }
    }

    var title: String {
        switch self {
        case .startFocus: return "Start Focus"
        case .pauseOrResume: return "Pause or Resume"
        case .stepAway: return "Step Away"
        case .takeBreak: return "Take a Break, or End It"
        case .laterBreak: return "Put Off the Break That Is Due"
        case .skipBreak: return "Skip the Break That Is Due"
        case .stopSession: return "Stop"
        case .togglePomodoro: return "Start or End Pomodoro"
        case .pausePomodoro: return "Pause or Resume Pomodoro"
        case .showStory: return "Story"
        case .showHistory: return "History"
        case .findInHistory: return "Find in History"
        case .goToDate: return "Go to Date…"
        case .askDaybook: return "Ask Daybook"
        case .previousDay: return "Previous Day"
        case .nextDay: return "Next Day"
        case .showAwards: return "Awards"
        case .showSessionControls: return "Session Controls"
        case .openSettings: return "Settings"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .actualSize: return "Actual Size"
        }
    }

    var defaultShortcut: AppShortcut {
        let cmd = GlobalShortcut.command
        let opt = GlobalShortcut.option
        let shift = GlobalShortcut.shift
        switch self {
        case .startFocus: return AppShortcut(key: "n", modifiers: opt | cmd)
        case .pauseOrResume: return AppShortcut(key: "p", modifiers: opt | cmd)
        case .stepAway: return AppShortcut(key: "a", modifiers: opt | cmd)
        case .takeBreak: return AppShortcut(key: "b", modifiers: opt | cmd)
        case .laterBreak: return AppShortcut(key: "l", modifiers: opt | cmd)
        case .skipBreak: return AppShortcut(key: "k", modifiers: opt | cmd)
        case .stopSession: return AppShortcut(key: "s", modifiers: opt | cmd)
        case .togglePomodoro: return AppShortcut(key: "t", modifiers: opt | cmd)
        case .pausePomodoro: return AppShortcut(key: "t", modifiers: shift | opt | cmd)
        case .showStory: return AppShortcut(key: "1", modifiers: cmd)
        case .showHistory: return AppShortcut(key: "2", modifiers: cmd)
        case .findInHistory: return AppShortcut(key: "f", modifiers: cmd)
        case .goToDate: return AppShortcut(key: "j", modifiers: cmd)
        case .askDaybook: return AppShortcut(key: "k", modifiers: cmd)
        case .previousDay: return AppShortcut(key: AppShortcut.leftArrow, modifiers: opt | cmd)
        case .nextDay: return AppShortcut(key: AppShortcut.rightArrow, modifiers: opt | cmd)
        case .showAwards: return AppShortcut(key: "6", modifiers: cmd)
        case .showSessionControls: return AppShortcut(key: "7", modifiers: cmd)
        case .openSettings: return AppShortcut(key: ",", modifiers: cmd)
        case .zoomIn: return AppShortcut(key: "+", modifiers: cmd)
        case .zoomOut: return AppShortcut(key: "-", modifiers: cmd)
        case .actualSize: return AppShortcut(key: "0", modifiers: cmd)
        }
    }
}

/// An in-app keyboard shortcut (key token + modifier bits). Core-safe and
/// independent of SwiftUI/AppKit so persistence, conflict checks and formatting
/// stay pure and testable.
struct AppShortcut: Codable, Hashable {
    /// Lowercased single printable character (e.g. "n", "1", ",", "+", "-")
    /// or one of the named non-printing keys below.
    let key: String
    /// Modifier mask using `GlobalShortcut.command`, `.shift`, `.option`, `.control`.
    let modifiers: UInt32

    static let leftArrow = "leftArrow"
    static let rightArrow = "rightArrow"
    static let upArrow = "upArrow"
    static let downArrow = "downArrow"
    static let space = "space"
    static let returnKey = "return"
    static let tab = "tab"
    static let deleteKey = "delete"
    static let home = "home"
    static let end = "end"
    static let pageUp = "pageUp"
    static let pageDown = "pageDown"

    private static let modifierOrder: [(bit: UInt32, glyph: String, word: String)] = [
        (GlobalShortcut.control, "⌃", "Control"),
        (GlobalShortcut.option, "⌥", "Option"),
        (GlobalShortcut.shift, "⇧", "Shift"),
        (GlobalShortcut.command, "⌘", "Command")
    ]

    private var activeModifiers: [(glyph: String, word: String)] {
        Self.modifierOrder
            .filter { modifiers & $0.bit != 0 }
            .map { ($0.glyph, $0.word) }
    }

    /// Display text for the key itself (e.g. "N", "←", "−", "Space").
    var keyGlyph: String {
        switch key {
        case Self.leftArrow: return "←"
        case Self.rightArrow: return "→"
        case Self.upArrow: return "↑"
        case Self.downArrow: return "↓"
        case Self.space: return "Space"
        case Self.returnKey: return "↩"
        case Self.tab: return "⇥"
        case Self.deleteKey: return "⌫"
        case Self.home: return "↖"
        case Self.end: return "↘"
        case Self.pageUp: return "⇞"
        case Self.pageDown: return "⇟"
        case "-": return "−"
        default: return key.uppercased()
        }
    }

    /// Spoken name for VoiceOver (e.g. "Left Arrow", "comma", "minus").
    var keySpoken: String {
        switch key {
        case Self.leftArrow: return "Left Arrow"
        case Self.rightArrow: return "Right Arrow"
        case Self.upArrow: return "Up Arrow"
        case Self.downArrow: return "Down Arrow"
        case Self.space: return "Space"
        case Self.returnKey: return "Return"
        case Self.tab: return "Tab"
        case Self.deleteKey: return "Delete"
        case Self.home: return "Home"
        case Self.end: return "End"
        case Self.pageUp: return "Page Up"
        case Self.pageDown: return "Page Down"
        case ",": return "comma"
        case ".": return "period"
        case "+": return "plus"
        case "-": return "minus"
        case "/": return "slash"
        case "[": return "Left Bracket"
        case "]": return "Right Bracket"
        case ";": return "semicolon"
        case "'": return "apostrophe"
        case "\\": return "backslash"
        case "`": return "grave"
        case "=": return "equals"
        default: return key.uppercased()
        }
    }

    /// Compact string such as "⌥⌘N" or "⌘−".
    var glyphs: String {
        activeModifiers.map(\.glyph).joined() + keyGlyph
    }

    /// Individual tokens for macOS keycap chips (e.g. ["⌥", "⌘", "N"]).
    var keycapTokens: [String] {
        activeModifiers.map(\.glyph) + [keyGlyph]
    }

    /// VoiceOver reading such as "Option-Command-N" or "Command-comma".
    var spoken: String {
        (activeModifiers.map(\.word) + [keySpoken]).joined(separator: "-")
    }

    /// Constructs a shortcut from a recorded macOS keyDown event.
    /// Returns nil for pure modifier presses or unsupported control keys.
    static func recorded(keyCode: UInt32,
                         charactersIgnoringModifiers: String,
                         modifiers: UInt32) -> AppShortcut? {
        if let special = specialKeyByCode[keyCode] {
            return AppShortcut(key: special, modifiers: modifiers)
        }
        let cleaned = charactersIgnoringModifiers.trimmingCharacters(in: .newlines)
        guard cleaned.count == 1, let scalar = cleaned.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else {
            return nil
        }
        let lowered = cleaned.lowercased()
        guard lowered != " " else {
            return AppShortcut(key: Self.space, modifiers: modifiers)
        }
        return AppShortcut(key: lowered, modifiers: modifiers)
    }

    /// Nil when `shortcut` can safely be assigned to `action`, otherwise a plain
    /// explanation of why it was refused.
    static func refusal(for shortcut: AppShortcut,
                        action: AppShortcutAction,
                        current: [AppShortcutAction: AppShortcut?]) -> String? {
        let required = GlobalShortcut.command | GlobalShortcut.option | GlobalShortcut.control
        if shortcut.modifiers & required == 0 {
            return "Add Command, Option or Control so this shortcut does not get in the way of typing."
        }
        if reservedSystemShortcuts.contains(shortcut) {
            return "\(shortcut.glyphs) is reserved by macOS. Try another combination."
        }
        for other in AppShortcutAction.allCases where other != action {
            if current[other] == shortcut {
                return "\(shortcut.glyphs) is already used by \(other.title)."
            }
        }
        return nil
    }

    private static let specialKeyByCode: [UInt32: String] = [
        49: space,
        36: returnKey,
        76: returnKey,
        48: tab,
        51: deleteKey,
        123: leftArrow,
        124: rightArrow,
        125: downArrow,
        126: upArrow,
        115: home,
        119: end,
        116: pageUp,
        121: pageDown
    ]

    /// Standard macOS editing and window shortcuts that must never be hijacked.
    private static let reservedSystemShortcuts: Set<AppShortcut> = {
        let cmd = GlobalShortcut.command
        let opt = GlobalShortcut.option
        let shift = GlobalShortcut.shift
        return [
            AppShortcut(key: "q", modifiers: cmd),
            AppShortcut(key: "w", modifiers: cmd),
            AppShortcut(key: "h", modifiers: cmd),
            AppShortcut(key: "h", modifiers: opt | cmd),
            AppShortcut(key: "m", modifiers: cmd),
            AppShortcut(key: "c", modifiers: cmd),
            AppShortcut(key: "v", modifiers: cmd),
            AppShortcut(key: "x", modifiers: cmd),
            AppShortcut(key: "a", modifiers: cmd),
            AppShortcut(key: "z", modifiers: cmd),
            AppShortcut(key: "z", modifiers: shift | cmd),
            AppShortcut(key: tab, modifiers: cmd),
            AppShortcut(key: space, modifiers: cmd)
        ]
    }()
}

/// Stored override for one action: either a custom chord or explicitly cleared.
enum AppShortcutBinding: Codable, Equatable {
    case custom(AppShortcut)
    case disabled
}

/// Shared live lookup for custom window shortcuts so SwiftUI Commands, button
/// tooltips and Settings › Keyboard always agree.
final class AppShortcutCatalog: ObservableObject {
    static let shared = AppShortcutCatalog()

    @Published private(set) var version: UInt64 = 0

    private let lock = NSLock()
    private var overrides: [String: AppShortcutBinding] = [:]

    func apply(overrides next: [String: AppShortcutBinding]) {
        let changed: Bool
        lock.lock()
        if overrides != next {
            overrides = next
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

    func shortcut(for action: AppShortcutAction) -> AppShortcut? {
        lock.lock()
        let binding = overrides[action.rawValue]
        lock.unlock()
        switch binding {
        case .custom(let custom): return custom
        case .disabled: return nil
        case nil: return action.defaultShortcut
        }
    }

    func isCustomized(_ action: AppShortcutAction) -> Bool {
        lock.lock()
        let customized = overrides[action.rawValue] != nil
        lock.unlock()
        return customized
    }

    var hasCustomizations: Bool {
        lock.lock()
        let any = !overrides.isEmpty
        lock.unlock()
        return any
    }

    func allResolved() -> [AppShortcutAction: AppShortcut?] {
        var result: [AppShortcutAction: AppShortcut?] = [:]
        for action in AppShortcutAction.allCases {
            result[action] = shortcut(for: action)
        }
        return result
    }

    /// Appends the bound shortcut glyphs in parentheses, or returns `base`
    /// cleanly without empty parentheses when the shortcut has been cleared.
    /// Preserves a trailing full stop so sentence tooltips stay grammatical.
    static func formatTooltip(_ base: String, shortcut: AppShortcut?) -> String {
        guard let glyphs = shortcut?.glyphs, !glyphs.isEmpty else { return base }
        if base.hasSuffix(".") {
            return "\(base.dropLast()) (\(glyphs))."
        }
        return "\(base) (\(glyphs))"
    }

    func tooltip(_ base: String, for action: AppShortcutAction) -> String {
        Self.formatTooltip(base, shortcut: shortcut(for: action))
    }

    func glyphs(for action: AppShortcutAction) -> String? {
        guard let glyphs = shortcut(for: action)?.glyphs, !glyphs.isEmpty else { return nil }
        return glyphs
    }

    func spoken(for action: AppShortcutAction) -> String? {
        guard let spoken = shortcut(for: action)?.spoken, !spoken.isEmpty else { return nil }
        return spoken
    }
}
