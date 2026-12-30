#!/usr/bin/env python3
"""Choose fast CI for documentation and release administration, otherwise full CI."""
import argparse
from pathlib import PurePosixPath
import re
import subprocess

DOCS = "docs"
AUTOMATION = "automation"
FULL = "full"

# Exact paths only. Native build recipes, generator inputs, dependencies,
# packaging/consumer tests and unknown files always require full validation.
AUTOMATION_PATHS = frozenset({
    ".github/workflows/build-and-publish-release.yml",
    ".github/workflows/check-maven-signing-key.yml",
    ".github/workflows/configure-maven-signing.yml",
    ".github/workflows/publish-maven.yml",
    ".github/workflows/publish-release.yml",
    "tools/central_bundle.py",
    "tools/check_maven_signing_key.py",
    "tools/configure_maven_signing.py",
    "tools/publish_maven.py",
    "tools/publish_release.py",
    "Tests/CI/test_maven_signing_reminder.py",
    "Tests/CI/test_publish_maven.py",
    "Tests/CI/test_publish_release.py",
})
SHA = re.compile(r"[0-9a-f]{40}")
RAW = re.compile(rb":([0-7]{6}) ([0-7]{6}) [0-9a-f]{40} [0-9a-f]{40} ([AMD])")
MODES = {b"A": (b"000000", b"100644"),
         b"M": (b"100644", b"100644"),
         b"D": (b"100644", b"000000")}
SCRIPT_MODES = {b"A": (b"000000", b"100755"),
                b"M": (b"100755", b"100755"),
                b"D": (b"100755", b"000000")}


def doc_path(name):
    path = PurePosixPath(name)
    return name in {"README.md", "Examples/iOS/README.md", "Examples/Android/README.md"} or (
        not path.is_absolute() and len(path.parts) > 1 and path.parts[0] == "docs"
        and path.suffix == ".md" and ".." not in path.parts)


def scope_for_raw_diff(diff):
    # No renames: Git reports both the old and new paths as separate changes.
    # Raw mode detects symlinks/gitlinks even if named like Markdown files.
    fields = diff.split(b"\0")
    if fields[-1:] != [b""] or len(fields) < 3 or len(fields) % 2 != 1:
        return FULL
    scope = DOCS
    try:
        for header, path in zip(fields[::2], fields[1::2]):
            match = RAW.fullmatch(header)
            if not match:
                return FULL
            old, new, status = match.groups()
            name = path.decode("utf-8")
            if name in AUTOMATION_PATHS:
                # Existing release helpers can be executable regular files.
                # Mode changes, symlinks and gitlinks still fail closed.
                if ((old, new) != MODES[status] and
                    not (name.startswith("tools/") and (old, new) == SCRIPT_MODES[status])):
                    return FULL
                scope = AUTOMATION
            elif (old, new) != MODES[status] or not doc_path(name):
                return FULL
    except UnicodeError:
        return FULL
    return scope


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL)


def change_scope(repo, event, base, head):
    if event not in {"pull_request", "push"}:
        return FULL
    if not all(SHA.fullmatch(value or "") and value != "0" * 40 for value in (base, head)):
        return FULL
    try:
        if any(git(repo, "cat-file", "-t", sha).strip() != b"commit" for sha in (base, head)):
            return FULL
        if event == "pull_request":
            # Compare the actual PR contribution against its merge base.
            bases = git(repo, "merge-base", "--all", base, head).splitlines()
            if len(bases) != 1:
                return FULL
            start = bases[0].decode("ascii")
        else:
            # New or force-pushed history is not a documentation-only signal.
            git(repo, "merge-base", "--is-ancestor", base, head)
            start = base
        diff = git(repo, "diff", "--raw", "-z", "--no-renames", "--no-abbrev",
                   "--no-ext-diff", "--ignore-submodules=none", start, head, "--")
        return scope_for_raw_diff(diff)
    except (OSError, subprocess.CalledProcessError, UnicodeError):
        return FULL


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=".")
    parser.add_argument("--event", required=True)
    parser.add_argument("--base", default="")
    parser.add_argument("--head", default="")
    args = parser.parse_args()
    print(change_scope(args.repo, args.event, args.base, args.head))


if __name__ == "__main__":
    main()
