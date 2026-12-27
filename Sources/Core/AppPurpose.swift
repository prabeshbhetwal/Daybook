import Foundation

/// What an app is *for*. The third and last classification axis, deliberately
/// separate from the two that already exist:
///
/// - `AppCategory` answers "should this app pause my session?"
/// - `WorkType` answers "what did the user say this session was?"
/// - `AppPurpose` answers "what is this tool?"
///
/// Collapsing any pair breaks something: Terminal and Figma are both `.work`,
/// but one is coding and the other design. The wire format is the bare string
/// identifier — built-ins keep their original raw values (`"coding"`,
/// `"writingAI"`, …) and user-created app categories carry `"custom.<uuid>"`.
struct AppPurpose: Hashable, Codable, Identifiable, CaseIterable, RawRepresentable {
    let rawValue: String

    var id: String { rawValue }

    static let coding = AppPurpose(uncheckedRawValue: "coding")
    static let writingAI = AppPurpose(uncheckedRawValue: "writingAI")
    static let design = AppPurpose(uncheckedRawValue: "design")
    static let communication = AppPurpose(uncheckedRawValue: "communication")
    static let research = AppPurpose(uncheckedRawValue: "research")
    static let media = AppPurpose(uncheckedRawValue: "media")
    static let utility = AppPurpose(uncheckedRawValue: "utility")

    /// Daybook's seven shipped app categories in canonical order.
    static let builtIn: [AppPurpose] = [
        .coding, .writingAI, .design, .communication, .research, .media, .utility
    ]

    /// Built-ins, then user-created app categories, with Everything else last.
    static var allCases: [AppPurpose] { AppPurposeCatalog.shared.activePurposes }

    init(uncheckedRawValue rawValue: String) {
        self.rawValue = rawValue
    }

    init?(rawValue: String) {
        guard AppPurposeCatalog.shared.contains(rawValue: rawValue) else { return nil }
        self.rawValue = rawValue
    }

    /// Decodes any non-empty stored identifier without requiring it to remain
    /// active in `AppPurposeCatalog.shared`, mirroring `WorkType.init(from:)`:
    /// deleting a custom app category must not wipe historical `activityShape`
    /// or `headSummary` entries from `session-metadata.json` on reload.
    /// `AppPurposeCatalog.shared.definition(for:)` supplies safe fallback
    /// metadata on display while `AppPurpose(rawValue:)` stays strict for live
    /// catalogue lookups.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath,
                                      debugDescription: "Empty AppPurpose"))
        }
        self = AppPurpose(uncheckedRawValue: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var isBuiltIn: Bool { Self.builtIn.contains(self) }

    var definition: AppPurposeDefinition { AppPurposeCatalog.shared.definition(for: self) }

    var displayName: String { definition.name }

    var symbolName: String { definition.symbolName }

    /// One colour per category, shared by pills, bars and lists.
    var hue: WorkTypeHue { definition.hue }

    /// Purposes that constitute focused work. `research` is excluded on purpose:
    /// it supports deep work, but a day of only reading is not a day of making.
    var isFocused: Bool { definition.isFocused }

    /// Whether an app of this purpose holding the screen awake represents
    /// watching or attending (a video, browser film, call or presentation)
    /// rather than a work tool keeping the Mac awake while idle (for example
    /// an Electron IDE's `NoDisplaySleepAssertion`).
    var canBeWatched: Bool { definition.canBeWatched }
}

/// How an app's purpose is decided.
enum PurposeRule: Equatable {
    /// Always this, whatever the user is doing.
    case fixed(AppPurpose)
    /// Decided by behaviour. Browsers and AI clients carry no fixed purpose, and
    /// without an Accessibility grant the app can never read the URL or window
    /// title to find out — so it reads input instead.
    case ambiguous(active: AppPurpose, passive: AppPurpose)
}

enum PurposeMap {

    /// Code-constant. Only bundle identifiers that are known-good go here;
    /// guessing an identifier would silently misfile an app forever.
    static let rules: [String: PurposeRule] = [
        // Coding
        "com.apple.dt.Xcode": .fixed(.coding),
        "com.microsoft.VSCode": .fixed(.coding),
        "com.microsoft.VSCodeInsiders": .fixed(.coding),
        "com.todesktop.230313mzl4w4u92": .fixed(.coding),   // Cursor
        "com.jetbrains.WebStorm": .fixed(.coding),
        "com.apple.Terminal": .fixed(.coding),
        "com.googlecode.iterm2": .fixed(.coding),
        "dev.warp.Warp-Stable": .fixed(.coding),
        "com.mitchellh.ghostty": .fixed(.coding),
        "com.github.wez.wezterm": .fixed(.coding),
        "net.kovidgoyal.kitty": .fixed(.coding),
        "com.openai.codex": .fixed(.coding),
        "com.t3tools.t3code": .fixed(.coding),
        "com.google.antigravity": .fixed(.coding),
        "com.google.antigravity-ide": .fixed(.coding),
        "com.mongodb.compass": .fixed(.coding),
        "com.docker.docker": .fixed(.coding),
        "com.tinyapp.TablePlus": .fixed(.coding),
        "com.postmanlabs.mac": .fixed(.coding),
        "com.github.GitHubClient": .fixed(.coding),
        "com.sublimetext.4": .fixed(.coding),
        "com.sublimetext.3": .fixed(.coding),
        "com.barebones.bbedit": .fixed(.coding),
        "org.vim.MacVim": .fixed(.coding),

        // Writing and AI
        "com.anthropic.claudefordesktop": .fixed(.writingAI),
        "com.google.GeminiMacOS": .fixed(.writingAI),
        "com.openai.chat": .fixed(.writingAI),
        "notion.id": .fixed(.writingAI),
        "com.apple.Notes": .fixed(.writingAI),
        "com.apple.TextEdit": .fixed(.writingAI),
        "com.apple.iWork.Pages": .fixed(.writingAI),
        "com.apple.iWork.Numbers": .fixed(.writingAI),
        "com.apple.iWork.Keynote": .fixed(.writingAI),
        "com.microsoft.Word": .fixed(.writingAI),
        "com.microsoft.Excel": .fixed(.writingAI),
        "com.microsoft.Powerpoint": .fixed(.writingAI),
        "com.microsoft.onenote.mac": .fixed(.writingAI),
        "md.obsidian": .fixed(.writingAI),
        "net.shinyfrog.bear": .fixed(.writingAI),
        "com.ulyssesapp.mac": .fixed(.writingAI),
        "com.literatureandlatte.scrivener3": .fixed(.writingAI),
        "pro.writer.mac": .fixed(.writingAI),
        "abnerworks.Typora": .fixed(.writingAI),
        "com.evernote.Evernote": .fixed(.writingAI),

        // Design
        "com.figma.Desktop": .fixed(.design),
        "com.bohemiancoding.sketch3": .fixed(.design),
        "com.adobe.Photoshop": .fixed(.design),

        // Communication
        "us.zoom.xos": .fixed(.communication),
        "com.microsoft.teams2": .fixed(.communication),
        "com.tinyspeck.slackmacgap": .fixed(.communication),
        "com.apple.iChat": .fixed(.communication),
        "com.apple.mail": .fixed(.communication),
        "com.microsoft.Outlook": .fixed(.communication),
        "com.readdle.smartemail-Mac": .fixed(.communication),
        "com.microsoft.teams": .fixed(.communication),
        "net.whatsapp.WhatsApp": .fixed(.communication),
        "desktop.WhatsApp": .fixed(.communication),

        // Media
        "com.netflix.Netflix": .fixed(.media),
        "com.apple.TV": .fixed(.media),
        "com.apple.Music": .fixed(.media),
        "com.spotify.client": .fixed(.media),
        "org.videolan.vlc": .fixed(.media),
        "com.valvesoftware.steam": .fixed(.media),
        "com.hnc.Discord": .fixed(.media),

        // Utility
        "com.apple.finder": .fixed(.utility),
        "com.apple.systemsettings": .fixed(.utility),
        "com.apple.systempreferences": .fixed(.utility),

        // Ambiguous — the whole reason `InputDensity` exists.
        "com.google.Chrome": .ambiguous(active: .research, passive: .media),
        "com.apple.Safari": .ambiguous(active: .research, passive: .media),
        "org.mozilla.firefox": .ambiguous(active: .research, passive: .media),
        "company.thebrowser.Browser": .ambiguous(active: .research, passive: .media),
        "company.thebrowser.dia": .ambiguous(active: .writingAI, passive: .media),
        // The rest of the browsers the site signal may read (`SiteSignalConstants.knownBrowsers`).
        "com.apple.SafariTechnologyPreview": .ambiguous(active: .research, passive: .media),
        "com.google.Chrome.canary": .ambiguous(active: .research, passive: .media),
        "org.chromium.Chromium": .ambiguous(active: .research, passive: .media),
        "org.mozilla.firefoxdeveloperedition": .ambiguous(active: .research, passive: .media),
        "com.microsoft.edgemac": .ambiguous(active: .research, passive: .media),
        "com.brave.Browser": .ambiguous(active: .research, passive: .media),
        "com.operasoftware.Opera": .ambiguous(active: .research, passive: .media),
        "com.vivaldi.Vivaldi": .ambiguous(active: .research, passive: .media),
        "com.kagi.kagimacOS": .ambiguous(active: .research, passive: .media),
        "app.zen-browser.zen": .ambiguous(active: .research, passive: .media)
    ]

    /// AI chat/assistant desktop clients whose real purpose often varies by
    /// workflow (coding vs writing/research), making them good candidates for
    /// privacy-safe co-usage learning when not pinned by the user.
    static let multiPurposeAIApps: Set<String> = [
        "com.openai.chat",
        "com.anthropic.claudefordesktop",
        "com.google.geminimacos",
        "com.openai.codex"
    ]

    /// Set once by the App layer: bundle id → the category the app declares
    /// about itself (`LSApplicationCategoryType`). Core cannot look inside app
    /// bundles. The value is a hint of last resort — a rule or an override
    /// always wins, it is self-reported, and many apps outside the App Store
    /// declare nothing at all (Dia and Chrome among them).
    static var declaredCategory: (String) -> String? = { _ in nil }

    /// Set once by the App layer: whether an app the rules do not list is a browser, as macOS sees it (it opens
    /// web links and says nothing more specific about itself). Such an app is read by behaviour like any browser.
    static var opensWebLinks: (String) -> Bool = { _ in false }

    /// An app whose purpose is behaviour-decided — in practice, a browser or
    /// an AI client. Named work in one of these is "Browsing", not the tool.
    static func isAmbiguous(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if case .ambiguous = rule(for: bundleID) { return true }
        return false
    }

    /// What an App Store category says about purpose, for apps the rules do
    /// not know. Deliberately partial: a category that says nothing useful
    /// returns nil and the caller keeps `.utility`. "Productivity" is a
    /// calendar as often as an editor, so it never makes an app focused work:
    /// the writing apps are rules, and the person can file any other.
    static func categoryFallback(_ category: String?) -> AppPurpose? {
        guard let category else { return nil }
        switch category {
        case "public.app-category.developer-tools":
            return .coding
        case "public.app-category.graphics-design",
             "public.app-category.photography":
            return .design
        case "public.app-category.productivity":
            return .utility
        case "public.app-category.education",
             "public.app-category.reference",
             "public.app-category.news":
            return .research
        case "public.app-category.social-networking",
             "public.app-category.business":
            return .communication
        case "public.app-category.music",
             "public.app-category.entertainment",
             "public.app-category.video",
             "public.app-category.games":
            return .media
        default:
            return nil
        }
    }

    /// Precedence: user override → rule → declared category; nil when nothing
    /// names the app. Shared by `purpose` and `WatchDetector` so precedence
    /// lives in one place.
    static func knownPurpose(for bundleID: String?,
                             activity: InputActivity,
                             overrides: [String: String] = [:]) -> AppPurpose? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let override = override(for: bundleID, in: overrides) {
            return override
        }
        switch rule(for: bundleID) {
        case .fixed(let purpose):
            return purpose
        case .ambiguous(let active, let passive):
            // An absent user is not doing research.
            return activity == .active ? active : passive
        case nil:
            return categoryFallback(declaredCategory(bundleID))
        }
    }

    /// Precedence: user override → rule → declared category → `.utility`. An
    /// unmapped, unlabelled app is far more often a utility than anything
    /// else, and a name describing the common case reads better in the UI
    /// than one describing a lookup failure.
    static func purpose(for bundleID: String?,
                        activity: InputActivity,
                        overrides: [String: String] = [:]) -> AppPurpose {
        knownPurpose(for: bundleID, activity: activity, overrides: overrides) ?? .utility
    }
}
