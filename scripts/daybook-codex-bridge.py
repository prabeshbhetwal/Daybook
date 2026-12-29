#!/usr/bin/env python3
"""
Daybook transparent stdio bridge for Codex App-Server sessions.

Usage:
    daybook-codex-bridge.py [--socket PATH] [--] [codex app-server args...]

Architecture:
- Explicitly wraps a client-owned `codex app-server` stdio JSON-RPC session.
- Relays client stdin <-> codex stdout byte-for-byte with zero interference,
  zero permission weakening, and zero auto-approvals.
- Passively observes documented JSON-RPC notifications & server requests
  (thread/started, thread/status/changed, turn/started, turn/completed,
  item/*/requestApproval, item/tool/requestUserInput, mcpServer/elicitation/request,
  serverRequest/resolved, thread/closed/archived/deleted).
- Drops all sensitive payload fields (commands, questions, prompts, diffs,
  reasons, tool args) at the bridge boundary and forwards sanitized envelopes
  asynchronously over Daybook's local per-user Unix socket (100 ms timeout).
- Emits `source/disconnected` for any non-closed thread on abrupt EOF/exit so
  Daybook moves live state to `unknown` rather than leaving a stuck alert.
"""

import argparse
import json
import os
import queue
import socket
import subprocess
import sys
import threading
import time

MAX_BYTES = 16384
SOCKET_TIMEOUT_SEC = 0.1
CLOSE_WAIT_SEC = 0.25
DEFAULT_SOCKET = os.path.expanduser(
    "~/Library/Application Support/Daybook/agent-events.sock"
)

OBSERVED_METHODS = {
    "thread/started",
    "thread/status/changed",
    "thread/closed",
    "thread/archived",
    "thread/deleted",
    "turn/started",
    "turn/completed",
    "item/commandExecution/requestApproval",
    "item/fileChange/requestApproval",
    "item/permissions/requestApproval",
    "applyPatchApproval",
    "execCommandApproval",
    "item/tool/requestUserInput",
    "mcpServer/elicitation/request",
    "serverRequest/resolved",
}

# Messages that end a thread. They still go out when the bridge is closing.
FINAL_METHODS = {"thread/closed", "thread/archived", "thread/deleted"}


def sanitize_rpc_message(msg: dict) -> dict:
    method = msg.get("method")
    if method not in OBSERVED_METHODS:
        return {}
    params = msg.get("params") if isinstance(msg.get("params"), dict) else {}
    safe_params = {}
    for k in ("threadId", "turnId", "itemId", "requestId", "approvalId", "cwd", "isBlocking", "startedAtMs"):
        if k in params and isinstance(params[k], (str, int, float, bool)):
            safe_params[k] = params[k]
    if isinstance(params.get("status"), dict):
        st = params["status"]
        safe_st = {}
        if isinstance(st.get("type"), str):
            safe_st["type"] = st["type"]
        if isinstance(st.get("activeFlags"), list):
            safe_st["activeFlags"] = [f for f in st["activeFlags"] if isinstance(f, str)][:8]
        safe_params["status"] = safe_st
    if isinstance(params.get("thread"), dict):
        t = params["thread"]
        safe_t = {}
        if isinstance(t.get("id"), str):
            safe_t["id"] = t["id"]
        if isinstance(t.get("cwd"), str):
            safe_t["cwd"] = t["cwd"]
        safe_params["thread"] = safe_t
    if isinstance(params.get("turn"), dict):
        tn = params["turn"]
        safe_tn = {}
        if isinstance(tn.get("id"), str):
            safe_tn["id"] = tn["id"]
        if isinstance(tn.get("status"), str):
            safe_tn["status"] = tn["status"]
        safe_params["turn"] = safe_tn

    out = {"method": method, "params": safe_params}
    if "id" in msg and isinstance(msg["id"], (str, int)):
        out["id"] = msg["id"]
    return out


class AsyncSocketEmitter:
    def __init__(self, socket_path: str, source_instance: str):
        self.socket_path = socket_path
        self.source_instance = source_instance
        self.q: "queue.Queue[tuple[bytes, bool] | None]" = queue.Queue(maxsize=256)
        # Final messages the full queue had no room for. Sent once it empties.
        self.waiting_finals: "list[bytes]" = []
        self.finals_lock = threading.Lock()
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _frame(self, sanitized_rpc: dict) -> bytes:
        envelope = {
            "adapter": "codex-app-server",
            "mode": "app_server",
            "sourceInstance": self.source_instance,
            "timestamp": int(time.time() * 1000),
            "payload": sanitized_rpc,
        }
        return json.dumps(envelope, separators=(",", ":")).encode("utf-8")

    def emit(self, sanitized_rpc: dict) -> None:
        if not sanitized_rpc:
            return
        try:
            frame = self._frame(sanitized_rpc)
            if len(frame) > MAX_BYTES:
                return
            final = sanitized_rpc.get("method") in FINAL_METHODS
            try:
                self.q.put_nowait((frame, final))
            except queue.Full:
                if final:
                    with self.finals_lock:
                        self.waiting_finals.append(frame)
        except Exception:
            pass

    def _take_waiting_finals(self) -> "list[bytes]":
        with self.finals_lock:
            frames, self.waiting_finals = self.waiting_finals, []
        return frames

    @staticmethod
    def _batches(frames: "list[bytes]") -> "list[bytes]":
        """Joins frames into newline-separated sends within the receiver's cap."""
        batches: "list[bytes]" = []
        for frame in frames:
            if batches and len(batches[-1]) + 1 + len(frame) <= MAX_BYTES:
                batches[-1] += b"\n" + frame
            else:
                batches.append(frame)
        return batches

    def close(self, dangling: "list[str]") -> None:
        # Closing waits only half a second. Ordinary messages still queued would
        # use that up and leave an ended thread looking alive, so drop them and
        # send every thread's ending together.
        finals = []
        while True:
            try:
                item = self.q.get_nowait()
            except queue.Empty:
                break
            if item is not None and item[1]:
                finals.append(item[0])
        finals += self._take_waiting_finals()
        for tid in dangling:
            frame = self._frame({"method": "source/disconnected", "params": {"threadId": tid}})
            if len(frame) <= MAX_BYTES:
                finals.append(frame)
        try:
            for batch in self._batches(finals):
                self.q.put_nowait((batch, True))
            self.q.put_nowait(None)
        except queue.Full:
            pass
        self.thread.join(timeout=0.5)

    def _run(self) -> None:
        while True:
            item = self.q.get()
            if item is None:
                return
            self._send(item[0])
            if self.q.empty():
                for batch in self._batches(self._take_waiting_finals()):
                    self._send(batch)

    def _send(self, data: bytes) -> None:
        if not self.socket_path or not os.path.exists(self.socket_path):
            return
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.settimeout(SOCKET_TIMEOUT_SEC)
            sock.connect(self.socket_path)
            sock.sendall(data + b"\n")
            # Half-close writes so the receiver sees EOF while keeping the
            # kernel peer link alive until it reads our PID and closes.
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


def main() -> int:
    parser = argparse.ArgumentParser(description="Daybook Codex App-Server stdio bridge")
    parser.add_argument("--socket", default=os.environ.get("DAYBOOK_AGENT_SOCKET", DEFAULT_SOCKET))
    parser.add_argument("--source-instance", default=f"codex-app-server-{os.getpid()}")
    parser.add_argument("cmd", nargs=argparse.REMAINDER)
    args = parser.parse_args()

    cmd = list(args.cmd)
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        cmd = ["codex", "app-server"]

    emitter = AsyncSocketEmitter(args.socket, args.source_instance)
    open_threads = set()
    closed_threads = set()
    lock = threading.Lock()

    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=sys.stderr,
        bufsize=0,
    )

    stdin_fd = sys.stdin.fileno()

    def pump_stdin():
        try:
            assert proc.stdin is not None
            while True:
                # Read the descriptor itself. A daemon thread blocked inside
                # sys.stdin.buffer holds that object's lock, and Python aborts
                # at exit when codex ends while the client's stdin is open.
                chunk = os.read(stdin_fd, 4096)
                if not chunk:
                    break
                proc.stdin.write(chunk)
                proc.stdin.flush()
        except Exception:
            pass
        finally:
            try:
                if proc.stdin:
                    proc.stdin.close()
            except Exception:
                pass

    t_in = threading.Thread(target=pump_stdin, daemon=True)
    t_in.start()

    try:
        assert proc.stdout is not None
        for raw_line in proc.stdout:
            sys.stdout.buffer.write(raw_line)
            sys.stdout.buffer.flush()
            try:
                msg = json.loads(raw_line.decode("utf-8", errors="ignore"))
                if isinstance(msg, dict) and msg.get("method") in OBSERVED_METHODS:
                    clean = sanitize_rpc_message(msg)
                    if clean:
                        params = clean.get("params", {})
                        tid = params.get("threadId") or (params.get("thread") or {}).get("id")
                        if tid:
                            with lock:
                                if clean["method"] in FINAL_METHODS:
                                    closed_threads.add(tid)
                                    open_threads.discard(tid)
                                else:
                                    open_threads.add(tid)
                        emitter.emit(clean)
            except Exception:
                pass
    finally:
        exit_code = proc.wait()
        with lock:
            dangling = list(open_threads - closed_threads)
        emitter.close(dangling)

    return exit_code


if __name__ == "__main__":
    sys.exit(main())
