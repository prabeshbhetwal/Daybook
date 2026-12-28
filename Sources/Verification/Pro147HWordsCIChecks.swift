import Foundation

/// What Daybook says about itself matches what it does: what can leave the Mac,
/// which Macs the download runs on, where its settings are, that the release
/// secrets have backup steps and that a failed job cannot pass the required
/// check.
enum Pro147HWordsCIChecks: CheckSuite {
    static var tests: [(String, () -> [String])] {
        [
            ("Settings lists everything that can leave this Mac, sync and team files included",
             settingsListsEverythingThatLeaves),
            ("Ask names the same things that can leave this Mac as Settings", askNamesWhatLeaves),
            ("A screen held by a browser helper with no parent counts as the browser, not the app in front",
             orphanedHelperIsItsBrowser)
        ] + directBuildTests
    }

    /// A sandboxed run cannot read the repository, and the store build has no
    /// site signal.
    private static var directBuildTests: [(String, () -> [String])] {
        #if MAS_BUILD
        []
        #else
        [
            ("The site signal says it reads private windows like any other", siteSignalSaysPrivateWindows),
            ("The README and the privacy policy say what Settings says can leave this Mac",
             publishedWordsMatchSettings),
            ("Every Settings page and Navigate item the guides name exists", guidesNameRealPlaces),
            ("The download says it needs Apple silicon and how to open it the first time",
             downloadSaysWhatItNeeds),
            ("The two release secrets have written backup steps", releaseSecretsHaveBackupSteps),
            ("Nothing can skip the required check, and it needs every other job",
             requiredCheckCannotBeSkipped)
        ]
        #endif
    }

    private static var leavingLeads: [String] {
        #if MAS_BUILD
        return ["Backups and exports", "Personal sync", "Team summaries", "Dictation"]
        #else
        return ["Backups and exports", "Personal sync", "Team summaries", "Update check", "Dictation"]
        #endif
    }

    private static func settingsListsEverythingThatLeaves() -> [String] {
        var problems: [String] = []
        let section = SettingsPrivacyDisclosure.current.sections.first { $0.id == "leaves-this-mac" }
        let leads = section?.items.compactMap(\.lead) ?? []
        expect(leads == leavingLeads, "What can leave this Mac should list \(leavingLeads), got \(leads)", &problems)
        let count = leavingLeads.count == 4 ? "Four" : "Five"
        let subtitle = section?.subtitle ?? "nil"
        expect(subtitle.hasPrefix(count), "its subtitle should count \(count) things, got \(subtitle)", &problems)
        return problems
    }

    private static func askNamesWhatLeaves() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            let store = FixtureFactory.store(for: .running)
            defer { FixtureFactory.cleanUp() }
            let answer = AskDaybookGuide.lookup(topic: "privacy data", store: store).text
            #if MAS_BUILD
            let named = ["backups and exports", "personal sync", "team summaries", "dictation"]
            #else
            let named = ["backups and exports", "personal sync", "team summaries", "dictation", "update check"]
            #endif
            for name in named {
                expect(answer.contains(name), "the privacy answer should name \(name), got: \(answer)", &problems)
            }
            expect(!answer.hasSuffix("…"), "the privacy answer should fit its limit, got: \(answer)", &problems)
            return problems
        }
    }

    private static func orphanedHelperIsItsBrowser() -> [String] {
        var problems: [String] = []
        let assertion: [String: Any] = ["AssertType": "PreventUserIdleDisplaySleep",
                                        "AssertName": "Video Wake Lock"]
        let byProcess: [AnyHashable: Any] = [NSNumber(value: 200): [assertion]]
        let reading = WatchDetector.reading(
            byProcess: byProcess, ownPID: 1_234,
            lookup: { pid in
                pid == 200 ? ProcessInfoLite(pid: 200, parent: 1, bundleID: "com.google.Chrome.helper",
                                             isRegularApp: false) : nil
            },
            regularApps: ["com.google.Chrome", "com.example.notes"],
            frontmostRegularBundleID: "com.example.notes")
        expect(reading.watching, "a playing video should read as watching", &problems)
        expect(reading.watchedApps == ["com.google.Chrome"],
               "the watched app should be the helper's browser, got \(reading.watchedApps.sorted())", &problems)
        return problems
    }

    #if !MAS_BUILD
    private static func siteSignalSaysPrivateWindows() -> [String] {
        var problems: [String] = []
        let said = SettingsPrivacyDisclosure.siteSignalItems.map(\.text).joined(separator: " ")
        expect(said.contains("private window"), "the site signal section should mention private windows, got: \(said)",
               &problems)
        return problems
    }

    /// The repository file at `path`, from the folder the suite runs in. A copy
    /// holding only what a build reads has none of them, and that is not a fault.
    private static func document(_ path: String, _ problems: inout [String]) -> String? {
        if let text = try? String(contentsOfFile: path, encoding: .utf8) { return text }
        if FileManager.default.fileExists(atPath: ".github") { problems.append("\(path) could not be read") }
        return nil
    }

    /// Without bold marks or line wrapping, so a sentence matches wherever it falls.
    private static func prose(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func publishedWordsMatchSettings() -> [String] {
        var problems: [String] = []
        let sentences = PrivacyWords.leaving.map { "\($0.lead): \($0.text)" }
            + [PrivacyWords.accessibilityPermission, PrivacyWords.inputMonitoringPermission,
               PrivacyWords.privateWindows]
        for path in ["README.md", "docs/privacy-policy.md"] {
            guard let text = document(path, &problems).map(prose) else { continue }
            for sentence in sentences {
                expect(text.contains(sentence), "\(path) should say: \(sentence)", &problems)
            }
        }
        if let policy = document("docs/privacy-policy.md", &problems).map(prose) {
            expect(!policy.contains("(Mac App Store edition)") && !policy.contains("never web addresses"),
                   "the policy the download's button opens must cover the download too", &problems)
        }
        return problems
    }

    private static func guidesNameRealPlaces() -> [String] {
        var problems: [String] = []
        let pages = SettingsPage.allCases.map(\.title) + ["About"]
        let menu = ["Today", "History", "Find in History", "Go to Date", "Ask Daybook", "Previous Day",
                    "Next Day", "Awards", "Session Controls", "Settings", "Projects", "Agent History"]
            + StorySheetKind.readingPanels.map(\.title)
        let guides = ["README.md", "DESIGN.md", "docs/usage.md", "docs/privacy-policy.md",
                      "docs/support.md", "docs/agent-adapter-recipe.md"]
        for path in guides {
            guard let text = document(path, &problems).map(prose) else { continue }
            for (opening, real) in [("Settings › ", pages), ("Settings → ", pages), ("Navigate › ", menu)] {
                let pieces = text.components(separatedBy: opening)
                for index in pieces.indices.dropFirst() {
                    // macOS's own settings are not Daybook's.
                    if pieces[index - 1].hasSuffix("System ") { continue }
                    let named = pieces[index]
                    expect(real.contains { named.hasPrefix($0) },
                           "\(path) names \(opening)\(named.prefix(30)), which does not exist", &problems)
                }
            }
        }
        // The sidebar's own group names, in its own order.
        let titles = SettingsSidebarGroup.allCases.map(\.title)
        let groups = titles.dropLast().joined(separator: ", ") + " and " + (titles.last ?? "")
        for path in ["README.md", "docs/usage.md"] {
            guard let text = document(path, &problems).map(prose) else { continue }
            expect(text.contains(groups), "\(path) should group Settings under \(groups)", &problems)
        }
        if let usage = document("docs/usage.md", &problems) {
            for page in SettingsPage.allCases {
                expect(usage.contains("| \(page.title) |"),
                       "the usage guide's Settings table should list \(page.title)", &problems)
            }
        }
        return problems
    }

    private static func downloadSaysWhatItNeeds() -> [String] {
        var problems: [String] = []
        if let readme = document("README.md", &problems) {
            // What someone reads before the first heading, beside the button.
            let opening = prose(readme.components(separatedBy: "\n## ").first ?? "")
            expect(opening.contains("Apple silicon") && opening.contains("does not run on an Intel Mac"),
                   "the README should say beside the download that it needs Apple silicon", &problems)
            expect(opening.contains("not notarised") && opening.contains("(#install-and-update)"),
                   "the README should warn beside the download about the first open", &problems)
        }
        if let support = document("docs/support.md", &problems).map(prose) {
            expect(support.contains("does not run on an Intel Mac") && !support.contains("Intel Macs)"),
                   "the support page should say the download does not run on Intel", &problems)
        }
        if let release = document("scripts/release.sh", &problems) {
            expect(release.contains("lipo -archs") && release.contains("Apple silicon"),
                   "a release should check the architecture and state it in its notes", &problems)
        }
        return problems
    }

    private static func releaseSecretsHaveBackupSteps() -> [String] {
        var problems: [String] = []
        if let guide = document("docs/release-keys.md", &problems) {
            for needed in ["--account Daybook -x", "--account Daybook -f", "daybook-signing.keychain-db",
                           "daybook-signing-keychain"] {
                expect(guide.contains(needed), "the backup guide should cover \(needed)", &problems)
            }
        }
        for path in ["README.md", "scripts/setup-local-signing.sh"] {
            guard let text = document(path, &problems) else { continue }
            expect(text.contains("docs/release-keys.md"), "\(path) should point to the backup guide", &problems)
        }
        return problems
    }

    private static func requiredCheckCannotBeSkipped() -> [String] {
        var problems: [String] = []
        guard let workflow = document(".github/workflows/check.yml", &problems) else { return problems }
        let lines = workflow.components(separatedBy: .newlines)
        guard let jobsStart = lines.firstIndex(of: "jobs:"),
              let gate = lines.firstIndex(of: "  check:"), gate > jobsStart else {
            return problems + ["check.yml should have a job named check"]
        }
        let jobs = lines[(jobsStart + 1)...].filter {
            $0.hasPrefix("  ") && !$0.hasPrefix("   ") && $0.hasSuffix(":") && !$0.hasPrefix("  #")
        }.map { String($0.dropFirst(2).dropLast()) }
        let block = lines[(gate + 1)...].prefix { $0.hasPrefix("    ") || $0.isEmpty }
        let needs = block.first { $0.hasPrefix("    needs:") }
        let condition = block.first { $0.hasPrefix("    if:") }
        // A job that waits on nothing and has no condition always runs. One
        // that waits is skipped when an earlier job fails, unless told not to.
        expect(condition == "    if: ${{ always() }}" || (needs == nil && condition == nil),
               "the required check must not be skippable, got \(needs ?? "") \(condition ?? "")", &problems)
        let waited = needs.map {
            $0.dropFirst("    needs: [".count).dropLast().components(separatedBy: ", ")
        } ?? []
        expect(Set(waited) == Set(jobs).subtracting(["check"]),
               "the required check should need every other job, got \(waited) of \(jobs)", &problems)
        return problems
    }
    #endif
}
