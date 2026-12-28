#!/usr/bin/env python3
"""Check inline relative Markdown link targets in tracked README/docs."""
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote, urlsplit

from ci_change_scope import doc_path

LINK = re.compile(r"\]\(\s*(?:<([^>\n]+)>|([^\s)]+))")
FENCE = re.compile(r"^\s*(`{3,}|~{3,})")


def check(repo):
    tracked = set(subprocess.check_output(
        ["git", "-C", str(repo), "ls-files", "-z"]).decode().split("\0")) - {""}
    errors = []
    for name in sorted(filter(doc_path, tracked)):
        doc = repo / name
        # Do not follow symlinks beyond the checkout, even on full CI.
        if doc.is_symlink() or not doc.is_file() or not doc.resolve().is_relative_to(repo):
            errors.append(f"{name}: expected a regular Markdown file")
            continue
        fence = None
        for line_number, line in enumerate(doc.read_text(encoding="utf-8").splitlines(), 1):
            marker = FENCE.match(line)
            if marker:
                text = marker.group(1)
                if fence is None:
                    fence = text
                elif text[0] == fence[0] and len(text) >= len(fence):
                    fence = None
                continue
            if fence:
                continue
            for match in LINK.finditer(line):
                link = next(value for value in match.groups() if value is not None)
                url = urlsplit(link)
                if url.scheme or url.netloc or not url.path:
                    continue
                target = (doc.parent / unquote(url.path)).resolve()
                if not target.is_relative_to(repo):
                    errors.append(f"{name}:{line_number}: link escapes repository: {link}")
                    continue
                relative = target.relative_to(repo).as_posix()
                if relative not in tracked and not any(
                        item.startswith(relative + "/") for item in tracked):
                    errors.append(f"{name}:{line_number}: missing tracked link target: {link}")
    return errors


if __name__ == "__main__":
    errors = check(Path(__file__).resolve().parents[1])
    for error in errors:
        print(error)
    if errors:
        raise SystemExit(1)
    print("Tracked README/docs relative links: PASS")
