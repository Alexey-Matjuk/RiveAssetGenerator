#!/usr/bin/env python3
"""Optional compiler CAS for non-publishing native CI only.

Swift 6.4's default build backend forwards C++ flags to Clang. Probe that
exact toolchain/SDK/configuration before using the CAS; never require caching.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import subprocess
import tempfile
import time

CAP = 1536 * 1024 * 1024
SCHEMA = "rive-cxx-cas-v1"
REPO = Path(__file__).resolve().parents[1]
HOSTS = ("macos-aarch64", "macos-x86_64", "linux-x86_64")


def flags(cas):
    # Each -Xcxx forwards exactly one token. The cache is confined to cas.
    return ["-Xcxx", "-fdepscan=inline", "-Xcxx", "-Xclang", "-Xcxx", "-fcas-path",
            "-Xcxx", "-Xclang", "-Xcxx", str(cas), "-Xcxx", "-Xclang", "-Xcxx",
            "-fcache-compile-job", "-Xcxx", "-Rcompile-job-cache"]


def env_for_cache(cas=None):
    env = dict(os.environ)
    env.pop("LLVM_CACHE_CAS_PATH", None)
    if cas is not None:
        env["LLVM_CACHE_CAS_PATH"] = str(cas)
    return env


def capture(*command):
    return subprocess.check_output(command, stderr=subprocess.STDOUT, timeout=30)


def cache_key(host, config, sdk, sdk_checksum, repo=REPO):
    # Git tree entries cover the Runtime gitlink, bridge, headers, overlay and
    # build settings, but not unrelated Swift source changes.
    source = capture("git", "-C", str(repo), "ls-tree", "-r", "HEAD",
                     "Package.swift", "Sources/RiveRuntimeC")
    if not re.search(rb"^160000 commit [0-9a-f]{40}\tSources/RiveRuntimeC/Runtime$", source, re.M):
        raise ValueError("Missing pinned Rive Runtime gitlink")
    toolchain = [capture("swift", "--version"), capture("swiftc", "-print-target-info"),
                 capture("clang", "--version")]
    if platform.system() == "Darwin":
        for option in ("--show-sdk-path", "--show-sdk-version", "--show-sdk-build-version"):
            toolchain.append(capture("xcrun", "--sdk", "macosx", option))
        toolchain.append(capture("xcrun", "--sdk", "macosx", "clang", "--version"))
        toolchain.append(capture("xcodebuild", "-version"))
    if sdk:
        if not re.fullmatch(r"[0-9a-f]{64}", sdk_checksum):
            raise ValueError("Static SDK requires its exact archive checksum")
        toolchain.append(capture("swift", "sdk", "list"))
    fingerprint = hashlib.sha256()
    for part in [SCHEMA.encode(), host.encode(), config.encode(), platform.platform().encode(),
                 os.environ.get("ImageOS", "").encode(), os.environ.get("ImageVersion", "").encode(),
                 sdk.encode(), sdk_checksum.encode(), json.dumps(flags("<cas>")).encode(),
                 Path(__file__).read_bytes(), source, *toolchain]:
        fingerprint.update(len(part).to_bytes(8, "big"))
        fingerprint.update(part)
    return f"{SCHEMA}-{host}-{config}-{fingerprint.hexdigest()}"


def cache_counts(output):
    return output.count("compile job cache hit for"), output.count("compile job cache miss for")


def probe(config, sdk):
    # Use a separate disposable cache, never a restored repository cache. A
    # real fresh SwiftPM build must miss, and a second fresh build must hit.
    with tempfile.TemporaryDirectory(prefix="rive-cas-probe-") as tmp:
        root = Path(tmp)
        package = root / "Package"
        source = package / "Sources/CProbe"
        (source / "include").mkdir(parents=True)
        (package / "Sources/Probe").mkdir()
        (source / "include/CProbe.h").write_text("#ifdef __cplusplus\nextern \"C\" {\n#endif\nint probe(void);\n#ifdef __cplusplus\n}\n#endif\n")
        (source / "probe.cpp").write_text('#include <array>\n#include <numeric>\nextern "C" int probe() { std::array<int,3> v{10,20,12}; return std::accumulate(v.begin(),v.end(),0); }\n')
        (package / "Sources/Probe/main.swift").write_text('import CProbe\nprecondition(probe() == 42)\nprint("CAS probe PASS")\n')
        (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "CASProbe", targets: [.target(name: "CProbe", publicHeadersPath: "include"), .executableTarget(name: "Probe", dependencies: ["CProbe"])], cxxLanguageStandard: .cxx17)
''')
        cas = root / "cas"
        cas.mkdir()
        command = ["swift", "run", "--package-path", str(package), "--disable-netrc", "-c", config]
        if platform.system() == "Darwin":
            command.append("--disable-keychain")
        if sdk:
            command += ["--swift-sdk", sdk]
        for index in (1, 2):
            result = subprocess.run(command + ["--scratch-path", str(root / f"build-{index}")] + flags(cas) + ["Probe"],
                                    env=env_for_cache(cas), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=120)
            hits, misses = cache_counts(result.stdout)
            print(f"CAS feature probe {config} round {index}: hits={hits} misses={misses} exit={result.returncode}")
            if result.returncode or "CAS probe PASS" not in result.stdout or (misses == 0 if index == 1 else hits == 0):
                print("\n".join(result.stdout.splitlines()[-18:]))
                return False
        return True


def output(**values):
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as stream:
            for key, value in values.items():
                stream.write(f"{key}={value}\n")
    else:
        print(json.dumps(values, sort_keys=True))


def prepare(args):
    try:
        key = cache_key(args.host, args.config, args.sdk, args.sdk_checksum)
        if not probe(args.config, args.sdk):
            raise ValueError("Compiler CAS probe did not demonstrate a warm hit")
        args.cas.mkdir(parents=True, exist_ok=True)
        output(enabled="true", key=key)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Compiler CAS unavailable; using ordinary compilation ({type(error).__name__})")
        output(enabled="false", key="")


def execute(command, cas=None):
    started = time.monotonic()
    hits = misses = 0
    with subprocess.Popen(command + (flags(cas) if cas is not None else []), env=env_for_cache(cas),
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace") as process:
        for line in process.stdout:
            row_hits, row_misses = cache_counts(line)
            hits += row_hits
            misses += row_misses
            # Keep actual diagnostics; replace thousands of routine cache
            # remarks with a summary, including any compiler failure output.
            if not (row_hits or row_misses):
                print(line, end="", flush=True)
        result = process.wait()
    print(f"Compiler CAS {'enabled' if cas is not None else 'off'}: hits={hits} misses={misses} "
          f"elapsed={time.monotonic() - started:.2f}s exit={result}", flush=True)
    return result


def run(args):
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        raise ValueError("Missing build command")
    # Root Swift builds get an explicit separate scratch path on fallback.
    # The resource smoke script allocates its own fresh package/build each run.
    use_cache = args.enabled == "true" and not args.disabled.exists()
    selected = args.scratch if use_cache else (Path(str(args.scratch) + "-uncached") if args.scratch else None)
    result = execute(command + (["--scratch-path", str(selected)] if selected else []), args.cas if use_cache else None)
    if result and use_cache:
        print("Cached validation failed; retrying once without cache in a fresh build.", flush=True)
        args.disabled.touch()
        selected = Path(str(args.scratch) + "-uncached") if args.scratch else None
        result = execute(command + (["--scratch-path", str(selected)] if selected else []))
    if result == 0 and args.result:
        args.result.write_text(str(selected) + "\n")
    return result


def cache_size(cas):
    if cas.is_symlink() or not cas.is_dir():
        return 0
    total = 0
    def fail_walk(error):
        raise error

    for root, dirs, files in os.walk(cas, followlinks=False, onerror=fail_walk):
        if any((Path(root) / name).is_symlink() for name in dirs):
            raise ValueError("Unexpected link in compiler CAS")
        for name in files:
            info = (Path(root) / name).lstat()
            if not stat.S_ISREG(info.st_mode):
                raise ValueError("Unexpected non-regular compiler CAS entry")
            total += info.st_size
            if total > CAP:
                return total
    return total


def eligibility(args):
    try:
        size = cache_size(args.cas)
        allowed = args.enabled == "true" and not args.disabled.exists() and 0 < size <= CAP
        print(f"Compiler CAS size={size} bytes, cap={CAP}, save={allowed}")
    except (OSError, ValueError):
        allowed = False
        print("Compiler CAS could not be safely measured; not saving")
    output(save="true" if allowed else "false")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)
    setup = sub.add_parser("prepare")
    setup.add_argument("--host", choices=HOSTS, required=True)
    setup.add_argument("--config", choices=("debug", "release"), required=True)
    setup.add_argument("--sdk", default="")
    setup.add_argument("--sdk-checksum", default="")
    setup.add_argument("--cas", type=Path, required=True)
    for name in ("run", "eligible"):
        child = sub.add_parser(name)
        child.add_argument("--enabled", choices=("true", "false"), required=True)
        child.add_argument("--cas", type=Path, required=True)
        child.add_argument("--disabled", type=Path, required=True)
        if name == "run":
            child.add_argument("--scratch", type=Path)
            child.add_argument("--result", type=Path)
            child.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.mode == "prepare":
        prepare(args)
    elif args.mode == "eligible":
        eligibility(args)
    else:
        raise SystemExit(run(args))


if __name__ == "__main__":
    main()
