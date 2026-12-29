#!/usr/bin/env python3
"""Open one reminder issue when the public Maven signing key nears expiration."""
from datetime import datetime, timezone
import json
import os
import re
import subprocess
import time

REPOSITORY = "Alexey-Matjuk/RiveAssetGenerator"
OWNER = "Alexey-Matjuk"
METADATA = "MAVEN_SIGNING_KEY_METADATA"
WINDOW = 60 * 24 * 60 * 60


def validate_metadata(record):
    if (not isinstance(record, dict) or set(record) != {"fingerprint", "expires_at"}
            or not isinstance(record["fingerprint"], str)
            or not re.fullmatch(r"[A-F0-9]{40}", record["fingerprint"])
            or type(record["expires_at"]) is not int
            or not 0 < record["expires_at"] <= 253402300799):
        raise ValueError("Invalid public signing-key metadata")
    return record


def public_metadata(listing):
    """Read the verified primary key fingerprint and GPG's UTC expiry epoch."""
    records = [line.split(":") for line in listing.splitlines()]
    primary = [record for record in records if record[0] == "pub"]
    fingerprints = [record[9] for record in records if record[0] == "fpr" and len(record) > 9]
    if len(primary) != 1 or len(primary[0]) < 7 or len(fingerprints) != 1:
        raise ValueError("Expected exactly one primary signing key")
    return validate_metadata({"fingerprint": fingerprints[0], "expires_at": int(primary[0][6])})


def gh(*args):
    return subprocess.run(["gh", *args], check=True, text=True, stdout=subprocess.PIPE).stdout


def list_issues():
    # Include closed issues and every page: one reminder per fingerprint/expiry.
    pages = json.loads(gh("api", "--paginate", "--slurp", f"repos/{REPOSITORY}/issues?state=all&per_page=100"))
    return [issue for page in pages for issue in page if "pull_request" not in issue]


def create_issue(title, body):
    return gh("issue", "create", "--repo", REPOSITORY, "--title", title, "--body", body, "--assignee", OWNER).strip()


def check(raw, now, *, existing=list_issues, create=create_issue):
    if not raw:
        raise ValueError(f"Missing {METADATA} environment variable; configure the Maven signing key first")
    record = validate_metadata(json.loads(raw))
    fingerprint, expiry = record["fingerprint"], record["expires_at"]
    date = datetime.fromtimestamp(expiry, timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    if expiry - now > WINDOW:
        return f"Maven signing key expires {date}; no reminder needed."

    marker = f"<!-- maven-signing-key:{fingerprint}:{expiry} -->"
    if any((issue.get("user") or {}).get("login") in (OWNER, "github-actions[bot]")
           and marker in (issue.get("body") or "") for issue in existing()):
        return "A reminder issue already exists for this signing key and expiry."

    status = "expired" if expiry <= now else "expires soon"
    title = f"Maven signing key {status}"
    body = f"""The Maven Central signing key expires at **{date}**.

Public fingerprint: `{fingerprint}`.

Rotate the key using the maintainer instructions in [Development](https://github.com/{REPOSITORY}/blob/main/docs/development.md):
1. Create a temporary fine-grained GitHub token for this repository with **Environments: Read and write** and save it as `MAVEN_SETUP_TOKEN` in the `maven-central` environment.
2. Run [Configure Maven Signing Key](https://github.com/{REPOSITORY}/actions/workflows/configure-maven-signing.yml) on `main` with operation `rotate`.
3. After the workflow succeeds, revoke the temporary GitHub token and close this issue.

The Sonatype user token is separate. Existing published artifacts do not need to be changed.

{marker}"""
    return f"Created reminder: {create(title, body)}"


def main():
    print(check(os.environ.get(METADATA, ""), time.time()))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Maven signing key check stopped: {error}") from None
