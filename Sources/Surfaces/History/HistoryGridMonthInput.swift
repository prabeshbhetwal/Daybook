import AppKit
import SwiftUI

/// A month's label and day slots share one pointer region. Recorded days
/// use native buttons for press tracking, keyboard navigation and VoiceOver.
struct HistoryGridMonthInput: NSViewRepresentable {
    let block: HistoryGridBlock
    let days: HistoryGridDays
    let cellSize: CGFloat
    let calendar: Calendar
    let link: HistoryGridLink
    let onPickDay: (Date) -> Void

    let month: HistoryGridLink.Month

    // SwiftUI owns a fresh host each time. A detached month can keep its native controls.
    final class Host: NSView {
        let content: MonthView
        init(_ content: MonthView) {
            self.content = content
            super.init(frame: .zero)
            content.frame = bounds
            content.autoresizingMask = [.width, .height]
            addSubview(content)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let target = super.hitTest(point)
            return target === self ? nil : target
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = month.detached ?? MonthView(frame: .zero)
        month.detached = nil
        return Host(view)
    }

    func updateNSView(_ host: Host, context: Context) {
        host.content.update(from: self, enabled: context.environment.isEnabled)
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.content.detach()
    }

    final class MonthView: NSView, NSViewToolTipOwner {
        private var input: HistoryGridMonthInput?
        private var buttons: [Date: DayButton] = [:]
        private var pointerInside = false
        private var hoveredIndex: Int?
        private var tooltip: NSView.ToolTipTag?
        private var tooltipRect: CGRect?
        private var buttonsEnabled = true
        private var keyLoopNeedsUpdate = false

        override var isFlipped: Bool { true }

        override init(frame: CGRect) {
            super.init(frame: frame)
            // Unclipped AppKit views can report a visibleRect larger than the month.
            clipsToBounds = true
            addTrackingArea(NSTrackingArea(rect: .zero, options: [
                .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag
            ], owner: self, userInfo: nil))
            NotificationCenter.default.addObserver(self, selector: #selector(stopTracking),
                                                   name: NSApplication.didResignActiveNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        private var dayArea: CGRect {
            guard let input else { return .zero }
            let size = input.days.size(count: input.block.cells.count)
            return CGRect(x: bounds.minX, y: bounds.maxY - size.height, width: size.width, height: size.height)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                if let window {
                    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
                    clearPointer()
                }
                if let newWindow {
                    NotificationCenter.default.addObserver(self, selector: #selector(stopTracking),
                                                           name: NSWindow.didResignKeyNotification, object: newWindow)
                }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if keyLoopNeedsUpdate && window != nil { needsLayout = true }
        }

        @objc private func stopTracking(_ notification: Notification) { clearPointer() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let target = super.hitTest(point)
            // The SwiftUI month heading remains the click target above the slots.
            if target === self, !dayArea.contains(convert(point, from: superview)) { return nil }
            return target
        }

        override func layout() {
            super.layout()
            guard let input else { return }
            let area = dayArea
            for button in buttons.values {
                let frame = input.days.hitRect(at: button.index).offsetBy(dx: area.minX, dy: area.minY)
                if button.frame != frame {
                    button.frame = frame
                    button.noteFocusRingMaskChanged()
                }
            }
            if let index = hoveredIndex, tooltipRect != hitRect(at: index) { setHelp(for: index) }
            if keyLoopNeedsUpdate, let window {
                keyLoopNeedsUpdate = false
                window.recalculateKeyViewLoop()
            }
        }

        fileprivate func detach() {
            clearPointer()
            let month = input?.month
            input = nil
            removeFromSuperview()
            guard let month, month.active === self else { return }
            month.active = nil
            for button in buttons.values where button.cell?.isHighlighted == true { button.highlight(false) }
            month.detached = self
        }

        func update(from input: HistoryGridMonthInput, enabled: Bool) {
            let old = self.input
            #if DAYBOOK_VERIFICATION
            if old?.block != input.block { input.link.changedMonths?.append(input.block.id) }
            #endif
            if let old, old.link !== input.link || old.block.month != input.block.month { clearPointer() }
            // During a rapid open and return the incoming view can precede the outgoing detach.
            if old?.month !== input.month {
                if let old, old.month.active === self { old.month.active = nil }
                input.month.active?.clearPointer()
                input.month.active = self
                input.month.detached = nil
            }
            self.input = input
            let geometryChanged = old?.days != input.days || old?.cellSize != input.cellSize
            // Keep existing native controls and their focus on live duration updates.
            let targetsMatch = old?.block.cells.elementsEqual(input.block.cells, by: {
                $0.day == $1.day && ($0.kind == .toCome) == ($1.kind == .toCome)
            }) == true
            guard geometryChanged || !targetsMatch || buttonsEnabled != enabled else { return }
            if geometryChanged || !targetsMatch { setHelp(for: nil) }
            buttonsEnabled = enabled
            var orderChanged = false
            var retained: [Date: DayButton] = [:]
            for (index, cell) in input.block.cells.enumerated() where cell.kind != .toCome {
                let button: DayButton
                if let existing = buttons.removeValue(forKey: cell.day) {
                    button = existing
                    if button.index != index { orderChanged = true }
                } else {
                    #if DAYBOOK_VERIFICATION
                    HistoryPerformance.count("grid.button.new")
                    #endif
                    button = DayButton(frame: .zero)
                    let pressCell = DayButton.PressCell(textCell: "")
                    button.cell = pressCell
                    pressCell.controlView = button
                    button.target = self
                    button.action = #selector(pick(_:))
                    button.isBordered = false
                    button.setButtonType(.momentaryChange)
                    button.focusRingType = .default
                    addSubview(button)
                }
                button.index = index
                button.updateMark(size: input.cellSize, cornerRadius: input.cellSize / 4)
                if button.isEnabled != enabled { button.isEnabled = enabled }
                retained[cell.day] = button
            }
            for obsolete in buttons.values { obsolete.removeFromSuperview() }
            buttons = retained
            if orderChanged {
                // An earlier record can introduce a button before the retained ones.
                sortSubviews({ lhs, rhs, _ in
                    let left = (lhs as? DayButton)?.index ?? 0
                    let right = (rhs as? DayButton)?.index ?? 0
                    if left == right { return .orderedSame }
                    return left < right ? .orderedAscending : .orderedDescending
                }, context: nil)
                keyLoopNeedsUpdate = true
            }
            needsLayout = true
        }

        override func mouseEntered(with event: NSEvent) { updatePointer(with: event) }
        override func mouseMoved(with event: NSEvent) { updatePointer(with: event) }
        override func mouseExited(with event: NSEvent) { clearPointer() }

        private func updatePointer(with event: NSEvent) {
            guard window?.isKeyWindow == true, NSApp.isActive else { return }
            updatePointer(at: convert(event.locationInWindow, from: nil))
        }

        func updatePointer(at point: CGPoint) {
            guard let input, input.month.active === self else { return }
            guard bounds.contains(point), visibleRect.contains(point) else {
                clearPointer()
                return
            }
            pointerInside = true
            if input.link.span != input.block.month { input.link.span = input.block.month }
            let index = index(at: point)
            if index != hoveredIndex { setHelp(for: index) }
            // Empty corners and the heading keep the last day in the readout.
            if let index {
                let day = input.block.cells[index].day
                if input.link.day != day { input.link.day = day }
            }
        }

        private func clearPointer() {
            guard pointerInside, let input else { return }
            pointerInside = false
            setHelp(for: nil)
            if input.link.span == input.block.month { input.link.span = nil }
            if let day = input.link.day, input.block.month.holds(day) { input.link.day = nil }
        }

        private func index(at point: CGPoint) -> Int? {
            guard let input else { return nil }
            let area = dayArea
            return input.days.index(at: CGPoint(x: point.x - area.minX, y: point.y - area.minY),
                                    count: input.block.cells.count)
        }

        private func hitRect(at index: Int) -> CGRect? {
            guard let input, input.block.cells.indices.contains(index) else { return nil }
            let area = dayArea
            return input.days.hitRect(at: index).offsetBy(dx: area.minX, dy: area.minY)
        }

        private func setHelp(for index: Int?) {
            if let tooltip { removeToolTip(tooltip) }
            hoveredIndex = index
            tooltipRect = index.flatMap(hitRect)
            tooltip = tooltipRect.map { addToolTip($0, owner: self, userData: nil) }
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData: UnsafeMutableRawPointer?) -> String {
            guard let input, let index = index(at: point) else { return "" }
            return HistoryGridWords.readout(input.block.cells[index], calendar: input.calendar)
        }

        @objc private func pick(_ button: DayButton) {
            guard button.isEnabled, let input, input.month.active === self, let cell = recordedCell(at: button.index),
                  buttons[cell.day] === button else { return }
            input.onPickDay(cell.day)
        }

        private func recordedCell(at index: Int) -> HistoryGridCell? {
            guard let cells = input?.block.cells, cells.indices.contains(index),
                  cells[index].kind != .toCome else { return nil }
            return cells[index]
        }

        fileprivate func spokenDay(at index: Int) -> String? {
            guard let calendar = input?.calendar, let cell = recordedCell(at: index) else { return nil }
            return HistoryGridWords.spokenDay(cell, calendar: calendar)
        }
    }
}

private final class DayButton: NSButton {
    var index = 0
    private var cellSize: CGFloat = 0
    private var cornerRadius: CGFloat = 0

    func updateMark(size: CGFloat, cornerRadius: CGFloat) {
        guard size != cellSize || cornerRadius != self.cornerRadius else { return }
        cellSize = size
        self.cornerRadius = cornerRadius
        noteFocusRingMaskChanged()
    }

    override func accessibilityLabel() -> String? {
        (superview as? HistoryGridMonthInput.MonthView)?.spokenDay(at: index)
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: (bounds.width - cellSize) / 2, dy: (bounds.height - cellSize) / 2)
    }

    private var mark: NSBezierPath {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return NSBezierPath(cgPath: shape.path(in: focusRingMaskBounds).cgPath)
    }

    override func drawFocusRingMask() { mark.fill() }

    final class PressCell: NSButtonCell {
        override func accessibilityLabel() -> String? {
            (controlView as? DayButton)?.accessibilityLabel()
        }

        override func accessibilityPerformPress() -> Bool {
            guard let button = controlView as? DayButton, button.isEnabled else { return false }
            button.performClick(nil)
            return true
        }

        override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
            guard isHighlighted, let button = controlView as? DayButton else { return }
            NSColor.labelColor.withAlphaComponent(0.24).setFill()
            button.mark.fill()
        }
    }

    override func keyDown(with event: NSEvent) {
        let commandModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(commandModifiers).isEmpty,
           event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
            if isEnabled, !event.isARepeat { performClick(nil) }
        } else {
            super.keyDown(with: event)
        }
    }
}
