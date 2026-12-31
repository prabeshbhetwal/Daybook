import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Focused geometry, narrow-bar hatch coverage, RTL coordinate, hover/keyboard
/// separation, rollover reconciliation, and time-zone accessibility checks for
/// `HistoryResultChart`.
enum HistoryChartInteractionChecks: CheckSuite {
    static let tests: [(String, () -> [String])] = [
        ("Day chart geometry scales bars, enforces spacing, and hatches every narrow 1pt outside segment without bleed",
         barGeometryAndNarrowHatch),
        ("Day chart uses one physical coordinate system for LTR/RTL hit-testing and preserves DST date identity",
         hitTestingDstAndRtl),
        ("Day chart keeps keyboard focus visible under hover and consumes Return/Space while focused without selection",
         hoverKeyboardAndReturnConsumption),
        ("Day chart reconciles shifted hover slots, preserves date-based focus, and never re-arms cancelled presses",
         rolloverHoverAndPressCancel),
        ("Day chart spoken summary and accessibility actions respect non-system calendar time zones across midnight/DST",
         hostedViewAndTimeZoneAccessibility),
    ]

    private static func barGeometryAndNarrowHatch() -> [String] {
        var problems: [String] = []
        expect(HistoryDayChartLayout.spacing(for: 120, scale: 1.5) == 3,
               "120 days should use 2pt zoomed spacing", &problems)
        expect(HistoryDayChartLayout.spacing(for: 121, scale: 1.5) == 1,
               "121 days should step down to 1pt spacing", &problems)
        expect(HistoryDayChartLayout.spacing(for: 241, scale: 1.5) == 0,
               "241+ days should use 0pt spacing", &problems)

        let layout = HistoryDayChartLayout(
            count: 4,
            size: CGSize(width: 406, height: 64),
            spacing: 2,
            isRTL: false,
            minBarHeight: 4,
            emptyBarHeight: 2
        )
        expect(abs(layout.slotWidth - 100) < 0.001, "expected 100pt slot width, got \(layout.slotWidth)", &problems)

        let blank = layout.barSegments(at: 0, value: nil, peak: 3_600)
        expect(blank.bar.height == 2 && !blank.hasOutsideHatch,
               "blank day should draw a 2pt bar without hatch", &problems)

        let primaryOnly = layout.barSegments(at: 1, value: .init(primary: 1_800, secondary: 0), peak: 3_600)
        expect(abs(primaryOnly.bar.height - 32) < 0.001 && !primaryOnly.hasOutsideHatch && primaryOnly.secondary == .zero,
               "primary-only bar should be 32pt tall with no hatch", &problems)

        let mixed = layout.barSegments(at: 2, value: .init(primary: 900, secondary: 2_700), peak: 3_600)
        expect(abs(mixed.bar.height - 64) < 0.001 && mixed.hasOutsideHatch,
               "mixed peak bar should fill height and hatch outside use", &problems)
        expect(abs(mixed.primary.height - 16) < 0.001 && abs(mixed.secondary.height - 48) < 0.001,
               "mixed bar should split 1/4 primary and 3/4 secondary", &problems)

        let tiny = layout.barSegments(at: 3, value: .init(primary: 10, secondary: 0), peak: 36_000)
        expect(tiny.bar.height == 4, "tiny positive bar should clamp to minimum height", &problems)

        // 1,000 narrow bars across 480pt width (0.48pt each) with 1pt outside segment:
        // every missed segment gets a strictly contained diagonal stripe with zero bleed.
        let dense = HistoryDayChartLayout(
            count: 1_000,
            size: CGSize(width: 480, height: 64),
            spacing: 0,
            isRTL: false,
            minBarHeight: 4,
            emptyBarHeight: 2
        )
        let peakValue = HistoryResultChart.Value(primary: 63 * 60, secondary: 60)
        var fallbackCount = 0
        var bleedCount = 0
        var uncoveredCount = 0
        for index in 0..<1_000 {
            let segment = dense.barSegments(at: index, value: peakValue, peak: 64 * 60).secondary
            if HistoryDayChartLayout.plotHatchIntersects(segment, step: 4) { continue }
            fallbackCount += 1
            let stripe = HistoryDayChartLayout.clippedDiagonalStripe(in: segment, lineWidth: 1.5)
            let bounds = stripe.boundingRect
            if stripe.isEmpty || bounds.width <= 0 || bounds.height <= 0 {
                uncoveredCount += 1
            }
            if bounds.minX < segment.minX - 0.001 || bounds.maxX > segment.maxX + 0.001
                || bounds.minY < segment.minY - 0.001 || bounds.maxY > segment.maxY + 0.001 {
                bleedCount += 1
            }
        }
        expect(fallbackCount > 0, "480pt/1000-day 1pt segments should exercise fallback hatch", &problems)
        expect(uncoveredCount == 0, "\(uncoveredCount) narrow 1pt outside segments missed hatch coverage", &problems)
        expect(bleedCount == 0, "\(bleedCount) narrow fallback stripes bled outside their segment bounds", &problems)
        return problems
    }

    private static func hitTestingDstAndRtl() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            var calendar = Calendar(identifier: .gregorian)
            guard let sydney = TimeZone(identifier: "Australia/Sydney") else {
                return ["could not load Australia/Sydney time zone"]
            }
            calendar.timeZone = sydney

            guard let first = calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)),
                  let fallBack = calendar.date(from: DateComponents(year: 2026, month: 4, day: 5)),
                  let springForward = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4)),
                  let last = calendar.date(from: DateComponents(year: 2026, month: 10, day: 10)) else {
                return ["could not construct DST dates"]
            }

            let fallBackDay = calendar.startOfDay(for: fallBack)
            let springDay = calendar.startOfDay(for: springForward)
            let values: [Date: HistoryResultChart.Value] = [
                fallBackDay: .init(primary: 3_600, secondary: 0),
                springDay: .init(primary: 1_800, secondary: 600),
            ]
            let chart = HistoryResultChart(
                firstDay: first,
                today: last,
                values: values,
                isLens: true,
                calendar: calendar,
                onPick: { _ in }
            )
            let drawing = chart.drawing
            guard let fallIndex = drawing.indexByDay[fallBackDay],
                  let springIndex = drawing.indexByDay[springDay] else {
                return ["DST transition days were missing from chart drawing"]
            }
            expect(drawing.positiveDays == [fallBackDay, springDay],
                   "precomputed positiveDays should hold exact DST dates in order", &problems)

            let size = CGSize(width: 500, height: 64)
            let ltr = HistoryDayChartLayout(count: drawing.days.count, size: size, spacing: 1, isRTL: false)
            let rtl = HistoryDayChartLayout(count: drawing.days.count, size: size, spacing: 1, isRTL: true)

            let ltrFall = ltr.slotRect(at: fallIndex)
            let rtlFall = rtl.slotRect(at: fallIndex)
            expect(abs((ltrFall.minX + rtlFall.maxX) - size.width) < 0.001,
                   "RTL slot should mirror once in physical coordinates", &problems)
            expect(ltr.positiveDay(at: CGPoint(x: ltrFall.midX, y: 32), in: drawing) == fallBackDay,
                   "LTR physical hit-test should return fall-back DST date", &problems)
            expect(rtl.positiveDay(at: CGPoint(x: rtlFall.midX, y: 32), in: drawing) == fallBackDay,
                   "RTL physical hit-test should round-trip fall-back DST date", &problems)
            expect(rtl.slotRect(at: fallIndex).minX > rtl.slotRect(at: springIndex).minX,
                   "RTL should place older days to the physical right of newer days", &problems)

            let blankIndex = fallIndex == 0 ? 1 : 0
            let blankMid = CGPoint(x: ltr.slotRect(at: blankIndex).midX, y: 32)
            expect(ltr.positiveDay(at: blankMid, in: drawing) == nil,
                   "blank day must not be interactive", &problems)
            expect(ltr.positiveDay(at: CGPoint(x: ltrFall.midX, y: -2), in: drawing) == nil,
                   "point outside plot bounds must not hit-test", &problems)
            return problems
        }
    }

    private static func hoverKeyboardAndReturnConsumption() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let base = calendar.startOfDay(for: SelfTest.base)
        let days = (0..<5).compactMap { calendar.date(byAdding: .day, value: $0, to: base) }
        guard days.count == 5 else { return ["could not construct 5 days"] }
        let values: [Date: HistoryResultChart.Value] = [
            days[0]: .init(primary: 1_200, secondary: 0),
            days[2]: .init(primary: 2_400, secondary: 0),
            days[4]: .init(primary: 3_600, secondary: 0),
        ]
        let drawing = HistoryResultChart.Drawing(days: days, values: values, peak: 3_600, scale: "Most 1h")
        var state = HistoryDayChartInteraction()

        state.setKeyboardFocused(true, in: drawing)
        expect(state.focusedDay == days[4] && state.readoutDay == days[4],
               "keyboard focus should land on newest positive day and drive readout", &problems)
        state.updateHover(days[0])
        expect(state.focusedDay == days[4], "pointer hover must not clear or conceal keyboard focus", &problems)
        expect(state.readoutDay == days[0], "active pointer move to a new bar updates hover readout", &problems)

        let moved = state.stepFocus(visualDirection: -1, in: drawing, isRTL: false)
        expect(moved == days[2] && state.focusedDay == days[2] && state.readoutDay == days[2],
               "keyboard motion must drive readout even while pointer hovers another bar", &problems)

        state.updateHover(days[0])
        expect(state.readoutDay == days[2], "stationary pointer must not steal readout back from keyboard", &problems)

        // Return/Space while focused activates focusedDay (not hoveredDay).
        let activePick = state.activateFocusedDay(isPlotFocused: true, in: drawing)
        expect(activePick.picked == days[2] && activePick.handled,
               "Return/Space while focused must pick focusedDay and consume the event", &problems)

        // After Escape clears focusedDay while plot retains focus, Return/Space must be consumed with no pick.
        state.focusedDay = nil
        let afterEscape = state.activateFocusedDay(isPlotFocused: true, in: drawing)
        expect(afterEscape.picked == nil && afterEscape.handled,
               "Return/Space with plot focus and no selected day must be consumed without picking", &problems)

        // When plot does not own focus, Return/Space is ignored.
        let unfocused = state.activateFocusedDay(isPlotFocused: false, in: drawing)
        expect(unfocused.picked == nil && !unfocused.handled,
               "Return/Space while unfocused must not be consumed", &problems)

        // RTL visual arrow direction: left moves toward newer days, right toward older.
        state.focusedDay = days[2]
        expect(state.stepFocus(visualDirection: -1, in: drawing, isRTL: true) == days[4],
               "RTL left arrow should step toward newer positive day", &problems)
        expect(state.stepFocus(visualDirection: 1, in: drawing, isRTL: true) == days[2],
               "RTL right arrow should step toward older positive day", &problems)
        return problems
    }

    private static func rolloverHoverAndPressCancel() -> [String] {
        var problems: [String] = []
        let calendar = Calendar.current
        let base = calendar.startOfDay(for: SelfTest.base)
        let daysA = (0..<4).compactMap { calendar.date(byAdding: .day, value: $0, to: base) }
        let daysB = (1..<5).compactMap { calendar.date(byAdding: .day, value: $0, to: base) }
        guard daysA.count == 4, daysB.count == 4 else { return ["could not construct shifted day ranges"] }

        // daysA[1] == daysB[0] and daysA[2] == daysB[1] (simulating a calendar rollover).
        let drawingA = HistoryResultChart.Drawing(
            days: daysA,
            values: [daysA[1]: .init(primary: 1_800, secondary: 0), daysA[2]: .init(primary: 3_600, secondary: 0)],
            peak: 3_600,
            scale: "Most 1h"
        )
        let drawingB = HistoryResultChart.Drawing(
            days: daysB,
            values: [daysB[0]: .init(primary: 1_800, secondary: 0), daysB[1]: .init(primary: 3_600, secondary: 0)],
            peak: 3_600,
            scale: "Most 1h"
        )
        let size = CGSize(width: 400, height: 64)
        let layoutA = HistoryDayChartLayout(count: 4, size: size, spacing: 0, isRTL: false)
        let layoutB = HistoryDayChartLayout(count: 4, size: size, spacing: 0, isRTL: false)
        let slot1Point = CGPoint(x: layoutA.slotRect(at: 1).midX, y: 32)

        var state = HistoryDayChartInteraction()
        state.setKeyboardFocused(true, in: drawingA)
        state.updateHover(layoutA.positiveDay(at: slot1Point, in: drawingA), point: slot1Point)
        expect(state.hoveredDay == daysA[1] && state.focusedDay == daysA[2],
               "initial hover should be daysA[1] and keyboard focus daysA[2]", &problems)

        // Rollover with known layout re-hit-tests stationary pointer at slot 1 -> daysB[1] (not shifted daysA[1] at slot 0).
        state.reconcile(with: drawingB, slotsChanged: true, layout: layoutB)
        expect(state.hoveredDay == daysB[1],
               "rollover should re-hit-test stationary hover onto slot 1's new day, got \(String(describing: state.hoveredDay))",
               &problems)
        expect(state.focusedDay == daysA[2] && drawingB.indexByDay[daysA[2]] == 1,
               "date-based keyboard focus must remain on daysA[2] across slot shift", &problems)

        // Flipping layout to RTL re-hit-tests the same physical pointer onto the mirrored slot (blank daysB[2] -> nil).
        let rtlLayoutB = HistoryDayChartLayout(count: 4, size: size, spacing: 0, isRTL: true)
        state.reconcile(with: drawingB, slotsChanged: true, layout: rtlLayoutB)
        expect(state.hoveredDay == nil,
               "RTL layout flip should re-hit-test physical pointer onto mirrored slot (blank -> nil)", &problems)
        expect(state.focusedDay == daysA[2],
               "RTL layout flip must keep date-based keyboard focus independent", &problems)

        // Rollover without layout invalidates hover when slot ordering changes while preserving keyboard focus.
        var noLayoutState = HistoryDayChartInteraction()
        noLayoutState.setKeyboardFocused(true, in: drawingA)
        noLayoutState.updateHover(daysA[1])
        noLayoutState.reconcile(with: drawingB, slotsChanged: true, layout: nil)
        expect(noLayoutState.hoveredDay == nil,
               "slot change without layout must invalidate stale hover", &problems)
        expect(noLayoutState.focusedDay == daysA[2],
               "slot change without layout must still preserve date-based keyboard focus", &problems)

        var totals = drawingB.values
        totals[daysB[1]] = .init(primary: 3_601, secondary: 0)
        let tick = HistoryResultChart.Drawing(days: daysB, values: totals, peak: 3_601, scale: "Most 1h")
        state.updatePress(startDay: daysB[0], currentDay: daysB[0])
        state.reconcile(with: tick, slotsChanged: false, layout: layoutB)
        expect(state.endPress(currentDay: daysB[0]) == daysB[0], "a live update swallowed a bar press", &problems)
        state.updatePress(startDay: daysB[0], currentDay: daysB[0])
        totals.removeValue(forKey: daysB[0])
        let removed = HistoryResultChart.Drawing(days: daysB, values: totals, peak: 3_601, scale: "Most 1h")
        state.reconcile(with: removed, slotsChanged: false, layout: layoutB)
        expect(state.endPress(currentDay: daysB[0]) == nil, "a removed bar kept its press", &problems)

        // In-flight press cancelled on rollover and cannot re-arm on continued drag.
        state.updatePress(startDay: daysB[0], currentDay: daysB[0])
        expect(state.activePressedDay == daysB[0], "press on daysB[0] should activate press feedback", &problems)
        state.reconcile(with: drawingA, slotsChanged: true, layout: layoutA)
        expect(state.activePressedDay == nil && state.pressOriginDay == nil,
               "range change must cancel an in-flight press", &problems)
        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        expect(state.activePressedDay == nil && state.endPress(currentDay: daysA[1]) == nil,
               "rollover-cancelled drag must not re-arm or pick", &problems)

        // Escape cancels drag without re-arming; interrupted drag clears cleanly; fresh drag picks.
        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        state.cancelPress()
        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        expect(state.activePressedDay == nil && state.endPress(currentDay: daysA[1]) == nil,
               "Escape-cancelled drag must not re-arm or pick", &problems)

        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        state.clearPressCycle()
        expect(!state.pressCycleActive && state.activePressedDay == nil,
               "lost drag reset should clear press cycle state", &problems)

        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        state.updatePress(startDay: daysA[1], currentDay: daysA[2])
        expect(state.activePressedDay == nil, "dragging off origin should cancel press feedback", &problems)
        state.updatePress(startDay: daysA[1], currentDay: daysA[1])
        expect(state.endPress(currentDay: daysA[1]) == daysA[1],
               "releasing back on origin should pick that exact date", &problems)
        return problems
    }

    private static func hostedViewAndTimeZoneAccessibility() -> [String] {
        MainActor.assumeIsolated {
            var problems: [String] = []
            // Pick a zone whose midnight (on a DST transition where possible) falls on a
            // different calendar date in the host's current time zone.
            let candidates: [(String, DateComponents)] = [
                ("Pacific/Auckland", DateComponents(year: 2026, month: 4, day: 5)),
                ("Pacific/Kiritimati", DateComponents(year: 2026, month: 4, day: 5)),
                ("Pacific/Honolulu", DateComponents(year: 2026, month: 3, day: 8)),
            ]
            var chosen: (TimeZone, Calendar, Date, String, String)?
            for (id, components) in candidates {
                guard let zone = TimeZone(identifier: id) else { continue }
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = zone
                guard let raw = cal.date(from: components) else { continue }
                let midnight = cal.startOfDay(for: raw)
                let zoneDate = DateFormats.longDate(midnight, in: zone)
                let hostDate = DateFormats.longDate(midnight, in: .current)
                if zoneDate != hostDate {
                    chosen = (zone, cal, midnight, zoneDate, hostDate)
                    break
                }
            }
            guard let (chartZone, calendar, dstDay, expectedChartDate, systemDate) = chosen,
                  let first = calendar.date(byAdding: .day, value: -2, to: dstDay),
                  let today = calendar.date(byAdding: .day, value: 2, to: dstDay) else {
                return ["could not build a non-system time zone date crossing midnight"]
            }
            let todayDay = calendar.startOfDay(for: today)
            let values: [Date: HistoryResultChart.Value] = [
                dstDay: .init(primary: 5_400, secondary: 900),
                todayDay: .init(primary: 1_800, secondary: 0),
            ]

            let summary = HistoryResultChart.spokenSummary(values, timeZone: chartZone)
            expect(summary.contains(expectedChartDate) && !summary.contains(systemDate),
                   "spokenSummary should use chart time zone (\(expectedChartDate)), got \(summary)", &problems)
            let dayLabel = HistoryResultChart.accessibilityDayLabel(for: dstDay, value: values[dstDay]!, timeZone: chartZone)
            expect(dayLabel.contains(expectedChartDate) && !dayLabel.contains(systemDate),
                   "accessibilityDayLabel should use chart time zone (\(expectedChartDate)), got \(dayLabel)", &problems)
            expect(HistoryResultChart.spokenSummary([:], timeZone: chartZone) == "nothing recorded",
                   "empty chart summary should say nothing recorded", &problems)

            var picked: [Date] = []
            let chart = HistoryResultChart(
                firstDay: first,
                today: todayDay,
                values: values,
                isLens: true,
                calendar: calendar,
                onPick: { picked.append($0) }
            )
            expect(chart.drawing.positiveDays == [dstDay, todayDay],
                   "accessible days should cover positive chart dates in order", &problems)

            #if !MAS_BUILD
            // SwiftUI creates accessibility nodes only once AppKit services AX requests.
            NSApp.finishLaunching()
            #endif
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let host = NSHostingView(rootView: chart
                    .environment(\.layoutDirection, direction)
                    .frame(width: 480)
                    .transaction {
                        $0.disablesAnimations = true
                        $0.animation = nil
                    })
                let window = NSWindow(
                    contentRect: NSRect(x: -10_000, y: -10_000, width: 520, height: 220),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                defer {
                    window.orderOut(nil)
                    window.close()
                }
                window.title = "History chart " + UUID().uuidString
                window.contentView = host
                window.orderFront(nil)
                host.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                expect(host.fittingSize.height > HistoryResultChart.height,
                       "hosted chart (\(direction)) should fit header, plot, axis, and legend", &problems)
                #if !MAS_BUILD
                picked.removeAll()
                // Window registration and the first SwiftUI accessibility tree can arrive on later turns.
                var elements = chartElements(in: window)
                let deadline = Date().addingTimeInterval(2)
                while Date() < deadline && elements.filter(\.isButton).count < 2 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    elements = chartElements(in: window)
                }
                let spoken = elements.first { $0.label == "Each day" }?.value ?? ""
                expect(spoken.contains(expectedChartDate), "unexpected accessible summary \(spoken)", &problems)
                let buttons = elements.filter(\.isButton)
                expect(buttons.count == 2, "expected two accessible days, found \(buttons.count)", &problems)
                for day in [dstDay, todayDay] {
                    let label = DateFormats.longDate(day, in: chartZone)
                    guard let button = buttons.first(where: { $0.label?.contains(label) == true }), button.press() else {
                        problems.append("could not press the accessible bar for \(label)")
                        continue
                    }
                }
                expect(picked == [dstDay, todayDay], "accessible chart presses picked \(picked)", &problems)
                #endif
            }
            return problems
        }
    }

    #if !MAS_BUILD
    private static func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
        return result
    }

    private struct ChartElement {
        let label: String?
        let value: String?
        let isButton: Bool
        let press: () -> Bool
    }

    @MainActor
    private static func chartElements(in window: NSWindow) -> [ChartElement] {
        let app = AXUIElementCreateApplication(getpid())
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        if let root = windows.first(where: { attribute($0, kAXTitleAttribute) as? String == window.title }) {
            func descendants(_ node: AXUIElement) -> [ChartElement] {
                guard !CFEqual(node, app) else { return [] }
                let element = ChartElement(label: attribute(node, kAXDescriptionAttribute) as? String,
                                           value: attribute(node, kAXValueDescriptionAttribute) as? String,
                                           isButton: attribute(node, kAXRoleAttribute) as? String == kAXButtonRole,
                                           press: { AXUIElementPerformAction(node, kAXPressAction as CFString) == .success })
                let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
                return [element] + children.flatMap(descendants)
            }
            return descendants(root)
        }
        // With the display asleep AX can return the application itself for every window.
        guard !windows.isEmpty, windows.allSatisfy({ CFEqual($0, app) }),
              NSApp.accessibilityWindows()?.contains(where: { ($0 as AnyObject) === window }) == true else { return [] }
        func localDescendants(_ node: AnyObject) -> [ChartElement] {
            let element = ChartElement(label: node.accessibilityLabel?(),
                                       value: node.accessibilityValueDescription?(),
                                       isButton: node.accessibilityRole?() == .button,
                                       press: { node.accessibilityPerformPress?() == true })
            return [element] + (node.accessibilityChildren?() ?? []).flatMap { localDescendants($0 as AnyObject) }
        }
        return localDescendants(window)
    }
    #endif
}
