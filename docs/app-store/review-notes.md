# App Store Connect — App Review Notes

> Paste the block below directly into **App Store Connect › App Review Information › Notes**.  
> **Sign-in required:** No (Daybook has no accounts, no servers, no subscriptions, and no paywalls).

---

```text
Thank you for reviewing Daybook.

Daybook is a 100% local, privacy-first macOS menu-bar focus tracker designed for one person on one Mac. No account, sign-in, or internet connection is required to test any core feature.

1. MENU-BAR LIFECYCLE (LSUIElement) & WINDOW REOPENING
- Daybook runs as an LSUIElement menu-bar app so a focus timer stays visible and active in the menu bar even after the main window is closed (`applicationShouldTerminateAfterLastWindowClosed` returns false).
- Closing the main window does not quit the app. Clicking the menu-bar icon opens the quick popover (with "Open Daybook", session controls, Pomodoro controls, and Quit).
- Reopening Daybook from Finder, Spotlight, or the Dock while it is already running immediately brings the main window forward (`applicationShouldHandleReopen`).
- Users can choose Dock icon visibility ("While the window is open", "Always", or "Never") in Settings › General. If the user hides the menu-bar icon, Daybook automatically keeps the Dock icon visible so the app can never become unreachable.

2. PUBLIC TRACKING APIS ONLY (NO SPECIAL SYSTEM PERMISSIONS)
- Core focus tracking, foreground-app timing, idle detection, watching detection, breaks, Pomodoro, and Force Touch trackpad haptics use only standard public macOS APIs:
  • NSWorkspace frontmost-application and sleep/wake notifications
  • CGEventSource idle time and aggregate event counters (counts only whether input is occurring — never which keys are pressed, never keylogging, never screen capture, never window titles, and never browser URLs)
  • CGSessionCopyCurrentDictionary for lock state
  • IOPMCopyAssertionsByProcess to distinguish passive video/call watching from active work
  • NSHapticFeedbackManager for built-in Force Touch trackpad taps
- This Mac App Store build does NOT use or request Accessibility, Input Monitoring, Screen Recording, Automation/AppleEvents to other apps, or any private APIs.

3. OPTIONAL PERMISSIONS & OPT-IN LOGIN ITEM
- Microphone & Speech Recognition (AVAudioEngine + SFSpeechRecognizer): Requested strictly on demand when the user clicks the microphone button inside a session note editor to dictate a note. Daybook sets `requiresOnDeviceRecognition = true` whenever the user's locale supports on-device recognition, falling back to Apple's Speech framework only where on-device models are unavailable.
- Open at Login (SMAppService.mainApp): Strictly opt-in and OFF by default. Only registered when the user explicitly toggles "Open at login" in Settings › General (or via Settings › Permissions).
- Notifications: Optional, used only for break reminders.

4. GLOBAL KEYBOARD SHORTCUT & VOICEOVER SAFETY
- Daybook registers a global shortcut (default: Control-Option-Space, customisable or removable in Settings › Keyboard) using Carbon's public `RegisterEventHotKey`, which requires no Accessibility or Input Monitoring permission.
- Because Control-Option-Space is also VoiceOver's activation chord (VO-Space), Daybook observes `NSWorkspace.shared.isVoiceOverEnabled` and automatically releases the shortcut whenever VoiceOver is active, restoring it when VoiceOver turns off.

5. ON-DEVICE AI (FoundationModels) ELIGIBILITY & DEGRADATION
- Optional on-device AI features (Ask Daybook via ⌘K, day/period review notes, unnamed-session name suggestions, automatic category suggestions, and History search assistance) use Apple's local FoundationModels framework strictly on-device.
- Eligibility: Available on macOS 26 or later on Apple Silicon Macs with Apple Intelligence enabled in System Settings › Apple Intelligence & Siri.
- Graceful degradation: On macOS 14–15, Intel Macs, or when Apple Intelligence is turned off or still downloading, all core features work normally; on-device AI controls gracefully hide or explain availability in plain language without errors or crashes. All model errors (guardrail violations, refusals, unsupported locales, context window limits) are handled with calm, user-friendly fallbacks.

6. SANDBOXED BACKUPS (iCLOUD DRIVE & CUSTOM FOLDER)
- Backups are OFF by default until the user turns them on or clicks "Back Up Now" in Settings › Privacy & Data.
- iCloud Drive backups write to Daybook's sandboxed ubiquity container (`iCloud.com.prabesh.daybook`).
- Custom-folder backups use the standard macOS NSOpenPanel and persist access strictly to the user-chosen folder via Security-Scoped Bookmarks.

7. OPTIONAL FULL-SCREEN AWAY PROMPT DISMISSAL
- When a focus session is running and the user returns after an extended absence (configurable in Settings › Away, default 30 minutes, or set to "Never"), Daybook can show a centred Away card over a dimmed backdrop asking how to file the gap ("It Was a Break", "I Was Working", "I Was Away", or "Start Fresh").
- The prompt never traps the user: it can always be dismissed immediately without answering by pressing Escape, clicking "Later", or clicking anywhere outside the card. Dismissing leaves the pending question calmly available in the menu-bar popover until answered.
- Reviewers can safely preview this card without waiting for an absence via the interactive Welcome Tour (Chapter 3, "Pause stops the clock. Step Away stops everything without asking."), where clicking any answer dismisses the rehearsal card without recording anything.

8. QUICK REVIEWER WALKTHROUGH (2 MINUTES)
1. Launch Daybook: the main window opens with the optional interactive Welcome Tour (can be skipped immediately via "Skip Tour" and replayed anytime in Settings › General).
2. Type a task name in the top bar (e.g., "App Review") and click "Start Focus" (or press Control-Option-Space). Observe the live timer in the menu bar and main window.
3. Click the menu-bar icon to inspect the quick popover, start/pause a Pomodoro countdown, or take a break.
4. Click "Stop" to see the session appear chronologically in Today's Story, then open History (⌘2), Awards (⌘6), and Settings (⌘,) to verify preferences, Permissions, Privacy & Data, and Backups.
```

---

## Pre-Submission Verification Notes (Internal — Do Not Paste)

Before pasting into App Store Connect:
1. Confirm the archive is built from the `Daybook-MAS` scheme (`-DMAS_BUILD`, App Sandbox enabled, Universal `arm64` + `x86_64`).
2. Confirm **Sign-in required** is unchecked in App Store Connect.
3. Confirm the **Support URL** (`https://prabeshbhetwal.github.io/Daybook/support`) and **Privacy Policy URL** (`https://prabeshbhetwal.github.io/Daybook/privacy-policy`) both return HTTP 200 and contain zero `.dmg` / direct-download links.
4. Confirm the `iCloud.com.prabesh.daybook` container is enabled on the `com.prabesh.daybook` App ID in Apple Developer Portal before uploading the archive.
