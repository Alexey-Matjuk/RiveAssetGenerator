#!/usr/bin/env python3
"""Verify the pinned, unmodified official Runtime and generated type labels."""

import argparse
from pathlib import Path
import re
import subprocess

PIN = "bf865e6df4cf57789504a84566627314322e210a"
REPO = Path(__file__).resolve().parents[1]
NATIVE = REPO / "Sources/RiveRuntimeC"
UPSTREAM = NATIVE / "Runtime"
LABELS = NATIVE / "ViewModelPropertyNames.inc"


def git(*args, cwd=UPSTREAM):
    return subprocess.check_output(["git", "-C", str(cwd), *args])


def labels_text():
    lines = ["// Generated name labels from the pinned official runtime headers."]
    for header in sorted((UPSTREAM / "include/rive/generated/viewmodel").glob("viewmodel_property*_base.hpp")):
        source = header.read_text()
        name = re.search(r"class\s+(\w+)Base\s*:", source)
        key = re.search(r"typeKey\s*=\s*(\d+)", source)
        if name and key:
            lines.append(f'case {key[1]}: return "{name[1]}";')
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sync-labels", action="store_true", help="regenerate property type names from official headers")
    args = parser.parse_args()
    gitlink = git("ls-files", "--stage", "Sources/RiveRuntimeC/Runtime", cwd=REPO).decode().strip().split()
    if gitlink[:2] != ["160000", PIN]:
        raise SystemExit("Unexpected Rive Runtime gitlink")
    if not (UPSTREAM / ".git").exists() or git("rev-parse", "HEAD").decode().strip() != PIN:
        raise SystemExit(f"Initialize the pinned Rive Runtime submodule ({PIN})")
    if git("status", "--porcelain", "--untracked-files=all").strip():
        raise SystemExit("The official Rive Runtime submodule must remain unmodified")
    labels = labels_text()
    if args.sync_labels:
        LABELS.write_text(labels)
    elif LABELS.read_text() != labels:
        raise SystemExit("Rive view-model property labels are stale")
    print(f"Verified unmodified Rive submodule {PIN} and official property labels")


if __name__ == "__main__":
    main()
