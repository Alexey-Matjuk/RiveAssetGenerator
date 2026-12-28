#!/usr/bin/env python3
"""Verify the exact upstream gitlink and regenerate only the safety overlay.

No network is used. The ordinary Git/SwiftPM checkout resolves the submodule.
The upstream source is never modified or copied during a build.
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

PIN = "bf865e6df4cf57789504a84566627314322e210a"
REPO = Path(__file__).resolve().parents[1]
NATIVE = REPO / "Sources/RiveRuntimeC"
UPSTREAM = NATIVE / "Runtime"
OVERLAY = NATIVE / "Overlay"
PATCH = REPO / "tools/rive-metadata-safety.patch"
LABELS = NATIVE / "ViewModelPropertyNames.inc"
FILES = {
    "include/rive/importers/runtime_object_reader.hpp": "include/rive/importers/runtime_object_reader.hpp",
    "include/rive/runtime_header.hpp": "include/rive/runtime_header.hpp",
    "src/importers/runtime_object_reader.cpp": "src/runtime_object_reader.cpp",
}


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
    parser.add_argument("--sync-overlay", action="store_true", help="explicitly regenerate just the reviewed overlay files and labels")
    args = parser.parse_args()
    gitlink = git("ls-files", "--stage", "Sources/RiveRuntimeC/Runtime", cwd=REPO).decode().strip().split()
    if gitlink[:2] != ["160000", PIN]:
        raise SystemExit("Unexpected Rive Runtime gitlink")
    if not (UPSTREAM / ".git").exists() or git("rev-parse", "HEAD").decode().strip() != PIN:
        raise SystemExit(f"Initialize the pinned Rive Runtime submodule ({PIN})")
    if git("status", "--porcelain", "--untracked-files=all").strip():
        raise SystemExit("The official Rive Runtime submodule must remain unmodified")
    with tempfile.TemporaryDirectory(prefix="rive-overlay-") as tmp:
        original = Path(tmp)
        for name in FILES:
            target = original / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(git("show", f"{PIN}:{name}"))
        subprocess.run(["patch", "--batch", "--forward", "-p1", "-i", str(PATCH)], cwd=original, check=True)
        expected = set(FILES.values())
        actual = {p.relative_to(OVERLAY).as_posix() for p in OVERLAY.rglob("*") if p.is_file()}
        if actual != expected:
            raise SystemExit("Unexpected overlay files")
        for name, path in FILES.items():
            content = (original / name).read_bytes()
            if args.sync_overlay:
                (OVERLAY / path).write_bytes(content)
            elif (OVERLAY / path).read_bytes() != content:
                raise SystemExit(f"Rive overlay differs from reviewed patch: {path}")
    labels = labels_text()
    if args.sync_overlay:
        LABELS.write_text(labels)
    elif LABELS.read_text() != labels:
        raise SystemExit("Rive view-model property labels are stale")
    print(f"Verified unmodified Rive submodule {PIN} and three-file metadata safety overlay")


if __name__ == "__main__":
    main()
