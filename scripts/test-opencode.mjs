import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import net from "node:net";
import test from "node:test";
import plugin from "../adapters/opencode/server.mjs";

// Exercise setup, the subscription, sanitization and shutdown without opening a socket.
async function forward(t, events) {
  const frames = [];
  t.mock.method(net, "createConnection", () => ({
    setTimeout() {},
    on(type, callback) { if (type === "connect") callback(); },
    end(bytes) { frames.push(bytes); },
    destroy() {},
  }));
  const close = await plugin.setup({
    event: { async *subscribe() { yield* events; } },
  });
  await new Promise(resolve => setImmediate(resolve));
  close();
  return frames.map(bytes => {
    assert.ok(bytes.endsWith("\n") && Buffer.byteLength(bytes) <= 16384);
    return JSON.parse(bytes);
  });
}

test("flat and nested approvals resolve independently and both sessions disconnect", async t => {
  const events = [
    { type: "permission.asked", data: { sessionID: "A", id: "first", resources: ["PRIVATE"] } },
    { type: "permission.asked", data: { request: { sessionID: "B", id: "second", title: "PRIVATE" } } },
    { type: "permission.asked", data: { request: { sessionID: "A", id: 22, input: "PRIVATE" } } },
    { type: "permission.replied", data: { request: { sessionID: "A", id: 22, token: "PRIVATE" }, reply: "once" } },
    { type: "permission.replied", data: { sessionID: "A", requestID: "first", reply: "deny" } },
    { type: "permission.evaluate", data: { sessionID: "ignored" } },
    { type: "location.shutdown", data: {} },
    { type: "location.shutdown", data: {} },
  ];
  const frames = await forward(t, events.map((ev, i) => ({ ...ev, created: 1800000000000 + i * 10000 })));
  // The Swift reader consumes exactly this sequence, with a fixed process ID.
  const fixture = new URL("../adapters/examples/opencode-v2-fixture.jsonl", import.meta.url);
  const expected = readFileSync(fixture, "utf8").trim().split(/\r?\n/).map(line => JSON.parse(line));
  for (const frame of expected) frame.sourceInstance = "opencode-" + process.pid;
  assert.deepEqual(frames, expected);
});

test("a deleted session stays closed and free-form answers stay local", async t => {
  const frames = await forward(t, [
    { type: "permission.asked", data: { request: { sessionID: "s", id: "r", resources: ["PRIVATE"] } } },
    { type: "question.replied", data: { sessionID: "s", requestID: "q", reply: "PRIVATE" } },
    { type: "session.deleted", data: { info: { id: "s", title: "PRIVATE" } } },
    { type: "location.shutdown", data: {} },
  ]);
  assert.deepEqual(frames.map(frame => frame.payload.type), ["permission.asked", "question.replied", "session.deleted"]);
  assert.ok(!JSON.stringify(frames).includes("PRIVATE"));
});
