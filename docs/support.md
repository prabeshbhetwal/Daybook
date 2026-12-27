# Daybook Support

Welcome to Daybook for macOS. Daybook is a private, local-first menu-bar focus tracker designed for one person on one Mac.

If you need help, check the common questions and troubleshooting steps below, or reach out via GitHub Issues or Discussions.

---

## Quick Answers (FAQ)

### Where did the Daybook window go? How do I reopen it?
Daybook is a menu-bar app, so closing the main window keeps your focus timer running quietly in the top menu bar. To reopen the main window at any time:
- Click the **Daybook icon** in the macOS menu bar and choose **Open Daybook**.
- Or open **Daybook** again from **Spotlight**, **Finder (/Applications)**, or the **Dock** (if you enabled the Dock icon).

If you hid the menu bar icon in **Settings › General**, Daybook automatically keeps its Dock icon visible so you always have a way back in.

### How does Daybook count Focus time vs. App time?
Daybook keeps declared work and observed app use separate:
- **App time** is what macOS observed in the frontmost window while you were actively using the keyboard, mouse, or trackpad (pausing automatically after 3 minutes of inactivity).
- **Focus time** is time inside a focus session you started (or an automatic/rule-based session).
- **Daily goal credit** counts focus session time that overlaps active app use, so forgotten timers never inflate your daily goal.

### What happens when I step away from my Mac?
- **Short quiet spells** pause the session from your last touch and are folded out quietly.
- **Longer absences** trigger the **Away prompt** when you return, letting you file the gap as **It Was a Break**, **I Was Working**, **I Was Away**, or **Start Fresh**.
- If the optional **full-screen Away prompt** appears after a long absence, you can dismiss it without answering at any time by pressing **Escape**, clicking **Later**, or clicking anywhere outside the card. The pending question stays waiting in the menu bar popover until you are ready.
- You can adjust every away threshold (or set the full-screen prompt to **Never**) in **Settings › Away**.

### Does Daybook need Accessibility, Input Monitoring, or Screen Recording?
**No.** Core focus tracking, foreground app timing, idle pauses, breaks, Pomodoro, global shortcuts, and Force Touch trackpad haptics work using standard public macOS APIs with **zero** Accessibility, Input Monitoring, or Screen Recording permissions. Two optional features in the download from GitHub each ask for one: the site signal asks for Accessibility, and haptics on an MX Master 4 mouse ask for Input Monitoring. Both are off until you turn them on.

### Which Macs does the download run on?
The download from GitHub runs on Macs with Apple silicon (M1 or later) and macOS 14 or later. It does not run on an Intel Mac.

### Do I need Apple Intelligence to use Daybook?
**No.** Every core feature — Focus sessions, Today's Story, History, Insights, Goals, Streaks, Awards, Breaks, Pomodoro, Activity Rules, Custom Categories, Dictation, and Backups — works on **macOS 14 or later**.

Optional on-device AI features (**Ask Daybook `⌘K`**, period review notes, session name suggestions, automatic category suggestions, and History search help) require **macOS 26 or later** on an eligible **Apple Silicon Mac** with **Apple Intelligence** turned on in **System Settings › Apple Intelligence & Siri**.

---

## Troubleshooting

### 1. Menu Bar & Dock Visibility
- **Missing menu bar icon:** Check **Settings › General › Show the icon in the menu bar**. On MacBooks with a camera notch, macOS may hide menu bar icons when the bar is crowded — try switching **Show the session time in the menu bar** off or quitting unused menu-bar utilities.
- **Prefer a Dock icon and standard app menus:** Set **Settings › General › Dock icon** to **While the window is open** or **Always**.

### 2. Optional Permissions (Microphone, Speech Recognition, Open at Login)
You can inspect live permission statuses at any time in **Settings › Permissions**:
- **Microphone & Speech Recognition** (used only when you click the microphone icon to dictate a session note): If previously denied, open **System Settings › Privacy & Security › Microphone** and **Speech Recognition**, then turn on **Daybook**.
- **Open at Login** (off by default): Turn on **Open at login** in **Settings › General**. If macOS shows *Needs approval*, click **Open Login Items** (or open **System Settings › General › Login Items**) and allow Daybook.
- **Notifications** (for optional break reminders): Manage alert style in **System Settings › Notifications › Daybook**.

### 3. Backups (iCloud Drive & Custom Folders)
Backups are off until you opt in under **Settings › Privacy & Data › Backups**:
- **iCloud Drive shows "off":** Ensure you are signed in to your Apple Account and **System Settings › Apple Account › iCloud › Drive** is turned on, with **Daybook** enabled under apps syncing to iCloud Drive.
- **Custom folder or external disk unavailable:** Reconnect the drive, or click **Choose Folder…** in **Settings › Privacy & Data › Backups** to grant Daybook fresh sandbox access to your backup location.
- **Where are my local files?** Click **Reveal Data Folder** in **Settings › Privacy & Data** to inspect your local JSON/JSONL records directly in Finder.
- **Automatic retention:** Automatic backups past your retention window are moved to the **Trash** (never permanently deleted), and manual **Back Up Now** snapshots are always kept.

### 4. On-Device AI Is Unavailable or Not Responding
- Confirm your Mac is running **macOS 26 or later** on **Apple Silicon**.
- Open **System Settings › Apple Intelligence & Siri** and verify **Apple Intelligence** is switched on and model downloads have completed.
- Check that **Use on-device AI** is enabled in Daybook's Settings.
- If a question in **Ask Daybook (`⌘K`)** is too long or complex for the local context window, start a **New Chat** or ask about one day or period at a time.

### 5. Global Shortcut & VoiceOver Compatibility
- The default global shortcut to start or stop a session from any app is **Control-Option-Space (`⌃⌥Space`)**.
- **VoiceOver users:** Because `⌃⌥Space` is VoiceOver's built-in activation command (`VO-Space`), Daybook automatically releases `⌃⌥Space` whenever VoiceOver is running and restores it when VoiceOver turns off.
- You can record a different global shortcut (or turn it off) and customise all in-app window shortcuts in **Settings › Keyboard**.
- If another app already claims your chosen global shortcut, macOS refuses registration and Daybook keeps your previous shortcut intact.

### 6. Trackpad Haptics Not Felt
- Trackpad haptic feedback uses Apple's built-in Force Touch trackpad (`NSHapticFeedbackManager`) and is felt only while a finger rests on the trackpad.
- Check **Settings › Haptics** to toggle haptic cues or adjust strength, style, and length.

### 7. Uninstalling Daybook
1. If you connected AI coding tools, turn off **Settings › AI & Agents › Watch AI coding tools** first. This takes Daybook's entries out of those tools. If a tool's file can't be changed, Daybook says which one.
2. Quit Daybook and move it from **Applications** to the Trash.
3. To delete your history too, delete the folder that **Settings › Privacy & Data › Reveal Data Folder** opens. A tool that still has a Daybook entry then skips it and carries on. **Codex** entries added by version 1.17 or earlier are the exception: disconnect and connect Codex once to renew them.

---

## Reporting a Bug or Requesting Help

When reporting an issue, you can help us diagnose it quickly without sharing any private session data:

1. Open Daybook **Settings › About & Updates** (**About** in the App Store edition).
2. Expand **Troubleshooting & local diagnostics** and click **Copy Diagnostics** (this copies only your Daybook version, macOS version, and local file recovery status — never session names, notes, or app history).
3. Submit an issue or question using one of the links below:

- **Bug Reports & Feature Requests:** [https://github.com/prabeshbhetwal/Daybook/issues](https://github.com/prabeshbhetwal/Daybook/issues)
- **Questions & Community Discussions:** [https://github.com/prabeshbhetwal/Daybook/discussions](https://github.com/prabeshbhetwal/Daybook/discussions)
- **Privacy Policy:** [https://prabeshbhetwal.github.io/Daybook/privacy-policy](https://prabeshbhetwal.github.io/Daybook/privacy-policy)
