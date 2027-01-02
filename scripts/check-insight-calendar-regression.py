"""Reintroduce one historical month-offset defect in an isolated build copy."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
(root / ".build").mkdir(exist_ok=True)
probe = Path(tempfile.mkdtemp(prefix="insight-calendar-regression-", dir=root / ".build"))
for name in ("Sources", "Assets", "scripts"):
    shutil.copytree(root / name, probe / name)
shutil.copytree(root / "adapters", probe / "adapters", ignore=shutil.ignore_patterns("node_modules"))
for name in ("build.sh", "CHANGELOG.md", "Daybook-Direct.entitlements"):
    shutil.copy2(root / name, probe / name)
# Seed just the download. The isolated build verifies the pinned hash before unpacking.
for archive in (root / ".build/vendor").glob("Sparkle-*.tar.xz"):
    vendor = probe / ".build/vendor"
    vendor.mkdir(parents=True, exist_ok=True)
    shutil.copy2(archive, vendor / archive.name)
source = probe / "Sources/App/SessionStore+Insights.swift"
text = source.read_text()
# One line, so the code around it can change without breaking the proof. The
# fallback never runs; it keeps both ordinals used, as warnings are errors.
fixed = "let dayOffset = currentOrdinal - firstOrdinal\n"
historical = ("let dayOffset = calendar.dateComponents([.day], from: currentBounds.start, to: currentDay)"
              ".day ?? (currentOrdinal - firstOrdinal)\n")
assert text.count(fixed) == 1, "the expected corrected month-offset line changed"
source.write_text(text.replace(fixed, historical))
result = subprocess.run(["bash", "build.sh", "--quick"], cwd=probe,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
print(result.stdout, end="")
# The quick build runs the suite in parts, each with its own summary.
summaries = re.findall(r"^(\d+)/(\d+) passed$", result.stdout, re.MULTILINE)
assert result.returncode == 1, f"expected a self-test refusal, got exit {result.returncode}"
assert summaries and sum(int(ran) - int(passed) for passed, ran in summaries) == 1, \
    "expected exactly one failed self-check"
assert result.stdout.count("[FAIL]") == 1, "an unrelated check failed"
assert ("the second day of a month starting at 01:00 compares with the previous month's second day"
        in result.stdout), "the intended Havana month-comparison regression did not fail"
print("Insight regression proof: only the historical month-offset assertion failed.")
