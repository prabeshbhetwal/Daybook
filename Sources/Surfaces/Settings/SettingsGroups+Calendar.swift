import AppKit
import SwiftUI

private struct CalendarAccessKey: EnvironmentKey {
    static let defaultValue = CalendarAccess.inert
}

extension EnvironmentValues {
    /// Live memory-only calendar access model; inert in previews and checks
    /// that do not supply a fake.
    var calendarAccess: CalendarAccess {
        get { self[CalendarAccessKey.self] }
        set { self[CalendarAccessKey.self] = newValue }
    }
}

extension SettingsGroups {
    var calendarPanel: some View {
        CalendarSettingsSection(groups: self, model: model)
    }
}

private struct CalendarSettingsSection: View {
    let groups: SettingsGroups
    @ObservedObject var model: SettingsModel
    @Environment(\.calendarAccess) private var calendar

    var body: some View {
        CalendarSettingsPanel(groups: groups, model: model, calendar: calendar)
    }
}

private struct CalendarSettingsPanel: View {
    let groups: SettingsGroups
    @ObservedObject var model: SettingsModel
    @ObservedObject var calendar: CalendarAccess
    @Environment(\.permissions) private var permissions
    @State private var showingConsentPrompt = false

    var body: some View {
        SurfacePanel(title: "Calendar", layout: groups.layout) {
            groups.toggleRow(
                "Use my calendar",
                detail: "Shows how long you have before your next meeting, in Focus and the menu bar.",
                isOn: useCalendarBinding
            )

            if model.useCalendar {
                statusOrCalendars
            }
        }
        .alert("Allow calendar access?", isPresented: $showingConsentPrompt) {
            Button("Allow Calendar Access") {
                model.useCalendar = true
                calendar.requestAccess { _ in
                    permissions.refresh()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(BeforeMeeting.consentExplanation)
        }
        .onAppear {
            if model.useCalendar { calendar.refreshAuthorization() }
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.useCalendar { calendar.refreshAuthorization() }
            permissions.refresh()
        }
    }

    private var useCalendarBinding: Binding<Bool> {
        Binding(
            get: { model.useCalendar },
            set: { enabled in
                guard enabled != model.useCalendar else { return }
                if !enabled {
                    model.useCalendar = false
                    permissions.refresh()
                    return
                }
                if calendar.probeAuthorizationForOptIn() == .notDetermined {
                    showingConsentPrompt = true
                } else {
                    model.useCalendar = true
                    permissions.refresh()
                }
            }
        )
    }

    @ViewBuilder
    private var statusOrCalendars: some View {
        switch calendar.authorization {
        case .denied, .writeOnly:
            groups.rowDivider
            groups.systemSettingsRow(
                "Calendar access is blocked. Allow Full Access for Daybook in System Settings › Privacy & Security › Calendars.",
                button: "Open Calendar Settings"
            ) {
                permissions.openSettings(for: .calendar)
            }
        case .restricted:
            groups.rowDivider
            groups.explanation("Calendar access is restricted on this Mac.")
        case .notDetermined:
            groups.rowDivider
            groups.systemSettingsRow(
                "Daybook does not have calendar access yet.",
                button: "Allow Calendar Access"
            ) {
                showingConsentPrompt = true
            }
        case .fullAccess:
            if !calendar.calendars.isEmpty {
                groups.rowDivider
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text("Calendars included")
                        .font(Tokens.Typography.label)
                        .foregroundStyle(StoryStyle.supportingInk)
                    ForEach(Array(calendar.calendars.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { groups.rowDivider }
                        groups.toggleRow(
                            item.title,
                            detail: item.accountNote(in: calendar.calendars),
                            isOn: Binding(
                                get: { model.isCalendarIncluded(item.id) },
                                set: { model.setCalendarIncluded($0, id: item.id) }
                            )
                        )
                    }
                }
            }
        }
    }
}
