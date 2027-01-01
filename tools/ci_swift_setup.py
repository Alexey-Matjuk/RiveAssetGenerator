#!/usr/bin/env python3
"""Run the pinned setup-swift action with a bounded, download-only retry.

Run attempts as separate Actions steps so the runner applies the upstream
action's GITHUB_PATH/GITHUB_ENV updates normally. Never retry a signature,
checksum, installation, unexpected error, or test failure.
"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess

ACTION_COMMIT = "364295d9c23900ce04d4e5cc708387921b4e50f9"
ACTION_SHA256 = "58b0ff386ff216122528e110d56d0f500fb5cf6f11944e7fe7293ac357b51a52"
ACTION_URL = f"https://raw.githubusercontent.com/swift-actions/setup-swift/{ACTION_COMMIT}/dist/index.js"
# Setup action invokes Swiftly install. Restrict to lines from the actual
# requested toolchain transfer, not arbitrary process/network failures.
TRANSFER_ERRORS = re.compile(
    r"(?im)^\s*(?:Error:\s*)?(?:POSIXErrorCode\(rawValue: (?:54|60|104|110)\):\s*"
    r"(?:Connection reset by peer|Operation timed out|Connection timed out)|"
    r"(?:NSURLErrorDomain\s+Code=-(?:1001|1005)\b[^\n]*|"
    r"(?:The network connection was lost\.?|The request timed out\.?)))\s*$"
)
SECURITY_OR_INSTALL_ERROR = re.compile(
    r"(?im)(?:bad signature|invalid signature|signature verification failed|"
    r"could not verify signature|unable to verify signature|no public key|"
    r"checksum (?:mismatch|failed|does not match)|hash mismatch|"
    r"certificate (?:verify failed|verification failed|expired|is not trusted)|"
    r"SSL certificate problem|TLS handshake failed|permission denied|"
    r"no space left|unauthorized|forbidden|installation failed|"
    r"failed to extract|installer:.*failed|failed to setup requested Swift version|"
    r"\b(?:401|403|404)\s+(?:Unauthorized|Forbidden|Not Found))"
)
VERSION_RE = re.compile(r"(?m)\bSwift version (\d+\.\d+\.\d+)(?=\s|$)")


def retryable_download(log, version):
    """Return True only for a positively identified Swiftly download reset/timeout."""
    if SECURITY_OR_INSTALL_ERROR.search(log):
        return False
    marker = re.compile(rf"(?m)^\s*Downloading Swift {re.escape(version)}\s*$")
    started = list(marker.finditer(log))
    if not started:
        return False
    tail = log[started[-1].end():]
    failure = TRANSFER_ERRORS.search(tail)
    if not failure:
        return False
    # A successful download followed by a different operation failing is
    # not a transfer failure. Swiftly reports these stages separately.
    before = tail[:failure.start()]
    return not re.search(r"(?im)^\s*(?:100%: Downloaded|Verifying|Extracting|Installing to|"
                         r"Running post-install script|Installation complete)", before)


def verify_action(path):
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != ACTION_SHA256:
        raise RuntimeError(f"Pinned setup-swift distribution checksum mismatch: {actual}")


def fetch_action(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    # curl's automatic retry is restricted to its documented transient
    # transfer errors/statuses (not --retry-all-errors). Content is verified
    # before Node executes any bytes.
    subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                    "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "2", "--retry-connrefused", "--retry-delay", "2",
                    "--connect-timeout", "20", "--max-time", "120",
                    "--output", str(path), ACTION_URL], check=True)
    verify_action(path)


def action_output(name, value):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"{name}={value}\n")


def run_attempt(path, version, attempt):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise RuntimeError("Swift version must be an exact x.y.z release")
    if attempt == 1:
        fetch_action(path)
    # Verify again on retry; never execute a modified action file.
    verify_action(path)
    env = dict(os.environ)
    env["INPUT_SWIFT-VERSION"] = version
    env["INPUT_SKIP-VERIFY-SIGNATURE"] = "false"
    if attempt == 2:
        # The first invocation may have initialized a partially downloaded
        # Swiftly home. Let the pinned action allocate a fresh temporary home.
        env.pop("SWIFTLY_HOME_DIR", None)
        env.pop("SWIFTLY_BIN_DIR", None)
    process = subprocess.Popen(["node", str(path)], env=env, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    lines = []
    assert process.stdout is not None
    for line in process.stdout:
        print(line, end="", flush=True)
        lines.append(line)
    status = process.wait()
    if status == 0:
        action_output("retry", "false")
        return 0
    if attempt == 1 and retryable_download("".join(lines), version):
        print("::warning title=Swift toolchain download interrupted::Retrying the pinned Swift download once; signature verification remains enabled.")
        action_output("retry", "true")
        return 0
    if attempt == 2 and retryable_download("".join(lines), version):
        # A verified second interruption is still a failed required step.
        action_output("transfer_interruption", "true")
    print("::error title=Swift toolchain setup failed::No further retry; inspect setup-swift output.")
    return status if status > 0 else 1


def verify_version(output, expected):
    matches = VERSION_RE.findall(output)
    return matches == [expected]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--attempt", type=int, choices=(1, 2))
    parser.add_argument("--action", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.verify:
        output = subprocess.check_output(["swift", "--version"], text=True)
        print(output, end="")
        if not verify_version(output, args.version):
            raise SystemExit(f"Wrong Swift toolchain: expected exact {args.version}")
        return
    if args.attempt is None or args.action is None:
        parser.error("--attempt and --action are required")
    raise SystemExit(run_attempt(args.action, args.version, args.attempt))


if __name__ == "__main__":
    main()
