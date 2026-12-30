#!/usr/bin/env python3
"""
Daybook read-only AI agent hook forwarder.

Safety guarantees:
- Strictly observational: never approves, denies, or modifies any agent tool call.
- Non-blocking & short-deadline: 100 ms Unix socket timeout; missing or stopped
  Daybook receiver fails silently and exits 0 in milliseconds.
- Privacy boundary: strips prompts, commands, tool inputs/outputs, transcripts,
  screenshots, resources, and credentials before sending over the local socket.
- Bounded input: reads at most 512 KiB per hook or normalized line and caps socket frames at 16 KiB.
- Local per-user Unix domain socket only (no TCP ports, no network traffic).
"""

import argparse
import json
import math
import os
import socket
import sys
import time
from typing import Any, Optional

MAX_FRAME_BYTES = 16384
MAX_STDIN_BYTES = 524288  # Read up to 512 KiB so large tool_input payloads can still be parsed and stripped safely.
MAX_STRING_CHARS = 1024
MAX_LIST_ITEMS = 32
SOCKET_TIMEOUT_SEC = 0.1
CLOSE_WAIT_SEC = 0.25
DEFAULT_SOCKET = os.path.expanduser(
    "~/Library/Application Support/Daybook/agent-events.sock"
)

# Field type sentinels for strict per-adapter allowlists. Anything not listed
# in the active adapter's schema is dropped before leaving this process.
_SCALAR = "scalar"
_STR_LIST = "str_list"
_STR_OR_STATUS_DICT = "str_or_status_dict"

_OPENCODE_DATA_SCHEMA = {
    "sessionID": _SCALAR,
    "directory": _SCALAR,
    "assistantMessageID": _SCALAR,
    "id": _SCALAR,
    "requestID": _SCALAR,
    "permissionID": _SCALAR,
    "formID": _SCALAR,
    "reply": _SCALAR,
    "decision": _SCALAR,
    "effect": _SCALAR,
    "action": _SCALAR,
    "status": _STR_OR_STATUS_DICT,
    "info": {
        "id": _SCALAR,
    },
    "request": {
        "id": _SCALAR,
        "sessionID": _SCALAR,
    },
}

_COPILOT_VSCODE_SCHEMA = {
    "hook_event_name": _SCALAR,
    "event": _SCALAR,
    "sessionId": _SCALAR,
    "session_id": _SCALAR,
    "cwd": _SCALAR,
    "timestamp": _SCALAR,
    "created": _SCALAR,
    "startedAtMs": _SCALAR,
    "notification_type": _SCALAR,
    "toolName": _SCALAR,
    "tool_name": _SCALAR,
}

ADAPTER_SCHEMAS = {
    "claude-code": {
        "hook_event_name": _SCALAR,
        "session_id": _SCALAR,
        "cwd": _SCALAR,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "notification_type": _SCALAR,
        "elicitation_id": _SCALAR,
        "action": _SCALAR,
        "reason": _SCALAR,
        "tool_name": _SCALAR,
    },
    "codex-cli": {
        "hook_event_name": _SCALAR,
        "session_id": _SCALAR,
        "turn_id": _SCALAR,
        "cwd": _SCALAR,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "tool_name": _SCALAR,
    },
    "codex-app-server": {
        "method": _SCALAR,
        "id": _SCALAR,
        "params": {
            "threadId": _SCALAR,
            "turnId": _SCALAR,
            "cwd": _SCALAR,
            "approvalId": _SCALAR,
            "itemId": _SCALAR,
            "isBlocking": _SCALAR,
            "requestId": _SCALAR,
            "decision": _SCALAR,
            "timestamp": _SCALAR,
            "created": _SCALAR,
            "startedAtMs": _SCALAR,
            "thread": {
                "id": _SCALAR,
                "cwd": _SCALAR,
            },
            "turn": {
                "id": _SCALAR,
            },
            "status": {
                "type": _SCALAR,
                "activeFlags": _STR_LIST,
            },
        },
    },
    "opencode": {
        "type": _SCALAR,
        "id": _SCALAR,
        "sessionID": _SCALAR,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "location": {
            "directory": _SCALAR,
            "workspaceID": _SCALAR,
        },
        "data": _OPENCODE_DATA_SCHEMA,
        "properties": _OPENCODE_DATA_SCHEMA,
    },
    "gemini-cli": {
        "hook_event_name": _SCALAR,
        "session_id": _SCALAR,
        "cwd": _SCALAR,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "notification_type": _SCALAR,
        "reason": _SCALAR,
        "tool_name": _SCALAR,
    },
    "antigravity": {
        "hookEventName": _SCALAR,
        "conversationId": _SCALAR,
        "cwd": _SCALAR,
        "workspacePaths": _STR_LIST,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "fullyIdle": _SCALAR,
        "toolName": _SCALAR,
        "tool_name": _SCALAR,
    },
    "cursor": {
        "hook_event_name": _SCALAR,
        "event": _SCALAR,
        "conversation_id": _SCALAR,
        "session_id": _SCALAR,
        "generation_id": _SCALAR,
        "cwd": _SCALAR,
        "workspace_roots": _STR_LIST,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "status": _SCALAR,
        "tool_name": _SCALAR,
    },
    "pi": {
        "type": _SCALAR,
        "event": _SCALAR,
        "sessionId": _SCALAR,
        "session_id": _SCALAR,
        "cwd": _SCALAR,
        "timestamp": _SCALAR,
        "created": _SCALAR,
        "startedAtMs": _SCALAR,
        "method": _SCALAR,
        "id": _SCALAR,
        "cancelled": _SCALAR,
        "confirmed": _SCALAR,
        "toolName": _SCALAR,
        "tool_name": _SCALAR,
    },
    "copilot": _COPILOT_VSCODE_SCHEMA,
    "vscode": _COPILOT_VSCODE_SCHEMA,
}

NORMALIZED_V1_SCHEMA = {
    "schemaVersion": _SCALAR,
    "provider": _SCALAR,
    "providerDisplayName": _SCALAR,
    "adapterID": _SCALAR,
    "mode": _SCALAR,
    "sourceInstance": _SCALAR,
    "sessionID": _SCALAR,
    "turnID": _SCALAR,
    "requestID": _SCALAR,
    "eventType": _SCALAR,
    "waitKind": _SCALAR,
    "resolution": _SCALAR,
    "endReason": _SCALAR,
    "timestamp": _SCALAR,
    "eventID": _SCALAR,
    "workspace": {
        "path": _SCALAR,
        "displayName": _SCALAR,
        "worktreeID": _SCALAR,
    },
    "sessionLink": {
        "url": _SCALAR,
        "label": _SCALAR,
    },
    "capabilities": {
        "provenWaitKinds": _STR_LIST,
        "supportsParallelRequests": _SCALAR,
    },
}


def sanitize_scalar(value: Any) -> Any:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        cleaned = value.replace("\x00", "")
        if len(cleaned) > MAX_STRING_CHARS:
            return cleaned[:MAX_STRING_CHARS]
        return cleaned
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    return None


def sanitize_str_list(value: Any) -> Optional[list]:
    if not isinstance(value, list):
        return None
    out = []
    for item in value[:MAX_LIST_ITEMS]:
        if isinstance(item, str):
            cleaned = item.replace("\x00", "")
            if len(cleaned) > MAX_STRING_CHARS:
                cleaned = cleaned[:MAX_STRING_CHARS]
            out.append(cleaned)
    return out


def sanitize_with_schema(value: Any, schema: Any, depth: int = 0) -> Any:
    if depth >= 6:
        return None
    if schema == _SCALAR:
        return sanitize_scalar(value)
    if schema == _STR_LIST:
        return sanitize_str_list(value)
    if schema == _STR_OR_STATUS_DICT:
        if isinstance(value, str):
            return sanitize_scalar(value)
        if isinstance(value, dict):
            return sanitize_with_schema(value, {"type": _SCALAR}, depth + 1)
        return None
    if isinstance(schema, dict):
        if not isinstance(value, dict):
            return None
        out = {}
        for key, field_schema in schema.items():
            if key not in value:
                continue
            cleaned = sanitize_with_schema(value[key], field_schema, depth + 1)
            if cleaned is not None:
                out[key] = cleaned
        return out if (depth == 0 or out) else None
    return None


def sanitize_payload(raw_obj: Any, adapter: str, normalized: bool) -> dict:
    if not isinstance(raw_obj, dict):
        return {}
    if normalized:
        schema = NORMALIZED_V1_SCHEMA
    else:
        schema = ADAPTER_SCHEMAS.get((adapter or "").strip().lower())
        if schema is None:
            return {}
    cleaned = sanitize_with_schema(raw_obj, schema, depth=0)
    return cleaned if isinstance(cleaned, dict) else {}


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
        # Half-close writes so the receiver sees EOF while keeping the kernel
        # peer link alive until it reads our PID and closes its side.
        sock.shutdown(socket.SHUT_WR)
        deadline = time.monotonic() + CLOSE_WAIT_SEC
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            sock.settimeout(remaining)
            if not sock.recv(1):
                break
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


def forward_normalized(socket_path: str) -> None:
    """Forward each complete JSON line immediately, even on a long-lived pipe."""
    stream = sys.stdin.buffer
    required = ("provider", "mode", "sourceInstance", "sessionID", "eventType")
    number = 0
    while True:
        line = stream.readline(MAX_STDIN_BYTES + 1)
        if not line:
            return
        number += 1
        if len(line) > MAX_STDIN_BYTES and not line.endswith(b"\n"):
            # Drain the entire oversized line in bounded chunks. Its tail is
            # never a new event, even if it looks like a valid JSON object.
            while line and not line.endswith(b"\n"):
                line = stream.readline(MAX_STDIN_BYTES + 1)
            print(f"Daybook: input too large on line {number}", file=sys.stderr)
            continue
        if not line.strip():
            continue
        try:
            raw = json.loads(line.decode("utf-8"))
            event = sanitize_payload(raw, "custom", normalized=True)
            # Never send an empty object or an adapter envelope. Swift checks
            # the detailed schema and capabilities at the receiver boundary.
            if (type(event.get("schemaVersion")) is not int or event["schemaVersion"] != 1 or
                    str(event.get("adapterID")).strip().lower() != "custom" or
                    any(not isinstance(event.get(key), str) or not event[key].strip() for key in required)):
                raise ValueError
            frame = json.dumps(event, separators=(",", ":"), allow_nan=False).encode("utf-8")
        except (ValueError, RecursionError):
            # Parser errors can quote prompts, paths and credentials.
            print(f"Daybook: invalid event on line {number}", file=sys.stderr)
            continue
        if len(frame) > MAX_FRAME_BYTES:
            print(f"Daybook: frame too large on line {number}", file=sys.stderr)
            continue
        try:
            send_frame(socket_path, frame)
        except OSError:
            # A transient failure to open the socket affects only this event.
            continue


def main() -> int:
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--adapter", default="custom", help="Adapter slug (e.g. claude-code, codex-cli, gemini-cli, antigravity, cursor, pi, copilot, vscode, custom)")
    parser.add_argument("--mode", default=None, help="Optional mode override (cli_interactive, cli_headless, ide, desktop, rpc, etc.)")
    parser.add_argument("--event", default=None, help="Optional hook event name fallback when stdin exceeds size bounds")
    parser.add_argument("--source-instance", default=None, help="Optional stable source instance identifier")
    parser.add_argument("--socket", default=os.environ.get("DAYBOOK_AGENT_SOCKET", DEFAULT_SOCKET))
    parser.add_argument("--normalized", action="store_true", help="Read one normalized Daybook schema v1 JSON object per line")
    args, _ = parser.parse_known_args()

    if args.normalized:
        try:
            forward_normalized(args.socket)
        except OSError:
            pass
        return 0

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
        envelope = {
            "adapter": args.adapter,
            "sourceInstance": args.source_instance or f"ppid-{os.getppid()}",
            "timestamp": int(time.time() * 1000),
            "payload": sanitize_payload(raw_obj, args.adapter, normalized=False),
        }
        if args.mode:
            envelope["mode"] = args.mode
        frame = json.dumps(envelope, separators=(",", ":"), allow_nan=False).encode("utf-8")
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
