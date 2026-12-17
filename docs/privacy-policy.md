# Daybook Privacy Policy

**Last updated:** 15 December 2026  
**Applies to:** Daybook for macOS (Mac App Store edition)

Daybook is built for one person on one Mac. Your focus history, notes, goals, and settings belong to you and stay on your Mac. Daybook has **no user accounts, no developer servers, no analytics, no telemetry, no advertising, and no third-party tracking SDKs**.

---

## Summary

| Topic | How Daybook handles it |
|---|---|
| **Data collected by the developer** | **None.** Daybook does not collect, receive, sell, or share any personal data. |
| **Where your data lives** | **100% locally on your Mac**, inside Daybook's sandboxed Application Support container and local preferences. |
| **What Daybook observes** | Public macOS foreground-app names/identifiers, session durations, and aggregate input activity counters — **never** what you type, never screenshots, never window titles, and never web addresses. |
| **What can ever leave your Mac** | Only two optional, Apple-provided features you explicitly trigger or turn on: **(1)** backups you choose to store in your own **iCloud Drive**, and **(2)** **Apple Speech Recognition** if you dictate a session note in a language that requires Apple's servers. |
| **On-device AI** | Strictly **on-device** via Apple's `FoundationModels` framework (macOS 26 or later on eligible Apple Silicon Macs). Nothing leaves your Mac. |

---

## 1. Information Stored Locally on Your Mac

Everything you create or record in Daybook is stored locally on your Mac inside the app's sandboxed data container:

- **Focus sessions and notes:** Session titles, categories, start/end times, pauses, breaks, away decisions, Pomodoro rounds, and any session notes you write or dictate.
- **Foreground app usage:** Which app was in front and for how long, plus short-lived aggregate counts of keyboard, mouse, and scroll activity used to tell whether you are actively working or idle.
- **Goals, streaks, and preferences:** Your daily focus targets, app or activity limits, custom categories, Activity Rules, break schedules, and interface preferences.
- **Power state metadata:** Basic battery level, charging state, and charger wattage observed during sessions, stored locally alongside session metadata.
- **Local pattern summaries:** Compact local fingerprints of category choices (kept for 90 days of inactivity) and 90-day local activity beats used to render your Story and History accurately.

None of these files are transmitted to the developer or any third party.

---

## 2. How Activity Tracking Works (Public APIs Only)

Daybook uses only standard, public macOS APIs to keep your time record honest:

- **Frontmost application:** Uses `NSWorkspace` notifications to note which application is active and when your Mac locks, unlocks, sleeps, or wakes.
- **Active vs. idle detection:** Uses `CGEventSource` system idle timers and aggregate event counters to count *how many* key presses, clicks, or scrolls occurred — **never** which keys were pressed, what was typed, or where you clicked.
- **Watching detection:** Uses public `IOKit` power-assertion metadata (`IOPMCopyAssertionsByProcess`) to distinguish passive media watching or calls from active keyboard work.

In the Mac App Store edition, Daybook:

- Does **not** perform keylogging or read text inside other apps.
- Does **not** capture your screen or record video.
- Does **not** read window titles, document contents, or browser URLs.
- Does **not** request Accessibility, Input Monitoring, or Screen Recording permissions.

You can turn off foreground app-usage recording at any time in **Settings › Privacy & Data › Record app use**.

---

## 3. Optional Features That May Use Apple Services

Daybook works completely offline by default. Two optional features can interact with Apple's own system services only when you explicitly choose to use them:

### a. Optional Backups (iCloud Drive or Custom Folder)

Backups are **off by default**. If you choose to turn them on or click **Back Up Now** in **Settings › Privacy & Data**:

- **iCloud Drive:** Daybook writes dated backup folders into its sandboxed iCloud Drive ubiquity container (`iCloud.com.prabesh.daybook`). Those files sync directly through your own Apple Account and iCloud Drive under Apple's privacy policy. The developer has no access to your iCloud container.
- **Custom folder or external disk:** You may instead choose any folder or external drive via macOS's standard folder picker. Daybook retains access solely to the folder you selected using macOS Security-Scoped Bookmarks.

### b. Optional Voice Dictation for Session Notes

If you click the microphone button inside a session note editor to dictate a note:

- Daybook requests macOS **Microphone** (`AVAudioEngine`) and **Speech Recognition** (`SFSpeechRecognizer`) permissions only at the moment you choose to dictate.
- The microphone is active **only** while you are actively dictating a note and stops immediately when you stop dictating.
- Daybook explicitly requests **on-device speech recognition** (`requiresOnDeviceRecognition = true`) whenever your macOS language and region support an on-device model.
- For languages or locales where macOS does not provide an on-device speech model, Apple's `SFSpeechRecognizer` framework may send audio to Apple's servers to transcribe your note, governed by Apple's privacy policy.
- Audio is never recorded to disk by Daybook and is never sent to the developer or any third party.

---

## 4. Optional On-Device AI

On eligible Apple Silicon Macs running **macOS 26 or later** with **Apple Intelligence** turned on in System Settings, Daybook offers optional on-device AI features powered exclusively by Apple's local `FoundationModels` framework:

- **Ask Daybook (`⌘K`):** Answers plain-language questions about your recorded history and settings using read-only local lookups.
- **Review notes:** Summarises a day, week, or month from your local figures.
- **Name and category suggestions:** Suggests session titles or categories based on local activity summaries.
- **History search assistance:** Helps translate natural-language time phrases into local History search filters.

All on-device AI processing runs **strictly locally on your Mac**. No prompts, session histories, notes, or responses leave your device. You can disable all on-device AI features at any time in **Settings › On-Device AI** (or in macOS System Settings).

---

## 5. Data Retention, Control, and Deletion

Because all data lives on your Mac (and optionally in your own iCloud Drive or chosen backup folder), you have complete control over it:

- **Inspect your files:** Open **Settings › Privacy & Data › Reveal Data Folder** to view every file Daybook stores.
- **Automatic local pruning:** Detailed 30-second activity beats are rotated locally after 90 days (and are excluded from backups). Unused category filing suggestions expire after 90 days.
- **Delete your data:** You can remove individual sessions inside Daybook, turn off recording in **Settings › Privacy & Data**, or delete Daybook's local data folder and any backups you created in iCloud Drive or your chosen backup folder at any time.

---

## 6. Children's Privacy

Daybook does not collect personal information from anyone, including children under the age of 13 (or the equivalent minimum age in your jurisdiction).

---

## 7. Changes to This Policy

If Daybook's privacy practices ever change, this policy will be updated with a new **Last updated** date before any change takes effect.

---

## 8. Contact

If you have questions about this privacy policy or how Daybook handles data on your Mac, please open a discussion or issue on the official Daybook repository:

- **Support & Privacy Questions:** [https://github.com/prabeshbhetwal/Daybook/issues](https://github.com/prabeshbhetwal/Daybook/issues)
- **Community Discussions:** [https://github.com/prabeshbhetwal/Daybook/discussions](https://github.com/prabeshbhetwal/Daybook/discussions)
