import Foundation

/// Settings bindings for Finish line, sharing the model's clock and calendar
/// so time pickers always reflect the stored local minute in any time zone.
extension SettingsModel {
    /// On sets today's finish time (suggesting the end of working hours when
    /// already configured); off clears it without touching working hours.
    var finishLineEnabled: Bool {
        get { store.finishLineMinute != nil }
        set {
            write {
                if newValue {
                    store.finishLineMinute = store.finishLineMinute
                        ?? FinishLine.suggestedMinute(workingHours: breakSchedule.workingHours)
                } else {
                    store.finishLineMinute = nil
                    store.finishLineEarlyDay = nil
                }
            }
        }
    }

    /// Today at the chosen finish-line minute in `pickerCalendar`.
    var finishLineTime: Date {
        get {
            let minute = store.finishLineMinute
                ?? FinishLine.suggestedMinute(workingHours: breakSchedule.workingHours)
            return FinishLine.finishDate(for: minute, on: currentDate(), calendar: pickerCalendar)
        }
        set {
            let parts = pickerCalendar.dateComponents([.hour, .minute], from: newValue)
            let raw = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let clamped = FinishLine.clampedMinute(raw)
            write {
                store.finishLineMinute = clamped
                // Moving the finish time lets a day finished early follow the
                // updated schedule; `finishLineSettledDays` stays so the moment
                // is never shown twice on the same day.
                store.finishLineEarlyDay = nil
            }
        }
    }

    /// Same-day picker range (`06:00` to `23:59` local) so finish times cannot
    /// cross midnight into the next calendar day.
    var finishLinePickerRange: ClosedRange<Date> {
        let day = currentDate()
        let start = FinishLine.finishDate(for: FinishLine.minimumMinute, on: day, calendar: pickerCalendar)
        let end = FinishLine.finishDate(for: FinishLine.maximumMinute, on: day, calendar: pickerCalendar)
        return start <= end ? start...end : start...start
    }

    var finishLineDetail: String {
        if let hours = breakSchedule.workingHours,
           hours.fromMinute < hours.toMinute,
           FinishLine.allowedMinutes.contains(hours.toMinute),
           !finishLineEnabled {
            let suggested = FinishLine.finishDate(for: hours.toMinute, on: currentDate(), calendar: pickerCalendar)
            let label = DateFormats.clockTime(suggested, in: pickerCalendar.timeZone)
            return "Marks the end of your workday and quiets nudges after it. Suggests \(label) from your working hours."
        }
        return "Marks the end of your workday and quiets optional nudges after it."
    }
}
