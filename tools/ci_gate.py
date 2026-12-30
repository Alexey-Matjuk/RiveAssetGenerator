#!/usr/bin/env python3
"""Report CI conclusion accurately; only complete required validation passes."""
import argparse
import os


def evaluate(classify, scope, native):
    if "cancelled" in (classify, native):
        # A skipped required job can count as successful on GitHub. Keep
        # incomplete validation non-green even if this was a superseded run.
        return False, "cancelled", "Required validation was cancelled or superseded; no passing result."
    if classify != "success":
        return False, "failed", f"Change classification did not succeed ({classify})."
    if (scope, native) in {("docs", "skipped"), ("automation", "skipped")}:
        return True, "passed", "Fast validation passed; native build not required."
    if (scope, native) == ("full", "success"):
        return True, "passed", "Selected native host validation passed."
    if native == "failure":
        return False, "failed", "Required native validation failed; inspect the failed step."
    return False, "incomplete", "Required validation did not produce the expected result."


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--classify", required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--native", required=True)
    args = parser.parse_args()
    success, kind, detail = evaluate(args.classify, args.scope, args.native)
    print(f"CI result: {kind.upper()}: {detail}")
    print(f"Classification={args.classify}; scope={args.scope}; native={args.native}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as out:
            out.write(f"### CI: {kind.upper()}\n\n{detail}\n\n")
            out.write(f"Classification: `{args.classify}`; scope: `{args.scope}`; native: `{args.native}`.\n")
    if not success:
        level = "notice" if kind == "cancelled" else "error"
        print(f"::{level} title=CI {kind}::{detail}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
