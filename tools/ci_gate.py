#!/usr/bin/env python3
"""Report CI conclusion accurately; only complete selected validation passes."""
import argparse
import json
import os
import re

from ci_change_scope import ANDROID, APPLE, AUTOMATION, DOCS, FULL

# The explicit order is part of the report, independent of completion order
# or the iteration order of GitHub's job result object.
LANES = (
    ("apple_debug", "Apple · Swift and iOS UI", "macos-aarch64"),
    ("apple_release", "Apple · Release host and Gradle", "macos-aarch64"),
    ("linux_debug", "Linux · Swift and SwiftPM", "linux-x86_64"),
    ("linux_release", "Linux · Release host and Android", "linux-x86_64"),
)
RESULTS = {"success", "failure", "cancelled", "skipped"}


def required_matrix(scope, event):
    # Independently state the required host plan. Do not validate a computed
    # matrix by asking the same planning function which produced it.
    mac = {"runner": "xcode-27", "host": "macos-aarch64"}
    linux = {"runner": "ubuntu-24.04", "host": "linux-x86_64"}
    if event == "workflow_dispatch":
        return {"include": [mac, linux]}
    return {"include": {DOCS: [], AUTOMATION: [], APPLE: [mac], ANDROID: [linux],
                        FULL: [mac, linux]}.get(scope, [mac, linux])}


def selected_lanes(scope, event):
    hosts = {row["host"] for row in required_matrix(scope, event)["include"]}
    return {key for key, _, host in LANES if host in hosts}


def lane_result(lanes, key):
    value = lanes.get(key) if isinstance(lanes, dict) else None
    return value if isinstance(value, str) and value in RESULTS else "unknown"


def evaluate(classify, scope, lanes, matrix=None, event="pull_request",
             base_ref="", head_ref="", reuse_run=""):
    values = [lane_result(lanes, key) for key, _, _ in LANES]
    if classify == "cancelled" or "cancelled" in values:
        return False, "cancelled", "Required validation was cancelled or superseded; no passing result."
    if classify != "success":
        return False, "failed", f"Change classification did not succeed ({classify})."
    if scope not in {DOCS, AUTOMATION, APPLE, ANDROID, FULL}:
        return False, "incomplete", "Change classification did not return a recognized scope."
    if event not in {"pull_request", "push", "workflow_dispatch"}:
        return False, "incomplete", "Unexpected validation event."
    full_required = event in {"push", "workflow_dispatch"} or (
        event == "pull_request" and base_ref == "main" and head_ref.startswith("release/"))
    if full_required and scope != FULL:
        return False, "incomplete", "Release, main push and manual validation require full scope."
    expected = required_matrix(scope, event)
    if matrix != expected:
        return False, "incomplete", "Selected native host matrix does not match the required scope."
    if not isinstance(lanes, dict) or set(lanes) != {key for key, _, _ in LANES}:
        return False, "incomplete", "Native job results are missing or unexpected."
    if reuse_run:
        if (event != "push" or scope != FULL or not re.fullmatch(r"[1-9][0-9]*", reuse_run) or
                any(value != "skipped" for value in values)):
            return False, "incomplete", "Unexpected release proof or native job result."
        return True, "reused", "The exact merged tree already passed full release CI."
    selected = selected_lanes(scope, event)
    if any(lane_result(lanes, key) == "failure" for key in selected):
        return False, "failed", "Native validation failed; inspect the platform job summary and failed step."
    # Each selected lane must succeed and every unselected lane must be skipped.
    # An aggregate result or a skipped job can never stand in for a missing lane.
    if any(lane_result(lanes, key) != ("success" if key in selected else "skipped")
           for key, _, _ in LANES):
        return False, "incomplete", "Required validation did not produce the expected result."
    if not selected:
        return True, "passed", "Fast validation passed; native build not required."
    return True, "passed", "All selected native host validation passed."


def lane_rows(lanes, scope, event):
    selected = selected_lanes(scope, event)
    return [(label, "required" if key in selected else "not required", lane_result(lanes, key))
            for key, label, _ in LANES]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--classify", required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--lanes", required=True)
    parser.add_argument("--matrix", required=True)
    parser.add_argument("--event", required=True)
    parser.add_argument("--base-ref", default="")
    parser.add_argument("--head-ref", default="")
    parser.add_argument("--reuse-run", default="")
    args = parser.parse_args()
    try:
        matrix = json.loads(args.matrix)
    except (ValueError, TypeError):
        matrix = None
    try:
        lanes = json.loads(args.lanes)
    except (ValueError, TypeError):
        lanes = None
    success, kind, detail = evaluate(args.classify, args.scope, lanes, matrix, args.event,
                                     args.base_ref, args.head_ref, args.reuse_run)
    print(f"CI result: {kind.upper()}: {detail}")
    native = ("reused" if kind == "reused" else
              ("skipped" if not selected_lanes(args.scope, args.event) else "success") if success else kind)
    print(f"Classification={args.classify}; scope={args.scope}; native={native}")
    rows = lane_rows(lanes, args.scope, args.event)
    if kind == "reused":
        rows = [(label, "previously passed", result) for label, _, result in rows]
        print(f"Verified release CI run: {args.reuse_run}")
    for label, requirement, result in rows:
        print(f"{label}: {result} ({requirement})")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as out:
            out.write(f"### CI: {kind.upper()}\n\n{detail}\n\n")
            out.write(f"Classification: {args.classify}; scope: {args.scope}; native: {native}.\n\n")
            if kind == "reused":
                server, repo = os.environ.get("GITHUB_SERVER_URL"), os.environ.get("GITHUB_REPOSITORY")
                if server and repo:
                    out.write(f"[Full release CI already passed]({server}/{repo}/actions/runs/{args.reuse_run}).\n\n")
            if isinstance(matrix, dict) and matrix == required_matrix(args.scope, args.event):
                hosts = ", ".join(row["host"] for row in matrix["include"]) or "none"
                label = "Previously validated hosts" if kind == "reused" else "Selected hosts"
                out.write(f"{label}: {hosts}.\n\n")
            out.write("| Validation lane | Selection | Result |\n| --- | --- | --- |\n")
            for label, requirement, result in rows:
                out.write(f"| {label} | {requirement} | {result} |\n")
            out.write("\n")
            server, repo, run = (os.environ.get(name) for name in
                                 ("GITHUB_SERVER_URL", "GITHUB_REPOSITORY", "GITHUB_RUN_ID"))
            if all((server, repo, run)):
                out.write(f"[Open workflow jobs, platform summaries, logs and artifacts]"
                          f"({server}/{repo}/actions/runs/{run}).\n")
    if not success:
        level = "notice" if kind == "cancelled" else "error"
        print(f"::{level} title=CI {kind}::{detail}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
