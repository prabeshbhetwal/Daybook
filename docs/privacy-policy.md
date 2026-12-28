# Daybook Privacy Policy

**Last updated:** 28 December 2026
**Applies to:** Daybook for macOS, both the Mac App Store edition and the download from GitHub. Where the two differ, this policy says so.

Daybook stores your working history on your Mac. You choose whether to copy it elsewhere. Daybook has **no user accounts, developer servers, analytics, telemetry, advertising or third-party tracking SDKs**.

---

## Summary

| Topic | How Daybook handles it |
|---|---|
| **Data collected by the developer** | **None.** Daybook does not collect, receive, sell, or share any personal data. |
| **Where your data lives** | Daybook’s Application Support folder and preferences on your Mac (sandboxed in the App Store edition), plus copies you send to folders you select. |
| **What Daybook observes** | Public macOS foreground-app names/identifiers, session durations, and aggregate input activity counters — **never** what you type, never screenshots and never window titles. No web address is read unless you turn on the site signal in the download from GitHub, and none is ever kept. |
| **What can leave your Mac** | Backups and exports, personal sync files, team summaries, dictation for languages that require Apple’s servers and, in the download from GitHub, the update check. Each is optional. |
| **Optional permissions** | Microphone and Speech Recognition for dictation. The download from GitHub can also ask for Accessibility (site signal) and Input Monitoring (MX Master 4 haptics). |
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

In both editions, Daybook:

- Does **not** perform keylogging or read text inside other apps.
- Does **not** capture your screen or record video.
- Does **not** read window titles or document contents.
- Does **not** request Screen Recording or Automation permissions.

The Mac App Store edition also reads no web addresses and never asks for Accessibility or Input Monitoring. The download from GitHub does either only for the optional features in section 4.

You can turn off foreground app-usage recording at any time in **Settings › Privacy & Data › Record app use**.

---

## 3. Optional Services and Sharing

Daybook works offline by default. You can choose to use these features.

### What can leave your Mac

Each of these is optional. The update check is in the download from GitHub only.

- **Backups and exports:** Backups you turn on or make with Back Up Now, and exports you save, go to iCloud Drive or a folder you choose. A synced or network folder carries them further.
- **Personal sync:** Completed sessions are written to a folder you choose each time you confirm a send. Notes go only if you include them.
- **Team summaries:** Your display name, daily totals and session counts are written to a shared folder each time you confirm a send. Category names go only if you include them.
- **Update check:** Daybook asks GitHub for the latest version, sending its own version number, and downloads updates from there. You can turn the check off.
- **Dictation:** Uses Apple's speech recognition, which may send the audio to Apple when this Mac cannot recognise your language itself.

### a. Optional Backups (iCloud Drive or Custom Folder)

Backups are **off by default**. If you choose to turn them on or click **Back Up Now** in **Settings › Privacy & Data**:

- **iCloud Drive:** Daybook writes dated backup folders into its sandboxed iCloud Drive ubiquity container (`iCloud.com.prabesh.daybook`). Those files sync directly through your own Apple Account and iCloud Drive under Apple's privacy policy. The developer has no access to your iCloud container.
- **Custom folder or external disk:** You may instead choose any folder or external drive via macOS's standard folder picker. Daybook retains access solely to the folder you selected using macOS Security-Scoped Bookmarks.

### Personal sync and team sharing

Both are off by default. There is no automatic upload to Daybook. When you
confirm a send, Daybook writes readable files to the folder you choose. A
cloud provider may synchronise those files to other devices and people with
access. Check the folder’s permissions before sending.

- Personal sync includes completed sessions with names, categories, times,
  pause intervals and identifiers for matching sessions and senders. Notes
  are optional. Use a private folder on your own Macs. The files are readable
  by anyone with access to that folder.
- Team files include your chosen display name, daily totals and session counts.
  Including category names is optional. Team files omit session names, notes
  and app-use history.
- Daybook sends each file only when you confirm. Use withdrawal before leaving
  a shared folder. Existing copies, provider versions and recipients’ downloads
  can remain. Remove personal files and manage access with your folder provider.

### b. Optional Voice Dictation for Session Notes

If you click the microphone button inside a session note editor to dictate a note:

- Daybook requests macOS **Microphone** (`AVAudioEngine`) and **Speech Recognition** (`SFSpeechRecognizer`) permissions only at the moment you choose to dictate.
- The microphone is active **only** while you are actively dictating a note and stops immediately when you stop dictating.
- Daybook explicitly requests **on-device speech recognition** (`requiresOnDeviceRecognition = true`) whenever your macOS language and region support an on-device model.
- For languages or locales where macOS does not provide an on-device speech model, Apple's `SFSpeechRecognizer` framework may send audio to Apple's servers to transcribe your note, governed by Apple's privacy policy.
- Audio is never recorded to disk by Daybook and is never sent to the developer or any third party.

---

## 4. Only in the Download from GitHub

The Mac App Store edition has none of the following.

- **Update check:** once a week by default, Daybook asks GitHub whether a newer version exists. GitHub receives the request, including the version you have and your IP address, under GitHub's privacy statement. Change how often, or turn it off, in **Settings › About & Updates**.
- **Site signal:** The site signal, off by default, asks for Accessibility. It reads the address of the front tab in the apps you confirm, keeps only the kind of site, discards the address and never reads page titles or page content. A site's name is kept only when you add it under Remember sites, never one Daybook knows as banking, health, government, sign-in or adult. Daybook does not tell private windows apart: in an app you tick, a private window is read like any other.
- **MX Master 4 haptics:** Haptics on an MX Master 4 mouse, off by default, asks for Input Monitoring. Daybook uses it to find the mouse's haptic motor and send it pulses, and keeps nothing it reads from the mouse.
- **Apps working for you:** while a session is quiet, Daybook can read how many bytes each app used in the session has sent and how much processor time it took, to tell a running build or agent from an empty chair. It never reads what was sent. These readings stay on your Mac. Turn it off in **Settings › AI & Agents**.
- **AI coding tools:** off by default. When you connect a tool, Daybook adds a small read-only observer to that tool's local configuration (removed when you turn it off) and keeps only the tool name, anonymous session markers, status times and optional workspace names, for 90 days. Prompts, commands, tool inputs and outputs, transcripts, screenshots and credentials are discarded.

---

## 5. Optional On-Device AI

On eligible Apple Silicon Macs running **macOS 26 or later** with **Apple Intelligence** turned on in System Settings, Daybook offers optional on-device AI features powered exclusively by Apple's local `FoundationModels` framework:

- **Ask Daybook (`⌘K`):** Answers plain-language questions about your recorded history and settings using read-only local lookups.
- **Review notes:** Summarises a day, week, or month from your local figures.
- **Name and category suggestions:** Suggests session titles or categories based on local activity summaries.
- **History search assistance:** Helps translate natural-language time phrases into local History search filters.

All on-device AI processing runs **strictly locally on your Mac**. AI processing sends no prompts, histories, notes or responses off your device. You can disable all on-device AI features at any time in **Settings › AI & Agents › On-device AI** (or in macOS System Settings).

---

## 6. Data Retention, Control, and Deletion

You can manage the local history and any separate backups, exports or shared copies.

- **Inspect your files:** Open **Settings › Privacy & Data › Reveal Data Folder** to view every file Daybook stores.
- **Automatic local pruning:** Detailed 30-second activity beats are rotated locally after 90 days (and are excluded from backups). Unused category filing suggestions expire after 90 days. If you connect an AI coding tool, its working and waiting times are kept for 90 days with the tool and project name; folder paths and session IDs are stored only as scrambled markers.
- **Removed sessions:** When you remove a session, Daybook keeps it, with its note, for 7 days so you can undo the removal. It then erases both from its own files, including any copy of damaged history it had set aside. Backups made before that still hold the session until you delete them, and so does the last file sent to your own sync folder until you next send.
- **Delete your data:** You can remove individual sessions inside Daybook, turn off recording in **Settings › Privacy & Data**, or delete Daybook's local data folder and any backups you created in iCloud Drive or your chosen backup folder at any time. If you connected AI coding tools, turn off **Settings › AI & Agents › Watch AI coding tools** before deleting the data folder, so Daybook can take its entries out of those tools.

---

## 7. Children's Privacy

Daybook does not collect personal information from anyone, including children under the age of 13 (or the equivalent minimum age in your jurisdiction).

---

## 8. Changes to This Policy

If Daybook's privacy practices ever change, this policy will be updated with a new **Last updated** date before any change takes effect.

---

## 9. Contact

If you have questions about this privacy policy or how Daybook handles data on your Mac, please open a discussion or issue on the official Daybook repository:

- **Support & Privacy Questions:** [https://github.com/prabeshbhetwal/Daybook/issues](https://github.com/prabeshbhetwal/Daybook/issues)
- **Community Discussions:** [https://github.com/prabeshbhetwal/Daybook/discussions](https://github.com/prabeshbhetwal/Daybook/discussions)
