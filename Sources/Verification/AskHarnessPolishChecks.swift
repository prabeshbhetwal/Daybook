import Foundation

/// Regression checks for the Ask Daybook harness polish:
/// 1. `daybookGuide` explains counting rules and reports live settings under 1 KB with Settings links.
/// 2. `proposeSettingChange` stays strictly read-only during lookup, applies cleanly only on explicit
///    user confirmation (`applyOffer`), reverts cleanly on `undoOffer`, and restricts sensitive settings
///    to `.openSettings` navigation offers.
/// 3. `MainWindowModel.follow(.settings(_))` routes directly to the exact `SettingsSection`.
enum AskHarnessPolishChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Ask daybookGuide explains app-vs-focus counting and reads live settings under 1 KB",
         daybookGuideCoversCountingAndSettings),
        ("Ask proposeSettingChange stays read-only until Apply, supports Undo, and guards sensitive settings",
         settingOffersAreConfirmedReversibleAndGuarded),
        ("Following an Ask settings source link opens Settings to the exact section",
         followSettingsLinkRoutesToSection),
    ]

    private static func daybookGuideCoversCountingAndSettings() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            f.engine.store.dailyGoal = 5 * 3_600
            f.engine.store.breakThreshold = 20 * 60
            f.engine.store.appearanceRawValue = AppearancePreference.dark.rawValue

            let counting = f.store.askLookupResult(.guide(topic: "how is app time counted?"))
            expect(counting.text.utf8.count <= AskFacts.maximumBytes,
                   "counting guide exceeded 1 KB (\(counting.text.utf8.count) bytes)", &problems)
            expect(counting.text.contains("3m idle") && counting.text.contains("Focus time") && counting.text.contains("5h"),
                   "counting guide missed key counting rules or live goal: “\(counting.text)”", &problems)
            expect(counting.links.contains { if case .settings = $0.target { return true }; return false },
                   "counting guide should include a clickable Settings link", &problems)

            let away = f.store.askLookupResult(.guide(topic: "away settings"))
            expect(away.text.utf8.count <= AskFacts.maximumBytes && away.text.contains("20m"),
                   "away guide should report live 20m threshold: “\(away.text)”", &problems)

            let appearance = f.store.askLookupResult(.guide(topic: "appearance and dark mode"))
            expect(appearance.text.utf8.count <= AskFacts.maximumBytes && appearance.text.contains("Dark"),
                   "appearance guide should report live Dark appearance: “\(appearance.text)”", &problems)

            let overview = f.store.askLookupResult(.guide(topic: "all settings"))
            expect(overview.text.utf8.count <= AskFacts.maximumBytes && overview.text.contains("5h"),
                   "overview guide should stay under 1 KB and carry live goal: “\(overview.text)”", &problems)
        }
    }

    private static func settingOffersAreConfirmedReversibleAndGuarded() -> [String] {
        AskModelChecks.withFixture { f, problems in
            let originalGoal = f.engine.store.dailyGoal // 4h default
            let settings = SettingsModel(store: f.engine.store, isTrackingEnabled: true,
                                         onChange: {}, onTrackingChanged: { _ in })
            let model = AskModel(store: f.store, settings: settings)

            // 1. Proposing a safe setting change via lookup MUST NOT mutate preferences.
            model.responder = { [unowned model] _, show in
                let text = model.lookup(name: "proposeSettingChange",
                                        arguments: ["setting": "daily goal", "value": "5h"],
                                        generation: model.generation)
                show(text)
            }
            model.ask("Set my daily goal to 5 hours")
            // Finishes on the first run-loop turn normally; the generous cap only matters on a loaded Mac.
            let deadline = Date().addingTimeInterval(10)
            while model.isAnswering && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }

            expect(f.engine.store.dailyGoal == originalGoal,
                   "proposeSettingChange mutated dailyGoal before user clicked Apply!", &problems)
            guard let turn = model.turns.last, let offer = turn.offers.first else {
                problems.append("turn did not attach a setting-change offer")
                return
            }
            expect(offer.status == .pending && offer.proposedLabel == "5h",
                   "expected pending 5h offer, got \(offer)", &problems)

            // 2. Explicit Apply updates both SettingsModel and PersistenceStore.
            expect(model.applyOffer(offer.id, in: turn.id), "applyOffer returned false", &problems)
            expect(f.engine.store.dailyGoal == 5 * 3_600 && settings.dailyGoal == 5 * 3_600,
                   "applyOffer did not persist 5h daily goal", &problems)
            expect(model.turns.last?.offers.first?.status == .applied,
                   "offer status did not transition to .applied", &problems)

            // 3. Explicit Undo restores the exact previous value.
            expect(model.undoOffer(offer.id, in: turn.id), "undoOffer returned false", &problems)
            expect(f.engine.store.dailyGoal == originalGoal && settings.dailyGoal == originalGoal,
                   "undoOffer did not restore original dailyGoal", &problems)
            expect(model.turns.last?.offers.first?.status == .undone,
                   "offer status did not transition to .undone", &problems)

            // 4. Sensitive settings NEVER return a direct .change offer—only .openSettings.
            for sensitive in [("open at login", "on"), ("record app use", "off"),
                              ("automatic backups", "daily"), ("site signal", "on"),
                              ("global shortcut", "cmd+k"), ("hand off to agent", "on")] {
                let result = f.store.askLookupResult(.proposeSetting(setting: sensitive.0, value: sensitive.1))
                let isOpenOnly: Bool
                if case .openSettings? = result.offers.first?.kind { isOpenOnly = true } else { isOpenOnly = false }
                expect(isOpenOnly,
                       "sensitive setting “\(sensitive.0)” must offer .openSettings only, got \(String(describing: result.offers.first))",
                       &problems)
            }

            // 5. Same-value proposal emits no redundant Apply offer.
            let same = f.store.askLookupResult(.proposeSetting(setting: "daily goal",
                                                               value: DurationText.compact(originalGoal)))
            expect(same.offers.isEmpty && same.text.contains("already set"),
                   "redundant setting proposal should not attach an Apply offer: “\(same.text)”", &problems)
        }
    }

    private static func followSettingsLinkRoutesToSection() -> [String] {
        AskModelChecks.withFixture { f, problems in
            let nav = MainWindowModel(opening: .story, store: f.store)
            let link = AskLink(target: .settings(SettingsSection.away.rawValue),
                               label: "Settings · Away", role: .settings)
            nav.follow(link)
            expect(nav.sheet == .settings && nav.settingsSection == .away,
                   "following .settings(away) opened sheet=\(String(describing: nav.sheet)) section=\(nav.settingsSection)",
                   &problems)
            expect(AskSourcesView.accessibilityLabel(for: AskSource(link: link, mention: nil)).hasSuffix("Opens Settings."),
                   "settings source accessibility label did not end with Opens Settings.", &problems)
        }
    }
}
