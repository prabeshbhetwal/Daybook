#!/usr/bin/env python3
"""Extract, validate and render user-facing release notes from CHANGELOG.md.

Single source of truth for GitHub Releases (Markdown) and the in-app updater
feed (HTML). Fails loudly if notes are missing, empty, placeholder text, or
leak internal engineering details (PR numbers, commit hashes, source paths).

Usage:
  release-notes.py --check <version> [--changelog CHANGELOG.md]
  release-notes.py --check-build-sh [--build-sh build.sh] [--changelog CHANGELOG.md]
  release-notes.py --version <version> --format markdown|html [--changelog CHANGELOG.md]
  release-notes.py --validate-file <notes.md>
  release-notes.py --self-test
"""
import argparse
import html
import re
import sys
from pathlib import Path

PLACEHOLDER_PATTERNS = [
    re.compile(r"^\s*[-*]?\s*improvements and fixes\.?\s*$", re.IGNORECASE),
    re.compile(r"\b(TBD|TODO|WIP|coming soon)\b", re.IGNORECASE),
]

LEAK_PATTERNS = [
    (re.compile(r"\(#\d+\)"), "raw pull request number (e.g. (#123))"),
    (re.compile(r"\bSources/[A-Za-z0-9_./+-]+"), "internal repository source path"),
    (re.compile(r"\b[A-Za-z0-9_]+\.swift\b"), "Swift source filename"),
    (re.compile(r"\b(?:ai-labels|corrections|leisure|pomodoro-log|sessions)\.json\b", re.IGNORECASE),
     "internal data filename"),
]

VERSION_HEADING_RE = re.compile(r"^##\s+\[([^\]]+)\](?:\s*-\s*\d{4}-\d{2}-\d{2})?\s*$")


def parse_sections(changelog_text: str) -> dict[str, str]:
    """Return mapping of section title (e.g. '1.10.0', 'Unreleased') -> body text."""
    sections: dict[str, list[str]] = {}
    current: str | None = None
    for raw_line in changelog_text.splitlines():
        match = VERSION_HEADING_RE.match(raw_line.strip())
        if match:
            current = match.group(1).strip()
            sections[current] = []
            continue
        if current is not None:
            sections[current].append(raw_line)
    return {key: "\n".join(lines).strip() for key, lines in sections.items()}


def validate_body(body: str, label: str) -> list[str]:
    """Return a list of validation errors (empty list means valid)."""
    errors: list[str] = []
    if not body or not body.strip():
        return [f"{label}: release notes are empty"]

    lines = [line.rstrip() for line in body.splitlines()]
    bullet_lines = [
        line for line in lines
        if re.match(r"^\s*([-*]|\d+\.)\s+\S", line)
    ]
    if not bullet_lines:
        errors.append(f"{label}: release notes must include at least one user-facing bullet item")

    for lineno, line in enumerate(lines, start=1):
        for pattern in PLACEHOLDER_PATTERNS:
            if pattern.search(line):
                errors.append(f"{label}:{lineno}: contains placeholder text: {line.strip()!r}")
        for pattern, description in LEAK_PATTERNS:
            if pattern.search(line):
                errors.append(f"{label}:{lineno}: contains {description}: {line.strip()!r}")
    return errors


def inline_html(text: str) -> str:
    escaped = html.escape(text, quote=True).replace("]]>", "]]&gt;")
    escaped = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", escaped)
    return re.sub(r"`(.+?)`", r"<code>\1</code>", escaped)


def render_html(markdown_text: str) -> str:
    """Render safe Markdown subset to HTML for the in-app update window."""
    out: list[str] = []
    open_list: str | None = None

    def close_list() -> None:
        nonlocal open_list
        if open_list:
            out.append(f"</{open_list}>")
            open_list = None

    for raw_line in markdown_text.splitlines():
        line = raw_line.rstrip()
        bullet = re.match(r"^\s*[-*]\s+(.+)", line)
        number = re.match(r"^\s*\d+\.\s+(.+)", line)
        heading = re.match(r"^(#{2,3})\s+(.+)", line)
        if bullet or number:
            kind = "ul" if bullet else "ol"
            if open_list != kind:
                close_list()
                out.append(f"<{kind}>")
                open_list = kind
            out.append(f"<li>{inline_html((bullet or number).group(1))}</li>")
            continue
        close_list()
        if heading:
            level = len(heading.group(1)) + 1  # ## -> h3, ### -> h4
            out.append(f"<h{level}>{inline_html(heading.group(2))}</h{level}>")
        elif line:
            out.append(f"<p>{inline_html(line)}</p>")
    close_list()
    return "".join(out)


def format_markdown(version: str, body: str) -> str:
    return f"## What's new in {version}\n\n{body.strip()}\n"


def read_build_sh_version(build_sh: Path) -> str:
    text = build_sh.read_text(encoding="utf-8")
    match = re.search(r'^APP_VERSION="([^"]+)"$', text, re.MULTILINE)
    if not match:
        raise ValueError(f"Could not find APP_VERSION in {build_sh}")
    return match.group(1).strip()


def run_self_test() -> int:
    sample = """# Changelog

## [Unreleased]

### Changed
- Cleaner settings.

## [1.10.0] - 2026-12-12

### Pomodoro
- **Countdown timer:** Added a menu-bar Pomodoro timer with `MM:SS` formatting.

## [1.9.9] - 2026-12-10

- Improvements and fixes

## [1.9.8] - 2026-12-09

- Fixed crash in Sources/App/SettingsModel.swift (#169)
"""
    sections = parse_sections(sample)
    assert "1.10.0" in sections, "failed to parse 1.10.0"
    assert not validate_body(sections["1.10.0"], "1.10.0"), "valid section failed validation"
    assert validate_body(sections["1.9.9"], "1.9.9"), "placeholder text should fail"
    leaks = validate_body(sections["1.9.8"], "1.9.8")
    assert len(leaks) >= 2, f"expected leak errors, got {leaks}"
    assert validate_body("", "empty"), "empty notes should fail"

    rendered = render_html(format_markdown("1.10.0", sections["1.10.0"]))
    assert "<h3>What&#x27;s new in 1.10.0</h3>" in rendered
    assert "<h4>Pomodoro</h4>" in rendered
    assert "<b>Countdown timer:</b>" in rendered
    assert "<code>MM:SS</code>" in rendered
    print("release-notes.py self-test passed.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Extract and validate Daybook release notes.")
    parser.add_argument("--changelog", default="CHANGELOG.md", help="Path to CHANGELOG.md")
    parser.add_argument("--build-sh", default="build.sh", help="Path to build.sh")
    parser.add_argument("--version", help="Release version to extract (e.g. 1.10.0)")
    parser.add_argument("--check", metavar="VERSION", help="Validate CHANGELOG.md entry for VERSION")
    parser.add_argument("--check-build-sh", action="store_true",
                        help="Validate CHANGELOG.md has a clean entry matching APP_VERSION in build.sh")
    parser.add_argument("--validate-file", metavar="PATH", help="Validate a standalone release notes Markdown file")
    parser.add_argument("--format", choices=["markdown", "html"], default="markdown",
                        help="Output format when using --version")
    parser.add_argument("--self-test", action="store_true", help="Run built-in validator tests")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if args.validate_file:
        notes_path = Path(args.validate_file)
        if not notes_path.is_file():
            print(f"error: release notes file not found: {notes_path}", file=sys.stderr)
            return 1
        errors = validate_body(notes_path.read_text(encoding="utf-8"), str(notes_path))
        if errors:
            for err in errors:
                print(f"error: {err}", file=sys.stderr)
            return 1
        return 0

    changelog_path = Path(args.changelog)
    if not changelog_path.is_file():
        print(f"error: {changelog_path} not found", file=sys.stderr)
        return 1
    sections = parse_sections(changelog_path.read_text(encoding="utf-8"))

    target_version = args.version or args.check
    if args.check_build_sh:
        try:
            target_version = read_build_sh_version(Path(args.build_sh))
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 1
        # Also validate every released section present in CHANGELOG.md has no placeholders/leaks.
        all_errors: list[str] = []
        for name, body in sections.items():
            if name.lower() == "unreleased":
                continue
            all_errors.extend(validate_body(body, f"{changelog_path} [{name}]"))
        if target_version not in sections:
            all_errors.append(
                f"{changelog_path}: missing '## [{target_version}]' section matching APP_VERSION in {args.build_sh}"
            )
        if all_errors:
            for err in all_errors:
                print(f"error: {err}", file=sys.stderr)
            return 1
        print(f"CHANGELOG.md validated for Daybook {target_version}.")
        return 0

    if not target_version:
        parser.print_usage(sys.stderr)
        return 2

    if target_version not in sections:
        print(
            f"error: {changelog_path} has no '## [{target_version}]' section. "
            f"Add curated user-facing release notes before cutting {target_version}.",
            file=sys.stderr,
        )
        return 1

    body = sections[target_version]
    errors = validate_body(body, f"{changelog_path} [{target_version}]")
    if errors:
        for err in errors:
            print(f"error: {err}", file=sys.stderr)
        return 1

    if args.check:
        return 0

    md = format_markdown(target_version, body)
    if args.format == "html":
        print(render_html(md))
    else:
        sys.stdout.write(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
