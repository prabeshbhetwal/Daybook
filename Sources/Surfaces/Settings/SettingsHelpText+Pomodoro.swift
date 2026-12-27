import Foundation

extension SettingsHelpText {
    static let pomodoroTimer: [HelpEntry] = [
        HelpEntry("Preset", """
            Picks the default work, short break and long break lengths for a Pomodoro run. \
            Changing this while a round is ticking takes effect on your next run.
            """),
        HelpEntry("Cycle mode", """
            Repeating rounds continue from each break into the next focus round. \
            Single block runs one timed stretch and stops after it finishes.
            """)
    ]

    static let pomodoroMenuBar: [HelpEntry] = [
        HelpEntry("Show in menu bar", """
            Places the Pomodoro countdown by itself, to the left or right of your session clock, \
            or hides it in the menu bar while keeping Pomodoro running.
            """),
        HelpEntry("Countdown format", """
            Choose a live minutes and seconds clock or a calmer minutes display that switches \
            to seconds in the final minute.
            """),
        HelpEntry("Menu bar icon", """
            Keep your daily goal ring beside a small timer mark, or replace the ring with a \
            Pomodoro ring that empties as the round counts down.
            """),
        HelpEntry("When work finishes", """
            Counts overtime past zero until you start a break, or holds quietly at zero \
            while waiting for your next choice.
            """)
    ]

    static let pomodoroSessions: [HelpEntry] = [
        HelpEntry("Starting while idle", """
            Choose whether starting Pomodoro with no session running also starts a focus session, \
            runs on its own, or waits until a session is already running.
            """),
        HelpEntry("When focus session stops", """
            Ends Pomodoro when you stop your focus session, or lets Pomodoro carry on by itself. \
            Switching to another activity always keeps Pomodoro going.
            """),
        HelpEntry("When session pauses", """
            Freezes the Pomodoro countdown whenever your session pauses, or keeps counting down \
            by wall time until you pause Pomodoro yourself.
            """),
        HelpEntry("After returning from away", """
            Follows your away answer by crediting work or resetting after a long break, resumes \
            without crediting away time, or waits for you to click Resume.
            """),
        HelpEntry("During Agent Hand-Off", """
            Pauses the Pomodoro countdown while your session is handed off to a coding tool, \
            or keeps the countdown moving in the background.
            """)
    ]

    static let pomodoroBreaks: [HelpEntry] = [
        HelpEntry("Auto-start breaks", """
            Starts the Pomodoro break as soon as a focus round reaches zero instead of showing \
            a prompt first. During a call it waits until the call ends.
            """),
        HelpEntry("Auto-start next round after break", """
            Begins the next focus round as soon as your Pomodoro break ends, without needing \
            another click.
            """),
        HelpEntry("Play a sound when a round ends", """
            Plays a short chime when a Pomodoro work block reaches zero. Use Play to hear it \
            first even when the switch is off.
            """),
        HelpEntry("Break reminders during Pomodoro", """
            Mutes your usual break rhythm while Pomodoro runs so prompts do not overlap, mutes \
            all break reminders, or leaves them all running.
            """)
    ]
}
