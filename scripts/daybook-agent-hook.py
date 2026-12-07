#!/usr/bin/env python3
"""
Daybook read-only AI agent hook forwarder.

Safety guarantees:
- Strictly observational: never approves, denies, or modifies any agent tool call.
- Non-blocking & short-deadline: 100 ms Unix socket timeout; missing or stopped
  Daybook receiver fails silently and exits 0 in milliseconds.
- Privacy boundary: strips prompts, commands, tool inputs/outputs, transcripts,
  screenshots, resources, and credentials before sending over the local socket.
- Bounded input: reads at most 512 KiB from stdin and caps socket frames at 16 KiB.
- Local per-user Unix domain socket only (no TCP ports, no network traffic).
"""

import argparse
import json
import os
import socket
import sys
import time
from typing import Optional

MAX_FRAME_BYTES = 16384
MAX_STDIN_BYTES = 524288  # Read up to 512 KiB so large tool_input payloads can still be parsed and stripped safely.
SOCKET_TIMEOUT_SEC = 0.1
DEFAULT_SOCKET = os.path.expanduser(
    "~/Library/Application Support/Daybook/agent-events.sock"
)

FORBIDDEN_KEYS = {
    "prompt", "prompts", "command", "commands", "tool_input", "toolInput",
    "tool_response", "toolResponse", "tool_output", "toolOutput", "args",
    "arguments", "transcript", "transcript_path", "transcriptPath",
    "messages", "content", "last_assistant_message", "lastUserInput",
    "prompt_response", "llm_request", "llm_response", "screenshot",
    "screenshots", "env", "credentials", "credential", "token", "api_key",
    "apiKey", "authorization", "password", "secret", "secrets", "cookies",
    "cookie", "cookieHeader", "diff", "patch", "stdout", "stderr", "stdin",
    "questions", "fields", "resources", "save",
}
FORBIDDEN_LOWER = {k.lower() for k in FORBIDDEN_KEYS}


def sanitize(value, depth=0):
    if depth >= 6:
        return None
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if not isinstance(k, str):
                continue
            if k in FORBIDDEN_KEYS or k.lower() in FORBIDDEN_LOWER:
                continue
            cleaned = sanitize(v, depth + 1)
            if cleaned is not None:
                out[k] = cleaned
        return out
    if isinstance(value, list):
        return [
            c for c in (sanitize(item, depth + 1) for item in value[:32])
            if c is not None
        ]
    if isinstance(value, (str, int, float, bool)):
        if isinstance(value, str) and len(value) > 1024:
            return value[:1024]
        return value
    return None


def send_frame(socket_path: str, payload_bytes: bytes) -> None:
    if not socket_path or len(payload_bytes) > MAX_FRAME_BYTES:
        return
    if not os.path.exists(socket_path):
        return
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(SOCKET_TIMEOUT_SEC)
        sock.connect(socket_path)
        sock.sendall(payload_bytes + b"\n")
    except OSError:
        pass
    finally:
        try:
            sock.close()
        except OSError:
            pass


def emit_safe_stdout(adapter: str, raw_obj: dict, raw_prefix: bytes, event_hint: Optional[str]) -> None:
    """Emit only the minimal non-interfering stdout required by the provider."""
    if adapter == "antigravity":
        event = raw_obj.get("hookEventName") or event_hint
        if event == "PreToolUse" or b'"PreToolUse"' in raw_prefix:
            # In Antigravity, "allow" delegates to the next hook / default policy
            # (unlike "auto_approve"). It never weakens permission prompts, and
            # MUST still be emitted when a large tool_input exceeds stdin caps.
            sys.stdout.write('{"decision":"allow"}\n')
        else:
            sys.stdout.write("{}\n")
    elif adapter in ("codex-cli", "gemini-cli"):
        sys.stdout.write("{}\n")
    # Claude Code, Cursor, Copilot, VS Code, Pi, and normalized passthrough:
    # empty stdout + exit 0 means "no decision / fall through normally".


def main() -> int:
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--adapter", default="custom", help="Adapter slug (e.g. claude-code, codex-cli, gemini-cli, antigravity, cursor, pi, copilot, vscode, custom)")
    parser.add_argument("--mode", default=None, help="Optional mode override (cli_interactive, cli_headless, ide, desktop, rpc, etc.)")
    parser.add_argument("--event", default=None, help="Optional hook event name fallback when stdin exceeds size bounds")
    parser.add_argument("--source-instance", default=None, help="Optional stable source instance identifier")
    parser.add_argument("--socket", default=os.environ.get("DAYBOOK_AGENT_SOCKET", DEFAULT_SOCKET))
    parser.add_argument("--normalized", action="store_true", help="Input stdin is already a normalized Daybook schema v1 JSON object")
    args, _ = parser.parse_known_args()

    raw_obj = {}
    raw_prefix = b""
    try:
        raw_bytes = sys.stdin.buffer.read(MAX_STDIN_BYTES + 1)
        raw_prefix = raw_bytes[:4096]
        if len(raw_bytes) <= MAX_STDIN_BYTES and raw_bytes.strip():
            parsed = json.loads(raw_bytes.decode("utf-8", errors="strict"))
            if isinstance(parsed, dict):
                raw_obj = parsed
    except Exception:
        raw_obj = {}

    try:
        clean_payload = sanitize(raw_obj) if isinstance(raw_obj, dict) else {}
        if not isinstance(clean_payload, dict):
            clean_payload = {}

        if args.normalized or clean_payload.get("schemaVersion") == 1:
            frame = json.dumps(clean_payload, separators=(",", ":")).encode("utf-8")
        else:
            source = args.source_instance or f"ppid-{os.getppid()}"
            envelope = {
                "adapter": args.adapter,
                "sourceInstance": source,
                "timestamp": int(time.time() * 1000),
                "payload": clean_payload,
            }
            if args.mode:
                envelope["mode"] = args.mode
            frame = json.dumps(envelope, separators=(",", ":")).encode("utf-8")

        send_frame(args.socket, frame)
    except Exception:
        pass

    try:
        emit_safe_stdout(args.adapter, raw_obj if isinstance(raw_obj, dict) else {}, raw_prefix, args.event)
    except Exception:
        pass

    return 0


if __name__ == "__main__":
    sys.exit(main())
