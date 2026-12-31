#!/usr/bin/env python3
"""Select Fast, Apple, Android, or both platform checks from a safe Git diff."""
import argparse
import json
from pathlib import PurePosixPath
import re
import subprocess

DOCS = "docs"
AUTOMATION = "automation"
APPLE = "apple"
ANDROID = "android"
FULL = "full"

# This small allowlist remains Fast. Code outside the explicitly owned
# platform trees below is shared or unknown and requires both platforms.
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
# Only directories with an unambiguous owner are eligible for routing.
# The Swift CLI, metadata reader, C++ runtime, Swift Core/plugin (also tested
# on Linux), Package.swift, and shared fixtures/build tooling are not here.
APPLE_PREFIXES = (
    "Sources/RiveAssetRuntime/",
    "Examples/iOS/BindingExampleAssets/",
    "Examples/iOS/RiveBindingExample/",
    "Examples/iOS/RiveBindingExampleUITests/",
    "Examples/iOS/RiveBindingExample.xcodeproj/",
)
APPLE_PATHS = frozenset({
    "Examples/iOS/.gitignore",
    "Tests/Smoke/apple-binding-channel.swift",
    "Tests/Smoke/apple-bindings.sh",
    "Tests/Smoke/apple-platforms.sh",
    "Tests/Smoke/apple-trigger-native.swift",
    "Tests/Smoke/ios-example.sh",
})
ANDROID_PREFIXES = (
    "android-libraries/",
    "gradle-plugin/",
    "Examples/Android/app/",
)
ANDROID_PATHS = frozenset({
    "Examples/Android/.gitignore",
    "Examples/Android/gradle.properties",
    "Examples/Android/settings.gradle.kts",
})
# Both Apple and Android host/resource smoke tests consume this generator.
SHARED_PATHS = frozenset({"gradle-plugin/smoke/fixture.py"})

APPLE_HOST = {"runner": "macos-26", "host": "macos-aarch64"}
INTEL_HOST = {"runner": "macos-26-intel", "host": "macos-x86_64"}
ANDROID_HOST = {"runner": "ubuntu-24.04", "host": "linux-x86_64"}


def validation_matrix(scope, event):
    if event not in {"pull_request", "push"}:
        return {"include": [APPLE_HOST, INTEL_HOST, ANDROID_HOST]}
    if scope in {DOCS, AUTOMATION}:
        return {"include": []}
    if scope == APPLE:
        return {"include": [APPLE_HOST]}
    if scope == ANDROID:
        return {"include": [ANDROID_HOST]}
    return {"include": [APPLE_HOST, ANDROID_HOST]}


def platform_path(name):
    if name in SHARED_PATHS:
        return FULL
    if name in APPLE_PATHS or name.startswith(APPLE_PREFIXES):
        return APPLE
    if name in ANDROID_PATHS or name.startswith(ANDROID_PREFIXES):
        return ANDROID
    return FULL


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
    scopes = set()
    try:
        for header, path in zip(fields[::2], fields[1::2]):
            match = RAW.fullmatch(header)
            if not match:
                return FULL
            old, new, status = match.groups()
            name = path.decode("utf-8")
            # Reject malformed/non-canonical names (Git itself cannot produce
            # these) instead of granting a narrower scope.
            path_parts = name.split("/")
            if any(part in {"", ".", ".."} for part in path_parts):
                return FULL
            if name in AUTOMATION_PATHS:
                # Existing release helpers can be executable regular files.
                # Mode changes, symlinks and gitlinks still fail closed.
                if ((old, new) != MODES[status] and
                    not (name.startswith("tools/") and (old, new) == SCRIPT_MODES[status])):
                    return FULL
                scopes.add(AUTOMATION)
            elif doc_path(name):
                if (old, new) != MODES[status]:
                    return FULL
                scopes.add(DOCS)
            else:
                # Normal executable scripts may stay executable; a type/mode
                # change, symlink, gitlink, or unknown path is shared/full.
                if (old, new) not in {MODES[status], SCRIPT_MODES[status]}:
                    return FULL
                scope = platform_path(name)
                if scope == FULL:
                    return FULL
                scopes.add(scope)
    except UnicodeError:
        return FULL
    scopes.discard(DOCS)
    if not scopes:
        return DOCS
    # Mixed Apple/Android or release administration + code requires both.
    return scopes.pop() if len(scopes) == 1 else FULL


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
    parser.add_argument("--matrix", choices=(DOCS, AUTOMATION, APPLE, ANDROID, FULL))
    args = parser.parse_args()
    if args.matrix is not None:
        print(json.dumps(validation_matrix(args.matrix, args.event), separators=(",", ":")))
    else:
        print(change_scope(args.repo, args.event, args.base, args.head))


if __name__ == "__main__":
    main()
