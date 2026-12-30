# Daybook AI Agent Adapters: Setup, Removal & Authoring Recipe

Daybook tracks AI coding agent activity and human handoffs through a provider-agnostic, local-only Unix domain socket contract (`schemaVersion: 1`). Every adapter is **opt-in and off by default**; Daybook never silently modifies global or repository agent configurations, never opens a listening network port, and never sends data off-device.

---

## Local Transport & Privacy Boundary

- **Socket path:** `~/Library/Application Support/Daybook/agent-events.sock`
- **Access control:** Parent folder `0700`, socket `0600`, plus macOS `getpeereid()` UID verification (owner only). The socket exists only while Daybook is running and at least one adapter is enabled in **Settings › AI & Agents › AI coding tools**.
- **Bounded input:** Maximum `16,384` bytes (16 KiB) per JSON line, `250 ms` server read deadline, `100 ms` helper send timeout. Unavailable or stopped Daybook receivers never block an agent or alter permissions.
- **Zero sensitive data:** Prompts, commands, tool inputs/outputs, transcripts, diffs, form fields, permission resource strings, screenshots, and credentials are stripped at the adapter boundary before reaching memory or disk.
- **Retention:** Recorded intervals are stored locally under `~/Library/Application Support/Daybook/agent-activity/YYYY-MM-DD.jsonl` (`0600`), excluded from iCloud backups alongside `beats/`, automatically pruned after 90 days, and clearable immediately in Settings.

---

## One-Click Automatic Setup vs. Manual Tools

Daybook ships **off by default** and never modifies external files silently. When you explicitly turn on **Watch AI coding tools** under **Settings › AI & Agents** (or from Daybook's Welcome tour), Daybook detects supported tools on your Mac and offers a one-click **Connect AI coding tools** sheet:

- **Automatic one-click connect & clean removal:** OpenCode (`~/.config/opencode/plugins/daybook-agent-activity/`), Claude Code (`~/.claude/settings.json`), Codex CLI (`~/.codex/hooks.json`), Google Antigravity (`~/.gemini/config/hooks.json`), Cursor (`~/.cursor/hooks.json`), Gemini CLI (`~/.gemini/settings.json`), and GitHub Copilot CLI (`~/.copilot/hooks/daybook.json`).
  - Daybook bundles its read-only helpers inside `Daybook.app`, stages them into `~/Library/Application Support/Daybook/adapters/` (`0700`), merges only tagged read-only entries while preserving every existing setting, and refuses to overwrite malformed files.
  - Turning a tool off (or turning the master switch off) cleanly removes Daybook's entries and unlinks `agent-events.sock`.
- **Manual setup (when another app launches the tool):** Codex App Server, Pi (RPC mode), and Custom / Schema v1 tools remain under **Manual setup & other tools** in **Settings › AI & Agents**, with plain numbered steps and one-click **Copy Command** buttons pointing to Daybook's staged helpers.

---

## Manual Setup & Removal Reference (Power Users & Custom Tools)

### 1. Codex App Server (`codex-app-server`, Verified Live)

1. In Daybook, open **Settings › AI & Agents › AI coding tools** and turn on **Codex (App Server)**.
2. Launch your app-server client through Daybook's transparent stdio wrapper instead of invoking `codex app-server` directly:
   ```bash
   /path/to/Daybook/scripts/daybook-codex-bridge.py -- codex app-server
   ```
3. **Disable / remove:** Turn off **Codex (App Server)** in Daybook Settings and invoke `codex app-server` directly again.

### 2. OpenCode v2 Server Plugin (`opencode`, Verified Live)

1. Turn on **OpenCode** in **Settings › AI & Agents › AI coding tools**.
2. Add the local plugin directory to your `opencode.json` (project or global):
   ```json
   {
     "plugins": [
       "/path/to/Daybook/adapters/opencode"
     ]
   }
   ```
3. **Disable / remove:** Turn off **OpenCode** in Daybook Settings and delete the `/path/to/Daybook/adapters/opencode` entry from `opencode.json`.

### 3. Claude Code (`claude-code`, Hooks — Limited locally due to subscription)

1. Turn on **Claude Code** in **Settings › AI & Agents › AI coding tools**.
2. Add the read-only Daybook command hook to `~/.claude/settings.json` (preserving any existing hooks):
   ```json
   {
     "hooks": {
       "SessionStart": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "PreToolUse": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "PostToolUse": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "PostToolUseFailure": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "Notification": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "ElicitationResult": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "Stop": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "StopFailure": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "Interrupt": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }],
       "SessionEnd": [{ "hooks": [{ "type": "command", "command": "/path/to/Daybook/scripts/daybook-agent-hook.py --adapter claude-code" }] }]
     }
   }
   ```
   > Notice: `PermissionRequest` is intentionally omitted because it runs before other hooks may auto-allow or deny. Daybook opens a wait only on confirmed `Notification` (`permission_prompt`, `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input`), never on `idle_prompt` or `Stop`.
3. **Disable / remove:** Turn off **Claude Code** in Daybook Settings and remove the `daybook-agent-hook.py` entries from `~/.claude/settings.json`.

### 4. Lifecycle-Only Hook Adapters (`codex-cli`, `antigravity`, `cursor`, `gemini-cli`, `copilot`, `pi`)

Point each tool's documented command hook to `scripts/daybook-agent-hook.py --adapter <slug> [--mode <mode>]`. Never return approval or denial decisions from Daybook hooks. Remove by turning off the toggle in Settings and removing the hook entries from that tool's config file.

---

## Recipe: Adding a New Adapter Without Changing Accounting or UI

Any local, IDE, CLI, or explicitly authorised remote connector can integrate with Daybook in three steps without touching `AgentActivityEngine`, `AgentAttribution`, or any SwiftUI view:

1. **Emit Schema v1 JSON lines** to `~/Library/Application Support/Daybook/agent-events.sock` (or pipe into `scripts/daybook-agent-hook.py --normalized`):
   ```json
   {
     "schemaVersion": 1,
     "provider": "my-agent",
     "providerDisplayName": "My Agent",
     "adapterID": "custom",
     "mode": "cli_interactive",
     "sourceInstance": "my-agent-pid-1234",
     "sessionID": "opaque-session-id",
     "turnID": "turn-1",
     "requestID": "req-42",
     "eventType": "wait_opened",
     "waitKind": "approval",
     "timestamp": "2026-12-07T09:02:00Z",
     "workspace": {
       "path": "/Users/example/Projects/repo-a",
       "displayName": "repo-a"
     },
     "sessionLink": {
       "url": "https://app.example.com/sessions/opaque-session-id",
       "label": "Open"
     },
     "capabilities": {
       "provenWaitKinds": ["approval", "input"],
       "supportsParallelRequests": true
     }
   }
   ```
   Send each event on one line and flush after the newline. The helper forwards each complete line immediately. It skips malformed JSON and oversized lines, reporting only the line number and a short reason on local stderr. The input limit is 512 KiB per line and the sanitized socket frame limit is 16 KiB. See `adapters/examples/custom-v1-fixture.jsonl` for a full sequence.

2. **Follow the strict event rules:**
   - **Required fields** include `schemaVersion` (`1`), `adapterID` (`"custom"`), `provider`, `mode`, `sourceInstance`, `sessionID`, `eventType` and `timestamp`.
   - **Allowed `eventType` values:** `session_started`, `working`, `wait_opened`, `wait_resolved`, `turn_idle`, `session_ended`, `heartbeat`, `source_disconnected`.
   - **Proven waits only:** Only include a `waitKind` (`approval`, `input`, `review`) in `capabilities.provenWaitKinds` when you have verified both when the human prompt actually appears and how your integration knows it closed. Lifecycle-only adapters must pass `"provenWaitKinds": []`.
   - **Independent request IDs:** Always pass a distinct `requestID` on `wait_opened` and matching `wait_resolved` when parallel prompts are possible.
   - **Never guess workspace or links:** Omit `workspace` if the directory/repo is not reliably known; omit `sessionLink` unless the tool documents a real session URL.
   - **Drop sensitive data before sending:** Never include prompts, commands, tool inputs/outputs, diffs, transcripts, or credentials.

3. **Optional built-in registration:** To add a dedicated opt-in toggle and raw-payload normalizer inside Daybook:
   - Add an `AgentAdapterDescriptor` entry to `AgentAdapterRegistry.descriptors` in `Sources/Core/AgentAdapterContract.swift`.
   - Add a pure `normalize...` case in `AgentAdapterNormalizer` (returning `.lifecycleOnly` if waits are unproven).
   - Add contract fixture tests in `Sources/Verification/AgentActivityChecks.swift` and record verification status honestly in `docs/agent-compatibility-matrix.md`.
