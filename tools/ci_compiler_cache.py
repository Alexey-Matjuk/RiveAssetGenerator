#!/usr/bin/env python3
"""Bounded C/C++ object cache for non-publishing native CI.

Use ccache around the pinned toolchain's Clang instead of storing Clang's
large CAS dependency graph. SwiftPM still performs normal dependency
resolution, compiles Swift sources, and links/tests the fresh executable.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time

CAP = 1536 * 1024 * 1024
MAX_SIZE = "1G"
SCHEMA = "rive-cxx-objects-v2"
REPO = Path(__file__).resolve().parents[1]
HOSTS = ("macos-aarch64", "linux-x86_64")
# Index output is not a compilation product needed by CI; disabling it makes
# compiler caching safe. Keep debug information, with a canonical debug cwd.
# SwiftBuild does not send Clang compilations through CC in the hosted
# toolchains. The native build backend explicitly uses the toolchain CC.
BUILD_FLAGS = ["--build-system", "native", "--disable-index-store", "-Xcxx", "-fdebug-compilation-dir=."]


def capture(*command, env=None):
    return subprocess.check_output(command, stderr=subprocess.STDOUT, timeout=30, env=env)


def toolchain_clang():
    # swift/swiftc may be Swiftly shims; the reported resource path identifies
    # the actual selected toolchain, including the native Clang on Linux.
    info = json.loads(capture("swiftc", "-print-target-info"))
    clang = Path(info["paths"]["runtimeResourcePath"]).parents[1] / "bin" / "clang"
    if not clang.is_file() or not os.access(clang, os.X_OK):
        raise ValueError("Selected Swift toolchain has no executable Clang")
    return clang


def platform_identity():
    # Hosted Linux runners can use different cloud VMs and kernel builds
    # for the *same* runner image. The kernel release is not a C/C++ compile
    # input for our user-space runtime. Keep OS ABI, distribution, machine,
    # exact image, compiler, SDK, build recipe and ccache's content checks.
    if platform.system() != "Linux":
        return platform.platform()
    distro = platform.freedesktop_os_release()
    libc, version = platform.libc_ver()
    values = ("Linux", platform.machine(), distro.get("ID"), distro.get("VERSION_ID"), libc, version)
    if not all(values):
        raise ValueError("Missing Linux distribution or libc ABI identity")
    return json.dumps(values, separators=(",", ":"))


def cache_key(host, config, sdk, sdk_checksum, clang, repo=REPO):
    # The Runtime commit and the compilation recipe are stable across unrelated
    # generator changes. ccache itself hashes individual compiler inputs.
    source = capture("git", "-C", str(repo), "ls-tree", "HEAD",
                     "Package.swift", "Sources/RiveRuntimeC/Runtime")
    if not re.search(rb"^160000 commit [0-9a-f]{40}\tSources/RiveRuntimeC/Runtime$", source, re.M):
        raise ValueError("Missing pinned Rive Runtime gitlink")
    toolchain = [capture("swift", "--version"), capture("swiftc", "-print-target-info"),
                 capture(str(clang), "--version"), capture("ccache", "--version")]
    if platform.system() == "Darwin":
        for option in ("--show-sdk-path", "--show-sdk-version", "--show-sdk-build-version"):
            toolchain.append(capture("xcrun", "--sdk", "macosx", option))
        toolchain.append(capture("xcodebuild", "-version"))
    if sdk:
        if not re.fullmatch(r"[0-9a-f]{64}", sdk_checksum):
            raise ValueError("Static SDK requires its exact archive checksum")
        toolchain.append(capture("swift", "sdk", "list"))
    fingerprint = hashlib.sha256()
    for part in [SCHEMA.encode(), host.encode(), config.encode(), platform_identity().encode(),
                 os.environ.get("ImageOS", "").encode(), os.environ.get("ImageVersion", "").encode(),
                 sdk.encode(), sdk_checksum.encode(), json.dumps(BUILD_FLAGS).encode(),
                 Path(__file__).read_bytes(), source, *toolchain]:
        fingerprint.update(len(part).to_bytes(8, "big"))
        fingerprint.update(part)
    return f"{SCHEMA}-{host}-{config}-{fingerprint.hexdigest()}"


def wrapper_for(clang, directory):
    ccache = shutil.which("ccache")
    if ccache is None:
        raise ValueError("ccache is unavailable")
    wrapper = directory / "clang"
    wrapper.write_text(f"#!/bin/sh\nexec {shlex.quote(ccache)} {shlex.quote(str(clang))} \"$@\"\n")
    wrapper.chmod(0o700)
    return wrapper


def env_for_cache(cache=None, wrapper=None):
    env = dict(os.environ)
    # Do not let an old CAS or developer ccache configuration affect CI.
    env.pop("LLVM_CACHE_CAS_PATH", None)
    if cache is not None:
        for key in tuple(env):
            if key.startswith("CCACHE_"):
                env.pop(key)
        env.update(CC=str(wrapper), CXX=str(wrapper),
                   CCACHE_DIR=str(cache), CCACHE_CONFIGPATH="/dev/null",
                   CCACHE_MAXSIZE=MAX_SIZE, CCACHE_COMPILERCHECK="content",
                   CCACHE_COMPRESS="true")
    return env


def cache_counts(env):
    values = {}
    for line in capture("ccache", "--print-stats", env=env).decode().splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].isdigit():
            values[parts[0]] = int(parts[1])
    return (values.get("direct_cache_hit", 0) + values.get("preprocessed_cache_hit", 0),
            values.get("cache_miss", 0))


def probe(config, sdk, clang):
    # Independent, disposable probe. Never claim support until a fresh build
    # actually misses then a second fresh build actually hits compiler output.
    with tempfile.TemporaryDirectory(prefix="rive-object-probe-") as tmp:
        root = Path(tmp)
        package = root / "Package"
        source = package / "Sources/CProbe"
        (source / "include").mkdir(parents=True)
        (package / "Sources/Probe").mkdir()
        (source / "include/CProbe.h").write_text("#ifdef __cplusplus\nextern \"C\" {\n#endif\nint probe(void);\n#ifdef __cplusplus\n}\n#endif\n")
        (source / "probe.cpp").write_text('#include <array>\n#include <numeric>\nextern "C" int probe() { std::array<int,3> v{10,20,12}; return std::accumulate(v.begin(),v.end(),0); }\n')
        (package / "Sources/Probe/main.swift").write_text('import CProbe\nguard probe() == 42 else { fatalError("Object cache probe produced the wrong value") }\nprint("Object cache probe PASS")\n')
        (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "CacheProbe", targets: [.target(name: "CProbe", publicHeadersPath: "include"), .executableTarget(name: "Probe", dependencies: ["CProbe"])], cxxLanguageStandard: .cxx17)
''')
        cache = root / "cache"
        cache.mkdir()
        env = env_for_cache(cache, wrapper_for(clang, root))
        command = ["swift", "run", "--package-path", str(package), "--disable-netrc", "-c", config]
        if platform.system() == "Darwin":
            command.append("--disable-keychain")
        if sdk:
            command += ["--swift-sdk", sdk]
        for index in (1, 2):
            capture("ccache", "--zero-stats", env=env)
            result = subprocess.run(command + ["--scratch-path", str(root / f"build-{index}")] + BUILD_FLAGS + ["--verbose", "Probe"],
                                    cwd=package, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=120)
            hits, misses = cache_counts(env)
            print(f"Object cache probe {config} round {index}: hits={hits} misses={misses} exit={result.returncode}")
            if result.returncode or "Object cache probe PASS" not in result.stdout or (misses == 0 if index == 1 else hits == 0):
                print("\n".join(result.stdout.splitlines()[-30:]))
                print(capture("ccache", "--show-stats", "--verbose", env=env).decode())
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
        clang = toolchain_clang()
        key = cache_key(args.host, args.config, args.sdk, args.sdk_checksum, clang)
        print(f"Compiler cache identity: host={args.host}; config={args.config}; "
              f"platform={platform_identity()}; image={os.environ.get('ImageOS', '')}/"
              f"{os.environ.get('ImageVersion', '')}; key={key}")
        if not probe(args.config, args.sdk, clang):
            raise ValueError("Compiler object-cache probe did not demonstrate a warm hit")
        args.cache.mkdir(parents=True, exist_ok=True)
        output(enabled="true", key=key)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"Compiler object cache unavailable; using ordinary compilation ({type(error).__name__}: {error})")
        output(enabled="false", key="")


# Match the Swift frontend's source-located timing diagnostics, not arbitrary
# compiler/tool failures. See debug_long_function_body, debug_long_closure_body
# and debug_long_expression in Swift's DiagnosticsSema.def.
SWIFT_SOURCE_LOCATION = rb"(?:/|(?:Sources|Tests|Plugins)/)[^\r\n]+\.swift:\d+:\d+"
SWIFT_TIMING_ERROR = re.compile(
    rb"^\s*(?:" + SWIFT_SOURCE_LOCATION + rb": error: |error: " + SWIFT_SOURCE_LOCATION + rb" )"
    rb"[^\r\n]+ took \d+ms to type-check \(limit: 150ms\)\s*$"
)
ANSI_ESCAPE = re.compile(rb"\x1b\[[0-9;]*m")


class SwiftTimingFailure(Exception):
    def __init__(self, returncode):
        self.returncode = returncode


def call_cached_build(command, env):
    if env.get("RIVE_CI_SWIFT_WARNINGS_AS_ERRORS") != "1":
        return subprocess.call(command, env=env)

    # Tee the original bytes immediately to the CI log. Do not buffer the whole
    # build, hide diagnostics, or replace the actual compiler's exit status.
    timing_error = False
    sys.stdout.flush()
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as process:
        for line in process.stdout:
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
            if SWIFT_TIMING_ERROR.search(ANSI_ESCAPE.sub(b"", line)):
                timing_error = True
        result = process.wait()
    if result and timing_error:
        raise SwiftTimingFailure(result)
    return result


def execute(command, cache=None):
    started = time.monotonic()
    hits = misses = 0
    if cache is not None:
        with tempfile.TemporaryDirectory(prefix="rive-cc-wrapper-") as tmp:
            env = env_for_cache(cache, wrapper_for(toolchain_clang(), Path(tmp)))
            capture("ccache", "--zero-stats", env=env)
            result = call_cached_build(command + BUILD_FLAGS, env)
            hits, misses = cache_counts(env)
    else:
        result = subprocess.call(command, env=env_for_cache())
    print(f"Compiler object cache {'enabled' if cache is not None else 'off'}: hits={hits} misses={misses} "
          f"elapsed={time.monotonic() - started:.2f}s exit={result}", flush=True)
    return result


def run(args):
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        raise ValueError("Missing build command")
    use_cache = args.enabled == "true" and not args.disabled.exists()
    selected = args.scratch if use_cache else (Path(str(args.scratch) + "-uncached") if args.scratch else None)
    try:
        result = execute(command + (["--scratch-path", str(selected)] if selected else []), args.cache if use_cache else None)
    except SwiftTimingFailure as error:
        print("Swift frontend timing limit exceeded; preserving compiler failure without cache fallback.", flush=True)
        return error.returncode
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        if not use_cache:
            raise
        print(f"Object cache tool failed: {error}", flush=True)
        result = 1
    if result and use_cache:
        print("Cached validation failed; retrying once without cache in a fresh build.", flush=True)
        args.disabled.touch()
        selected = Path(str(args.scratch) + "-uncached") if args.scratch else None
        result = execute(command + (["--scratch-path", str(selected)] if selected else []))
    if result == 0 and args.result:
        args.result.write_text(str(selected) + "\n")
    return result


def cache_size(cache):
    if cache.is_symlink() or not cache.is_dir():
        return 0
    total = 0
    def fail_walk(error):
        raise error
    for root, dirs, files in os.walk(cache, followlinks=False, onerror=fail_walk):
        if any((Path(root) / name).is_symlink() for name in dirs):
            raise ValueError("Unexpected link in compiler cache")
        for name in files:
            info = (Path(root) / name).lstat()
            if not stat.S_ISREG(info.st_mode):
                raise ValueError("Unexpected non-regular compiler cache entry")
            total += info.st_size
            if total > CAP:
                return total
    return total


def eligibility(args):
    try:
        size = cache_size(args.cache)
        allowed = args.enabled == "true" and not args.disabled.exists() and 0 < size <= CAP
        print(f"Compiler object cache size={size} bytes, cap={CAP}, save={allowed}")
    except (OSError, ValueError):
        allowed = False
        print("Compiler object cache could not be safely measured; not saving")
    output(save="true" if allowed else "false")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)
    setup = sub.add_parser("prepare")
    setup.add_argument("--host", choices=HOSTS, required=True)
    setup.add_argument("--config", choices=("debug", "release"), required=True)
    setup.add_argument("--sdk", default="")
    setup.add_argument("--sdk-checksum", default="")
    setup.add_argument("--cache", type=Path, required=True)
    for name in ("run", "eligible"):
        child = sub.add_parser(name)
        child.add_argument("--enabled", choices=("true", "false"), required=True)
        child.add_argument("--cache", type=Path, required=True)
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
