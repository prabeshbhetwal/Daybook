/**
 * Daybook read-only OpenCode v2 Server Plugin.
 *
 * - Strictly observational: subscribes only to published events via
 *   `ctx.event.subscribe`. Never registers a `permission.evaluate` hook and
 *   never approves, denies, or modifies any agent operation.
 * - Drops sensitive fields (resources, prompts, messages, form fields, titles)
 *   at the boundary before writing to Daybook's per-user Unix domain socket.
 * - Non-blocking with a 100 ms socket timeout: an unavailable Daybook receiver
 *   never stalls or breaks OpenCode.
 */

import net from "node:net";
import os from "node:os";
import path from "node:path";

const DEFAULT_SOCKET = path.join(
  os.homedir(),
  "Library",
  "Application Support",
  "Daybook",
  "agent-events.sock"
);
const MAX_BYTES = 16384;
const SOCKET_TIMEOUT_MS = 100;
const PERMISSION_DECISIONS = new Set(["once", "always", "allow", "reject", "deny"]);

const WATCHED_TYPES = new Set([
  "session.created",
  "session.deleted",
  "session.status",
  "session.idle",
  "session.execution.started",
  "session.execution.succeeded",
  "session.execution.failed",
  "session.execution.interrupted",
  "session.step.started",
  "permission.asked",
  "permission.replied",
  "form.created",
  "form.replied",
  "form.cancelled",
  "question.asked",
  "question.replied",
  "question.rejected",
  "location.shutdown",
]);

function sendToDaybook(socketPath, envelope) {
  let payload;
  try {
    payload = JSON.stringify(envelope) + "\n";
  } catch {
    return;
  }
  if (Buffer.byteLength(payload, "utf8") > MAX_BYTES) return;

  try {
    const client = net.createConnection({ path: socketPath });
    client.setTimeout(SOCKET_TIMEOUT_MS);
    client.on("connect", () => {
      try {
        client.end(payload);
      } catch {
        client.destroy();
      }
    });
    client.on("timeout", () => client.destroy());
    client.on("error", () => client.destroy());
  } catch {
    // Non-blocking: ignore unavailable receiver.
  }
}

function sanitizeEvent(ev) {
  const data = ev.data && typeof ev.data === "object" ? ev.data : {};
  const safeData = {};

  if (typeof data.sessionID === "string") safeData.sessionID = data.sessionID;
  if (data.info && typeof data.info.id === "string") {
    safeData.info = { id: data.info.id };
  }
  if (typeof data.assistantMessageID === "string") {
    safeData.assistantMessageID = data.assistantMessageID;
  }
  if (typeof data.id === "string" || typeof data.id === "number") {
    safeData.id = String(data.id);
  }
  if (typeof data.requestID === "string" || typeof data.requestID === "number") {
    safeData.requestID = String(data.requestID);
  }
  if (typeof data.permissionID === "string" || typeof data.permissionID === "number") {
    safeData.permissionID = String(data.permissionID);
  }
  if (typeof data.formID === "string" || typeof data.formID === "number") {
    safeData.formID = String(data.formID);
  }
  // A request also contains resources and prompt text. Only its identifiers
  // belong on the wire, for both the opening and the matching reply.
  if (ev.type === "permission.asked" || ev.type === "permission.replied") {
    const request = {};
    if (typeof data.request?.sessionID === "string") request.sessionID = data.request.sessionID;
    if (typeof data.request?.id === "string" || Number.isFinite(data.request?.id)) {
      request.id = String(data.request.id);
    }
    if (Object.keys(request).length) safeData.request = request;
  }
  // A question or form reply can be free text.
  if (ev.type === "permission.replied") {
    for (const key of ["reply", "decision", "effect"]) {
      if (typeof data[key] === "string" && PERMISSION_DECISIONS.has(data[key].toLowerCase())) {
        safeData[key] = data[key];
      }
    }
  }
  if (typeof data.status === "string") {
    safeData.status = data.status;
  } else if (data.status && typeof data.status.type === "string") {
    safeData.status = { type: data.status.type };
  }

  const out = {
    type: ev.type,
    data: safeData,
  };
  if (typeof ev.id === "string") out.id = ev.id;
  if (typeof ev.created === "number") out.created = ev.created;
  if (ev.location && typeof ev.location === "object") {
    const loc = {};
    if (typeof ev.location.directory === "string") {
      loc.directory = ev.location.directory;
    }
    if (typeof ev.location.workspaceID === "string") {
      loc.workspaceID = ev.location.workspaceID;
    }
    if (Object.keys(loc).length > 0) out.location = loc;
  }
  return out;
}

export default {
  id: "daybook-agent-activity",
  async setup(ctx) {
    const socketPath = process.env.DAYBOOK_AGENT_SOCKET || DEFAULT_SOCKET;
    const sourceInstance = `opencode-${process.pid}`;
    const controller = new AbortController();
    const activeSessions = new Set();

    void (async () => {
      try {
        for await (const ev of ctx.event.subscribe({ signal: controller.signal })) {
          if (!ev || !WATCHED_TYPES.has(ev.type)) continue;
          const sanitized = sanitizeEvent(ev);
          // Match the Swift reader's precedence for flat and nested IDs.
          const { sessionID, request, info } = sanitized.data;
          const sid = sessionID ?? request?.sessionID ?? info?.id;
          if (sid) {
            if (ev.type === "session.deleted") {
              activeSessions.delete(sid);
            } else {
              activeSessions.add(sid);
            }
          }
          if (ev.type === "location.shutdown") {
            for (const openID of activeSessions) {
              sendToDaybook(socketPath, {
                adapter: "opencode",
                mode: "cli_interactive",
                sourceInstance,
                timestamp: sanitized.created || Date.now(),
                payload: {
                  type: "location.shutdown",
                  data: { sessionID: openID },
                  location: sanitized.location,
                },
              });
            }
            activeSessions.clear();
            continue;
          }
          sendToDaybook(socketPath, {
            adapter: "opencode",
            mode: "cli_interactive",
            sourceInstance,
            timestamp: sanitized.created || Date.now(),
            payload: sanitized,
          });
        }
      } catch {
        // Subscription aborted or ended cleanly; never throw into server.
      }
    })();

    return () => controller.abort();
  },
};
