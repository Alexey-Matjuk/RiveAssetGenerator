#!/usr/bin/env python3
"""Report CI conclusion accurately; only complete selected validation passes."""
import argparse
import json
import os

from ci_change_scope import ANDROID, APPLE, AUTOMATION, DOCS, FULL


def required_matrix(scope, event):
    # Independently state the required host plan. Do not validate a computed
    # matrix by asking the same planning function which produced it.
    mac = {"runner": "macos-26", "host": "macos-aarch64"}
    linux = {"runner": "ubuntu-24.04", "host": "linux-x86_64"}
    intel = {"runner": "macos-26-intel", "host": "macos-x86_64"}
    if event == "workflow_dispatch":
        return {"include": [mac, intel, linux]}
    return {"include": {DOCS: [], AUTOMATION: [], APPLE: [mac], ANDROID: [linux],
                        FULL: [mac, linux]}.get(scope, [mac, linux])}


def evaluate(classify, scope, native, matrix=None, event="pull_request"):
    if "cancelled" in (classify, native):
        return False, "cancelled", "Required validation was cancelled or superseded; no passing result."
    if classify != "success":
        return False, "failed", f"Change classification did not succeed ({classify})."
    if scope not in {DOCS, AUTOMATION, APPLE, ANDROID, FULL}:
        return False, "incomplete", "Change classification did not return a recognized scope."
    if event not in {"pull_request", "push", "workflow_dispatch"}:
        return False, "incomplete", "Unexpected validation event."
    if event == "workflow_dispatch" and scope != FULL:
        return False, "incomplete", "Manual validation must select every native host."
    expected = required_matrix(scope, event)
    # The aggregate matrix result is sufficient only if the exact planned
    # runner/host entries were selected. Missing or extra hosts are not green.
    if matrix != expected:
        return False, "incomplete", "Selected native host matrix does not match the required scope."
    if scope in {DOCS, AUTOMATION} and native == "skipped":
        return True, "passed", "Fast validation passed; native build not required."
    if scope in {APPLE, ANDROID, FULL} and native == "success":
        return True, "passed", "All selected native host validation passed."
    if native == "failure":
        return False, "failed", "Native validation failed; inspect the platform job summary and failed step."
    return False, "incomplete", "Required validation did not produce the expected result."


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--classify", required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--native", required=True)
    parser.add_argument("--matrix", required=True)
    parser.add_argument("--event", required=True)
    args = parser.parse_args()
    try:
        matrix = json.loads(args.matrix)
    except (ValueError, TypeError):
        matrix = None
    success, kind, detail = evaluate(args.classify, args.scope, args.native, matrix, args.event)
    print(f"CI result: {kind.upper()}: {detail}")
    print(f"Classification={args.classify}; scope={args.scope}; native={args.native}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as out:
            out.write(f"### CI: {kind.upper()}\n\n{detail}\n\n")
            out.write(f"Classification: {args.classify}; scope: {args.scope}; native: {args.native}.\n\n")
            if isinstance(matrix, dict) and matrix == required_matrix(args.scope, args.event):
                hosts = ", ".join(row["host"] for row in matrix["include"]) or "none"
                out.write(f"Selected hosts: {hosts}.\n\n")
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
