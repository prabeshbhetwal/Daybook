"""Run the shipping hook with in-memory stdin and a recording socket transport."""

import io
import json
from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
HOOK = runpy.run_path(str(ROOT / "scripts/daybook-agent-hook.py"))
FIXTURE = (ROOT / "adapters/examples/custom-v1-fixture.jsonl").read_bytes().splitlines()


class AgentHookTests(unittest.TestCase):
    def forward(self, data, *args, before_read=None, fail_first=False):
        frames = []

        class Stream(io.BytesIO):
            def readline(self, size=-1):
                if before_read:
                    before_read(self.tell(), len(frames), size)
                return super().readline(size)

        def capture(_path, frame):
            nonlocal fail_first
            if fail_first:
                fail_first = False
                raise OSError("receiver unavailable")
            frames.append(frame)

        stdin = io.TextIOWrapper(Stream(data))
        stdout, stderr = io.StringIO(), io.StringIO()
        argv = ["daybook-agent-hook.py", *(args or ("--normalized",))]
        with patch.dict(HOOK["main"].__globals__, send_frame=capture), \
                patch.multiple(sys, stdin=stdin, stdout=stdout, stderr=stderr, argv=argv):
            self.assertEqual(HOOK["main"](), 0)
        for frame in frames:
            self.assertLessEqual(len(frame), HOOK["MAX_FRAME_BYTES"])
        self.assertEqual(stdout.getvalue(), "")
        return [json.loads(frame) for frame in frames], stderr.getvalue()

    def test_each_event_arrives_before_the_next_read(self):
        data = b"\n".join(FIXTURE) + b"\n"
        reads = []

        def observe(offset, sent, size):
            self.assertTrue(0 < size <= HOOK["MAX_STDIN_BYTES"] + 2)
            reads.append((data[:offset].count(b"\n"), sent))

        frames, errors = self.forward(data, before_read=observe)
        # Swift replays these same frames through its receiver and checks the totals.
        self.assertEqual(frames, [json.loads(line) for line in FIXTURE])
        self.assertEqual(reads, [(i, i) for i in range(7)])
        self.assertEqual(errors, "")

    def test_bad_lines_do_not_swallow_or_inject_events(self):
        # A valid-looking suffix inside an oversized line is still part of that line.
        huge = b"x" * (HOOK["MAX_STDIN_BYTES"] + 1) + FIXTURE[2]
        large_frame = dict(json.loads(FIXTURE[1]), capabilities={"provenWaitKinds": ["x" * 1024] * 32})
        data = b"\n".join([FIXTURE[0], b'{"prompt":"PRIVATE"', b"\xff", b"[]", b"{}",
                            huge, json.dumps(large_frame).encode(), FIXTURE[1]])
        frames, errors = self.forward(data)
        self.assertEqual(frames, [json.loads(line) for line in FIXTURE[:2]])
        self.assertEqual(len(errors.splitlines()), 6)
        self.assertNotIn("PRIVATE", errors)
        self.assertNotIn("acme", errors)

    def test_one_unavailable_receiver_does_not_end_the_pipe(self):
        frames, errors = self.forward(b"\n".join(FIXTURE[:2]), fail_first=True)
        self.assertEqual(frames, [json.loads(FIXTURE[1])])
        self.assertEqual(errors, "")

    def test_limits_and_redaction_apply_to_every_line(self):
        event = dict(json.loads(FIXTURE[1]), prompt="PRIVATE", command="PRIVATE",
                     providerDisplayName="x" * 2048, workspace={"path": "/repo", "token": "PRIVATE"},
                     capabilities={"provenWaitKinds": ["approval"] * 90})
        frames, errors = self.forward((json.dumps(event).encode() + b"\r\n") * 2)
        self.assertEqual(errors, "")
        self.assertEqual(len(frames), 2)
        for frame in frames:
            self.assertNotIn("PRIVATE", json.dumps(frame))
            self.assertEqual(len(frame["providerDisplayName"]), 1024)
            self.assertEqual(len(frame["capabilities"]["provenWaitKinds"]), 32)

    def test_raw_hook_still_accepts_one_pretty_printed_object(self):
        raw = dict(hook_event_name="Stop", session_id="s", prompt="PRIVATE", schemaVersion=1)
        frames, errors = self.forward(json.dumps(raw, indent=2).encode(), "--adapter", "claude-code")
        self.assertEqual(errors, "")
        self.assertEqual(len(frames), 1)
        self.assertEqual(frames[0]["adapter"], "claude-code")
        self.assertEqual(frames[0]["payload"], {"hook_event_name": "Stop", "session_id": "s"})


if __name__ == "__main__":
    unittest.main()
