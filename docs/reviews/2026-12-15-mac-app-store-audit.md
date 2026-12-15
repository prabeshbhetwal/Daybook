# Daybook — Mac App Store Readiness & App Review Audit

**Date:** 2026-12-15  
**Audited Version:** Daybook 1.12.0 (build 38)  
**Target:** Mac App Store (MAS) distribution alongside Direct Download (Developer ID + Sparkle)  
**Host Toolchain Observed:** Xcode 27.2 (`27B52`), macOS 27.3 (`26C60`), macOS 27.2 SDK (`DEPLOYMENT_TARGET="14.0"`)  
**Scope:** Strictly research + codebase audit (no source files modified).

---

## Executive Summary

Daybook is already remarkably well-engineered for a native macOS app: zero analytics/telemetry, zero accounts, zero paywalls/monetization (Guideline 3.1 clean), strict typography/contrast/zoom/accessibility guards, strong `FoundationModels` availability & error fallbacks, thoughtful `LSUIElement` / menu-bar / window-reopen lifecycle, and strictly opt-in `SMAppService.mainApp` login-item handling.

However, **as currently built, Daybook cannot pass Mac App Store automated validation or App Review**. It has **9 hard blockers**—spanning build/packaging, App Sandbox absence, Sparkle auto-updates, out-of-container writes/script staging for AI coding tools, `/usr/bin/nettop` + `proc_pidinfo` process inspection, `AXUIElement` browser reading, `IOHIDDeviceOpen` / Input Monitoring for MX Master 4 haptics, broken iCloud Drive & non-bookmarked backup paths under sandbox, and legacy `FocusContinuity` process termination.

**Recommended Distribution Strategy — Dual Build Flavors (`MAS_BUILD` vs. Direct Download):**
Because several power-user features (Sparkle updates, Logitech MX Master 4 HID++ haptics, Browser Site Signal via Accessibility, one-click AI coding tool config hooks, and `nettop`/CPU `WorkTrafficReader`) are structurally incompatible with App Sandbox and Guideline 2.4.5, Daybook should adopt a **two-flavor compilation strategy** (`-DMAS_BUILD` via an Xcode project/target for the Mac App Store, alongside the existing Developer ID + notarized Direct Download build):

| Capability | Direct Download (Developer ID) | Mac App Store (`MAS_BUILD`) |
|---|---|---|
| Core focus tracking, Story, History, Insights, Goals, Breaks, Pomodoro, Awards | Full | Full |
| On-device AI (`FoundationModels`: Ask, Notes, Categories, Search Rescue) | Full | Full |
| Dictated session notes (`AVAudioEngine` + `SFSpeechRecognizer`) | Full | Full (with `audio-input` + `network.client` entitlements) |
| Global shortcut (`RegisterEventHotKey`, yields to VoiceOver) | Full | Full |
| Force Touch Trackpad haptics (`NSHapticFeedbackManager`) | Full | Full |
| Open at Login (`SMAppService.mainApp`, off by default) | Full | Full |
| Backups (iCloud Drive + custom folder) | Direct path | Sandboxed Ubiquity Container (`url(forUbiquityContainerIdentifier:)`) + Security-Scoped Bookmarks |
| Updates | Sparkle (`SUFeedURL`, GitHub Releases) | **Mac App Store only** (Sparkle completely stripped) |
| MX Master 4 Bluetooth HID++ haptics + Input Monitoring | Full | **Excluded** (trackpad haptics retained) |
| Browser Site Signal (`AXUIElement` / Accessibility) | Full | **Excluded** |
| AI coding tool auto-installer (`~/.claude`, `~/.cursor`, Python/Node scripts, Unix socket) | Full | **Excluded** (optional Darwin notification ping only, or omitted completely for MAS v1) |
| `WorkTrafficReader` (`/usr/bin/nettop`, `proc_listallpids`, `proc_pid_rusage`) | Full | **Excluded** |
| Legacy `FocusContinuity` termination & preference migration | Full | **Excluded** |

---

## 1. Hard App Store Blockers / Guaranteed Rejections

Every item below will cause either an **automated App Store Connect / ITMS rejection on upload**, a **guaranteed Guideline 2.4.5 / 2.5.2 rejection**, or an **immediate runtime break under App Sandbox (Guideline 2.1)**.

### Blocker 1 — No App Sandbox & No Entitlements (`Guideline 2.4.5(i)` / ITMS Rejection)
- **Rule:** Guideline 2.4.5(i) mandates that every Mac App Store app must enable App Sandbox (`com.apple.security.app-sandbox = true`) and request only minimal, justified sandbox entitlements.
- **Code Citations:**
  - `build.sh:518-542`: `sign_app_bundle()` runs `codesign --force` with zero `--entitlements` plist. No `.entitlements` file exists in the repository.
- **Required Fix:** Create a dedicated `Daybook-MAS.entitlements` plist with the minimal required set:
  ```xml
  <key>com.apple.security.app-sandbox</key>
  <true/>
  <key>com.apple.security.device.audio-input</key>
  <true/>
  <!-- Required if SFSpeechRecognizer falls back to Apple's server for non-on-device locales;
       can be omitted entirely if dictation restricts to supportsOnDeviceRecognition. -->
  <key>com.apple.security.network.client</key>
  <true/>
  <key>com.apple.security.files.user-selected.read-write</key>
  <true/>
  <key>com.apple.security.files.bookmarks.app-scope</key>
  <true/>
  <!-- Required only if shipping iCloud Drive backups via Apple's sandboxed Ubiquity container: -->
  <key>com.apple.developer.icloud-container-identifiers</key>
  <array>
      <string>iCloud.com.prabesh.daybook</string>
  </array>
  <key>com.apple.developer.ubiquity-container-identifiers</key>
  <array>
      <string>iCloud.com.prabesh.daybook</string>
  </array>
  <key>com.apple.developer.icloud-services</key>
  <array>
      <string>CloudDocuments</string>
  </array>
  ```

### Blocker 2 — Sparkle Auto-Updater Linked, Bundled, and Exposed in UI (`Guidelines 2.4.5(iv), 2.4.5(vii), 2.5.2`)
- **Rule:** Guideline 2.4.5(vii): *"They must use the Mac App Store to distribute updates; other update mechanisms are not allowed."* Guideline 2.5.2 prohibits downloading/executing code that changes app functionality. Automated ITMS scans immediately reject embedded Sparkle helpers (`Installer.xpc`, `Downloader.xpc`, `Autoupdate`, `Updater.app`).
- **Code Citations:**
  - `build.sh:22-23, 48, 281-283, 303, 416-425, 528-540`: Unconditionally fetches/links `-framework Sparkle`, embeds `Sparkle.framework` (and its XPC services / `Updater.app`), and writes `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`, `SUScheduledCheckInterval`, and `SUAllowsAutomaticUpdates` into `Info.plist`.
  - `Sources/App/AppUpdater.swift:3, 21-126`: Unconditionally imports `Sparkle` and starts `SPUStandardUpdaterController`.
  - `Sources/App/AppCoordinator.swift:98, 651-655`: Instantiates `AppUpdater` and assigns `settings.updater`.
  - `Sources/App/DaybookApp.swift:147, 166-175`: Adds `"Check for Updates…"` to the Daybook menu.
  - `Sources/Surfaces/Settings/SettingsGroups+Data.swift:146-216`: Renders `"Last checked"`, `"Check Now"`, `"Automatic updates"`, and `"What's New…"` linking to GitHub Releases.
  - `Sources/Surfaces/Settings/SettingsSidebar.swift:102, 123, 192-193`: Titles the section `"About & Updates"`.
  - `Sources/App/SettingsModel.swift:380-382` & `Sources/Core/FirstRun.swift:424`: Privacy disclosure and onboarding copy claim Daybook checks GitHub for updates.
- **Required Fix:** Under `#if MAS_BUILD`, do not link or copy `Sparkle.framework`, omit all `SU*` keys from `Info.plist`, exclude `AppUpdater` (or compile a no-op/absent updater), omit `UpdateCommands`, rename `"About & Updates"` to `"About"`, hide the `"Automatic updates"` panel and `"Check Now"` row, and update `SettingsPrivacyDisclosure` + `FirstRun.swift` copy.

### Blocker 3 — Raw `swiftc` Packaging, Missing Mandatory `Info.plist` Keys, Architecture, and Signing (`Guideline 2.4.5(ii)` & ITMS Errors)
- **Rule:** Guideline 2.4.5(ii) requires Mac App Store apps to be packaged and submitted using Xcode technologies (`xcodebuild archive` / Xcode / Transporter). App Store Connect validates `Info.plist` build/platform metadata, category, export compliance, icon catalog, provisioning profile, and architecture.
- **Code Citations:**
  - `build.sh:14-15, 272-285`: Compiles directly via `swiftc` with single-arch host triple (`arm64-apple-macos14.0` on Apple Silicon) and no Xcode project/workspace.
  - `build.sh:399-441`: Generated `Info.plist` is **missing**:
    - `LSApplicationCategoryType` (e.g., `public.app-category.productivity`) — **hard ITMS-90242 rejection**. (Ironically, Daybook reads this key from other apps in `Sources/App/AppCategoryReader.swift:18`.)
    - `ITSAppUsesNonExemptEncryption` (`<false/>`) — stalls builds in App Store Connect "Missing Compliance".
    - `CFBundleDevelopmentRegion` (`en`) & `en.lproj` localization directory (Guideline 2.4.5(ix)).
    - `NSHumanReadableCopyright` (expected in About panel & Finder Info).
    - Xcode build metadata keys (`DTXcode`, `DTXcodeBuild`, `DTSDKName`, `DTSDKBuild`, `DTPlatformName`, `DTPlatformVersion`, `DTPlatformBuild`, `DTCompiler`), which Xcode injects automatically during archive.
  - `build.sh:470-542`: Signs with Developer ID / local self-signed / ad-hoc cert; no `Contents/embedded.provisionprofile`, no `Apple Distribution` certificate, and no `productbuild` / Xcode App Store installer `.pkg` signed with `3rd Party Mac Developer Installer` / `Mac Installer Distribution`.
  - **Architecture Check:** With `LSMinimumSystemVersion = 14.0`, Xcode's standard Universal Binary (`arm64` + `x86_64`) avoids Intel-support ITMS rejections (note: Daybook has no arm64-only code—`FoundationModels` is already guarded behind `#available(macOS 26, *)` and `.deviceNotEligible`).
  - **Xcode Version Check:** This machine currently reports `Xcode 27.2 (27B52)` / `macOS 27.3 (26C60)`. Verify the release build is archived with a **non-beta GM Xcode** accepted by App Store Connect (App Store Connect rejects builds compiled with beta Xcode or beta SDKs).
- **Required Fix:** Create an Xcode project (e.g., via XcodeGen `project.yml` or checked-in `Daybook.xcodeproj`) defining a `Daybook (Mac App Store)` target with `-DMAS_BUILD`, `ARCHS = $(ARCHS_STANDARD)` (Universal), App Sandbox entitlements, `Assets.car` compilation from `Assets/AppIcon.icon`, all required `Info.plist` keys, and automatic/manual App Store Connect archiving & upload. Keep `build.sh` intact for rapid local iteration and Direct Download releases (or unify both targets under the same Xcode project).

### Blocker 4 — AI Coding Tool Auto-Installer: Out-of-Container File Writes, Bundled Scripts, and Socket Path Overflow (`Guidelines 2.4.5(i), 2.4.5(ii), 2.4.5(iv), 2.4.5(viii)` & Sandbox Failure)
- **Rule:**
  - **Guideline 2.4.5(i) & App Sandbox:** Apps cannot read/write arbitrary dotfiles in `$HOME` or modify other applications' configuration files without sanctioned macOS APIs.
  - **Guideline 2.4.5(ii):** Apps must be single self-contained bundles and *"cannot install code or resources in shared locations."*
  - **Guideline 2.4.5(viii):** Apps may not depend on optionally installed technologies (on a fresh Mac without Xcode CLT, `#!/usr/bin/env python3` triggers Apple's Command Line Developer Tools install prompt).
- **Code Citations:**
  - `build.sh:445-459`: Bundles `scripts/daybook-agent-hook.py` (`#!/usr/bin/env python3`), `scripts/daybook-codex-bridge.py`, and `adapters/opencode/{package.json,server.mjs}` into `Contents/Resources/AgentAdapters/`.
  - `Sources/Core/AgentAdapterInstaller.swift:59-86, 116-135, 202-244, 248-281, 316-600`:
    - Scans `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.opencode/bin`, `~/.bun/bin`, `~/.npm-global/bin`.
    - Stages executable (`chmod 0755`) Python/Node scripts into `Application Support/Daybook/adapters/`.
    - Directly mutates 7 external third-party config locations in `$HOME`:
      1. `~/.config/opencode/plugins/daybook-agent-activity/` (installs executable `server.mjs` + `package.json`)
      2. `~/.claude/settings.json`
      3. `~/.codex/hooks.json`
      4. `~/.gemini/config/hooks.json`
      5. `~/.cursor/hooks.json`
      6. `~/.gemini/settings.json`
      7. `~/.copilot/hooks/daybook.json`
  - `Sources/App/AgentEventReceiver.swift:40, 76-83, 88-125`: Binds an `AF_UNIX` socket at `SessionArchive.defaultDirectory/agent-events.sock`. Under App Sandbox, `SessionArchive.defaultDirectory` expands to `~/Library/Containers/com.prabesh.daybook/Data/Library/Application Support/Daybook/agent-events.sock` (**~119 bytes**, exceeding macOS's hard **104-byte `sockaddr_un.sun_path` limit**), causing `start()` to fail immediately! Moreover, `scripts/daybook-agent-hook.py:26-28` and `adapters/opencode/server.mjs:17-23` hardcode the non-sandboxed `~/Library/Application Support/Daybook/agent-events.sock` path.
  - `Sources/Surfaces/Settings/SettingsGroups+Agents.swift:103-184, 261-309`, `Sources/Surfaces/Settings/AgentToolsSetupSheet.swift:9-107`, and `Sources/Core/FirstRun.swift:435-442`: Surface one-click AI coding tool auto-install in both Onboarding and Settings.
- **Required Fix:** Exclude `AgentAdapters` bundled scripts, `AgentAdapterInstaller`, `AgentEventReceiver`, `AgentToolsSetupSheet`, and `OnboardingAgentSetupCard` from `MAS_BUILD`. Keep this full integration in the Direct Download build. *(Note: `Sources/App/AgentPings.swift` uses Darwin notifications via `notify_register_dispatch`, which is sandbox-safe and requires no socket or file writes, so passive ping listening can remain or be cleanly hidden in MAS v1 to avoid confusing non-developer reviewers.)*

### Blocker 5 — `WorkTrafficReader`: Spawning `/usr/bin/nettop` & Foreign Process Inspection (`proc_listallpids` / `proc_pid_rusage` / `proc_pidinfo`) (`Guideline 2.4.5(i)` & Hard Sandbox Failure)
- **Rule:** Under App Sandbox, child processes spawned via `Process()` inherit the sandbox and cannot access privileged network-statistics Mach services used by `/usr/bin/nettop`. Similarly, `proc_listallpids`, `proc_pid_rusage`, and `proc_pidinfo(PROC_PIDTBSDINFO)` fail with `EPERM` for processes outside the app's sandbox. Leaving a non-functional Settings switch violates **Guideline 2.1 (App Completeness)**.
- **Code Citations:**
  - `Sources/App/WorkTrafficReader.swift:46-64`: Spawns `/usr/bin/nettop -P -L 1 -x -J bytes_out` via `Process()` and calls `kill(pid, SIGKILL)` on timeout.
  - `Sources/App/WorkTrafficReader.swift:72-107`: Calls `proc_listallpids`, `proc_pid_rusage`, and `proc_pidinfo(PROC_PIDTBSDINFO)` across all system PIDs.
  - `Sources/App/AppCoordinator.swift:627`: Wires `store.readWorkTraffic = WorkTrafficReader.read`.
  - `Sources/Surfaces/Settings/SettingsGroups+Agents.swift:38-41`: Exposes `"Notice apps working for you by themselves — Reads network and processor load of apps used this session, never content."`
  - **Related Secondary Impact:** `Sources/App/WatchDetector.swift:81-96` also calls `proc_pidinfo(current, PROC_PIDTBSDINFO, ...)` to walk `pbi_ppid` up from Chromium/WebKit helper subprocesses to their parent Dock app. Under App Sandbox, `proc_pidinfo` returns `EPERM` on other processes, which will cause browser video wake locks held by subprocesses to fail parent resolution and be misclassified as `keptAwake` rather than `watching`. (`Sources/App/MachineEventRecorder.swift:170-174` also calls `proc_pidpath(pid, ...)`, though it degrades gracefully to `NSRunningApplication`.)
- **Required Fix:**
  - Exclude `WorkTrafficReader` and the `"Notice apps working for you by themselves"` toggle under `#if MAS_BUILD`.
  - Test `WatchDetector.read()` under a real sandboxed binary; if `proc_pidinfo` fails on helper PIDs, add a sandbox-safe fallback (e.g., classifying explicit `"Video Wake Lock"` / `"Media Playback"` assertions or checking `NSWorkspace.shared.frontmostApplication` when `owningRegularApp` cannot walk `ppid`).

### Blocker 6 — Browser Site Signal via Accessibility API (`AXUIElement` / `AXIsProcessTrusted`) (`Guideline 2.4.5(i)` Rejection)
- **Rule:** Using Accessibility APIs (`AXUIElementCreateApplication`, `kAXURLAttribute`, `AXIsProcessTrustedWithOptions`) in a non-assistive productivity app to inspect other applications' windows and read browser URLs is one of the most reliable **Guideline 2.4.5(i)** rejections on the Mac App Store.
- **Code Citations:**
  - `Sources/App/AXSiteAddressReader.swift:1-66`: Walks focused windows of Safari/Dia via `AXUIElementCopyAttributeValue` to extract `AXWebArea`'s `kAXURLAttribute`.
  - `Sources/App/SettingsModel+SiteSignal.swift:64-69` & `Sources/App/SessionStore+SiteSignal.swift:57`: Calls `AXIsProcessTrusted()` and `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`.
  - `Sources/Core/SignalGate.swift:19-28`: Currently **enabled** on macOS 27 (`passing: [.siteKind: [27]]`) for `com.apple.Safari` and `company.thebrowser.dia`.
  - `Sources/Core/Permissions.swift:17, 38-39, 86-92`, `Sources/Surfaces/Settings/PermissionsChecklistView.swift:103-112, 173-191`, `Sources/Surfaces/Settings/SettingsGroups+SiteSignal.swift`, `Sources/Surfaces/Settings/SiteSignalConsentSheet.swift`: Expose Accessibility opt-in and stale-grant repair flows.
- **Required Fix:** Under `#if MAS_BUILD`, compile out `AXSiteAddressReader` and all `AXIsProcessTrusted*` calls completely (so the symbols do not even appear in the MAS binary), close `SignalGate` unconditionally, and omit Accessibility from `PermissionsChecklistView`, `SettingsGroups+Data`, and `SettingsPrivacyDisclosure`. Keep Site Signal exclusively in the Direct Download build.

### Blocker 7 — Logitech MX Master 4 HID++ Haptics & Input Monitoring (`IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)`) (`Guidelines 2.4.5(i), 2.1, 5.1.1`)
- **Rule:** Calling `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)` requests macOS **Input Monitoring** TCC permission—the highest-privilege keyboard/mouse event-sniffing grant on macOS. Requesting Input Monitoring and opening a Bluetooth HID pointing device (`IOHIDDeviceOpen`) inside a Mac App Store focus tracker for an optional third-party mouse (which App Reviewers will not have attached) triggers rejections under **Guideline 2.4.5(i)** (sandbox/HID input monitoring), **Guideline 5.1.1(iv)** (unnecessary sensitive permission), and **Guideline 2.1** (unverifiable hardware flow).
- **Code Citations:**
  - `Sources/App/MXMaster4Link.swift:43-246`: Uses `IOKit.hid`, `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)`, `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)`, `IOHIDDeviceCreate`, `IOHIDDeviceOpen`, `IOHIDDeviceRegisterInputReportCallback`, and `IOHIDDeviceSetReport` for Logitech VID `0x046D` / PID `0xB042`.
  - `Sources/App/PermissionsModel.swift:92-93, 135, 218-228` & `Sources/Core/Permissions.swift:16, 36-37, 79-85`: Surfaces `Input Monitoring` as the first permission row in Onboarding and Settings, complete with manual `/Applications/Daybook.app` stale-entry removal steps.
  - `Sources/Surfaces/Settings/PermissionsChecklistView.swift:84-102, 118-123, 159-172`, `Sources/Surfaces/Settings/SettingsGroups+Interface.swift:117-194`, `Sources/App/HapticPlayer.swift:11-24`, `Sources/Core/FirstRun.swift:431`: Reference MX Master 4, Logi Options+, and Input Monitoring in user-facing UI.
- **Required Fix:** Under `#if MAS_BUILD`, exclude `MXMaster4Link.swift` and inject a no-op `MouseHapticLink` into `HapticPlayer`. Retain **Force Touch Trackpad haptics** (`NSHapticFeedbackManager.defaultPerformer`, 100% sandbox-safe with zero permissions), remove Input Monitoring from `DaybookPermission` / Onboarding / Settings, and update Haptics copy to describe trackpad haptics cleanly. Keep MX Master 4 HID++ support in the Direct Download build.

### Blocker 8 — Broken iCloud Drive Backups & Non-Bookmarked Custom Backup Folders Under App Sandbox (`Guidelines 2.1, 2.4.5(i)`)
- **Rule:** Inside App Sandbox, `FileManager.default.homeDirectoryForCurrentUser` points to `~/Library/Containers/com.prabesh.daybook/Data/`—**not** `/Users/<name>/`. Access to arbitrary paths outside the container (including `~/Library/Mobile Documents/com~apple~CloudDocs`) is blocked, and folders selected via `NSOpenPanel` lose write access after app relaunch unless saved as a Security-Scoped Bookmark.
- **Code Citations:**
  - `Sources/Core/DataBackup.swift:12-15, 38-40`: Hardcodes `FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")` with comment *"the app needs no iCloud entitlement to do it."* In App Sandbox this path points inside the container, never exists, and causes `iCloudDriveIsOn` to always return `false`—making the first-launch `BackupOfferNotice` (`Sources/Surfaces/Story/BackupOfferNotice.swift:11-34`) and Settings › Backups › *"Back Up Now"* fail 100% of the time!
  - `Sources/App/SettingsModel.swift:1400-1423` & `Sources/Core/PersistenceStore.swift:1003-1006`: `chooseBackupFolder()` runs `NSOpenPanel` and persists only a plain path string (`Key.backupFolder`) with **zero** `bookmarkData(options: .withSecurityScope)` or `startAccessingSecurityScopedResource()` calls anywhere in the codebase. Scheduled/manual backups to custom folders will fail with `EPERM` after relaunch.
- **Required Fix:**
  1. **iCloud Drive Backups (MAS):** Configure the official iCloud Documents capability (`com.apple.developer.ubiquity-container-identifiers` + `NSUbiquitousContainers` in `Info.plist` with `NSUbiquitousContainerIsDocumentScopePublic = true`, `NSUbiquitousContainerName = "Daybook"`) and resolve the backup root asynchronously off the main thread via `FileManager.default.url(forUbiquityContainerIdentifier: nil)?.appendingPathComponent("Documents")`.
  2. **Custom Backup Folder (MAS & Direct):** Persist an app-scoped Security-Scoped Bookmark (`url.bookmarkData(options: .withSecurityScope)`) alongside `com.apple.security.files.user-selected.read-write` + `com.apple.security.files.bookmarks.app-scope`, resolving with `URL(resolvingBookmarkData:options:[.withSecurityScope])` (refreshing if `isStale`) and bracketing every backup write, prune, upload-state check, and Finder reveal inside `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`.

### Blocker 9 — Legacy `FocusContinuity` Process Termination & Cross-App Preference Reading (`Guideline 2.4.5(i)` & Sandbox Failure)
- **Rule:** A sandboxed Mac App Store app cannot terminate/SIGKILL another app or read another app's `UserDefaults` persistent domain.
- **Code Citations:**
  - `Sources/App/DaybookApp.swift:29-30, 59-74`: `quitLegacyApp()` finds running `com.prabesh.focuscontinuity` instances and invokes `$0.terminate()` and `$0.forceTerminate()`.
  - `Sources/Core/NameMigration.swift:27-32, 89-97`: Calls `defaults.persistentDomain(forName: "com.prabesh.focuscontinuity")` and moves `Application Support/FocusContinuity`.
  - `Sources/Core/DataBackup.swift:60-62`: Calls `NameMigration.carryFolder(...)` on `FocusContinuity Backups`.
- **Required Fix:** Guard `quitLegacyApp()`, `NameMigration.run()`, and legacy backup-folder renaming behind `#if !MAS_BUILD`.

---

## 2. High-Risk Review Rejections

These issues frequently trigger human App Review rejections or automated App Store Connect warnings even after all hard sandbox blockers are resolved.

### High-Risk 1 — Missing Public Privacy Policy URL & In-App Link (`Guideline 5.1.1(i)`)
- **Finding:** Daybook has an exemplary in-app `SettingsPrivacyDisclosure` (`Sources/App/SettingsModel.swift:311-419`, `Sources/Surfaces/Settings/SettingsGroups+Data.swift:9-20`), **but no hosted public Privacy Policy URL exists in the app or repo**.
- **Rule:** Guideline 5.1.1(i) strictly requires a live Privacy Policy URL in **both** App Store Connect metadata and inside the app UI (even when zero data is collected).
- **Fix:** Host a clean static Privacy Policy page (HTTPS) accurately describing local storage, optional iCloud Drive backups, optional Apple Speech Recognition audio transmission (when on-device recognition is unavailable for the user's locale), and on-device `FoundationModels`. Add a clickable `"Privacy Policy…"` link in Settings › Privacy & Data, Settings › About, and the Help menu.

### High-Risk 2 — Missing `PrivacyInfo.xcprivacy` Privacy Manifest (`Guideline 5.1.1` / Required Reason APIs)
- **Finding:** No `PrivacyInfo.xcprivacy` file exists anywhere in the project or `Contents/Resources/`.
- **Required Reason APIs Confirmed in Daybook:**
  - `NSPrivacyAccessedAPICategoryUserDefaults` -> reason `CA92.1` (`Sources/Core/PersistenceStore.swift:130`, `Sources/App/DaybookApp.swift:82`).
  - `NSPrivacyAccessedAPICategoryFileTimestamp` -> reason `C617.1` (`Sources/Core/LaunchEvidence.swift:61`, `Sources/Core/DataBackup.swift`).
  - `NSPrivacyAccessedAPICategorySystemBootTime` -> reason `35F9.1` (`Sources/Core/LaunchEvidence.swift:87` `sysctlbyname("kern.boottime")`, `Sources/App/AXSiteAddressReader.swift:16` `ProcessInfo.processInfo.systemUptime`).
  - `NSPrivacyTracking`: `false`, `NSPrivacyTrackingDomains`: `[]`, `NSPrivacyCollectedDataTypes`: `[]`.
- **Fix:** Add `PrivacyInfo.xcprivacy` to `Contents/Resources/PrivacyInfo.xcprivacy` in the MAS bundle. While Apple's automated ITMS-91053 Required Reason API checks primarily enforce on iOS/iPadOS/tvOS/visionOS/watchOS, Apple requires data collection manifests across all platforms and shipping a complete manifest prevents future macOS enforcement surprises.

### High-Risk 3 — `"Experimental (Labs)"` / `"Still being tried out"` Copy in Production Settings (`Guideline 2.2`)
- **Finding:** `Sources/Surfaces/Settings/SettingsGroups+Labs.swift:45, 69-72` displays `"Experimental (Labs)"`, `"Still being tried out"`, and `"Features here are early. They may change, or leave Daybook, as we learn how they hold up."`
- **Risk:** App Reviewers enforcing Guideline 2.2 (*"Demos, betas, and trial versions of your app don't belong on the App Store"*) routinely reject production apps with UI labeled "Beta", "Experimental", or "early / still being tried out".
- **Fix:** Either graduate `"Hand off to agent"` into a clean, standard optional toggle (removing "Experimental (Labs)" and "early / still being tried out" language) or exclude the Labs panel from `MAS_BUILD`.

### High-Risk 4 — `"What's New…"` Link Opens GitHub Releases Page Hosting Direct `.dmg` Downloads (`Guidelines 2.4.5(iv), 2.4.5(vii), 2.3`)
- **Finding:** `Sources/Surfaces/Settings/SettingsGroups+Data.swift:159-163, 209-216` opens `https://github.com/prabeshbhetwal/Daybook/releases/tag/v<version>`, which hosts `Daybook.dmg`, `Daybook-<version>.zip`, and `appcast.xml`.
- **Risk:** Reviewers clicking `"What's New…"` from a Mac App Store build land directly on a page offering outside binary downloads/installers, risking a 2.4.5(vii) / 2.3 rejection.
- **Fix:** In `MAS_BUILD`, display release notes in-app (from a bundled changelog resource) or link to a clean release-notes webpage that contains no direct `.dmg`/installer download links.

### High-Risk 5 — `LaunchEvidence` Reads Outside Sandbox (`~/Library/Logs/DiagnosticReports`, `/Library/Logs/DiagnosticReports`, `utmpx`)
- **Finding:** `Sources/Core/LaunchEvidence.swift:30-43, 107-120` reads `~/Library/Logs/DiagnosticReports` (resolves inside the sandbox container -> always empty), `/Library/Logs/DiagnosticReports` (denied by sandbox), and calls `setutxent()`/`getutxent()` (`/var/run/utmpx`).
- **Risk:** Does not crash (guarded by `try?`), **but** real Daybook crashes or kernel panics cannot be distinguished from unexpected exits/power losses inside App Sandbox.
- **Fix:** Test `LaunchEvidence.gather` under real App Sandbox (`sysctlbyname("kern.bootsessionuuid")`, `kern.boottime`, `setutxent`) and ensure Machine Events uses accurate wording when crash/panic report folders are unavailable in a sandboxed build (e.g., `"ended unexpectedly"` instead of falsely claiming `"power loss"`).

### High-Risk 6 — Default Broken `Help` Menu & Bare `About Daybook` Panel (`Guidelines 2.1, 4.0`)
- **Finding:** `Sources/App/DaybookApp.swift:141-148` and `Sources/Surfaces/Main/MainWindowCommands.swift` define no `CommandGroup(replacing: .help)` and no Help Book. Clicking `Help › Daybook Help` shows macOS's dead `"Help isn't available for Daybook."` dialog. `Daybook › About Daybook` opens SwiftUI's bare default panel with no copyright (`NSHumanReadableCopyright` missing).
- **Fix:** Add `CommandGroup(replacing: .help)` with `"Show Welcome Tour"`, `"Daybook Support…"`, and `"Privacy Policy…"`; add `NSHumanReadableCopyright` to `Info.plist` (and optionally wire `About Daybook` to open Settings › About or supply `Credits.rtf`).

### High-Risk 7 — Untested Runtime Behavior of Core Signals Under App Sandbox
Daybook has **never been tested with `com.apple.security.app-sandbox = true`**. Before submission, run a live sandboxed verification probe on all of the following public APIs:
1. `CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: kCGAnyInputEventType)` (`Sources/Core/IdleMonitor.swift:23-24`) & `CGEventSource.counterForEventType(.hidSystemState, ...)` (`Sources/Core/InputDensity.swift:24-39`) — verify counters actually increment (not stuck at `0`) inside a sandboxed build on macOS 14/15/26/27.
2. `IOPSCopyPowerSourcesInfo()` + `IOServiceMatching("AppleSmartBattery")` (`Sources/App/PowerSourceMonitor.swift:75-105`) — verify battery state and charger wattage read cleanly in sandbox (or degrade gracefully).
3. `IOPMCopyAssertionsByProcess()` (`Sources/App/WatchDetector.swift:101`) — verify display sleep assertions return cleanly in sandbox without `proc_pidinfo`.
4. `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]` (`Sources/App/AppCoordinator.swift:976-977`) & `DistributedNotificationCenter` (`com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`, `com.apple.Music.playerInfo`, `com.spotify.client.PlaybackStateChanged` in `EventMonitor.swift:42-52`, `AppCoordinator.swift:169`) — verify delivery under sandbox.
5. `RegisterEventHotKey` (`Sources/App/HotKeyMonitor.swift:96-101`) — verify global shortcut fires inside sandbox without TCC prompts.
6. `InstalledAppCatalog` (`Sources/App/InstalledAppCatalog.swift:93-166`) — verify `/Applications`, `/System/Applications`, and `NSMetadataQuery` populate apps inside sandbox (note `~/Applications` resolves inside container -> empty; `Add App…` via `NSOpenPanel` covers apps elsewhere).
7. `InstanceLock` (`Sources/App/DaybookApp.swift:40-55`) — verify `flock` inside container works cleanly (Launch Services already enforces single-instance for MAS bundles).

### High-Risk 8 — Debug CLI Flags Remaining in Release Builds
- **Finding:** `Sources/App/AppCoordinator.swift:586` (`--onboarding`) and `Sources/App/AppCoordinator.swift:848-871` (`--preview-away`, which instantiates a `"Daybook (preview)"` window and injects synthetic away state) are compiled into `--release` builds (not wrapped in `#if DAYBOOK_VERIFICATION` like `Sources/App/DaybookApp.swift:10-28`).
- **Fix:** Wrap `--preview-away` (and `--onboarding` if not intended for end users) in `#if DAYBOOK_VERIFICATION`.

### High-Risk 9 — Usage Descriptions & Speech Network Disclosure (`Guideline 5.1.1(ii)`)
- **Finding:** `build.sh:434-437` already includes `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription`. Wording is concise and honest, though slightly expanding `NSMicrophoneUsageDescription` with a concrete action/example (e.g., *"Daybook uses the microphone only while you click the dictate button to record spoken session notes."*) reduces risk of strict Guideline 5.1.1(ii) pushback.
- **Note on Dictation & Network Entitlement:** `Sources/App/SpeechDictation.swift:109` prefers `requiresOnDeviceRecognition = true` when supported, falling back to Apple's server-based speech recognition for languages without on-device support. Ensure `com.apple.security.network.client = true` is set if keeping server fallback—otherwise dictation will silently fail on languages lacking on-device models (Guideline 2.1).
- **App Store Connect Privacy Nutrition Label:** With Sparkle removed and zero telemetry/servers/accounts, Daybook qualifies for **"Data Not Collected"** (user-owned iCloud Drive backups and Apple's built-in Speech/FoundationModels frameworks do not count as developer data collection).

---

## 3. HIG & Polish Improvements (macOS Conventions, Liquid Glass, Onboarding & Submission)

### 3.1 App Icon & macOS 26/27 Liquid Glass Compatibility
- **Finding:** `build.sh:334-394` already compiles `Assets/AppIcon.icon` via `actool` into `Assets.car` + `AppIcon.icns` and declares both `CFBundleIconFile` and `CFBundleIconName`—great!
- **Issue:**
  1. `Sources/Design/Components/DaybookAppIcon.swift:64-71` + `Sources/App/AppCoordinator.swift:602, 929, 934-947` overwrite `NSApp.applicationIconImage` at runtime with static `AppIconLight.png` / `AppIconDark.png`. On macOS 26+ (Tahoe/27), setting `NSApp.applicationIconImage` **overrides and breaks native Liquid Glass / Clear / Tinted Dock icon rendering** from `Assets.car`.
  2. `Assets/AppIcon.icon/icon.json:19, 33` sets `"glass": false` on both layers.
- **Recommendation:** Skip `DaybookAppIcon.syncApplicationIcon` on `@available(macOS 26, *)` so macOS renders the compiled `Assets.car` icon natively across Light, Dark, Clear, and Tinted modes; refine `Assets/AppIcon.icon` in Icon Composer with native glass/specular layering where appropriate.

### 3.2 Window & Menu Bar Presence Edge Cases (`Guideline 4.0`)
- **What already works well:**
  - `applicationShouldTerminateAfterLastWindowClosed` returns `false` (`AppCoordinator.swift:910-912`).
  - `applicationShouldHandleReopen` reopens the main window (`AppCoordinator.swift:917-921`, `DaybookApp.swift:92-95`).
  - `AppPresence.showsDockIcon` prevents hiding both the menu bar icon and Dock icon simultaneously (`AppPresence.swift:14-21`, `SettingsModel.swift:1046`).
  - `SheetQuitPolicy` (`Sources/App/SheetQuitPolicy.swift`) ensures open sheets never block `⌘Q` or macOS shutdown/logout.
- **Two Polish Fixes:**
  1. **Settings Window Open Without Main Window:** `AppCoordinator.mainWindowOpen` (`DaybookApp.swift:135`, `AppCoordinator+Presence.swift:9-14`) tracks only `"main"`, not `SettingsWindow`. When `dockIconMode == .whileWindowOpen` and the user closes the main window while Settings is open, the app drops to `.accessory` and the top menu bar vanishes while Settings remains visible. Track `settingsWindowOpen` too (`windowOpen: mainWindowOpen || settingsWindowOpen`).
  2. **Login-Item Launch Behavior:** `DaybookApp.swift:123` declares `Window("Daybook", id: "main")` without suppressing auto-open on background login launch (`SMAppService.mainApp`), even though `Permissions.swift:45` promises *"Opens Daybook in the menu bar when you sign in."* Verify whether login-item launch pops the main window unexpectedly; if so, suppress auto-opening `"main"` only on login-item starts while keeping it open on user launches (especially first launch for App Review!).

### 3.3 Private AppKit View-Hierarchy Fragility
- `Sources/Surfaces/AwayPrompt/AwayQuickPanel.swift:283-285`: Inspects `$0.className == "NSStatusBarWindow"` (private AppKit class name string; safe fallback exists at line 290 and no private symbols are linked, so it won't fail static binary checks, but could drift on future macOS versions).
- `Sources/Surfaces/Main/TrafficLightCentre.swift:62-79`: Walks `close.superview` -> `titlebar.superview` -> `container.superview` and repositions AppKit titlebar container/button frames directly. Test thoroughly on macOS 26/27 Liquid Glass window geometry and corner radii; consider migrating to standard SwiftUI `.toolbar` / `toolbarStyle(.unified)` long-term.

### 3.4 Liquid Glass Materials & Full-Screen Away Prompt
- **Floating HUDs & Chrome:** `RewardHUD`, `BreakHUD`, `AwayQuickPanel`, and `AwayFullPrompt` (`NSVisualEffectView(.hudWindow)` at `AwayFullPrompt.swift:247-250`) can adopt `.glassEffect()` / `NSGlassEffectView` behind `#available(macOS 26, *)` for native Liquid Glass appearance while preserving Daybook's 4.5:1 supporting-ink contrast and pitch-black OLED mode.
- **Full-Screen Away Prompt (`AwayFullPrompt.swift:231`):** Uses `window.level = .screenSaver` (default after 30 minutes away via `FocusConstants.defaultFullPromptAfter`). Dismissal via `Escape`, clicking outside, and the `"Later"` button is well-implemented; explain this behavior clearly in App Review Notes so a reviewer who steps away during testing is not surprised.

### 3.5 On-Device AI (`FoundationModels`) Audit
- **Already strong:** Strict `#available(macOS 26, *)` + `SystemLanguageModel.default.availability` gating (`ModelGate.swift`, `AskModel+Availability.swift`), complete handling of `.deviceNotEligible`, `.appleIntelligenceNotEnabled`, `.modelNotReady`, `.guardrailViolation`, `.refusal`, `.unsupportedLanguageOrLocale`, and context-window overflow (`AskModel+Notices.swift`), plus a `build.sh:201-220` guard ensuring Apple's trademark (`"Apple Intelligence"`) and `apple.intelligence` SF Symbol are never misused.
- **Verify:** Double-check `NoteWriter.swift`, `CategoryAssistant+Model.swift`, `NameSuggester.swift`, and `SearchRescue.swift` also gracefully swallow `.guardrailViolation` / `.refusal` / `.unavailable` errors without raw error strings, and confirm `#if compiler(>=6.4)` / `#available(macOS 27, *)` compiles cleanly under the GM Xcode version used for App Store submission.

### 3.6 App Store Connect Metadata, Screenshots & Review Notes Checklist (`Guidelines 2.1, 2.3`)
- **App Store Description & Metadata:**
  - Describe only features present in `MAS_BUILD` — **do NOT mention** Sparkle/GitHub updates, Logitech MX Master 4 haptics, Browser Site Signal, or automatic Claude/Codex/Cursor/OpenCode hook installation.
  - Note clearly that optional On-Device AI features (*Ask Daybook*, generated notes, category suggestions) require Apple Silicon and macOS 26+ with Apple Intelligence enabled, and that all core tracking features work without it.
- **Screenshots:** Capture at native Mac App Store dimensions (`1280×800`, `1440×900`, `2560×1600`, or `2880×1800`) directly from the **MAS build** (confirm zero "Updates", "Input Monitoring", "Accessibility", "AI coding tools", or "Experimental (Labs)" UI appears).
- **Mandatory URLs:**
  - **Privacy Policy URL:** Dedicated, live HTTPS page (no direct `.dmg` download links).
  - **Support URL:** Dedicated support / contact page (clean landing page or GitHub Discussions/Issues page).
- **App Review Notes (Template Points to Include):**
  1. **Menu Bar & Window Lifecycle:** Explain that Daybook is a menu-bar focus tracker (`LSUIElement = true`) that opens its main window on launch, can be closed without quitting, and can always be reopened by clicking the menu-bar ring icon -> *Open Daybook* or reopening from Finder/Spotlight/Dock.
  2. **How Tracking Works (No Restricted Permissions):** Explain that Daybook observes foreground app switches via public `NSWorkspace.didActivateApplicationNotification` and measures idle time via read-only `CGEventSource` idle counters—requiring no Accessibility, no Input Monitoring, and no Screen Recording, and never capturing keystrokes, window titles, URLs, or screen contents.
  3. **Optional Permissions:** Explain that **Microphone** and **Speech Recognition** are requested only when clicking the dictate microphone button inside a session note, and **Open at Login** (`SMAppService.mainApp`) is off by default and strictly opt-in in Settings › General or Onboarding.
  4. **Global Shortcut:** Explain that `⌃⌥Space` uses Carbon `RegisterEventHotKey` (sandbox-safe, no Accessibility needed) solely to start/stop Daybook's own focus timer and automatically yields when VoiceOver is active.
  5. **On-Device AI:** Note that Ask Daybook & AI summaries use Apple's local `FoundationModels` framework on Apple Silicon Macs running macOS 26+ with Apple Intelligence turned on, and gracefully hide/disable on unsupported systems.
  6. **Backups & Away Prompt:** Note how backups are off by default until enabled by the user (iCloud Drive container or user-selected folder via `NSOpenPanel`), and that the optional full-screen Away prompt (after 30 min absence) dismisses cleanly via Escape, clicking outside, or *Later*.

---

## 4. Prioritized Implementation Roadmap

### Phase 1 — Mac App Store Build Variant & Conditional Compilation (`MAS_BUILD`)
1. **Introduce `-DMAS_BUILD` compile flag & Xcode project/target** (e.g., XcodeGen `project.yml` -> `Daybook.xcodeproj` with `Daybook-MAS` target):
   - Configure Universal Binary (`arm64` + `x86_64`), `App Sandbox`, `Apple Distribution` signing, `Assets.car` compilation from `Assets/AppIcon.icon`, `LSApplicationCategoryType = public.app-category.productivity`, `ITSAppUsesNonExemptEncryption = false`, `CFBundleDevelopmentRegion = en`, `NSHumanReadableCopyright`, and `PrivacyInfo.xcprivacy`.
   - Omit `Sparkle.framework`, all `SU*` Info.plist keys, and `Contents/Resources/AgentAdapters/` from the MAS target.
2. **Isolate MAS-incompatible subsystems behind `#if !MAS_BUILD`:**
   - **Sparkle Updater:** Exclude `AppUpdater.swift` Sparkle code, `UpdateCommands` menu item, and Settings update controls; rename `"About & Updates"` -> `"About"`; update `SettingsPrivacyDisclosure` and `FirstRun.swift` copy; replace GitHub Releases `"What's New…"` link with in-app release notes or clean non-download URL.
   - **MX Master 4 HID++ Haptics:** Exclude `MXMaster4Link.swift` and `IOKit.hid` / `IOHIDRequestAccess`; pass a no-op `MouseHapticLink` into `HapticPlayer`; remove `.inputMonitoring` from `DaybookPermission`, Onboarding, and Settings Haptics UI (retain trackpad haptics).
   - **Browser Site Signal (Accessibility):** Exclude `AXSiteAddressReader.swift` and `AXIsProcessTrusted*` calls; close `SignalGate` in MAS; remove `.accessibility` from `DaybookPermission`, Onboarding, Settings Privacy, and `SettingsPrivacyDisclosure`.
   - **AI Coding Tool Auto-Installer & `WorkTrafficReader`:** Exclude `AgentAdapterInstaller`, `AgentEventReceiver`, `AgentToolsSetupSheet`, `OnboardingAgentSetupCard`, `WorkTrafficReader` (`/usr/bin/nettop` + `proc_listallpids`/`proc_pid_rusage`), and the `noticesAppsAtWork` toggle in MAS.
   - **Legacy `FocusContinuity` Migration:** Exclude `quitLegacyApp()`, `NameMigration.run()`, and legacy backup-folder renaming in MAS.
   - **Debug CLI Flags:** Guard `--preview-away` (and `--onboarding`) under `#if DAYBOOK_VERIFICATION`.

### Phase 2 — Must-Fix Before Submission (App Sandbox & Guideline Compliance)
3. **Fix Backups for App Sandbox (`DataBackup.swift` & `SettingsModel.swift`):**
   - Implement official iCloud Documents Ubiquity Container (`com.apple.developer.ubiquity-container-identifiers` + `NSUbiquitousContainers` + async `FileManager.default.url(forUbiquityContainerIdentifier: nil)`).
   - Implement persistent **Security-Scoped Bookmarks** (`bookmarkData(options: .withSecurityScope)` + `startAccessingSecurityScopedResource()`) for user-selected backup folders from `NSOpenPanel`.
4. **Run Live App Sandbox Smoke & Signal Verification:**
   - Build & launch the real sandboxed MAS target (`com.apple.security.app-sandbox = true`) and verify in Activity Monitor (`Sandbox = Yes`):
     - `CGEventSource` idle timer & input counters advance properly.
     - `PowerSourceMonitor` (`IOPSCopyPowerSourcesInfo` + `AppleSmartBattery`), `WatchDetector` (`IOPMCopyAssertionsByProcess` without `proc_pidinfo`), `EventMonitor` (`screenIsLocked`/`screenIsUnlocked`), `HotKeyMonitor` (`RegisterEventHotKey`), `InstalledAppCatalog`, `SpeechDictation` (mic + speech), `SMAppService.mainApp`, `FoundationModels`, and iCloud/custom backups all work cleanly with zero sandbox console denials.
   - Fix `WatchDetector.owningRegularApp` fallback when `proc_pidinfo` returns `EPERM` in sandbox.
   - Update `LaunchEvidence` so unreadable `DiagnosticReports` in sandbox do not misreport crashes as power losses.
5. **Resolve High-Risk Review Items:**
   - Publish hosted **Privacy Policy URL** and **Support URL** (no `.dmg` links) and link them inside Settings › Privacy & Data, Settings › About, and the Help menu.
   - Bundle `PrivacyInfo.xcprivacy` (`CA92.1`, `C617.1`, `35F9.1`, zero data collection).
   - Graduate or remove `"Experimental (Labs)"` / `"Still being tried out"` wording (`SettingsGroups+Labs.swift`) to avoid Guideline 2.2 rejections.
   - Implement `CommandGroup(replacing: .help)` so `Help › Daybook Help` is never a dead menu item.
   - Refine `NSMicrophoneUsageDescription` wording and confirm `com.apple.security.network.client` vs on-device-only dictation decision.

### Phase 3 — HIG Polish & App Store Connect Release Prep
6. **macOS 26/27 Native Polish:**
   - Guard `DaybookAppIcon.syncApplicationIcon` to `macOS < 26` so macOS 26+ renders `Assets.car` natively (Light/Dark/Clear/Tinted), and polish `Assets/AppIcon.icon` Liquid Glass layers in Icon Composer.
   - Track `settingsWindowOpen` alongside `mainWindowOpen` in `AppCoordinator+Presence.swift` so closing the main window while Settings is open keeps the Dock icon & top menu bar visible in `.whileWindowOpen` mode.
   - Verify `SMAppService.mainApp` login-item launch behavior vs manual user launch (`LSUIElement` + `Window`).
   - Verify `TrafficLightCentre` alignment & floating HUDs (`RewardHUD`, `BreakHUD`, `AwayQuickPanel`, `AwayFullPrompt`) across Light, Dark, OLED, macOS 26/27 Liquid Glass, Reduce Motion, Increase Contrast, VoiceOver, and 80%–160% zoom.
7. **Archive, Validate & Submit:**
   - Archive with a **non-beta GM Xcode**, run Xcode Organizer *Validate App* (zero ITMS errors/warnings), test a **TestFlight** build on a clean macOS user account (both Apple Silicon and—if Universal—Intel or Rosetta), verify fresh-install onboarding and empty states, prepare MAS-specific screenshots & metadata, and attach the App Review Notes checklist above.
