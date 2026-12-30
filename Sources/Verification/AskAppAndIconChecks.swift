import Foundation

/// Ask resolves a recorded app before measuring its time. A card for either
/// app icon can change only the pair of settings it actually described.
enum AskAppAndIconChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Code and its aliases have zero time on a day with only Xcode", exactAppAcrossPeriods),
        ("Ask requests a bundle identifier when two recorded apps share a name", sameNameApps),
        ("Apply and Undo preserve later choices for either the Dock or menu bar icon", coupledIcons),
    ]

    private static func exactAppAcrossPeriods() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            let yesterday = f.calendar.date(byAdding: .day, value: -1, to: today)!
            let code = AppUsageSession(bundleID: "com.microsoft.VSCode", appName: "Code", start: yesterday,
                                       end: yesterday.addingTimeInterval(600))
            let xcode = AppUsageSession(bundleID: "com.apple.dt.Xcode", appName: "Xcode", start: today,
                                        end: today.addingTimeInterval(900))
            guard f.store.usage?.record(code) == true, f.store.usage?.record(xcode) == true else {
                return problems.append("could not record Code and Xcode")
            }
            f.store.refreshReview(rebuildingHistory: true)
            for query in ["Code", "VS Code", "Visual Studio Code", "vscode", "VS-Code"] {
                let result = f.store.askLookupResult(.appTime(.today, app: query))
                expect(result.text.hasPrefix("Code today: 0m in front") && !result.text.contains("Xcode")
                       && result.named == [AskNamedTime(name: "Code", seconds: [0])],
                       "expected only Code's zero for \(query), got \(result.text), \(result.named)", &problems)
                let earlier = f.store.askLookup(.appTime(.yesterday, app: query))
                expect(earlier.hasPrefix("Code yesterday: 10m in front"), "\(query) yesterday gave \(earlier)", &problems)
            }
            let used = f.store.askLookup(.appTime(.today, app: "Xcode"))
            expect(used.hasPrefix("Xcode today: 15m in front"), "Xcode today gave \(used)", &problems)
            let focus = f.store.askLookup(.focusTotals(.today, words: "Code"))
            expect(focus.contains("Code itself was in front for 0m"), "matching totals gave \(focus)", &problems)
            let comparison = f.store.askLookup(.compare(.today, with: .lastWeek, words: "VS Code"))
            expect(comparison.hasPrefix("Code in front today") && comparison.contains(": 0m"),
                   "two unused periods gave \(comparison)", &problems)
        }
    }

    private static func sameNameApps() -> [String] {
        AskLookupChecks.withFixture { f, problems in
            let today = f.calendar.startOfDay(for: f.clock.value)
            let yesterday = f.calendar.date(byAdding: .day, value: -1, to: today)!
            let one = "org.example.first", two = "org.example.second"
            for (id, start) in [(one, yesterday), (two, today)] {
                let visit = AppUsageSession(bundleID: id, appName: "Sketchbook", start: start,
                                            end: start.addingTimeInterval(600))
                expect(f.store.usage?.record(visit) == true, "could not record \(id)", &problems)
            }
            f.store.refreshReview(rebuildingHistory: true)
            let queries: [AskRequest] = [.appTime(.today, app: "Sketchbook"), .appTime(.yesterday, app: "Sketch"),
                                         .focusTotals(.today, words: "Sketchbook"),
                                         .compare(.today, with: .yesterday, words: "Sketchbook")]
            for query in queries {
                let got = f.store.askLookupResult(query)
                expect(got.text.contains("Which app") && got.text.contains(one) && got.text.contains(two)
                       && got.named.isEmpty && !got.text.contains("10m"),
                       "\(query) should ask which app, got \(got.text), \(got.named)", &problems)
            }
            let unused = f.store.askLookup(.appTime(.today, app: one))
            let used = f.store.askLookup(.appTime(.today, app: two))
            expect(unused.hasPrefix("Sketchbook today: 0m in front") && used.hasPrefix("Sketchbook today: 10m in front"),
                   "the identifiers should resolve separately, got \(unused) and \(used)", &problems)
        }
    }

    private static func coupledIcons() -> [String] {
        AskModelChecks.withFixture { f, problems in
            let settings = SettingsModel(store: f.engine.store, isTrackingEnabled: true, onChange: {}, onTrackingChanged: { _ in })
            for attached in [true, false] {
                let model = AskModel(store: f.store, settings: attached ? settings : nil)
                @MainActor func card(_ setting: String, _ value: String) -> (turn: UUID, offer: UUID)? {
                    let result = f.store.askLookupResult(.proposeSetting(setting: setting, value: value))
                    guard let offer = result.offers.first, case .change = offer.kind else {
                        problems.append("no card for \(setting) \(value), got \(result.text)")
                        return nil
                    }
                    let turn = AskTurn(question: "Set it", answer: "Ready.", state: .answered, provenance: [], offers: [offer])
                    model.present(turns: [turn])
                    return (turn.id, offer.id)
                }

                settings.showsMenuBarIcon = false
                guard let show = card("menu bar icon", "on") else { return }
                expect(model.applyOffer(show.offer, in: show.turn) && settings.showsMenuBarIcon,
                       "showing the icon failed, got \(model.turns[0].offers)", &problems)
                settings.dockIconMode = .never
                expect(!model.undoOffer(show.offer, in: show.turn) && settings.showsMenuBarIcon
                       && settings.dockIconMode == .never && model.turns[0].offers[0].error?.contains("changed") == true,
                       "Undo must leave the new Dock choice alone, got \(settings.showsMenuBarIcon), \(settings.dockIconMode)", &problems)

                guard let hide = card("menu bar icon", "off") else { return }
                settings.dockIconMode = .whileWindowOpen
                expect(!model.applyOffer(hide.offer, in: hide.turn) && settings.showsMenuBarIcon
                       && settings.dockIconMode == .whileWindowOpen && model.turns[0].offers[0].error != nil,
                       "stale Apply changed the icons, got \(settings.showsMenuBarIcon), \(settings.dockIconMode)", &problems)

                guard let dock = card("dock icon", "always") else { return }
                expect(model.applyOffer(dock.offer, in: dock.turn) && settings.dockIconMode == .always,
                       "could not apply the Dock card, got \(settings.dockIconMode)", &problems)
                settings.showsMenuBarIcon = false
                expect(!model.undoOffer(dock.offer, in: dock.turn) && !settings.showsMenuBarIcon
                       && settings.dockIconMode == .always && model.turns[0].offers[0].error?.contains("changed") == true,
                       "the hidden menu icon should conflict, got \(model.turns[0].offers)", &problems)

                settings.showsMenuBarIcon = true
                settings.dockIconMode = .never
                guard let fresh = card("menu bar icon", "off") else { return }
                expect(model.applyOffer(fresh.offer, in: fresh.turn) && !settings.showsMenuBarIcon
                       && settings.dockIconMode == .always, "the Dock should remain available, got \(settings.dockIconMode)", &problems)
                expect(model.undoOffer(fresh.offer, in: fresh.turn) && settings.showsMenuBarIcon
                       && settings.dockIconMode == .never, "fresh Undo should restore both icons, got \(settings.dockIconMode)", &problems)
            }
        }
    }
}
